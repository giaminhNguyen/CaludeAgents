# Test-only hook: appends one line per hook event to $Log; at SubagentStop also records the models in the subagent transcript.
param([string]$Log)
$in = (New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json
$rec = [ordered]@{ ev = $in.hook_event_name; tool = $in.tool_name; agent_type = $in.agent_type; agent_id = $in.agent_id; sub = $in.tool_input.subagent_type }
if ($in.hook_event_name -eq 'SubagentStop' -and $in.agent_transcript_path -and (Test-Path -LiteralPath $in.agent_transcript_path)) {
  $rec.reply = $in.last_assistant_message
  $rec.models = @(Get-Content -LiteralPath $in.agent_transcript_path | ForEach-Object { try { ($_ | ConvertFrom-Json).message.model } catch { } } |
      Where-Object { $_ -and $_ -ne '<synthetic>' } | Select-Object -Unique)
}
$line = ConvertTo-Json $rec -Compress
for ($i = 0; $i -lt 50; $i++) { try { Add-Content -LiteralPath $Log -Value $line -ErrorAction Stop; break } catch { Start-Sleep -Milliseconds 40 } }
