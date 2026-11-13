# Test-only barrier: registers this worker with a marker file, then waits until $Need workers are registered at once.
# Prints RELEASED only when the workers really overlap, so concurrency tests do not depend on timing or sleep commands.
param([string]$Dir, [int]$Need, [int]$TimeoutSec = 60)
New-Item -ItemType Directory -Force $Dir | Out-Null
Set-Content (Join-Path $Dir ([guid]::NewGuid().ToString('N') + '.m')) (Get-Date -Format o)
$deadline = (Get-Date).AddSeconds($TimeoutSec)
while ((Get-Date) -lt $deadline) {
  $n = @(Get-ChildItem $Dir -Filter *.m).Count
  if ($n -ge $Need) { "RELEASED peers=$n"; exit 0 }
  Start-Sleep -Milliseconds 200
}
"TIMEOUT peers=$(@(Get-ChildItem $Dir -Filter *.m).Count)"
exit 1
