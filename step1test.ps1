# Step 1 check: proxy alone does what the launch options did (-local mount, no_network, net_media lan).
# usage: step1test.ps1 <tag> [args="..."]   (default launch options: -multiplayer only)
$tag = $args[0]; $la = '-multiplayer'; foreach ($opt in $args) { if ("$opt" -match '^args=(.*)$') { $la = $Matches[1] } }
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$T = "$G\mods-src\_coop\tools\tg.ps1"; $M = "$G\mods-src\_coop\mp2.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
function Tg { & powershell -NoProfile -File $T @args }
if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
if (Test-Path "$G\local") { "local exists - abort"; exit 1 }
New-Item -ItemType Directory -Force "$G\local" | Out-Null
Copy-Item "$G\mods-src\_coop\menutest\menu" "$G\local\menu" -Recurse
Copy-Item "$G\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
$env:TG_ARGS = $la
try {
  Tg start
  $A = (Get-Process -Name Thief1Remastered | Select-Object -First 1).Id
  Start-Sleep -Seconds 2
  Tg shot "$Q\$tag`_main.png" 1280 | Out-Null
  & powershell -NoProfile -File $M console $A; & powershell -NoProfile -File $M cmd $A "net_host"; & powershell -NoProfile -File $M console $A
  Start-Sleep -Seconds 2
  & powershell -NoProfile -File $M ports
} finally {
  $env:TG_ARGS = $null
  & powershell -NoProfile -File $M kill | Out-Null
  Start-Sleep -Seconds 2
  Remove-Item "$G\local" -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\dxgi.dll" -Force -ErrorAction SilentlyContinue
  "cleanup: local=$(Test-Path "$G\local") dxgi=$(Test-Path "$G\dxgi.dll")"
  "=== proxy log:"; Get-Content "$SG\tfcoop_*.log" | Select-Object -First 30
  "=== kexengine.log net lines:"
  Select-String -Path "$SG\kexengine.log" -Pattern 'darksession|created player|net_host|Couldn|playfab|lan|\[rmlui\] WARN' | Select-Object -Last 15 | ForEach-Object { $_.Line }
}
