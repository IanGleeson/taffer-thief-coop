# Install-path test: tfcoop.kpf enabled in cam_mod.ini (backup restored afterwards), dxgi.dll + local\ menu,
# NO launch options. Checks that the proxy switches itself on, then plays single player (regression).
# usage: modtest.ps1 <tag>
$tag = $args[0]
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$T = "$G\_dromed\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$INI = "$SG\cam_mod.ini"; $BAK = "$Q\cam_mod.ini.$tag.bak"
function Tg { & powershell -NoProfile -File $T @args }
if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
if ((Test-Path "$G\local") -or (Test-Path "$G\res")) { "local\ or res\ exists - abort"; exit 1 }
& python -I "$G\mods-src\build.py" dist _coop/tfcoop
Copy-Item $INI $BAK -Force
$text = [System.IO.File]::ReadAllText($INI)
$text = $text -replace '(?m)^mod_path kpf:/mods/', 'mod_path kpf:/mods/tfcoop+kpf:/mods/'
[System.IO.File]::WriteAllText($INI, $text)
"mod_path now: " + (Select-String -Path $INI -Pattern '^mod_path ').Line
Copy-Item "$G\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
Copy-Item "$G\mods-src\_coop\tfcoop\local" "$G\local" -Recurse
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
$env:TG_ARGS = $null
try {
  Tg start
  Tg shot "$Q\$tag`_main.png" 1280 | Out-Null
  Tg load
  Tg shot "$Q\$tag`_play1.png" 1280 | Out-Null
  Tg hold 11 2500 | Out-Null
  Tg shot "$Q\$tag`_play2.png" 1280 | Out-Null
  "--- quick load (Alt+L) through the proxy's quick_load wrapper"; Tg qload
  Tg run 6
} finally {
  Tg quit | Out-Null
  Start-Sleep -Seconds 2
  Copy-Item $BAK $INI -Force
  Remove-Item "$G\dxgi.dll" -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\local" -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\mods\tfcoop.kpf" -Force -ErrorAction SilentlyContinue
  "cleanup: ini restored=$(((Get-FileHash $INI).Hash) -eq ((Get-FileHash $BAK).Hash)) dxgi=$(Test-Path "$G\dxgi.dll") local=$(Test-Path "$G\local") kpf=$(Test-Path "$G\mods\tfcoop.kpf")"
  "=== proxy log:"; Get-Content "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch 'ghosts|queues|flow' } | Select-Object -First 25
  "=== darkscript COOP / errors:"; Select-String -Path "$SG\darkscript.log" -Pattern 'COOP|rror' -ErrorAction SilentlyContinue | Select-Object -First 25 | ForEach-Object { $_.Line }
}
