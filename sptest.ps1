# Single-player check on the user's installed co-op: only dxgi.dll is swapped for the new build (old one put back).
$tag = $args[0]
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$T = "$G\_dromed\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$K = "C:\Users\Ian_G\AppData\Local\Temp\claude\s\221450352793\scratchpad\keep_sp"
function Tg { & powershell -NoProfile -File $T @args }
if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
New-Item -ItemType Directory -Force $K | Out-Null
Copy-Item "$G\dxgi.dll" "$K\dxgi.dll" -Force
$QS = "$SG\saves\quick.sav"; Copy-Item $QS "$K\quick.sav" -Force; $qsHash = (Get-FileHash $QS).Hash
$logsBefore = @(Get-ChildItem "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
Copy-Item "$G\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
$env:TG_ARGS = $null
try {
  Tg start
  Tg load
  Tg shot "$Q\$tag`_play1.png" 1280 | Out-Null
  Tg hold 11 2500 | Out-Null
  Tg shot "$Q\$tag`_play2.png" 1280 | Out-Null
  "--- quick load (Alt+L)"; Tg qload
  Tg run 6
  Tg shot "$Q\$tag`_play3.png" 1280 | Out-Null
} finally {
  Tg quit | Out-Null
  Start-Sleep -Seconds 3
  Copy-Item "$K\dxgi.dll" "$G\dxgi.dll" -Force
  if ((Get-FileHash $QS).Hash -ne $qsHash) { Copy-Item "$K\quick.sav" $QS -Force; "quick.sav changed - restored" } else { "quick.sav unchanged" }
  "dxgi.dll restored: " + ((Get-FileHash "$G\dxgi.dll").Hash -eq (Get-FileHash "$K\dxgi.dll").Hash)
  $new = Get-ChildItem "$SG\tfcoop_*.log" | Where-Object { $logsBefore -notcontains $_.Name } | Sort-Object LastWriteTime | Select-Object -Last 1
  if ($new) { "=== proxy log $($new.Name):"; Get-Content $new.FullName | Select-Object -First 40 }
  if (Get-ChildItem "$G\*.dmp" -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-5) }) { "CRASH DUMP FOUND" }
}
