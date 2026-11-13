# Measures framework hook overhead per operation, as Claude Code runs it (Git Bash), for any git revision of the bundle.
# Usage: pwsh -NoProfile -File tests/bench-hooks.ps1 [-Rev HEAD] [-Runs 5]
# Prints, per operation, which hooks fire and the median wall time of running them one after another.
param([string]$Rev = 'HEAD', [int]$Runs = 5)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$bash = Join-Path (Split-Path (Split-Path (Split-Path (git --exec-path)))) 'bin\bash.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ("bench-hooks-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $work | Out-Null
Push-Location $repo
try { git archive $Rev framework | tar -x -C $work } finally { Pop-Location }
$dir = (Join-Path $work 'framework') -replace '\\', '/'
$settings = (Get-Content -Raw "$dir/settings.json").Replace('{{CLAUDE_DIR}}', $dir) | ConvertFrom-Json

$proj = Join-Path $work 'proj'; New-Item -ItemType Directory -Force $proj | Out-Null
Push-Location $proj; git init -q; Pop-Location
$base = @{ session_id = 'bench'; cwd = $proj }
$ops = [ordered]@{
  'main Read'                 = @(@{ hook_event_name = 'PreToolUse'; tool_name = 'Read'; agent_type = 'commander'; tool_input = @{ file_path = "$proj\a.js" } })
  'main Bash'                 = @(@{ hook_event_name = 'PreToolUse'; tool_name = 'Bash'; agent_type = 'commander'; tool_input = @{ command = 'git status' } })
  'main Edit'                 = @(@{ hook_event_name = 'PreToolUse'; tool_name = 'Edit'; agent_type = 'commander'; tool_input = @{ file_path = "$proj\a.js" } })
  'worker Edit (developer)'   = @(@{ hook_event_name = 'PreToolUse'; tool_name = 'Edit'; agent_id = 'w'; agent_type = 'developer'; tool_input = @{ file_path = "$proj\a.js" } })
  'searcher Bash'             = @(@{ hook_event_name = 'PreToolUse'; tool_name = 'Bash'; agent_id = 'w'; agent_type = 'searcher'; tool_input = @{ command = 'git log --oneline' } })
  'Agent call, developer'     = @(
    @{ hook_event_name = 'PreToolUse'; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = 't1'; tool_input = @{ subagent_type = 'developer'; prompt = 'x' } },
    @{ hook_event_name = 'SubagentStart'; agent_id = 'b1'; agent_type = 'developer' },
    @{ hook_event_name = 'SubagentStop'; agent_id = 'b1'; agent_type = 'developer'; stop_hook_active = $false },
    @{ hook_event_name = 'PostToolUse'; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = 't1'; tool_input = @{ subagent_type = 'developer' }; tool_response = @{} })
  'Agent call, test-engineer' = @(
    @{ hook_event_name = 'PreToolUse'; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = 't2'; tool_input = @{ subagent_type = 'test-engineer'; prompt = 'x' } },
    @{ hook_event_name = 'SubagentStart'; agent_id = 'b2'; agent_type = 'test-engineer' },
    @{ hook_event_name = 'SubagentStop'; agent_id = 'b2'; agent_type = 'test-engineer'; stop_hook_active = $false },
    @{ hook_event_name = 'PostToolUse'; tool_name = 'Agent'; agent_type = 'commander'; tool_use_id = 't2'; tool_input = @{ subagent_type = 'test-engineer' }; tool_response = @{} })
}

# Hooks Claude Code would run for an event: matcher is a regex on the tool name (or agent type for Subagent* events).
function Hooks-For($evt) {
  $target = if ($evt.hook_event_name -like 'Subagent*') { $evt.agent_type } else { $evt.tool_name }
  foreach ($group in @($settings.hooks.($evt.hook_event_name))) {
    if (-not $group) { continue }
    $m = $group.matcher
    if (-not $m -or $m -eq '*' -or ($target -and $target -match $m)) { foreach ($h in $group.hooks) { $h.command } }
  }
}

"Revision: $(git -C $repo rev-parse --short $Rev)   runs: $Runs (median)"
foreach ($op in $ops.Keys) {
  $calls = foreach ($evt in $ops[$op]) { $e = $base + $evt; foreach ($c in Hooks-For $e) { [pscustomobject]@{ cmd = $c; json = (ConvertTo-Json $e -Compress -Depth 5) } } }
  $times = foreach ($i in 1..$Runs) {
    (Measure-Command { foreach ($c in $calls) { $c.json | & $bash -c $c.cmd *> $null } }).TotalMilliseconds
  }
  '{0,-28} hooks {1,2}   {2,6:N0} ms' -f $op, @($calls).Count, (($times | Sort-Object)[[int][math]::Floor($Runs / 2)])
}
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
