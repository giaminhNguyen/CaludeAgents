# Self-check for framework/hooks/agent-guard.ps1. Feeds hook events on stdin and asserts decisions.
# Usage: pwsh -NoProfile -File tests/agent-guard.tests.ps1 [-Shell powershell|pwsh]   (exit 0 = all pass)
param([string]$Shell = 'powershell')

$ErrorActionPreference = 'Stop'
$guard = Join-Path $PSScriptRoot '..\framework\hooks\agent-guard.ps1'
$state = Join-Path ([IO.Path]::GetTempPath()) ("agent-guard-test-" + [guid]::NewGuid())
$failed = 0

function Invoke-Guard([hashtable]$evt) {
  $json = ConvertTo-Json -InputObject $evt -Compress -Depth 5
  $out = $json | & $Shell -NoProfile -ExecutionPolicy Bypass -File $guard -StateDir $state 2>&1
  [pscustomobject]@{ code = $LASTEXITCODE; out = ($out | Out-String).Trim() }
}
function Check([string]$name, [bool]$ok, $detail) {
  if ($ok) { Write-Host "PASS $name" } else { Write-Host "FAIL $name :: $detail"; $script:failed++ }
}
function Denied($r) { $r.code -eq 0 -and $r.out -match '"permissionDecision":"deny"' }
function Silent($r) { $r.code -eq 0 -and $r.out -eq '' }
function Spawn([string]$type, [string]$tu, [string]$session = 's1') {
  Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = $session; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = $tu; tool_input = @{ subagent_type = $type; prompt = 'x' } }
}
function Start-Sub([string]$type, [string]$id, [string]$session = 's1') { Invoke-Guard @{ hook_event_name = 'SubagentStart'; session_id = $session; agent_type = $type; agent_id = $id } }
function Stop-Sub([string]$type, [string]$id, [string]$session = 's1') { Invoke-Guard @{ hook_event_name = 'SubagentStop'; session_id = $session; agent_type = $type; agent_id = $id } }

try {
  # Built-in and plugin agents stay usable; only the commander profile is refused as a subagent
  foreach ($t in 'general-purpose', 'Explore', 'Plan', 'claude-code-guide', 'some-plugin:agent') {
    $r = Spawn $t "c-$t" 'compat'; Check "$t allowed" (Silent $r) $r.out
    [void](Invoke-Guard @{ hook_event_name = 'PostToolUseFailure'; session_id = 'compat'; tool_name = 'Agent'; tool_use_id = "c-$t" })
  }
  $r = Spawn 'commander' 't0c'; Check 'commander cannot be spawned as subagent' (Denied $r) $r.out

  # Workers cannot spawn
  $r = Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = 's1'; tool_name = 'Agent'; agent_id = 'w1'; agent_type = 'developer'; tool_use_id = 'tw'; tool_input = @{ subagent_type = 'searcher' } }
  Check 'worker calling Agent denied' (Denied $r) $r.out
  $r = Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = 'cw'; tool_name = 'Agent'; agent_id = 'w1'; agent_type = 'developer'; tool_use_id = 'tcw'; tool_input = @{ subagent_type = 'commit-writer' } }
  Check 'worker calling commit-writer denied' (Denied $r) $r.out
  $r = Spawn 'commit-writer' 'tcw2' 'cw'; Check 'commander may call commit-writer' (Silent $r) $r.out

  # Concurrency: 3 allowed, 4th denied, slot frees on SubagentStop
  foreach ($i in 1..3) { $r = Spawn 'searcher' "t$i"; Check "spawn $i allowed" (Silent $r) $r.out }
  $r = Spawn 'developer' 't4'; Check '4th concurrent spawn denied' ((Denied $r) -and $r.out -match 'already active') $r.out
  $r = Start-Sub 'searcher' 'a1'; Check 'SubagentStart ok' (Silent $r) $r.out
  $r = Start-Sub 'searcher' 'a2'; $r = Start-Sub 'searcher' 'a3'
  $r = Stop-Sub 'searcher' 'a2'; Check 'SubagentStop ok' (Silent $r) $r.out
  $r = Spawn 'developer' 't5'; Check 'spawn allowed after a slot frees' (Silent $r) $r.out
  $r = Spawn 'debugger' 't6'; Check 'still capped at 3' (Denied $r) $r.out
  $r = Invoke-Guard @{ hook_event_name = 'PostToolUseFailure'; session_id = 's1'; tool_name = 'Agent'; tool_use_id = 't5' }
  $r = Spawn 'debugger' 't7'; Check 'failed launch releases its reservation' (Silent $r) $r.out
  $r = Spawn 'researcher' 'x1' 's2'; Check 'sessions are counted separately' (Silent $r) $r.out

  # Parallel spawns in one message must not exceed the cap
  $jobs = foreach ($i in 1..5) {
    $json = ConvertTo-Json -Compress -Depth 5 @{ hook_event_name = 'PreToolUse'; session_id = 'race'; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = "r$i"; tool_input = @{ subagent_type = 'searcher' } }
    Start-Job -ArgumentList $Shell, $guard, $state, $json { param($sh, $g, $st, $j) $j | & $sh -NoProfile -ExecutionPolicy Bypass -File $g -StateDir $st }
  }
  $outs = $jobs | Wait-Job | Receive-Job; $jobs | Remove-Job
  $deniedCount = @($outs | Where-Object { $_ -match '"deny"' }).Count
  Check 'parallel burst of 5 admits exactly 3' ($deniedCount -eq 2) "denied=$deniedCount"

  # Write scope for restricted workers
  $edit = { param($type, $path) Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = 's1'; tool_name = 'Edit'; agent_id = 'w2'; agent_type = $type; cwd = 'C:\repo'; tool_input = @{ file_path = $path } } }
  foreach ($p in 'C:\repo\tests\foo.py', 'C:\repo\src\foo.test.ts', 'C:\repo\src\__tests__\a.js', 'C:\repo\Tests\PlayerTests.cs', 'C:\repo\pkg\x_test.go', 'C:\repo\test_api.py', 'C:\repo\conftest.py', 'C:\repo\spec\fixtures\a.json') {
    $r = & $edit 'test-engineer' $p; Check "test-engineer may edit $p" (Silent $r) $r.out
  }
  foreach ($p in 'C:\repo\src\foo.ts', 'C:\repo\src\Player.cs', 'C:\repo\package.json', 'C:\repo\src\latest.py') {
    $r = & $edit 'test-engineer' $p; Check "test-engineer blocked from $p" (Denied $r) $r.out
  }
  $r = Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = 's1'; tool_name = 'Write'; agent_id = 'w2'; agent_type = 'test-engineer'; cwd = 'C:\test\repo'; tool_input = @{ file_path = 'C:\test\repo\src\app.js' } }
  Check 'repo living under a folder named test does not unlock product code' (Denied $r) $r.out
  foreach ($p in 'C:\repo\README.md', 'C:\repo\docs\setup.md', 'C:\repo\CHANGELOG', 'C:\repo\docs\api\index.rst', 'C:\repo\LICENSE.txt') {
    $r = & $edit 'documentation-writer' $p; Check "documentation-writer may edit $p" (Silent $r) $r.out
  }
  foreach ($p in 'C:\repo\src\main.py', 'C:\repo\settings.json', 'C:\repo\docsgen.py') {
    $r = & $edit 'documentation-writer' $p; Check "documentation-writer blocked from $p" (Denied $r) $r.out
  }
  $r = & $edit 'developer' 'C:\repo\src\main.py'; Check 'developer edits are not restricted by the guard' (Silent $r) $r.out
  $r = Invoke-Guard @{ hook_event_name = 'PreToolUse'; session_id = 's1'; tool_name = 'Edit'; agent_type = 'commander'; cwd = 'C:\repo'; tool_input = @{ file_path = 'C:\repo\src\main.py' } }
  Check 'main session edits are not restricted' (Silent $r) $r.out

  # Override detection
  $proj = Join-Path $state 'proj'
  [void](New-Item -ItemType Directory -Force (Join-Path $proj '.claude\agents'))
  $r = Invoke-Guard @{ hook_event_name = 'SessionStart'; session_id = 's3'; cwd = $proj }
  Check 'clean project gives no warning' (Silent $r) $r.out
  Set-Content (Join-Path $proj '.claude\settings.json') '{"agent":"reviewer"}'
  Set-Content (Join-Path $proj '.claude\agents\searcher.md') '---'
  $r = Invoke-Guard @{ hook_event_name = 'SessionStart'; session_id = 's3'; cwd = $proj }
  Check 'project agent key and shadowed agent are reported' ($r.out -match 'agent=reviewer' -and $r.out -match "shadows the framework agent (\\u0027|')searcher" -and $r.out -match 'systemMessage') $r.out
  Check 'override files left untouched' ((Get-Content -Raw (Join-Path $proj '.claude\settings.json')).Trim() -eq '{"agent":"reviewer"}') ''

  # Failure modes
  $r = 'not json' | & $Shell -NoProfile -ExecutionPolicy Bypass -File $guard -StateDir $state 2>&1
  Check 'garbage input on a lifecycle event does not block' ($LASTEXITCODE -eq 0) $r
  $r = '{"hook_event_name":"PreToolUse","tool_name":"Agent","tool_input":' | & $Shell -NoProfile -ExecutionPolicy Bypass -File $guard -StateDir $state 2>&1
  Check 'broken PreToolUse input fails closed (exit 2)' ($LASTEXITCODE -eq 2) $r
  $r = '{"hook_event_name":"PreToolUse","agent_id":"w","agent_type":"test-engineer","tool_name":"Write","tool_input":' | & $Shell -NoProfile -ExecutionPolicy Bypass -File $guard -StateDir $state 2>&1
  Check 'broken input from a restricted worker fails closed' ($LASTEXITCODE -eq 2) $r
  $r = '{"hook_event_name":"PreToolUse","tool_name":"Edit","agent_type":"commander","tool_input":' | & $Shell -NoProfile -ExecutionPolicy Bypass -File $guard -StateDir $state 2>&1
  Check 'broken input from a main-session edit does not block' ($LASTEXITCODE -eq 0) $r
} finally {
  Remove-Item -Recurse -Force $state -ErrorAction SilentlyContinue
}

Write-Host "`n$failed failed"
exit [int]($failed -gt 0)
