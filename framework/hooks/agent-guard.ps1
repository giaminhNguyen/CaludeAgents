# agent-guard.ps1 - enforces the Global Agent Framework rules that agent frontmatter cannot express:
#   PreToolUse Agent        only the main session may spawn; any agent type except the commander profile; at most 3 active
#   SubagentStart/Stop,     track active subagents per session (slot accounting for the limit above)
#   PostToolUseFailure
#   PreToolUse Edit/Write/  test-engineer: test files only; documentation-writer: doc files only (best effort, by path)
#   NotebookEdit            (registered in settings, not agent frontmatter: frontmatter hooks did not fire in testing)
#   SessionStart            warn when project/local config overrides the framework (never changes it)
# Reads one hook event as JSON on stdin. Windows PowerShell 5.1 and PowerShell 7 compatible.
# Main session vs worker: worker events carry agent_id; main-session events do not (verified on Claude Code 2.1.323).
param([string]$StateDir = (Join-Path ([IO.Path]::GetTempPath()) 'claude-agent-guard'))

$ErrorActionPreference = 'Stop'
$Allowed = @('searcher', 'researcher', 'developer', 'debugger', 'test-engineer', 'documentation-writer', 'commit-writer', 'opus-auditor')
$MaxActive = 3
$PendingTtl = 120      # seconds a reservation waits for its SubagentStart (covers calls denied after this hook allowed them)
$RunningTtl = 6 * 3600 # shortcut: a subagent killed without SubagentStop holds its slot this long; lower it if that happens
$TestPath = '(^|/)(tests?|__tests__|specs?|testing|testdata|test-?utils?|test-?helpers?|fixtures?|__fixtures__|mocks?|__mocks__|e2e)/|[._-](tests?|specs?)\.[^/.]+$|(^|/)test_[^/]*\.py$|(^|/)conftest\.py$|Tests?\.(cs|java|kt|swift)$'
$DocPath = '\.(md|mdx|markdown|rst|txt|adoc|asciidoc)$|(^|/)docs?/|(^|/)(README|CHANGELOG|CHANGES|CONTRIBUTING|LICENSE|NOTICE|AUTHORS|HISTORY)([./][^/]*)?$'

function Out-Json($obj) { [Console]::Out.Write((ConvertTo-Json -InputObject $obj -Compress -Depth 5)); exit 0 }
function Deny([string]$reason) {
  Out-Json @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = "agent-guard: $reason" } }
}

# Runs $change on this session's slot list under an exclusive file lock (released by the OS even if we crash).
function Update-Slots([string]$sessionId, [scriptblock]$change) {
  [void](New-Item -ItemType Directory -Force $StateDir)
  $name = if ($sessionId) { $sessionId -replace '[^\w-]', '_' } else { 'no-session' }
  $file = Join-Path $StateDir "$name.json"
  $fs = $null
  for ($i = 0; $i -lt 400 -and -not $fs; $i++) {
    try { $fs = [IO.File]::Open($file, 'OpenOrCreate', 'ReadWrite', 'None') } catch [IO.IOException] { Start-Sleep -Milliseconds 25 }
  }
  if (-not $fs) { throw "state file stayed locked: $file" }
  try {
    $text = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd()
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $slots = New-Object Collections.ArrayList
    if ($text.Trim()) {
      foreach ($s in (ConvertFrom-Json $text)) {
        $ttl = if ($s.id) { $RunningTtl } else { $PendingTtl }
        if ($s -and ($now - $s.ts) -lt $ttl) { [void]$slots.Add($s) }
      }
    }
    $result = & $change $slots $now
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject @($slots.ToArray()) -Compress -Depth 3))
    $fs.SetLength(0); $fs.Write($bytes, 0, $bytes.Length)
    return $result
  } finally { $fs.Close() }
}

$raw = ''
try {
  $raw = (New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)).ReadToEnd()
  $in = ConvertFrom-Json $raw
  $evt = [string]$in.hook_event_name

  if ($evt -eq 'PreToolUse' -and $in.tool_name -eq 'Agent') {
    if ($in.agent_id) { Deny "only the Commander (main session) may call agents. Worker '$($in.agent_type)' must report this need back to the Commander instead." }
    $type = [string]$in.tool_input.subagent_type
    if ($type -eq 'commander') { Deny "'commander' is the main-session profile and cannot run as a subagent. Delegate to a worker instead." }
    $busy = Update-Slots $in.session_id {
      param($slots, $now)
      if ($slots.Count -ge $MaxActive) { return (@($slots | ForEach-Object { $_.type }) -join ', ') }
      [void]$slots.Add([pscustomobject]@{ key = $in.tool_use_id; id = $null; type = $type; ts = $now })
    }
    if ($busy) { Deny "$MaxActive subagents are already active ($busy). Wait for one to finish before delegating more; run in parallel only independent tasks." }
    exit 0
  }

  if ($evt -eq 'PreToolUse' -and $in.agent_id) {
    $path = [string]$in.tool_input.file_path
    if (-not $path) { $path = [string]$in.tool_input.notebook_path }
    $rel = $path
    if ($in.cwd -and $path.StartsWith([string]$in.cwd, [StringComparison]::OrdinalIgnoreCase)) { $rel = $path.Substring(([string]$in.cwd).Length) }
    $rel = ($rel -replace '\\', '/').TrimStart('/')
    if ($in.agent_type -eq 'test-engineer' -and $rel -notmatch $TestPath) {
      Deny "test-engineer may only change tests and test support; '$path' does not look like a test path. Report the needed change to the Commander instead."
    }
    if ($in.agent_type -eq 'documentation-writer' -and $rel -notmatch $DocPath) {
      Deny "documentation-writer may only change documentation; '$path' is not a doc file. Report the needed change to the Commander instead."
    }
    exit 0
  }

  if ($evt -eq 'SubagentStart') {
    [void](Update-Slots $in.session_id {
      param($slots, $now)
      $mine = @($slots | Where-Object { $_.id -eq $in.agent_id })[0]
      if (-not $mine) { $mine = @($slots | Where-Object { -not $_.id -and $_.type -eq $in.agent_type } | Sort-Object ts)[0] }
      if ($mine) { $mine.id = $in.agent_id; $mine.ts = $now }
      else { [void]$slots.Add([pscustomobject]@{ key = $null; id = $in.agent_id; type = $in.agent_type; ts = $now }) }
    })
    exit 0
  }

  if ($evt -eq 'SubagentStop' -or ($evt -eq 'PostToolUseFailure' -and $in.tool_name -eq 'Agent')) {
    [void](Update-Slots $in.session_id {
      param($slots)
      $gone = @($slots | Where-Object { ($evt -eq 'SubagentStop' -and $_.id -eq $in.agent_id) -or ($evt -ne 'SubagentStop' -and -not $_.id -and $_.key -eq $in.tool_use_id) })
      foreach ($s in $gone) { $slots.Remove($s) }
    })
    exit 0
  }

  if ($evt -eq 'SessionStart') {
    Get-ChildItem $StateDir -Filter *.json -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | Remove-Item -ErrorAction SilentlyContinue
    $root = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { [string]$in.cwd }
    $warn = @()
    foreach ($f in 'settings.json', 'settings.local.json') {
      $p = Join-Path $root ".claude\$f"
      if (-not (Test-Path -LiteralPath $p)) { continue }
      try { $j = Get-Content -Raw -LiteralPath $p | ConvertFrom-Json } catch { $warn += "$p is not valid JSON"; continue }
      if ($j.PSObject.Properties.Name -contains 'agent' -and $j.agent -ne 'commander') { $warn += "$p sets agent=$($j.agent), replacing the Commander profile" }
    }
    foreach ($a in $Allowed + 'commander') {
      $p = Join-Path $root ".claude\agents\$a.md"
      if (Test-Path -LiteralPath $p) { $warn += "$p shadows the framework agent '$a'" }
    }
    if ($warn.Count) {
      $msg = 'Global Agent Framework: project configuration overrides it: ' + ($warn -join '; ') + '. Tell the user; do not change or delete project or managed configuration.'
      Out-Json @{ systemMessage = $msg; hookSpecificOutput = @{ hookEventName = 'SessionStart'; additionalContext = $msg } }
    }
    exit 0
  }
  exit 0
} catch {
  [Console]::Error.WriteLine("agent-guard failed: $($_.Exception.Message)")
  # Fail closed for Agent calls and restricted workers; main-session edits and lifecycle events are never blocked by a crash.
  if ($raw -match '"hook_event_name"\s*:\s*"PreToolUse"' -and $raw -match '"tool_name"\s*:\s*"Agent"|"agent_type"\s*:\s*"(test-engineer|documentation-writer)"') { exit 2 }
  exit 0
}
