# Co-op step 0 menu test (single copy, no proxy): menu override, kex.execute arguments,
# dofile as a proxy->Lua channel, animation poll loop. Installs the test menu only for the run.
# usage: menutest.ps1 <tag> [local] [links=N]
#   local: install into <game>\local and launch with -local (otherwise <game>\res)
#   links=N: Down presses from Continue to reach CO-OP TEST (default 6)
$tag = $args[0]; $useLocal = ($args -contains 'local'); $slot20 = ($args -contains 'slot20')   # slot20: copy the test save (game0005.sav) to game0020.sav, the page loads slot 20
$downs = 6; foreach ($opt in $args) { if ("$opt" -match '^links=(\d+)$') { $downs = [int]$Matches[1] } }
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$T = "$G\mods-src\_coop\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'
New-Item -ItemType Directory -Force $Q | Out-Null
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$ABS = "$SG\tfcoop_state.lua"; $REL = "$G\tfcoop_state.lua"
function Tg { & powershell -NoProfile -File $T @args }
function Shot([string]$name) { Tg shot "$Q\$tag`_$name.png" 1280 | Out-Null; "shot $name" }
function Key([string]$sc, [int]$n = 1) { for ($i = 0; $i -lt $n; $i++) { Tg hold $sc 60 | Out-Null; Start-Sleep -Milliseconds 150 } }

if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
$DST = if ($useLocal) { "$G\local" } else { "$G\res" }
if (Test-Path $DST) { "$DST already exists - abort"; exit 1 }
New-Item -ItemType Directory -Force $DST | Out-Null
Copy-Item "$G\mods-src\_coop\menutest\menu" "$DST\menu" -Recurse
[System.IO.File]::WriteAllText($ABS, "tfc_state = { n = 1, msg = `"abs file`" }`r`n")
[System.IO.File]::WriteAllText($REL, "tfc_state = { n = 2, msg = `"rel file`" }`r`n")
if ($useLocal) { $env:TG_ARGS = '-local' }
$S20 = "$SG\saves\game0020.sav"
if ($slot20) { if (Test-Path $S20) { "game0020.sav exists - abort"; exit 1 }; Copy-Item "$SG\saves\game0005.sav" $S20 }
try {
  Tg start
  Start-Sleep -Seconds 2
  Shot 'main'
  Key 148 3          # Up x3: top link (Continue)
  Key 150 $downs     # Down: Continue, New Game, Load Game, Options, Intro, Extras -> CO-OP TEST
  Start-Sleep -Milliseconds 300
  Shot 'main_sel'
  Key 1C             # Enter
  Start-Sleep -Seconds 2
  Shot 'page1'
  [System.IO.File]::WriteAllText($ABS, "tfc_state = { n = 99, msg = `"abs file changed`" }`r`n")
  Start-Sleep -Seconds 2
  Shot 'page2'
  if ($slot20) {
    [System.IO.File]::WriteAllText($ABS, "tfc_state = { n = 100, msg = `"load`", loadslot = 20 }`r`n")
    Start-Sleep -Seconds 10
    Shot 'loaded'
    Remove-Item $S20 -Force -ErrorAction SilentlyContinue
  }
  Key 01             # Esc: back to the main menu
  Start-Sleep -Seconds 1
  Shot 'back'
} finally {
  Tg quit | Out-Null
  $env:TG_ARGS = $null
  Start-Sleep -Seconds 2
  Remove-Item $DST -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item $ABS, $REL -Force -ErrorAction SilentlyContinue
  if ($slot20) { Remove-Item $S20 -Force -ErrorAction SilentlyContinue; "game0020.sav present=$(Test-Path $S20)" }
  "cleanup: $DST present=$(Test-Path $DST) state files present=$((Test-Path $ABS) -or (Test-Path $REL))"
  "=== kexengine.log TFC / lua / local lines:"
  Select-String -Path "$SG\kexengine.log" -Pattern 'TFC_|tfc|modscript|\[lua|local|ERROR|WARN' -ErrorAction SilentlyContinue | Where-Object { $_.Line -notmatch 'font face' } | Select-Object -Last 40 | ForEach-Object { $_.Line }
}
