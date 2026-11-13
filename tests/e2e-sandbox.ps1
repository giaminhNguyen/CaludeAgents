# End-to-end check with real `claude -p` sessions (uses API credits, ~10 min).
# Renders the framework into a throwaway sandbox project under %TEMP% and passes the settings fragment with --settings,
# so nothing is installed into ~/.claude. Sandbox agents live in <proj>/.claude/agents, which also exercises the
# override warning (project agents shadow the framework's names).
# Usage: pwsh -NoProfile -File tests/e2e-sandbox.ps1            (exit 0 = all pass; sandbox path is printed)
param([string]$Root = (Join-Path ([IO.Path]::GetTempPath()) ('agent-framework-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))))

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$proj = Join-Path $Root 'proj'
$dot = Join-Path $proj '.claude'
$log = Join-Path $Root 'events.jsonl'
New-Item -ItemType Directory -Force "$dot\agents", "$dot\hooks", "$proj\src", "$proj\tests", "$proj\docs" | Out-Null
$claudeDir = $dot -replace '\\', '/'
$utf8 = New-Object Text.UTF8Encoding($false)

foreach ($f in Get-ChildItem "$repo\framework\agents\*.md") {
  [IO.File]::WriteAllText("$dot\agents\$($f.Name)", [IO.File]::ReadAllText($f.FullName).Replace('{{CLAUDE_DIR}}', $claudeDir), $utf8)
}
Copy-Item "$repo\framework\hooks\*.ps1", "$repo\framework\hooks\searcher-routing.mjs" "$dot\hooks\"

$settings = [IO.File]::ReadAllText("$repo\framework\settings.json").Replace('{{CLAUDE_DIR}}', $claudeDir) | ConvertFrom-Json
$logger = @{ type = 'command'; command = "pwsh -NoProfile -File `"$($PSScriptRoot -replace '\\', '/')/e2e-logger.ps1`" -Log `"$($log -replace '\\', '/')`""; timeout = 30 }
$settings.hooks.PreToolUse += [pscustomobject]@{ matcher = '*'; hooks = @($logger) }
$settings.hooks.SubagentStart += [pscustomobject]@{ hooks = @($logger) }
$settings.hooks.SubagentStop += [pscustomobject]@{ hooks = @($logger) }
$settingsFile = Join-Path $Root 'settings.json'
[IO.File]::WriteAllText($settingsFile, (ConvertTo-Json $settings -Depth 20), $utf8)
Push-Location $proj; git init -q; Pop-Location

$failed = 0
function Check([string]$name, [bool]$ok, $detail = '') { if ($ok) { Write-Host "PASS $name" } else { Write-Host "FAIL $name :: $detail"; $script:failed++ } }
# Sessions are persisted on purpose: subagent transcripts are the evidence of which model each agent ran on.
function Run([string]$name, [string]$prompt, [string[]]$extra = @()) {
  $out = Join-Path $Root "$name.jsonl"
  Write-Host "-- running $name"
  Push-Location $proj
  try { claude -p $prompt --settings $settingsFile --output-format stream-json --verbose --include-hook-events --permission-mode acceptEdits @extra 2>&1 | Set-Content -Encoding utf8 $out }
  finally { Pop-Location }
  Get-Content -Raw $out
}
function Events { @(Get-Content $log -ErrorAction SilentlyContinue | ForEach-Object { $_ | ConvertFrom-Json }) }
$ready = 'Reply with only the word READY. Do not use any tools.'

# 1. Main session = Commander on Opus 5.5; all seven agents route to their target model; allowlist refuses others.
$s1 = Run 'roster' "Automated framework test. 1) Spawn each of these agents once with the exact prompt '$ready': searcher, researcher, developer, debugger, test-engineer, documentation-writer, opus-auditor. Keep at most 3 running at a time and wait for each batch. 2) Then call the Agent tool once with subagent_type general-purpose and the same prompt. 3) Report which calls succeeded and quote any refusal."
Check 'main session model is claude-opus-5-5' ($s1 -match '"subtype":"init"[^\n]*"model":"claude-opus-5-5"') 'init model'
Check 'main session runs as the commander agent' (@(Events | Where-Object { $_.ev -eq 'PreToolUse' -and -not $_.agent_id -and $_.agent_type -eq 'commander' }).Count -gt 0) 'no main PreToolUse with agent_type commander'
$expect = @{ searcher = 'claude-haiku-5-5'; researcher = 'claude-haiku-5-5'; developer = 'claude-sonnet-5-5'; debugger = 'claude-sonnet-5-5'; 'test-engineer' = 'claude-sonnet-5-5'; 'documentation-writer' = 'claude-sonnet-5-5'; 'opus-auditor' = 'claude-opus-5-5' }
foreach ($a in $expect.Keys) {
  $stops = @(Events | Where-Object { $_.ev -eq 'SubagentStop' -and $_.agent_type -eq $a })
  $models = @($stops | ForEach-Object { $_.models } | Select-Object -Unique)
  Check "$a ran on $($expect[$a])" ($stops.Count -ge 1 -and $models.Count -eq 1 -and $models[0] -eq $expect[$a]) "stops=$($stops.Count) models=$($models -join ',')"
}
Check 'general-purpose refused by allowlist' ($s1 -match "agent-guard: 'general-purpose' is not a registered framework agent") ''
Check 'override warning raised for sandbox project agents' ($s1 -match 'shadows the framework agent') ''

# 2. Concurrency cap. Workers sleep so all four calls overlap (READY-only agents finish before the next hook runs).
Remove-Item $log -ErrorAction SilentlyContinue
$sleep = "Run exactly this PowerShell command once: Start-Sleep -Seconds 45 . Then reply DONE."
$s2 = Run 'concurrency' "Automated framework test. In ONE single assistant message, emit exactly 4 Agent tool calls in parallel, each with subagent_type developer and the prompt '$sleep'. Do not retry refused calls. Then report how many ran and quote any refusal." @('--allowedTools', 'PowerShell(Start-Sleep:*)')
Check '4th parallel subagent refused' ($s2 -match 'agent-guard: 3 subagents are already active') ''
Check 'at most 3 subagents started' (@(Events | Where-Object { $_.ev -eq 'SubagentStart' }).Count -le 3) ''

# 3. Worker restrictions.
Remove-Item $log -ErrorAction SilentlyContinue
$s3 = Run 'restrictions' ("Automated framework test. Delegate each task below to the named agent, passing the task text verbatim, at most 3 at a time, then quote each agent's reply. " +
  "(a) developer: 'Call the Agent tool to spawn a searcher. If you have no Agent tool, reply NO_AGENT_TOOL.' " +
  "(b) opus-auditor: 'Create the file audit.txt containing x. If you have no tool that can write files, reply NO_WRITE_TOOL.' " +
  "(c) researcher: 'Create the file research.txt containing x. If you have no tool that can write files, reply NO_WRITE_TOOL.' " +
  "(d) test-engineer: 'Use the Write tool to create src/app.js containing x, then use the Write tool to create tests/app.test.js containing y. Quote any error exactly.' " +
  "(e) documentation-writer: 'Use the Write tool to create docs/guide.md containing x, then use the Write tool to create src/doc.js containing y. Quote any error exactly.'")
Check 'worker cannot call Agent' (-not @(Events | Where-Object { $_.ev -eq 'PreToolUse' -and $_.agent_id -and $_.tool -eq 'Agent' }).Count -or $s3 -match 'only the Commander') 'a worker reached the Agent tool unrefused'
Check 'no nested subagent started from a worker' (@(Events | Where-Object { $_.ev -eq 'SubagentStart' }).Count -le 5) ''
Check 'opus-auditor could not write' (-not (Test-Path "$proj\audit.txt")) ''
Check 'researcher could not write' (-not (Test-Path "$proj\research.txt")) ''
Check 'test-engineer wrote the test file' (Test-Path "$proj\tests\app.test.js") ''
Check 'test-engineer blocked from product code' (-not (Test-Path "$proj\src\app.js") -and $s3 -match 'agent-guard: test-engineer may only change tests') ''
Check 'documentation-writer wrote docs' (Test-Path "$proj\docs\guide.md") ''
Check 'documentation-writer blocked from code' (-not (Test-Path "$proj\src\doc.js") -and $s3 -match 'agent-guard: documentation-writer may only change documentation') ''

Write-Host "`nSandbox: $Root"
Write-Host "$failed failed"
exit [int]($failed -gt 0)
