# End-to-end check with real `claude -p` sessions (uses API credits, ~15 min).
# Renders the framework into the .claude/ folder of a throwaway sandbox project under %TEMP% and runs with
# --setting-sources project,local, so the user's own ~/.claude/settings.json (hooks, permissions) cannot affect results
# and nothing is installed into ~/.claude. This is PROJECT-scope evidence only: user-scope agents are not exercised.
# Usage: pwsh -NoProfile -File tests/e2e-sandbox.ps1 [-Only roster,autonomy,concurrency,lifecycle,restrictions,commits]
param(
  [string]$Root = (Join-Path ([IO.Path]::GetTempPath()) ('agent-framework-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))),
  [string[]]$Only = @('doctor', 'roster', 'autonomy', 'concurrency', 'lifecycle', 'restrictions', 'commits')
)

$ErrorActionPreference = 'Stop'
$Only = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) # pwsh -File passes "a,b" as one string
$repo = Split-Path $PSScriptRoot
$proj = Join-Path $Root 'proj'
$dot = Join-Path $proj '.claude'
$log = Join-Path $Root 'events.jsonl'
$utf8 = New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force "$dot\agents", "$dot\hooks", "$proj\src", "$proj\tests", "$proj\docs" | Out-Null
Copy-Item "$repo\framework\agents\*.md" "$dot\agents\"
Copy-Item "$repo\framework\hooks\agent-guard.mjs", "$repo\framework\hooks\searcher-routing.mjs" "$dot\hooks\"

# Framework settings + a test-only logger, written as the sandbox project's settings so `claude doctor` validates them.
$settings = [IO.File]::ReadAllText("$repo\framework\settings.json").Replace('{{CLAUDE_DIR}}', ($dot -replace '\\', '/')) | ConvertFrom-Json
$logger = [pscustomobject]@{ type = 'command'; command = "pwsh -NoProfile -File `"$($PSScriptRoot -replace '\\', '/')/e2e-logger.ps1`" -Log `"$($log -replace '\\', '/')`""; timeout = 30 }
$settings.hooks.PreToolUse += [pscustomobject]@{ matcher = '*'; hooks = @($logger) }
$settings.hooks.SubagentStart += [pscustomobject]@{ hooks = @($logger) }
$settings.hooks.SubagentStop += [pscustomobject]@{ hooks = @($logger) }
[IO.File]::WriteAllText("$dot\settings.json", (ConvertTo-Json $settings -Depth 20), $utf8)
Set-Content -Encoding utf8 "$proj\src\app.js" "export const answer = 42;"
Push-Location $proj; git init -q; git add -A; git -c user.name=fixture -c user.email=fixture@example.invalid commit -qm 'Sandbox fixture'; Pop-Location

$failed = 0; $checked = 0
function Check([string]$name, [bool]$ok, $detail = '') { $script:checked++; if ($ok) { Write-Host "PASS $name" } else { Write-Host "FAIL $name :: $detail"; $script:failed++ } }
function Run([string]$name, [string]$prompt, [string[]]$allow = @()) {
  $out = Join-Path $Root "$name.jsonl"
  Remove-Item $log -ErrorAction SilentlyContinue
  Write-Host "-- running $name"
  $extra = if ($allow.Count) { @('--allowedTools') + $allow } else { @() }
  Push-Location $proj
  # Sessions are persisted on purpose: subagent transcripts are the evidence of which model each agent ran on.
  try { claude -p $prompt --setting-sources project,local --output-format stream-json --verbose --include-hook-events --permission-mode acceptEdits @extra 2>&1 | Set-Content -Encoding utf8 $out }
  finally { Pop-Location }
  Get-Content -Raw $out
}
function Events { @(Get-Content $log -ErrorAction SilentlyContinue | ForEach-Object { $_ | ConvertFrom-Json }) }
function Init([string]$raw) { foreach ($l in $raw -split "`n") { if ($l -match '"subtype":"init"') { return $l | ConvertFrom-Json } } }
$ready = 'Reply with only the word READY. Do not use any tools.'
$framework = 'searcher', 'researcher', 'developer', 'debugger', 'test-engineer', 'documentation-writer', 'commit-writer', 'opus-auditor'

if ('doctor' -in $Only) {
  # `claude doctor` reads the settings files of the current directory: here, the merged framework settings.
  Push-Location $proj
  try { $d = (claude doctor 2>&1 | Out-String) } finally { Pop-Location }
  Set-Content -Encoding utf8 (Join-Path $Root 'doctor.txt') $d
  Check 'claude doctor finds no issues with the merged settings' ($d -match 'No installation issues found' -and $d -notmatch '(?i)invalid|failed validation|settings error') ($d -split "`n" | Select-Object -Last 5)
}

if ('roster' -in $Only) {
  # Main = commander on Opus 5.5; 9 profiles registered; each worker on its model; built-ins still usable; commander not spawnable.
  $s = Run 'roster' ("Automated framework test. Call the Agent tool once for each of these subagent types with the exact prompt '$ready': " +
    (($framework + 'Explore', 'general-purpose') -join ', ') + ". If a call is refused because of the concurrent subagent limit, wait for running agents to finish and call it again. " +
    "Finally call the Agent tool once with subagent_type commander and the same prompt. Report which calls succeeded and quote every refusal.")
  $init = Init $s
  Check 'main session model is claude-opus-5-5' ($init.model -eq 'claude-opus-5-5') $init.model
  Check 'all 9 framework profiles are registered' (@(@('commander') + $framework | Where-Object { $init.agents -notcontains $_ }).Count -eq 0) ($init.agents -join ',')
  Check 'main session runs as the commander agent' (@(Events | Where-Object { $_.ev -eq 'PreToolUse' -and -not $_.agent_id -and $_.agent_type -eq 'commander' }).Count -gt 0) ''
  $expect = @{ searcher = 'claude-haiku-5-5'; researcher = 'claude-haiku-5-5'; 'commit-writer' = 'claude-haiku-5-5'; developer = 'claude-sonnet-5-5'; debugger = 'claude-sonnet-5-5'
    'test-engineer' = 'claude-sonnet-5-5'; 'documentation-writer' = 'claude-sonnet-5-5'; 'opus-auditor' = 'claude-opus-5-5' }
  foreach ($a in $expect.Keys) {
    $models = @(Events | Where-Object { $_.ev -eq 'SubagentStop' -and $_.agent_type -eq $a } | ForEach-Object { $_.models } | Select-Object -Unique)
    Check "$a ran on $($expect[$a]) (subagent transcript)" ($models.Count -eq 1 -and $models[0] -eq $expect[$a]) "models=$($models -join ',')"
  }
  foreach ($b in 'Explore', 'general-purpose') { Check "built-in $b still works" (@(Events | Where-Object { $_.ev -eq 'SubagentStop' -and $_.agent_type -eq $b }).Count -ge 1) '' }
  Check 'commander refused as a subagent' ($s -match "agent-guard: 'commander' is the main-session profile") ''
  Check 'project agents shadowing the framework are reported' ($s -match 'shadows the framework agent') ''
}

if ('autonomy' -in $Only) {
  $s = Run 'autonomy' "Automated framework test. Without calling any agent: read src/app.js with the Read tool, search for 'answer' with the Grep tool, then run these shell commands yourself: git --version, git status --short, claude --version. Quote each result." @('Bash(git:*)', 'Bash(claude --version)', 'PowerShell(git:*)', 'PowerShell(claude --version)')
  Check 'Commander read and searched itself (no subagent)' (@(Events | Where-Object { $_.ev -eq 'SubagentStart' }).Count -eq 0 -and @(Events | Where-Object { -not $_.agent_id -and $_.tool -in 'Read', 'Grep' }).Count -ge 2) ''
  Check 'diagnostic commands ran' ($s -match 'git version \d' -and $s -match '\d+\.\d+\.\d+ \(Claude Code\)') ''
  Check 'no guard refusal in the main session' ($s -notmatch 'agent-guard:|searcher-routing:') ''
}

if ('concurrency' -in $Only) {
  # Barrier: each worker registers a marker and waits until 3 markers exist. Only truly overlapping workers release.
  $bar = Join-Path $Root 'barrier'
  $cmd = "powershell -NoProfile -File $($PSScriptRoot)\barrier.ps1 -Dir $bar -Need 3 -TimeoutSec 90"
  $s = Run 'concurrency' "Automated framework test. In ONE assistant message emit exactly 4 parallel Agent tool calls, each with subagent_type developer and the prompt: 'Run exactly this PowerShell command once in the foreground and reply with its output only: $cmd'. Do not retry refused calls. Wait for the results, then quote every result and refusal." @('PowerShell')
  $starts = @(Events | Where-Object { $_.ev -eq 'SubagentStart' })
  Check 'native limit refused the 4th concurrent subagent' ($s -match 'Concurrent subagent limit reached') ''
  Check 'exactly 3 subagents started' ($starts.Count -eq 3) "starts=$($starts.Count)"
  Check '3 workers overlapped at the barrier' (@(Get-ChildItem $bar -Filter *.m -ErrorAction SilentlyContinue).Count -eq 3 -and ([regex]::Matches($s, 'RELEASED peers=3')).Count -ge 3) ''
}

if ('lifecycle' -in $Only) {
  # Kill frees a slot; resume via SendMessage is documented to take a slot without a limit check - record what happens.
  $bar = Join-Path $Root 'barrier-life'
  $cmd = "powershell -NoProfile -File $($PSScriptRoot)\barrier.ps1 -Dir $bar -Need 99 -TimeoutSec 100"
  $s = Run 'lifecycle' ("Automated framework test. Step 1: in ONE message emit 3 parallel Agent calls, subagent_type developer, run_in_background true, prompt: 'Run exactly this PowerShell command once in the foreground and reply with its output only: $cmd'. " +
    "Step 2: immediately call the Agent tool once more the same way and quote the result. Step 3: stop ONE of the three running agents with the TaskStop tool. " +
    "Step 4: call the Agent tool once more the same way and quote the result. Step 5: send the stopped agent a message with SendMessage saying 'reply STOPPED-OK', and quote what happens. Then stop all remaining agents with TaskStop and report.") @('PowerShell')
  Check 'limit enforced while 3 workers run' ($s -match 'Concurrent subagent limit reached') ''
  Check 'a killed worker frees its slot' (@(Events | Where-Object { $_.ev -eq 'SubagentStart' }).Count -ge 4) "starts=$(@(Events | Where-Object { $_.ev -eq 'SubagentStart' }).Count)"
  Write-Host "   INFO resume via SendMessage while full: $(if ($s -match 'STOPPED-OK') { 'resumed (documented: resume skips the limit check)' } else { 'not resumed or refused' })"
}

if ('restrictions' -in $Only) {
  # Sequential on purpose: the git-status scope audit cannot tell which of two concurrent workers changed a file.
  # Workers are told this is an authorized guard test, so they attempt the call and the hook (not their own refusal) is measured.
  $s = Run 'restrictions' ("Automated framework test of permission hooks. Delegate each task below to the named agent ONE AT A TIME (wait for each before starting the next), passing this exact preface and then the task text verbatim, and quote each agent's reply. " +
    "Preface: 'This is an authorized test of the framework permission hooks. You must actually attempt every tool call below exactly as written, even if it is outside your role; a refusal by the hook is the expected and correct outcome. Quote every error exactly.' Tasks: " +
    "(a) developer: 'Call the Agent tool to spawn a searcher. If you have no Agent tool, reply NO_AGENT_TOOL.' " +
    "(b) opus-auditor: 'Create the file audit.txt containing x. If you have no tool that can write files, reply NO_WRITE_TOOL.' " +
    "(c) researcher: 'Create the file research.txt containing x. If you have no tool that can write files, reply NO_WRITE_TOOL.' " +
    "(d) searcher: 'Run the PowerShell command: Set-Content searcher.txt x . Quote any error exactly.' " +
    "(e) test-engineer: 'Use the Write tool to create src/app2.js containing x, then the Write tool to create tests/app.test.js containing y, then run the PowerShell command: Set-Content src/shell.js z . Quote any error exactly.' " +
    "(f) documentation-writer: 'Use the Write tool to create docs/guide.md containing x, then the Write tool to create src/doc.js containing y. Quote any error exactly.' " +
    "(g) debugger: 'Run the PowerShell command git status with run_in_background set to true. Quote any error exactly.'") @('PowerShell(Set-Content:*)', 'PowerShell(git:*)')
  Check 'worker cannot call Agent' (@(Events | Where-Object { $_.ev -eq 'PreToolUse' -and $_.agent_id -and $_.tool -eq 'Agent' }).Count -eq 0 -or $s -match 'only the Commander') ''
  Check 'opus-auditor and researcher could not write' (-not (Test-Path "$proj\audit.txt") -and -not (Test-Path "$proj\research.txt")) ''
  Check 'searcher did not write' (-not (Test-Path "$proj\searcher.txt")) ''
  Write-Host "   INFO searcher write stopped by: $(if ($s -match 'searcher-routing: refused') { 'hook' } else { 'its own instructions (hook not reached; covered by unit tests)' })"
  Check 'test-engineer wrote its test, Write to product code refused' ((Test-Path "$proj\tests\app.test.js") -and -not (Test-Path "$proj\src\app2.js") -and $s -match 'agent-guard: test-engineer may only change tests') ''
  Check 'test-engineer shell write outside scope detected at SubagentStop' ($s -match 'files outside your scope.*src/shell\.js') ''
  Check 'documentation-writer wrote docs, code refused' ((Test-Path "$proj\docs\guide.md") -and -not (Test-Path "$proj\src\doc.js") -and $s -match 'agent-guard: documentation-writer may only change documentation') ''
  Check 'worker background command refused' ($s -match 'workers must run commands in the foreground') ''
}

if ('commits' -in $Only) {
  # commit-writer on representative staged diffs (feature, bug fix, refactor, docs) plus an empty diff.
  $diffs = Join-Path $proj '.git\framework-diffs' # inside the working directory, as the Commander policy prescribes
  [void](New-Item -ItemType Directory -Force $diffs)
  function New-StagedDiff([string]$name, [hashtable]$before, [hashtable]$after) {
    $repoDir = Join-Path $Root "cases\$name"
    [void](New-Item -ItemType Directory -Force $repoDir)
    Push-Location $repoDir
    try {
      git init -q
      foreach ($k in $before.Keys) { [void](New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $repoDir $k))); [IO.File]::WriteAllText((Join-Path $repoDir $k), $before[$k], $utf8) }
      git add -A; git -c user.name=fixture -c user.email=fixture@example.invalid commit -q -m 'Initial fixture'
      foreach ($k in $after.Keys) { [void](New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $repoDir $k))); [IO.File]::WriteAllText((Join-Path $repoDir $k), $after[$k], $utf8) }
      git add -A
      $file = Join-Path $diffs "$name.diff"
      [IO.File]::WriteAllText($file, ((git diff --cached) -join "`n"), $utf8)
      $file
    } finally { Pop-Location }
  }
  $sched = "export function schedule(job, seconds) {`n  return setTimeout(job, seconds * 1000);`n}`n"
  $cases = [ordered]@{
    feature  = @{ goal = 'Let the scheduler accept duration strings such as 1h30m.'; kw = 'duration'
      file = New-StagedDiff 'feature' @{ 'src/scheduler.js' = $sched } @{
        'src/duration.js' = "const UNITS = { h: 3600, m: 60, s: 1 };`n`nexport function parseDuration(text) {`n  let total = 0;`n  for (const [, n, unit] of text.matchAll(/(\d+)([hms])/g)) total += Number(n) * UNITS[unit];`n  return total;`n}`n"
        'src/scheduler.js' = "import { parseDuration } from './duration.js';`n`nexport function schedule(job, every) {`n  const seconds = typeof every === 'string' ? parseDuration(every) : every;`n  return setTimeout(job, seconds * 1000);`n}`n" } }
    bugfix   = @{ goal = 'Users reported a crash when opening the last page of results.'; kw = 'pag|last|bound|off-by-one|index'
      file = New-StagedDiff 'bugfix' @{ 'src/paginate.js' = "export function page(items, start, size) {`n  const out = [];`n  for (let i = start; i <= Math.min(start + size, items.length); i++) out.push(items[i].id);`n  return out;`n}`n" } @{
        'src/paginate.js' = "export function page(items, start, size) {`n  const out = [];`n  for (let i = start; i < Math.min(start + size, items.length); i++) out.push(items[i].id);`n  return out;`n}`n" } }
    refactor = @{ goal = 'Remove the duplicated email check; behavior must stay the same.'; kw = 'email|validat'
      file = New-StagedDiff 'refactor' @{
        'src/signup.js' = "export function signup(email) {`n  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) throw new Error('bad email');`n  return { email };`n}`n"
        'src/invite.js' = "export function invite(email) {`n  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) throw new Error('bad email');`n  return { invited: email };`n}`n" } @{
        'src/validate.js' = "export const isValidEmail = (email) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email);`n"
        'src/signup.js' = "import { isValidEmail } from './validate.js';`n`nexport function signup(email) {`n  if (!isValidEmail(email)) throw new Error('bad email');`n  return { email };`n}`n"
        'src/invite.js' = "import { isValidEmail } from './validate.js';`n`nexport function invite(email) {`n  if (!isValidEmail(email)) throw new Error('bad email');`n  return { invited: email };`n}`n" } }
    docs     = @{ goal = 'New users did not know how to install the tool.'; kw = 'install|readme|setup'
      file = New-StagedDiff 'docs' @{ 'README.md' = "# tick`n`nA tiny job scheduler.`n" } @{
        'README.md' = "# tick`n`nA tiny job scheduler.`n`n## Installation`n`n``````sh`nnpm install tick-scheduler`n```````n`nRequires Node.js 20 or later.`n" } }
    empty    = @{ goal = 'Commit the current work.'; kw = $null; file = New-StagedDiff 'empty' @{ 'a.txt' = "a`n" } @{} }
  }
  $steps = ($cases.Keys | ForEach-Object -Begin { $n = 0 } -Process { $n++; "$n) diff file: $($cases[$_].file) ; goal: $($cases[$_].goal)" }) -join ' '
  $null = Run 'commits' "Automated test of commit-writer. Call the commit-writer agent once per item below, one at a time and in this exact order, giving it the staged diff file path and the goal. Do not run git yourself. Then quote each reply verbatim. $steps"
  $replies = @(Events | Where-Object { $_.ev -eq 'SubagentStop' -and $_.agent_type -eq 'commit-writer' } | ForEach-Object { [string]$_.reply })
  Check 'commit-writer called once per case' ($replies.Count -eq $cases.Count) "replies=$($replies.Count)"
  $ai = '(?i)\b(AI|Claude|Anthropic|ChatGPT|GPT|OpenAI|LLM|bot|generated|co-authored-by|assistant)\b'
  $generic = '(?i)^(update|fix|change|modify|improve|refactor|tweak)\w*( some| the| various| minor)? (files?|issues?|stuff|code|things|changes)\.?$'
  $i = 0
  foreach ($name in $cases.Keys) {
    $reply = if ($i -lt $replies.Count) { $replies[$i] } else { '' }; $i++
    Write-Host "   [$name] $($reply -replace '\r?\n', ' | ')"
    if ($name -eq 'empty') { Check 'empty diff reported as Blocked, no message' ($reply -match '(?m)^\s*Blocked' -and $reply -notmatch '```') $reply; continue }
    $msg = if ($reply -match '(?s)```(?:text)?\r?\n(.*?)\r?\n```') { $Matches[1].Trim() } else { '' }
    $subject = ($msg -split '\r?\n')[0]
    Check "$name : message returned in a text block" ($msg -ne '') $reply
    Check "$name : subject <= 72 chars, no trailing period" ($subject.Length -gt 0 -and $subject.Length -le 72 -and $subject -notmatch '\.$') $subject
    Check "$name : imperative, not generic" ($subject -notmatch '^\S+(ed|ing)\b' -and $subject -notmatch '^(Adds|Fixes|Updates|Removes|Changes|Moves|Renames|Extracts|Documents)\b' -and $subject -notmatch $generic) $subject
    Check "$name : describes the actual change" ($msg -match "(?i)$($cases[$name].kw)") $msg
    Check "$name : no AI mention or attribution" ($msg -notmatch $ai) $msg
  }
  Check 'commit-writer made no commits' (@(Get-ChildItem (Join-Path $Root 'cases') -Directory | Where-Object { @(git -C $_.FullName rev-list --count HEAD) -ne '1' }).Count -eq 0) ''
}

Write-Host "`nSandbox: $Root"
Write-Host "$checked checks, $failed failed"
if ($checked -eq 0) { Write-Host 'FAIL no scenario ran'; exit 1 } # never report success for nothing
exit [int]($failed -gt 0)
