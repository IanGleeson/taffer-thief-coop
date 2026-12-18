# Install-path test in the TEST COPY of the game (make_testgame.py; TFCOOP_GAME, default D:\ThiefTest): the package as
# players get it (dxgi.dll + tfengine\plugins\tfcoop.dll + mods\tfcoop.kpf with the co-op pages), tfcoop enabled in cam_mod.ini, NO launch options. Checks
# that the proxy switches itself on, then plays single player (regression). Never touches the real game folder.
# Shared with the real game: Saved Games (cam_mod.ini is backed up and put back; the test save and quick.sav must not change).
# usage: modtest.ps1 <tag>
$tag = $args[0]
$SRC = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$G = if ($env:TFCOOP_GAME) { $env:TFCOOP_GAME } else { 'D:\ThiefTest' }
$env:TFCOOP_GAME = $G   # tg start launches the test copy's exe
$T = "$SRC\mods-src\_coop\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$INI = "$SG\cam_mod.ini"; $BAK = "$Q\cam_mod.ini.$tag.bak"
function Tg { & powershell -NoProfile -File $T @args }
if ($G -eq $SRC) { "TFCOOP_GAME is the real game folder - this test only runs in a test copy"; exit 1 }
if (-not (Test-Path "$G\Thief1Remastered.exe")) { "no test copy at $G - run: python -I mods-src/_coop/make_testgame.py"; exit 1 }
if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
if ((Test-Path "$G\local") -or (Test-Path "$G\res")) { "local\ or res\ exists in the test copy - abort (an interrupted run? remove them)"; exit 1 }
$QS = "$SG\saves\game0005.sav"; $qsHash = (Get-FileHash $QS).Hash   # the test save (File 6)
Copy-Item $INI $BAK -Force
$text = [System.IO.File]::ReadAllText($INI)
if ($text -notmatch '(?m)^mod_path .*kpf:/mods/tfcoop') { $text = $text -replace '(?m)^mod_path kpf:/mods/', 'mod_path kpf:/mods/tfcoop+kpf:/mods/'; [System.IO.File]::WriteAllText($INI, $text) }
"mod_path now: " + (Select-String -Path $INI -Pattern '^mod_path ').Line
Remove-Item "$G\mods\tfcoop.kpf" -Force -ErrorAction SilentlyContinue   # v55: never written into (test-copy files may be hardlinks)
& python -I "$SRC\mods-src\_coop\package.py" --kpf "$G\mods\tfcoop.kpf"
Copy-Item "$SRC\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
New-Item -ItemType Directory "$G\tfengine\plugins" -Force | Out-Null; Copy-Item "$SRC\mods-src\_coop\tfcoop.dll" "$G\tfengine\plugins\tfcoop.dll" -Force   # v54: dxgi.dll = Taffer's Engine, co-op = its plugin
[System.IO.File]::WriteAllText("$G\steam_appid.txt", "4200960")   # started from the exe
$logsBefore = @(Get-ChildItem "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$env:TG_ARGS = $null
try {
  Tg start
  Tg shot "$Q\$tag`_main.png" 1280 | Out-Null
  Tg load
  Tg shot "$Q\$tag`_play1.png" 1280 | Out-Null
  Tg hold 11 2500 | Out-Null
  Tg shot "$Q\$tag`_play2.png" 1280 | Out-Null
  "--- load File 6 again from the pause menu (F9 would load the user's own quick save)"; Tg qload
  Tg run 6
} finally {
  Tg quit | Out-Null
  Start-Sleep -Seconds 2
  Copy-Item $BAK $INI -Force
  Remove-Item "$G\dxgi.dll", "$G\steam_appid.txt" -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\local", "$G\tfengine" -Recurse -Force -ErrorAction SilentlyContinue   # v54: tfengine\plugins\tfcoop.dll
  "cleanup: ini restored=$(((Get-FileHash $INI).Hash) -eq ((Get-FileHash $BAK).Hash)) dxgi=$(Test-Path "$G\dxgi.dll") local=$(Test-Path "$G\local") test save unchanged=$((Get-FileHash $QS).Hash -eq $qsHash)"
  $new = Get-ChildItem "$SG\tfcoop_*.log" | Where-Object { $logsBefore -notcontains $_.Name } | Sort-Object LastWriteTime | Select-Object -Last 1
  if ($new) { "=== proxy log $($new.Name):"; Get-Content $new.FullName | Where-Object { $_ -notmatch 'ghosts|queues|flow' } | Select-Object -First 25 }
  "=== darkscript COOP / errors:"; Select-String -Path "$SG\darkscript.log" -Pattern 'COOP|rror' -ErrorAction SilentlyContinue | Select-Object -First 25 | ForEach-Object { $_.Line }
}
