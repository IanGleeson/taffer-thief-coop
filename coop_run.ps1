# One co-op test run on this PC: host via Steam, client from the exe, both join, both load the test save (File 6).
# usage: coop_run.ps1 <tag> [menu] [probe] [nopause] [manual] [test=<name>] [quiet] [wait=N] [newgame [mission=N] [ending]]
#   menu:  start the session through the Co-op pages (Host / Join / Load Game) instead of console commands
#   probe: also install the probe scripts (on-screen/log probe, door and loot watch)
# Installs for the run only, and removes afterwards: dxgi.dll, steam_appid.txt (2nd copy), res\ (the tfcoop
# package staged by build.py, the test script tests\zz_coop_tests.nut, the probe), tfengine\ (the engine's plugin and page files); the
# candidate tfcoop.kpf (with the co-op pages) replaces the test copy's for the run. Launch option: -multiplayer only
# (the proxy patches what -local / -lg-unset no_network / -lg-set net_media=lan used to do).
$tag = $args[0]; $nopause = ($args -contains 'nopause'); $probe = ($args -contains 'probe'); $menu = ($args -contains 'menu')
$wait = 0; foreach ($opt in $args) { if ("$opt" -match '^wait=(\d+)$') { $wait = [int]$Matches[1] } }   # wait=N: watch both copies N more seconds (shots every 10 s)
$SRC = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'   # sources and tools (always the real tree)
# the game folder the run uses: TFCOOP_GAME, else the test copy D:\ThiefTest when it exists (make_testgame.py), else the real one
$G = if ($env:TFCOOP_GAME) { $env:TFCOOP_GAME } elseif (Test-Path 'D:\ThiefTest\Thief1Remastered.exe') { 'D:\ThiefTest' } else { $SRC }
if ($G -ne $SRC) { $env:TFCOOP_GAME = $G }   # tg start and mp2 launchB start this copy's exe
"game folder for this run: $G"
$T = "$SRC\mods-src\_coop\tools\tg.ps1"
# v58: TFCOOP_SRC = another checkout of this repository (a git worktree) whose co-op package, kpf and tests the run uses;
# TFCOOP_DLLS = the folder with the dxgi.dll, tfcoop.dll (and for plugtest coop_ping.dll) to install (default: that checkout)
$CO = if ($env:TFCOOP_SRC) { $env:TFCOOP_SRC } else { "$SRC\mods-src\_coop" }
$DL = if ($env:TFCOOP_DLLS) { $env:TFCOOP_DLLS } else { $CO }
if ($env:TFCOOP_SRC) { $env:TFCOOP_MODS_SRC = "$SRC\mods-src"; "co-op sources: $CO; DLLs: $DL" }
$Q = Join-Path $env:TEMP 'tfcoop_runs'          # screenshots
New-Item -ItemType Directory -Force $Q | Out-Null
$M = "$SRC\mods-src\_coop\mp2.ps1"   # NOTE: PowerShell names ignore case - never use $m, $t, $q, $g for anything else
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
. $T   # the harness, loaded once into this process: tg / tgp run its commands without starting a process each
# a picture of that copy's own window (no focus change; works while the other copy covers it)
$shotW = 1280; foreach ($opt in $args) { if ("$opt" -match '^shotw=(\d+)$') { $shotW = [int]$Matches[1] } }   # shotw=N: picture width (borders need full size)
function Shot([int]$id, [string]$name) { if (Get-Process -Id $id -ErrorAction SilentlyContinue) { $r = tgp $id wshot "$Q\$tag`_$name.png" $shotW; "shot $name $(Get-Date -Format HH:mm:ss.fff)" + $(if ($TGRC) { " ($r)" } else { '' }) } }
function CoopLog([int]$id) { $f = "$SG\tfcoop_$id.log"; if (Test-Path $f) { $fs = [System.IO.File]::Open($f, 'Open', 'Read', 'ReadWrite'); $sr = New-Object System.IO.StreamReader -ArgumentList $fs; $t = $sr.ReadToEnd(); $sr.Close(); $t } }
# TgP <pid> <cmd> ... below is the harness's own tgp (PowerShell names ignore case)
# keys: names (up/down/left/right/enter/esc/tab) or hex scan codes IN QUOTES ('14D' unquoted is the number 14)
function KeyP([int]$id, [string]$sc, [int]$n = 1) { tgp $id key $sc $n | Out-Null }
# wait for a line in that copy's proxy log written after $mark (tgLogSize before the action); prints how long it took
function WaitLog([int]$id, [long]$mark, [string]$re, [double]$secs, [string]$what) {
  $sw = [Diagnostics.Stopwatch]::StartNew(); $ln = tgWaitLog "tfcoop_$id.log" $re $secs $mark
  if ($ln) { "  ($what after {0:N1} s)" -f $sw.Elapsed.TotalSeconds } else { "  ($what NOT seen in $secs s)" }
}
# Continue on a mission debrief, safely. Enter goes only to a highlighted Continue button: the debrief's first
# button is Save Game, and Enter there opens the save list with Quick Save selected (run e11: one Right was
# lost while the window came to the front and the host ended up in the save list). A highlighted button has
# ~150 more bright-green pixels (Save Game 417 highlighted, Continue 266 not). Throws when it can't get there.
function DebriefContinue([int]$id) {
  for ($k = 0; $k -lt 16; $k++) {   # v18: up to ~5 s (a lagged client's debrief comes later)
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $n = tgBox 795 590 1075 630 'green' } finally { $env:TG_PID = $old }
    if ($n -gt 340) { KeyP $id enter; "  (debrief $id`: Continue highlighted ($n), Enter)"; return }
    KeyP $id right 1; Start-Sleep -Milliseconds 300
  }
  throw "debrief $id`: Continue never highlighted - nothing confirmed"
}

# View Stats on a mission debrief (or Objectives on the stats page: same middle button), with the same care:
# Enter only when the middle button is highlighted; from Save Game one Right gets there. Throws otherwise.
function DebriefStats([int]$id) {
  for ($k = 0; $k -lt 6; $k++) {
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $n = tgBox 505 590 785 630 'green' } finally { $env:TG_PID = $old }
    if ($n -gt 340) { KeyP $id enter; "  (debrief $id`: middle button highlighted ($n), Enter)"; return }
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $c = tgBox 795 590 1075 630 'green' } finally { $env:TG_PID = $old }
    if ($c -gt 340) { KeyP $id left 1 } else { KeyP $id right 1 }
    Start-Sleep -Milliseconds 300
  }
  throw "debrief $id`: View Stats never highlighted - nothing confirmed"
}

# batch D: Load Game on a failed mission's debrief (its first button), with the same care: Enter only when it is
# highlighted. Throws otherwise.
function DebriefLeft([int]$id) {
  for ($k = 0; $k -lt 8; $k++) {
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $n = tgBox 215 590 495 630 'green' } finally { $env:TG_PID = $old }
    if ($n -gt 340) { KeyP $id enter; "  (debrief $id`: first button highlighted ($n), Enter)"; return }
    KeyP $id left 1; Start-Sleep -Milliseconds 300
  }
  throw "debrief $id`: Load Game never highlighted - nothing confirmed"
}

# main menu -> Co-op page (Continue, New Game, Load Game, Co-op); waits for the page's own log line
$burst = ($args -contains 'openburst')   # v32: pictures every ~0.1 s while the Co-op page opens and after Host
function Burst([int]$id, [string]$name) { for ($k = 0; $k -lt 12; $k++) { Shot $id "$name$('{0:D2}' -f $k)" | Out-Null; Start-Sleep -Milliseconds 40 } }
# v38: the client in its own briefing after a restart: objectives, shop, buys two of the 7th item, back, Play
function ClientOwnShop([int]$id, [string]$tag2) {
  TgP $id toobj | Out-Null; KeyP $id enter; Start-Sleep -Milliseconds 1500; Shot $id "$tag2`_client_shop"
  KeyP $id down 6; KeyP $id enter 2; Start-Sleep -Milliseconds 600; Shot $id "$tag2`_client_bought"
  KeyP $id esc; Start-Sleep -Milliseconds 800; KeyP $id right 3; KeyP $id enter; Start-Sleep -Milliseconds 1200; Shot $id "$tag2`_client_play"
}
# v43 lobby ready check: each client presses Ready (its lobby focuses it), then the host presses Start (focused once a
# save is chosen); waits for the host's log to say so
function LobbyGo([int]$hostId, [int[]]$clients) {
  foreach ($c in $clients) {
    $mk = tgLogSize "tfcoop_$hostId.log"; KeyP $c enter
    WaitLog $hostId $mk 'lobby: .* is ready' 10 "copy $c ready"
  }
  Start-Sleep -Milliseconds 700
  $mk = tgLogSize "tfcoop_$hostId.log"; KeyP $hostId enter
  WaitLog $hostId $mk 'page: Start \(' 8 'host pressed Start'
}
function OpenCoop([int]$id) {
  $mark = tgLogSize "tfcoop_$id.log"
  KeyP $id up 3; KeyP $id down 3; KeyP $id enter
  if ($burst) { Burst $id "open$id`_" }
  WaitLog $id $mark 'session: page key' 5 'co-op page'; Start-Sleep -Milliseconds 300
}

if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
if (Test-Path "$G\res") { "res\ already exists - abort (the run stages the tfcoop package there)"; exit 1 }
if (Test-Path "$G\local") { "local\ already exists - abort (the run installs the co-op menu there)"; exit 1 }
# v55: the candidate tfcoop.kpf replaces the test copy's for the run (restored after): only in a test copy, and never over
# a backup a killed run left behind
$KPF = "$G\mods\tfcoop.kpf"; $KPFB = "$Q\tfcoop.kpf.$tag.bak"; $hadKpf = Test-Path $KPF
if ($G -eq $SRC) { "no test copy (D:\ThiefTest) - co-op runs swap tfcoop.kpf, so they only run in one: python -I mods-src/_coop/make_testgame.py"; exit 1 }
if (Test-Path $KPFB) { "a tfcoop.kpf backup from an earlier run is still there ($KPFB) - put it back in $G\mods first"; exit 1 }
Copy-Item "$DL\dxgi.dll" "$G\dxgi.dll" -Force
New-Item -ItemType Directory "$G\tfengine\plugins" -Force | Out-Null; Copy-Item "$DL\tfcoop.dll" "$G\tfengine\plugins\tfcoop.dll" -Force   # v54: dxgi.dll = Taffer's Engine, co-op = its plugin
# v58 plugtest: the example plugin coop_ping.dll runs on the host; the client starts without it (TFE_TEST_SKIP), allows
# plugins (acceptPlugins on), and downloads it (TFCOOP_PLUGGET_MISS; plugnodl: switched on from the shared folder instead)
$plugTest = $args -contains 'plugtest'
if ($plugTest) { Copy-Item "$DL\coop_ping.dll" "$G\tfengine\plugins\coop_ping.dll" -Force; "plugtest: coop_ping.dll installed" }
[System.IO.File]::WriteAllText("$G\steam_appid.txt", "4200960")
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
Remove-Item "$SG\tfcoop_last.txt", "$SG\tfcoop_recent.txt" -ErrorAction SilentlyContinue   # empty address field: the run types it
if ($args -contains 'recentseed') { [System.IO.File]::WriteAllText("$SG\tfcoop_recent.txt", "10.0.0.99`tOld Friend`r`n192.168.1.50:5069`tLAN party`r`n"); "recentseed: two recent hosts (the Join page's Recent list)" }   # v39
$CFG = "$SG\tp_coop.json"; $CFGB = "$Q\tp_coop.json.$tag.bak"; $hadCfg = Test-Path $CFG; if ($hadCfg) { Copy-Item $CFG $CFGB -Force }   # the Settings page writes it
# v29 openlist: the host lists its game (open games list); the client's Join page should find it (same account: greyed "your own game")
if ($args -contains 'openlist') { [System.IO.File]::WriteAllText($CFG, '{ "settings": { "listing": "listed" } }') }
if ($plugTest) { [System.IO.File]::WriteAllText($CFG, '{ "settings": { "acceptPlugins": "' + $(if ($args -contains 'noaccept') { 'off' } else { 'on' }) + '" } }') }   # v58 (shared by both copies; only a client reads it)
$PGD = "$SG\tfcoop_mods\plugins"; $pgdHad = @(Get-ChildItem $PGD -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$TS = "$SG\saves\game0005.sav"; $TSB = "$Q\game0005.sav.$tag.bak"; Copy-Item $TS $TSB -Force; $tsHash = (Get-FileHash $TS).Hash   # the test save (File 6) must never change
# campaign check: fm=<name>: that fan mission keeps its saves in saves\<name>. With none there the main menu has no
# Continue, every button moves up one and the menu checks (and New Game = second button) miss. A copy of the test
# save there brings Continue back; the folder goes after the run (only when the run made it).
$fmSeedDir = $null
# fmA=<name>: the host alone plays that fan mission (fan mission downloads). The run removes every saves subfolder it
# made (a fan mission's), and puts cam_mod.ini back (loading a campaign writes its "fm" line there).
$savesDirs0 = @(Get-ChildItem "$SG\saves" -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$CMI = "$SG\cam_mod.ini"; $CMIB = "$Q\cam_mod.ini.$tag.bak"; Copy-Item $CMI $CMIB -Force; $cmiHash = (Get-FileHash $CMI).Hash
$fmOpt = @($args | Where-Object { $_ -like 'fm=*' -or $_ -like 'fmA=*' -or $_ -like 'fmB=*' })   # fmB: the client's menu needs Continue too
if ($fmOpt.Count) {
  $d = "$SG\saves\$($fmOpt[0].Substring($fmOpt[0].IndexOf('=') + 1))"
  if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null; Copy-Item "$SG\saves\game0005.sav" "$d\game0005.sav"; $fmSeedDir = $d; "fm: made $d with a copy of the test save (Continue on the menu)" }
  else { "fm: $d already there (left as it is)" }
}
# campA=<name>: the host loads that campaign from its main menu once running (TFCOOP_TEST_CAMPAIGN; a Workshop one,
# workshop:<id>, can't load at start-up). Its saves folder gets a copy of the test save too (Continue on the menu).
$campA = @($args | Where-Object { $_ -like 'campA=*' }); $campA = if ($campA.Count) { $campA[0].Substring(6) } else { '' }
if ($campA) {
  $stem = $campA
  if ($campA -like 'workshop:*') { $wf = Get-ChildItem "D:\SteamLibrary\steamapps\workshop\content\4200960\$($campA.Substring(9))" -File -ErrorAction SilentlyContinue | Select-Object -First 1; $stem = if ($wf) { $wf.BaseName } else { '' } }
  else { $stem = [System.IO.Path]::GetFileNameWithoutExtension($campA) }
  if ($stem) {
    $d = "$SG\saves\$stem"
    if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null; Copy-Item "$SG\saves\game0005.sav" "$d\game0005.sav"; "campA: made $d with a copy of the test save" }
  }
}
# fmgetas=<file>: the client downloads the host's fan mission under this name (both copies share fms\); fmauto: the
# client's page takes the download or load offer by itself
$fmGetAs = @($args | Where-Object { $_ -like 'fmgetas=*' }); $fmGetAs = if ($fmGetAs.Count) { $fmGetAs[0].Substring(8) } else { '' }
# the host's mods (tfc_modget.c): modmiss=<name>[,<name>...]: once the host is up, cam_mod.ini loses that mod, so the client starts
# without it and is offered the host's list; modget: the client also treats its file as missing and downloads it (into
# Saved Games\tfcoop_mods - both copies share mods\); modleave: once in, the client leaves (its own list must come back).
# (unquoted, PowerShell passes "modmiss=a,b,c" as one argument that is a list: its items are joined back with commas)
$modMiss = ''; foreach ($opt in $args) { $s = if ($opt -is [array]) { $opt -join ',' } else { "$opt" }; if ($s -like 'modmiss=*') { $modMiss = $s.Substring(8) } }
$MGD = "$SG\tfcoop_mods"; $mgdHad = @(Get-ChildItem $MGD -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
function ModPathLine { ((Get-Content $CMI) | Where-Object { $_ -match '^\s*mod_path\s' } | Select-Object -First 1) }
$QS = "$SG\saves\quick.sav"; $QSB = "$Q\quick.sav.$tag.bak"; $hadQs = Test-Path $QS; if ($hadQs) { Copy-Item $QS $QSB -Force; $qsHash = (Get-FileHash $QS).Hash }   # the user's own quick save: put back after the run
# the tfcoop package (as build.py would put it in the kpf) + the co-op menu
& python -I "$SRC\mods-src\build.py" stage $(if ($env:TFCOOP_SRC) { "$CO\tfcoop" } else { '_coop/tfcoop' }) "$G\res" | Out-Null
if ($args -contains 'mods') { & python -I "$SRC\mods-src\build.py" stage tptools "$G\res" | Out-Null; "mods: tptools staged (the working tree's tools, not the installed kpf)" }
# the driven tests and test-run logging (not in the package): tests\zz_coop_tests.nut, its __WHERE__ marks filled in as build.py does
& python -I -c "import sys; sys.path.insert(0, sys.argv[1]); import build; open(sys.argv[3], 'wb').write(build.content(sys.argv[2]))" "$SRC\mods-src" "$CO\tests\zz_coop_tests.nut" "$G\res\sq_scripts\zz_coop_tests.nut"
if (-not (Test-Path "$G\res\sq_scripts\zz_coop_tests.nut")) { "WARNING: tests\zz_coop_tests.nut not installed - no driven test or test logging in this run" }
# v55: the co-op pages are in tfcoop.kpf: the candidate kpf goes into the test copy's mods\ for the run (its own copy back
# afterwards; deleted first, never written into: test-copy files may be hardlinks), and the staged res\menu goes, so the
# pages and their pictures come from mods/tfcoop as in a player's game
if ($hadKpf) {
  Copy-Item $KPF $KPFB -Force
  if (-not (Test-Path $KPFB)) { "the test copy's tfcoop.kpf couldn't be backed up - abort"; exit 1 }
  Remove-Item $KPF -Force
  if (Test-Path $KPF) { "the test copy's tfcoop.kpf couldn't be removed (in use?) - abort"; exit 1 }
}
& python -I "$CO\package.py" --kpf $KPF | Out-Null
Remove-Item "$G\res\menu" -Recurse -Force -ErrorAction SilentlyContinue
# gold=own|shared|split: the host's shop money setting (both copies read this file; the host's applies)
Remove-Item "$SG\tfcoop_kit*.txt" -ErrorAction SilentlyContinue
$GEAR = "$SG\tfcoop_gear_5.txt"; $GEARB = "$Q\tfcoop_gear_5.$tag.bak"; $hadGear = Test-Path $GEAR; if ($hadGear) { Copy-Item $GEAR $GEARB -Force }   # the test save's (slot 5)
$GEARQ = "$SG\tfcoop_gear_15.txt"; $GEARQB = "$Q\tfcoop_gear_15.$tag.bak"; $hadGearQ = Test-Path $GEARQ; if ($hadGearQ) { Copy-Item $GEARQ $GEARQB -Force }   # the quick save's (the quicksave option writes it)
Remove-Item $GEAR -ErrorAction SilentlyContinue
if ($args -contains 'gearseed') {   # 9 sleep darts, 50 gold and tp_qt_c=777 for the client when the test save (File 6) loads
  [System.IO.File]::WriteAllText($GEAR, "name=Player Two`ngear=-6095:9,`nloot=50,0,0`nq 1 777 tp_qt_c`n"); "gearseed: written"
}
$sets = @(); foreach ($opt in $args) { if ("$opt" -match '^(gold|shop|confirmLoad|lateJoin)=(\w+)$') { $sets += "`"$($Matches[1])`": `"$($Matches[2])`""; "$($Matches[1]): $($Matches[2])" } }
if ($sets.Count) { [System.IO.File]::WriteAllText($CFG, "{ `"settings`": { " + ($sets -join ", ") + " } }`r`n") }   # gold=own|shared|split shop=separate|shared
if ($probe) {
  Copy-Item "$SRC\mods-src\_coop\probe\dbmods\*" "$G\res\dbmods\" -Force
  Copy-Item "$SRC\mods-src\_coop\probe\sq_scripts\*" "$G\res\sq_scripts\" -Force
  Remove-Item "$SG\coop_probe_*.txt" -ErrorAction SilentlyContinue
}
# test=<name>: tell the scripts which driven test to run (::TFC_TEST)
# quiet: every mission AI blind, deaf and Neutral from load (mods-src/_devtools tp_devquiet.nut), for tests that
# don't need guards (the Bafford test save's two street guards otherwise walk over and fight). Off by default:
# most driven co-op tests pick a mission guard on purpose.
if ($args -contains 'quiet') {
  Copy-Item "$SRC\mods-src\_devtools\sq_scripts\tp_devquiet.nut" "$G\res\sq_scripts\" -Force
  Copy-Item "$SRC\mods-src\_devtools\dbmods\zz_tp_devquiet.dml" "$G\res\dbmods\" -Force
  "quiet: mission AIs blind, deaf and Neutral"
}
foreach ($opt in $args) { if ("$opt" -match '^test=(\w+)$') { [System.IO.File]::WriteAllText("$G\res\sq_scripts\zz_coop_testcfg.nut", "::TFC_TEST <- `"$($Matches[1])`";`r`n"); "test: $($Matches[1])" } }
if ($args -contains 'slow') { [System.IO.File]::WriteAllText("$SG\tfcoop_slowsend.txt", "test") } else { Remove-Item "$SG\tfcoop_slowsend.txt" -ErrorAction SilentlyContinue }   # slow: visible save transfer
if ($nopause) { [System.IO.File]::WriteAllText("$SG\tfcoop_nopause.txt", "test") } else { Remove-Item "$SG\tfcoop_nopause.txt" -ErrorAction SilentlyContinue }
# v18 link: the internet tunnel between the copies over the local test link (port 5075) instead of Steam;
# the client types the host's code. sim=<lag>,<jitter>,<loss%>: simulated network on both sending sides.
if ($args -contains 'link') { [System.IO.File]::WriteAllText("$SG\tfcoop_testlink.txt", "test"); "link: test link" } else { Remove-Item "$SG\tfcoop_testlink.txt" -ErrorAction SilentlyContinue }
Remove-Item "$SG\tfcoop_netsim.txt" -ErrorAction SilentlyContinue
foreach ($opt in $args) { if ("$opt" -match '^sim=(\d+),(\d+),(\d+)$') { [System.IO.File]::WriteAllText("$SG\tfcoop_netsim.txt", "lag=$($Matches[1]) jitter=$($Matches[2]) loss=$($Matches[3])"); "sim: $($Matches[1]) ms lag, $($Matches[2]) ms jitter, $($Matches[3])% loss" } }
try {
  $runClock = [Diagnostics.Stopwatch]::StartNew()
  if ($args -contains 'fakever') { $env:TFCOOP_FAKEMODS = '1.0' }   # v33 fakever: testmod 1.0 here, 2.0 on the client (a version mismatch)
  # campaign check: fm=<name> = both copies play that fan mission (-fm=<name>, a file in the game's fms folder)
  $fmBoth = @($args | Where-Object { $_ -like 'fm=*' }); $fmBoth = if ($fmBoth.Count) { $fmBoth[0].Substring(3) } else { '' }
  $fmHost = @($args | Where-Object { $_ -like 'fmA=*' }); $fmHost = if ($fmHost.Count) { $fmHost[0].Substring(4) } else { $fmBoth }
  $env:TFCOOP_LOGSPLIT = '1'   # each copy writes its own engine log, kex_<pid % 100000>.log (the proxy renames it)
  if ($campA) { $env:TFCOOP_TEST_CAMPAIGN = $campA }
  $fakeA = @($args | Where-Object { $_ -like 'fakefmA=*' }); if ($fakeA.Count) { $env:TFCOOP_FAKEFM = $fakeA[0].Substring(8) }   # the host claims this campaign (its hello: <value>:1)
  $env:TG_ARGS = '-multiplayer' + $(if ($fmHost) { " -fm=$fmHost" } else { '' }); tg start; $env:TG_ARGS = $null   # launches through Steam, waits for the menu
  $env:TFCOOP_TEST_CAMPAIGN = $null
  $env:TFCOOP_FAKEFM = $null
  $env:TFCOOP_FAKEMODS = $null
  if ($TGRC) { throw "host didn't reach the main menu" }
  $A = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -First 1).Id; "host A pid $A"
  if ($campA) { WaitLog $A 0 'test - the campaign .* loaded' 45 "host loaded $campA"; Start-Sleep -Milliseconds 1500; Shot $A 'host_campaign_menu' }
  # mission=N (with newgame): the host picks mission N (campaign order, 0 = Training, 13 = Escape!, 15 = Maw) from
  # the New Game list; developer 1 (console, this run only) lists every mission
  $pickN = -1; foreach ($opt in $args) { if ("$opt" -match '^mission=(\d+)$') { $pickN = [int]$Matches[1] } }
  if ($pickN -ge 0) { & powershell -NoProfile -File $M console $A; & powershell -NoProfile -File $M cmd $A "developer 1"; & powershell -NoProfile -File $M console $A; "host: developer 1 (mission $pickN)" }
  if ($menu) {
    "--- host: Co-op > Host"
    OpenCoop $A; Start-Sleep -Milliseconds 400; Shot $A 'coop_first'   # the page before Host / Join
    $mark = tgLogSize "tfcoop_$A.log"; KeyP $A enter
    if ($burst) { Burst $A 'hostburst_' }
    WaitLog $A $mark 'session: listening' 5 'host listening'; Start-Sleep -Milliseconds 300
    Shot $A 'host_page'
    if ($args -contains 'codeshot') {   # v32: the host page once Steam has made the join code
      WaitLog $A 0 'Steam lobby .* ready' 15 'Steam lobby'; Start-Sleep -Milliseconds 800; Shot $A 'host_code'
    }
    if ($args -contains 'invite') {   # v18: Invite Friend (first button) opens the Steam overlay's invite list
      WaitLog $A 0 'Steam lobby .* ready' 15 'Steam lobby'; Start-Sleep -Milliseconds 600
      $mk = tgLogSize "tfcoop_$A.log"; KeyP $A enter; WaitLog $A $mk 'invite dialog' 5 'invite dialog'
      Start-Sleep -Seconds 2; Shot $A 'host_invite'   # left open (Esc could reach the page and leave)
    }
  } else {
    & powershell -NoProfile -File $M console $A; & powershell -NoProfile -File $M cmd $A "net_host"; & powershell -NoProfile -File $M console $A
  }
  # v19 stranger: a raw TCP connection that skips the handshake: a fake "start save" must be refused, then a huge
  # frame header must close it. busy (after the join): a third connection must get M_BUSY (22) with a reason.
  function RawFrame([System.Net.Sockets.NetworkStream]$ns, [uint32]$total, [byte]$type, [byte[]]$body) {
    $h = [BitConverter]::GetBytes($total) + @($type); $ns.Write($h, 0, 5); if ($body) { $ns.Write($body, 0, $body.Length) }; $ns.Flush()
  }
  if ($menu -and ($args -contains 'stranger')) {
    "--- stranger: connects without a hello and asks the host to store a save"
    $mk = tgLogSize "tfcoop_$A.log"
    $tc = New-Object System.Net.Sockets.TcpClient; $tc.Connect('127.0.0.1', 5069); $ns = $tc.GetStream()
    RawFrame $ns 9 2 ([byte[]](15, 0, 0, 0, 1, 2, 3, 4)); Start-Sleep -Milliseconds 400
    WaitLog $A $mk 'message 2 refused' 3 'fake start-save refused'
    "--- stranger: a 1 MB frame header before the hello"
    RawFrame $ns (1024 * 1024) 1 $null; Start-Sleep -Milliseconds 400
    WaitLog $A $mk 'message of 1048576 bytes refused' 3 'oversized frame refused'
    $tc.Close(); Start-Sleep -Milliseconds 500
    $slot20 = Test-Path "$SG\saves\game0020.sav"; "  slot 20 written by the stranger: $slot20"
    Shot $A 'host_after_stranger'
  }
  # fakemods: the client's proxy adds a mod to its handshake (mismatch test; environment of the 2nd copy only)
  if ($args -contains 'fakemods') { $env:TFCOOP_FAKEMODS = '1' }
  if ($args -contains 'fakever') { $env:TFCOOP_FAKEMODS = '2.0' }
  # campaign check: fakefm = the client's proxy says it plays a fan mission (testfm.kpf); fmB=<name> = the client
  # really loads one (-fm=<name>, a file in the game's fms folder)
  if ($args -contains 'fakefm') { $env:TFCOOP_FAKEFM = 'testfm.kpf' }
  $fmArg = @($args | Where-Object { $_ -like 'fmB=*' }); if ($fmArg.Count) { $env:TFCOOP_FM_ARG = $fmArg[0].Substring(4) } elseif ($fmBoth) { $env:TFCOOP_FM_ARG = $fmBoth }
  if ($fmGetAs) { $env:TFCOOP_FMGET_AS = $fmGetAs }
  if ($args -contains 'fmauto') { $env:TFCOOP_FMGET_AUTO = '1' }
  if ($args -contains 'fmopen') { $env:TFCOOP_FMGET_OPEN = '1' }   # the client's page: as if joined from the open games list
  if ($modMiss) {   # the client starts without that mod (the host already has its list mounted and in its hello)
    $lines = [System.IO.File]::ReadAllLines($CMI)
    for ($k = 0; $k -lt $lines.Count; $k++) {
      if ($lines[$k] -match '^(\s*mod_path\s+)(.*)$') { $gone = @($modMiss -split ',' | ForEach-Object { "kpf:/mods/$_" }); $ents = @($Matches[2] -split '\+' | Where-Object { $gone -notcontains $_ }); $lines[$k] = $Matches[1] + ($ents -join '+') }
    }
    [System.IO.File]::WriteAllLines($CMI, $lines); "modmiss: the client starts without $modMiss`: $(ModPathLine)"
    if ($args -contains 'modget') { $env:TFCOOP_MODGET_MISS = $modMiss; "modget: the client downloads $modMiss" }
  }
  $env:TFCOOP_NAME = 'Player Two'   # both copies share one Steam account: give the 2nd its own name
  if ($plugTest) { $env:TFE_TEST_SKIP = 'coop_ping'; if (-not ($args -contains 'plugnodl')) { $env:TFCOOP_PLUGGET_MISS = 'coop_ping' } }   # v58 (the restarted copy inherits them: its next-start choice overrides the skip)
  if ($args -contains 'nosynch') { $env:TFCOOP_NOSYNCH = '1' }   # v20: the client never calls StartSynch
  & powershell -NoProfile -File $M launchB | Out-Null
  $env:TFCOOP_NOSYNCH = $null
  $env:TFE_TEST_SKIP = $null; $env:TFCOOP_PLUGGET_MISS = $null
  $env:TFCOOP_FAKEMODS = $null; $env:TFCOOP_NAME = $null; $env:TFCOOP_FAKEFM = $null; $env:TFCOOP_FM_ARG = $null; $env:TFCOOP_FMGET_AS = $null; $env:TFCOOP_FMGET_AUTO = $null; $env:TFCOOP_FMGET_OPEN = $null; $env:TFCOOP_MODGET_MISS = $null
  $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 40) { $ps = @(Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime); if ($ps.Count -ge 2 -and $ps[-1].MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 200 }
  $B = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -Last 1).Id; "client B pid $B"
  if ($B -eq $A) { throw "the second copy didn't start" }
  TgP $B waitmenu 30
  if ($menu) {
    $addr = '127.0.0.1'; if ($args -contains 'link') { $addr = 'TEST-1234-5678' }   # v18: the test link's join code (v40: 12 characters)
    if (-not ($args -contains 'link')) {   # v40: an address join needs the host's join key as well ("<address> <key>": the page splits it)
      WaitLog $A 0 'session: hosting, join key' 15 'host key'
      $km = [regex]::Match((CoopLog $A), 'hosting, join key (\S+)'); if ($km.Success) { $addr = "127.0.0.1 $($km.Groups[1].Value)" }   # not $m: names ignore case ($M = mp2.ps1)
    }
    if ($args -contains 'steamcode') {   # v18: the host's real Steam join code (same account: expect "your own game")
      WaitLog $A 0 'Steam lobby .* ready, code' 15 'Steam lobby'
      $sm = [regex]::Match((CoopLog $A), 'ready, code (\S+)'); if ($sm.Success) { $addr = $sm.Groups[1].Value }
    }
    foreach ($opt in $args) { if ("$opt" -match '^addr=(.+)$') { $addr = $Matches[1] } }   # addr=: type another address
    "--- client: Co-op > Join > $addr > Connect"
    OpenCoop $B; KeyP $B down 1; KeyP $B enter
    if ($burst) { Burst $B 'joinburst_' }   # v39: pictures every ~0.1 s after Join
    Start-Sleep -Milliseconds 500
    Shot $B 'client_form'
    if ($args -contains 'tabs') {   # v43: PgDn through Join Game's four tabs (back to the first), a picture of each
      if ($args -contains 'openlist') { WaitLog $B 0 'open games search: [1-9]\d* found' 30 'client found a game' }
      Start-Sleep -Seconds 2
      for ($k = 1; $k -le 4; $k++) { KeyP $B 151; Start-Sleep -Milliseconds 1500; Shot $B "client_tab$k" }
    }
    if ($args -contains 'emptyjoin') {   # v32: Enter with nothing typed: the red notice line
      KeyP $B enter; Start-Sleep -Milliseconds 700; Shot $B 'client_empty'
    }
    if ($args -contains 'openlist') {
      WaitLog $A 0 'game shown in the open games list' 15 'host listed'
      WaitLog $B 0 'open games search: [1-9]\d* found' 30 'client found a game'
      Start-Sleep -Milliseconds 800; Shot $B 'client_openlist'
      $ol = (CoopLog $B) -split "`n" | Select-String 'open games|lobby search'; "  client: $($ol -join ' / ')"
    }
    TgP $B type $addr | Out-Null
    $markB = tgLogSize "tfcoop_$B.log"; $markA = tgLogSize "tfcoop_$A.log"
    KeyP $B enter                          # v18: Enter in the field connects (Tab landed on a LAN row)
    if ($args -contains 'fmcancel') {   # campaign check: Esc while the host's fan mission downloads (as the Cancel button)
      WaitLog $B $markB 'fmget: downloading ' 20 'client downloading'
      Start-Sleep -Milliseconds 1200; Shot $B 'client_downloading'
      KeyP $B esc; Start-Sleep -Milliseconds 1500; Shot $B 'client_cancelled'
      WaitLog $B $markB 'page: download cancelled' 5 'client cancelled'
      WaitLog $B $markB 'unfinished download .* removed' 5 'the .part removed'
      "  .part files left in fms: $(@(Get-ChildItem "$G\fms" -Filter '*.part' -ErrorAction SilentlyContinue).Count)"
    }
    if ($modMiss) {   # the host's mods: offer, (download,) switch, join again
      WaitLog $B $markB 'modget: offer' 15 'client offered the host''s mods'
      if ($args -contains 'modshot') {   # (without fmauto) the mismatch box with its fix and what it does; the run ends here
        Start-Sleep -Milliseconds 1500; Shot $B 'client_mismatch'
        "modshot: the run ends here"
        return
      }
      if ($args -contains 'modget') { WaitLog $B $markB 'modget: all \d+ mods downloaded' 60 'client downloaded'; WaitLog $A $markA 'has downloaded your mods' 10 'host saw the download' }
      WaitLog $B $markB 'mods: the game.s list now' 30 'client switched'
      "  cam_mod.ini now: $(ModPathLine)"
      Start-Sleep -Milliseconds 300; Shot $B 'client_switched'
    }
    if ($plugTest) {   # v58: refused over the plugin, the offer, (the download,) the restart, and the restarted copy joins by itself
      WaitLog $B $markB 'plugget: offer' 20 'client offered the host''s plugins'
      if ($args -contains 'plugshot') {   # (without fmauto) the mismatch box, its fix, the list of files it asks about; the run ends here
        Start-Sleep -Milliseconds 1500; Shot $B 'client_mismatch'
        KeyP $B left 1; Start-Sleep -Milliseconds 300; KeyP $B enter; Start-Sleep -Milliseconds 1500; Shot $B 'client_consent'
        "plugshot: the run ends here"; return
      }
      if ($args -contains 'noaccept') { WaitLog $B $markB 'plugget: no offer' 20 'no offer (acceptPlugins off)'; Start-Sleep -Seconds 2; Shot $B 'client_noaccept'; "noaccept: the run ends here"; return }
      if (-not ($args -contains 'plugnodl')) { WaitLog $B $markB 'plugget: all \d+ plugins downloaded' 40 'client downloaded'; WaitLog $A $markA 'has downloaded your plugins' 10 'host saw the download' }
      WaitLog $B $markB 'plugget: restarting the game' 30 'client restarting'
      $old = $B; $t0 = Get-Date
      while (((Get-Date) - $t0).TotalSeconds -lt 30 -and (Get-Process -Id $old -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 300 }
      "  client $old closed after {0:N1} s" -f ((Get-Date) - $t0).TotalSeconds
      $t0 = Get-Date; $B = 0
      while (((Get-Date) - $t0).TotalSeconds -lt 90 -and -not $B) {
        $np = Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $A -and $_.Id -ne $old -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if ($np) { $B = $np.Id } else { Start-Sleep -Milliseconds 500 }
      }
      if (-not $B) { throw "the client didn't come back after its restart" }
      "  client restarted: pid $B after {0:N1} s" -f ((Get-Date) - $t0).TotalSeconds
      Start-Sleep -Seconds 6; Shot $B 'client_restarted'
      $markB = 0
      Start-Sleep -Seconds 3   # the engine's log of the restarted copy: which copy of coop_ping it loaded
      $el = Get-ChildItem "$SG\tfengine_$B.log" -ErrorAction SilentlyContinue; if ($el) { "  engine: " + ((Get-Content $el.FullName | Select-String 'coop_ping') -join ' / ') } else { "  engine: no tfengine_$B.log" }
      $rj = tgWaitLog "tfcoop_$B.log" 'main menu: back after the restart' 60 0
      if (-not $rj) { "  restarted client did NOT rejoin in 60 s - the run ends here"; Shot $B 'client_norejoin'; "=== tfcoop client ($B):"; CoopLog $B; return }
      "  restarted client rejoins by itself"
    }
    WaitLog $B $markB 'session: ready - Connected' 30 'client connected'
    WaitLog $A $markA 'session: ready - .* joined' 5 'host saw the join'
    Start-Sleep -Milliseconds 500           # the pages redraw their text
    Shot $B 'client_joined'; Shot $A 'host_joined'
    if ($modMiss -and ($args -contains 'modleave')) {   # Esc asks (Stay focused, on the right), Left + Enter = Leave: the client's own mods come back
      $mk = tgLogSize "tfcoop_$B.log"
      KeyP $B esc; Start-Sleep -Milliseconds 900; Shot $B 'client_leave_asked'
      KeyP $B left 1; KeyP $B enter
      WaitLog $B $mk 'your own list is back' 10 'client''s own mods back'
      Start-Sleep -Milliseconds 800; Shot $B 'client_left'
      "  cam_mod.ini now: $(ModPathLine)"
      "  own.txt left: $(Test-Path "$MGD\own.txt")"
      "modleave: the run ends here (the client has left; the lobby steps after this would press buttons on its hub)"
      return   # (the finally block below still cleans up)
    }
    if ($args -contains 'busy') {
      "--- third player: connects while Player Two is in"
      $tc = New-Object System.Net.Sockets.TcpClient; $tc.Connect('127.0.0.1', 5069); $ns = $tc.GetStream(); $ns.ReadTimeout = 3000
      $buf = New-Object byte[] 512; $got = 0
      try { while ($got -lt 5 -or $got -lt 4 + [BitConverter]::ToUInt32($buf, 0)) { $k = $ns.Read($buf, $got, $buf.Length - $got); if ($k -le 0) { break }; $got += $k } } catch { "  read: $($_.Exception.Message)" }
      if ($got -ge 5) { "  reply type $($buf[4]): '" + [Text.Encoding]::ASCII.GetString($buf, 5, [math]::Min($got, 4 + [BitConverter]::ToUInt32($buf, 0)) - 5) + "'" } else { "  no reply ($got bytes)" }
      $tc.Close()
    }
    if ($args -contains 'leaveask') {
      "--- host: Esc on the Co-op page (should ask), then Stay"
      KeyP $A esc; Start-Sleep -Milliseconds 800; Shot $A 'host_leave_asked'
      KeyP $A enter; Start-Sleep -Milliseconds 800; Shot $A 'host_stayed'
    }
    if ($args -contains 'clientsettings') {   # v19: the client's Settings page (the host's lines greyed)
      "--- client: Settings (S), Lobby Rules tab (PgUp), then back"
      KeyP $B 1F; Start-Sleep -Seconds 1; Shot $B 'client_settings'
      KeyP $B 149; Start-Sleep -Milliseconds 800; Shot $B 'client_settings_rules'
      KeyP $B 01; Start-Sleep -Seconds 1
    }
    if ($args -contains 'pages') {
      "--- host: Settings, change the first line, back"
      KeyP $A 1F; Start-Sleep -Seconds 1                          # v43: S opens Settings (Lobby Rules, first row focused)
      Shot $A 'host_settings'
      if ($args -contains 'skinpage') {   # v43: PgDn to Your Thief (Outfit focused), Enter twice: the picture follows the choice
        KeyP $A 151; Start-Sleep -Milliseconds 600; Shot $A 'host_skin0'
        KeyP $A 1C; Start-Sleep -Milliseconds 900; Shot $A 'host_skin1'
        KeyP $A 1C; Start-Sleep -Milliseconds 900; Shot $A 'host_skin2'
        KeyP $A 0F 1; KeyP $A 1C; Start-Sleep -Milliseconds 900; Shot $A 'host_colour1'   # Tab to Colour, Enter
        KeyP $A 1C; Start-Sleep -Milliseconds 900; Shot $A 'host_colour2'
      } else {
      KeyP $A 1C; Start-Sleep -Milliseconds 1500; Shot $A 'host_settings_enter'   # Enter cycles the focused first line
      KeyP $A '14D'; Start-Sleep -Milliseconds 1500; Shot $A 'host_settings_right'   # Right: the next value again
      KeyP $A '14B'; KeyP $A '14B'; Start-Sleep -Milliseconds 800     # Left twice: back to where it was
      }
      Shot $A 'host_settings2'
      KeyP $A 01; Start-Sleep -Seconds 1                           # Esc: back to the host view
      Shot $B 'client_settings_seen'
    }
    if ($args -contains 'copy') {   # leaves the focus on the Copy link: use with joinonly
      "--- host: Copy (Tab past the buttons to the Copy link)"
      Set-Clipboard -Value 'nothing yet'
      KeyP $A 0F 4; KeyP $A 1C; Start-Sleep -Milliseconds 600
      "clipboard: " + (Get-Clipboard)
      Shot $A 'host_copied'
    }
    if ($args -contains 'leavetest') {   # the host leaves (Esc on its page): both run net_leave; no assertion dialog
      "--- host: Esc (Leave)"
      KeyP $A 01; Start-Sleep -Seconds 4
      Shot $A 'host_left'; Shot $B 'client_left'
      $asserts = @(Get-ChildItem $G -Filter 'assert_*.txt' -ErrorAction SilentlyContinue)
      "assert files: $($asserts.Count)"
    }
    if ($args -contains 'joinonly') {
      "--- join only: no mission"
    } elseif ($args -contains 'newgame') {
      "--- host: New Game > Start Mission (the picker's current mission)"
      KeyP $A '14D' 1; Start-Sleep -Milliseconds 300; Shot $A 'host_newgame_focus'; KeyP $A 1C; Start-Sleep -Milliseconds 1000     # v43: Right to New Game (the lobby's middle slot)
      if ($pickN -ge 0) {   # S = stats dialog with the mission list (starts at Training in a fresh game), PgDn N times, back
        KeyP $A 1F; Start-Sleep -Milliseconds 700
        for ($i = 0; $i -lt $pickN; $i++) { KeyP $A 151; Start-Sleep -Milliseconds 120 }
        Start-Sleep -Milliseconds 300; Shot $A 'host_pick'; KeyP $A 01; Start-Sleep -Milliseconds 400
      }
      Shot $A 'host_newgame'
      KeyP $A 1C                                                    # Start Mission (focused)
      Start-Sleep -Milliseconds 1200; Shot $A 'host_lobby_chosen'; Shot $B 'client_lobby_chosen'
      LobbyGo $A @($B)                                              # v43: Ready, then Start
      $markB = tgLogSize "tfcoop_$B.log"
      "--- host to play"; TgP $A toplay
      "--- client: its own briefing for the same mission, then Play"
      TgP $B toobj; Shot $B 'newgame_client_obj'; KeyP $B right 3; KeyP $B enter
      WaitLog $B $markB 'kit: .* own values restored' 40 'host''s mission loaded after the client''s own start'
      WaitLog $B $markB 'hook: synch done' 30 'client synched'
      TgP $B waitplay 20
    } else {
    "--- host: Load Game > File 6 (the test save)"
    $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A 1C; Start-Sleep -Milliseconds 300     # Load Game (first button)
    TgP $A listload
    Start-Sleep -Milliseconds 1200; Shot $A 'host_lobby_chosen'; Shot $B 'client_lobby_chosen'
    LobbyGo $A @($B)                              # v43: Ready, then Start
    if ($args -contains 'slow') { Shot $B 'client_xfer'; Shot $A 'host_xfer' }
    if ($args -contains 'dropload=client') {   # v20: the client's game dies while it loads the host's save
      WaitLog $B $markB 'received the host''s save' 20 'client got the save'
      Start-Sleep -Milliseconds 1200
      "--- killing the client ($B) while it loads"; Stop-Process -Id $B -Force
      $markA = tgLogSize "tfcoop_$A.log"
      TgP $A waitplay 60
      WaitLog $A 0 'synch: the partner is gone' 40 'host plays on alone'
      Start-Sleep -Seconds 3; Shot $A 'dropload_host1'
      TgP $A hold 11 1500 | Out-Null; Start-Sleep -Seconds 1; Shot $A 'dropload_host2'
    } else {
    Start-Sleep -Seconds 1
    Shot $A 'host_wait'
    "--- both loading"
    TgP $A waitplay 60
    TgP $B waitplay 30
    }
    }
  } else {
    & powershell -NoProfile -File $M console $B; & powershell -NoProfile -File $M cmd $B "net_client 127.0.0.1:5069"; & powershell -NoProfile -File $M console $B
    Start-Sleep -Seconds 3
    "--- host loads"; TgP $A load
    Start-Sleep -Seconds 2
    "--- client loads"; TgP $B load
  }
  Start-Sleep -Seconds 3   # both copies settle (the partner appears) before the first shots
  # v18: a script that doesn't compile is left out without a word in game: stop here instead of timing out later
  $cerr = Select-String -Path "$SG\darkscript.log" -Pattern 'sq_scripts/.*line = \(\d+\).*error' -ErrorAction SilentlyContinue | Select-Object -First 3
  if ($cerr) { "SCRIPT COMPILE ERROR:"; $cerr | ForEach-Object { '  ' + $_.Line }; throw 'a script did not compile' }
  if ($args -contains 'joinonly') {
    if ($wait -gt 0) { "--- watching both copies $wait s"; Start-Sleep -Seconds $wait }   # e.g. a Workshop download finishing on the client
    Shot $B 'client_end'; Shot $A 'host_end'
  } elseif ($args -contains 'dropload=client') {
    "--- (dropload: done above)"
  } elseif ($args -contains 'guardleave') {   # v20, with test=guard: the client stands in a guard's way, then leaves the mission
    Start-Sleep -Seconds 10; Shot $A 'gl_host0'; Shot $B 'gl_client0'
    "--- the client ends its game (Esc > End Game); the guard walks on to where its avatar stood"
    KeyP $B 01; Start-Sleep -Milliseconds 1200; KeyP $B 150 5; Start-Sleep -Milliseconds 300
    KeyP $B 1C; Start-Sleep -Milliseconds 800; KeyP $B 1C
    for ($k = 1; $k -le 6; $k++) { Start-Sleep -Seconds 5; Shot $A "gl_host$k" }
  } elseif ($args -contains 'nosynch') {   # v20: the client never finishes loading (TFCOOP_NOSYNCH): the host drops it after 45 s
    Shot $A 'nosynch_host_wait'; Shot $B 'nosynch_client'
    WaitLog $A 0 'dropping them' 70 'host gave up on the client'
    WaitLog $A 0 'synch: the partner is gone' 10 'host plays on alone'
    Start-Sleep -Seconds 3; Shot $A 'nosynch_host1'; Shot $B 'nosynch_client2'
    TgP $A hold 11 1500 | Out-Null; Start-Sleep -Seconds 1; Shot $A 'nosynch_host2'
  } elseif ($args -contains 'test=hudgrid') {   # every cell of the name tag letter sheet at once (DrawSubBitmap limits)
    $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'hud test: client stepped' 30 'client stepped ahead'
    Start-Sleep -Seconds 2
    Shot $A 'grid_host'
    Start-Sleep -Seconds 3
    Shot $A 'grid_host2'
  } elseif ($args -contains 'test=hudtag') {
    # the name tag (small letters, no box): the client steps 8 ft ahead of the host
    $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'hud test: client stepped' 30 'client stepped ahead'
    Start-Sleep -Seconds 2
    Shot $A 'tag_host'; Shot $B 'tag_client'
  } elseif ($args -contains 'test=hudjit') {
    # the name tag in motion (and the compass): the client steps 8 ft ahead, strafes right then left; the host turns
    # right, strafes left, then turns round (partner behind: compass points down). The host's script logs every
    # frame's tag position ("hj" lines in its proxy log); pictures of the host's view all along.
    $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'hud test: client stepped' 30 'client stepped ahead'
    Start-Sleep -Milliseconds 800
    Shot $A 'hj_host0'
    # keys: D / A strafe (user.bnd); turning = small mouse moves (no turn key is bound)
    $steps = @(@($B, '20', 'cR'), @($B, '1E', 'cL'), @($A, 'mouse', 'hT', 10), @($A, '1E', 'hS'), @($A, 'mouse', 'hB', -14))
    foreach ($st in $steps) {
      if ($st[1] -eq 'mouse') {
        for ($k = 0; $k -lt 60; $k++) {
          TgP $st[0] move $st[3] 0 | Out-Null; Start-Sleep -Milliseconds 15
          if ($k % 15 -eq 14) { Shot $A "hj_$($st[2])$k" | Out-Null }
        }
      } else {
        TgP $st[0] down $st[1] | Out-Null
        for ($k = 0; $k -lt 4; $k++) { Start-Sleep -Milliseconds 250; Shot $A "hj_$($st[2])$k" | Out-Null }
        TgP $st[0] up $st[1] | Out-Null
      }
      Start-Sleep -Milliseconds 400
    }
    Shot $A 'hj_hostEnd'; Shot $B 'hj_clientEnd'
  } elseif ($args -contains 'hudtest') {
    # with test=hud (v14 HUD): the client steps 8 ft ahead on the open street, then the host's script turns it a
    # quarter left every 3 s - the client is on its right, behind, on its left, then ahead (name tag) again
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'hud test: client stepped' 30 'client stepped ahead'
    Start-Sleep -Milliseconds 700
    Shot $A 'hud_host0'; Shot $B 'hud_client0'
    foreach ($ph in 1..4) {
      WaitLog $A $markA "hud test: phase $ph" 30 "host turn $ph"
      Start-Sleep -Milliseconds 700
      Shot $A "hud_host$ph"
    }
  } elseif ($args -contains 'swings') {
    # with test=swings (v17): the client (skin garrett_blue) swings its sword three times, the blackjack twice, then
    # draws and looses an arrow; pictures of the host's view of its avatar during each
    $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'avanim: host at' 40 'players placed'
    Start-Sleep -Seconds 2
    Shot $A 'sw_0'
    $acts = @( @('02', 'sword', 600, 3), @('03', 'blackjack', 500, 2) )
    foreach ($w in $acts) {
      KeyP $B $w[0]; Start-Sleep -Milliseconds 1800; Shot $A "sw_$($w[1])_held"
      for ($k = 1; $k -le $w[3]; $k++) {
        $r = TgP $B lhold $w[2]; Start-Sleep -Milliseconds 250; Shot $A "sw_$($w[1])$($k)a"
        Start-Sleep -Milliseconds 350; Shot $A "sw_$($w[1])$($k)b"; Start-Sleep -Milliseconds 600
      }
    }
    KeyP $B '04'; Start-Sleep -Milliseconds 1800; Shot $A 'sw_bow_held'
    $r = TgP $B ldown; Start-Sleep -Milliseconds 900; Shot $A 'sw_bow_draw1'; Start-Sleep -Milliseconds 900; Shot $A 'sw_bow_draw2'
    $r = TgP $B lup; Start-Sleep -Milliseconds 400; Shot $A 'sw_bow_after'
    # v17: a swing while sidestepping (A held): the wind-up must not freeze the legs
    KeyP $B '02'; Start-Sleep -Milliseconds 1800
    $r = TgP $B down 1E; Start-Sleep -Milliseconds 500; Shot $A 'sw_walk0'
    $r = TgP $B ldown; Start-Sleep -Milliseconds 500; Shot $A 'sw_walk_windup'
    $r = TgP $B lup; Start-Sleep -Milliseconds 250; Shot $A 'sw_walk_swing'; Start-Sleep -Milliseconds 600; Shot $A 'sw_walk_after'
    $r = TgP $B up 1E
    $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'swings: client is a green Hammerite' 30 'green Hammerite'
    KeyP $B '04'; Start-Sleep -Milliseconds 1800; Shot $A 'sw_ham_bow'
    $r = TgP $B ldown; Start-Sleep -Milliseconds 1200; Shot $A 'sw_ham_draw'; $r = TgP $B lup; Start-Sleep -Milliseconds 300
    KeyP $B '03'; Start-Sleep -Milliseconds 1500; Shot $A 'sw_ham_blackjack'
    WaitLog $B $markB 'swings: client hurt' 30 'client hurt'
    Start-Sleep -Milliseconds 250; Shot $A 'sw_hit'
    Start-Sleep -Seconds 2
  } elseif ($args -contains 'carryhead') {
    # v31, with test=carryhead: bursts of 10 pictures of the carried body (phases 4-8), the carrier standing still
    $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'avanim: host at' 40 'players placed'
    for ($ph = 2; $ph -le 9; $ph++) {
      WaitLog $A $markA "avanim: phase $ph " 20 "phase $ph"
      if ($ph -ge 4 -and $ph -le 8) { Start-Sleep -Milliseconds 600; for ($k = 0; $k -lt 10; $k++) { Shot $A ('ch_p{0:D2}_{1}' -f $ph, $k) } }
    }
    WaitLog $A $markA 'avanim: done' 20 'done'
  } elseif ($args -contains 'carrybow') {
    # v31, with test=carrybow: the client carries a body (phases 4-12: still from three sides, the body placed three
    # other ways, walking, walking back), puts it down, then takes its bow (14-16: at rest, walking), draws (17), looks
    # up (18) and down (19), looses (20)
    $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'avanim: host at' 40 'players placed'
    for ($ph = 2; $ph -le 20; $ph++) {
      WaitLog $A $markA "avanim: phase $ph " 20 "phase $ph"
      $nm = 'cb_p{0:D2}' -f $ph
      switch ($ph) {
        { $_ -in 10, 12, 16 } {   # walking: forward (S back in phase 12)
          $k = if ($ph -eq 12) { '1F' } else { '11' }
          $r = TgP $B down $k; Start-Sleep -Milliseconds 450; Shot $A "${nm}w1"; Start-Sleep -Milliseconds 350; Shot $A "${nm}w2"
          Start-Sleep -Milliseconds 300; $r = TgP $B up $k; break }
        14 { KeyP $B '04'; Start-Sleep -Milliseconds 1900; Shot $A "${nm}a"; break }
        17 { $r = TgP $B ldown; Start-Sleep -Milliseconds 900; Shot $A "${nm}draw"; Start-Sleep -Milliseconds 1900; Shot $A "${nm}level"; break }
        18 { $r = TgP $B move 0 -2600; Start-Sleep -Milliseconds 1300; Shot $A "${nm}up"; break }   # ~65 units a degree (run cb1)
        19 { $r = TgP $B move 0 5200; Start-Sleep -Milliseconds 1300; Shot $A "${nm}down"; break }
        20 { $r = TgP $B move 0 -2600; Start-Sleep -Milliseconds 900; Shot $A "${nm}level"; $r = TgP $B lup; Start-Sleep -Milliseconds 700; Shot $A "${nm}loosed"; break }
        default { Start-Sleep -Milliseconds 700; Shot $A "${nm}a"; Start-Sleep -Milliseconds 800; Shot $A "${nm}b" }
      }
    }
    WaitLog $A $markA 'avanim: done' 20 'done'
  } elseif ($args -contains 'bannershot') {
    # with test=bannershot: the host's fixed view - the empty street, the hooded thief with the sword ready, Garrett
    # drawing the bow (make_banner.py composites them); three pictures of each
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'bannershot: plate' 40 'plate'
    Start-Sleep -Milliseconds 1500; foreach ($k in 1..3) { Shot $A "bn_plate$k"; Start-Sleep -Milliseconds 300 }
    WaitLog $B $markB 'bannershot: B' 30 'thief B'
    KeyP $B '02'; Start-Sleep -Milliseconds 3500; foreach ($k in 1..3) { Shot $A "bn_B$k"; Start-Sleep -Milliseconds 400 }
    WaitLog $B $markB 'bannershot: A' 30 'thief A'
    KeyP $B '04'; Start-Sleep -Milliseconds 2200; $r = TgP $B ldown; Start-Sleep -Milliseconds 2600
    foreach ($k in 1..3) { Shot $A "bn_A$k"; Start-Sleep -Milliseconds 300 }
    $r = TgP $B lup
    WaitLog $B $markB 'bannershot: done' 30 'done'
  } elseif ($args -contains 'roperun') {
    # v36, with test=roperun: the client walks into a rope made in the street, looks up and climbs, hangs, turns twice
    # (45 then 90 deg), climbs again; pictures of the host's view (side on) and the client's
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'roperun: phase 1' 40 'rope made'
    Start-Sleep -Milliseconds 1200; Shot $A 'rr_host0'; Shot $B 'rr_client0'
    $r = TgP $B hold 11 1100                                   # walk into the rope
    $r = TgP $B move 0 -2600; Start-Sleep -Milliseconds 300    # look up (~40 deg)
    $r = TgP $B down 11; Start-Sleep -Milliseconds 700; Shot $A 'rr_climb1'; Start-Sleep -Milliseconds 500; Shot $A 'rr_climb2'; $r = TgP $B up 11
    Start-Sleep -Milliseconds 1200; Shot $A 'rr_hang'; Shot $B 'rr_client_hang'
    $r = TgP $B move 2900 0; Start-Sleep -Milliseconds 1500; Shot $A 'rr_turn45'; Shot $B 'rr_client_turn45'
    $r = TgP $B move 2900 0; Start-Sleep -Milliseconds 1500; Shot $A 'rr_turn90'; Shot $B 'rr_client_turn90'
    $r = TgP $B down 11; Start-Sleep -Milliseconds 700; Shot $A 'rr_climb3'; $r = TgP $B up 11
    Start-Sleep -Milliseconds 1000; Shot $A 'rr_end'
  } elseif ($args -contains 'usekeyc' -or $args -contains 'usekeyh') {
    # v35, with test=usekeyc: the client uses a key on a hosted door (one Use click with the key in hand), then opens it;
    # test=usekeyh (+ coop_run usekeyh): the host does it (a control: the host owns the door)
    if ($args -contains 'usekeyh') { $P = $A; $W = $B } else { $P = $B; $W = $A }
    $markP = tgLogSize "tfcoop_$P.log"
    WaitLog $P $markP 'keytest: phase 1' 40 'key in hand'
    Start-Sleep -Milliseconds 600; Shot $P 'uk_user0'; Shot $W 'uk_watch0'
    $r = TgP $P rdown; Start-Sleep -Milliseconds 700; Shot $P 'uk_user1h'; Start-Sleep -Milliseconds 800; $r = TgP $P rup; Start-Sleep -Milliseconds 700; Shot $P 'uk_user1'; Shot $W 'uk_watch1'   # held 1.5 s (a 150 ms click left the key on the tool cursor, uk1-uk3)
    WaitLog $P $markP 'keytest: phase 2' 30 'hand emptied'
    Start-Sleep -Milliseconds 500
    $r = TgP $P rhold 120; Start-Sleep -Milliseconds 1500; Shot $P 'uk_user2'; Shot $W 'uk_watch2'
    WaitLog $P $markP 'keytest: done' 30 'done'
  } elseif ($args -contains 'usereal' -or $args -contains 'usepickc') {
    # v34, with test=usereal: the HOST picks a lock (Use held ~5 s twice), opens the door and takes a flash bomb
    # (pictures of the client's view of the host's avatar), then the client swims in Bafford's cellar water (the host's
    # view). v35, with test=usepickc (+ coop_run usepickc): the CLIENT picks and the host watches.
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    if ($args -contains 'usepickc') { $P = $B; $W = $A; $markP = $markB } else { $P = $A; $W = $B; $markP = $markA }
    WaitLog $P $markP 'usereal: phase 1' 40 'lockpick in hand'
    Start-Sleep -Milliseconds 800; Shot $W 'ur_p1_0'; Shot $P 'ur_p1_picker'
    $r = TgP $P rdown
    foreach ($k in 1..4) { Start-Sleep -Milliseconds 1200; Shot $W "ur_p1_$k"; if ($k % 2 -eq 0) { Shot $P "ur_p1_picker$k" } }   # v35: the knob from both sides
    $r = TgP $P rup; Start-Sleep -Milliseconds 300; Shot $W 'ur_p1_gap'; Start-Sleep -Milliseconds 300   # some locks take several goes
    $r = TgP $P rdown
    foreach ($k in 5..8) { Start-Sleep -Milliseconds 1200; Shot $W "ur_p1_$k"; if ($k % 2 -eq 0) { Shot $P "ur_p1_picker$k" } }
    if ($args -contains 'usepickc') { Start-Sleep -Milliseconds 3000 }   # v35: the client's second go a little longer (pc2 stopped 0.5 s short)
    $r = TgP $P rup; Start-Sleep -Milliseconds 2200; Shot $W 'ur_p1_after'
    WaitLog $P $markP 'usereal: phase 2' 30 'hand emptied'
    Start-Sleep -Milliseconds 500
    $r = TgP $P rhold 120; Start-Sleep -Milliseconds 250; Shot $W 'ur_p2_a'; Start-Sleep -Milliseconds 350; Shot $W 'ur_p2_b'
    WaitLog $P $markP 'usereal: phase 3' 30 'flash bomb taken'
    Start-Sleep -Milliseconds 350; Shot $W 'ur_p3_a'; Start-Sleep -Milliseconds 450; Shot $W 'ur_p3_b'
    WaitLog $B $markB 'usereal: phase 4' 30 'client in the water'
    WaitLog $A $markA 'usereal: phase 4' 30 'host in the water'
    Start-Sleep -Milliseconds 2500; Shot $A 'ur_p4_still'; Shot $B 'ur_p4_client'
    $r = TgP $B down 11; Start-Sleep -Milliseconds 600; Shot $A 'ur_p4_swim1'; Start-Sleep -Milliseconds 500; Shot $A 'ur_p4_swim2'
    $r = TgP $B up 11; Start-Sleep -Milliseconds 1500; Shot $A 'ur_p4_after'
    WaitLog $B $markB 'usereal: done' 30 'done'
  } elseif ($args -contains 'avanim') {
    # with test=avanim (v17 research): the host faces the client's avatar and tries one thing every 3 s on it
    # (see TfcAvAnimTick); phase 1 = the client's own sword swings. Two pictures of the host's view per phase.
    $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'avanim: host at' 40 'players placed'
    KeyP $B '02'   # the client draws its sword
    WaitLog $A $markA 'avanim: phase 1 ' 20 'phase 1'
    $r = TgP $B lhold 600; Start-Sleep -Milliseconds 150; Shot $A 'av_p01a'
    Start-Sleep -Milliseconds 400; $r = TgP $B lhold 600; Start-Sleep -Milliseconds 350; Shot $A 'av_p01b'; Shot $B 'av_p01_client'
    $nph = 21; foreach ($opt in $args) { if ("$opt" -match '^phases=(\d+)$') { $nph = [int]$Matches[1] } }
    for ($ph = 2; $ph -le $nph; $ph++) {
      WaitLog $A $markA "avanim: phase $ph " 20 "phase $ph"
      Start-Sleep -Milliseconds 450; Shot $A ('av_p{0:D2}a' -f $ph)
      Start-Sleep -Milliseconds 800; Shot $A ('av_p{0:D2}b' -f $ph)
    }
    WaitLog $A $markA 'avanim: done' 20 'done'
  } elseif ($args -contains 'carryk') {   # test=carryk: the host walks three times (W then S), knockouts between
    $markA = tgLogSize "tfcoop_$A.log"
    foreach ($w in 6, 16, 22) { WaitLog $A $markA "carryk: walk $w" 40 "walk $w"; $r = TgP $A hold 11 700; $r = TgP $A hold 1F 700 }
    Start-Sleep -Seconds 4
  } elseif ($args -contains 'carry') {   # test=carry: the client's script picks the body up and drops it twice; pictures after each step
    $markB = tgLogSize "tfcoop_$B.log"; $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'carry test: guard' 40 'guard knocked out'
    Start-Sleep -Milliseconds 1500; Shot $B 'carry_0'; Shot $A 'carry_0host'
    $k = 0
    foreach ($step in 'picks up', 'drops', 'picks up', 'drops') {
      WaitLog $B $markB "carry test: client $step" 30 "client $step"; $markB = tgLogSize "tfcoop_$B.log"
      Start-Sleep -Milliseconds 2000; $k++; $n = "$k" + ($step -replace ' ', ''); Shot $B "carry_$n"; Shot $A "carry_$($n)_host"
    }
    foreach ($step in 'picks up', 'drops') {
      WaitLog $A $markA "carry test: host $step" 30 "host $step"; $markA = tgLogSize "tfcoop_$A.log"
      Start-Sleep -Milliseconds 2000; $k++; $n = "$k" + "host" + ($step -replace ' ', ''); Shot $B "carry_$n"; Shot $A "carry_$($n)_host"
    }
    WaitLog $A $markA 'carry test: done' 40 'done'
  } elseif ($args -contains 'bedcheck') {   # test=testbed, automated look: the setup, a picture from each copy
    $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'testbed: ' 40 'testbed set up'
    Start-Sleep -Seconds 4; Shot $A 'bed_host'; Shot $B 'bed_client'
  } elseif ($args -contains 'modshots') {
    # with test=modshots: the client throws a Smoke Bomb (right button) and fires a Flare Arrow (left, held)
    $markB = tgLogSize "tfcoop_$B.log"; $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $B $markB 'modshots: TP_SmokeBomb ready' 40 'smoke bomb in hand'
    Start-Sleep -Milliseconds 1200; $r = TgP $B rhold 300; Start-Sleep -Milliseconds 1500; Shot $B 'mod_smoke_client'; Shot $A 'mod_smoke_host'
    Start-Sleep -Milliseconds 1800; Shot $B 'mod_smoke_client2'; Start-Sleep -Milliseconds 1800; Shot $B 'mod_smoke_client3'
    WaitLog $B $markB 'modshots: TP_FlareArrow ready' 40 'flare arrow on the bow'
    Start-Sleep -Milliseconds 1500; $r = TgP $B lhold 1400; Start-Sleep -Milliseconds 2500; Shot $B 'mod_flare_client'; Shot $A 'mod_flare_host'
    WaitLog $A $markA 'modshots: done' 40 'done'
  } elseif ($args -contains 'smokefade') {
    # with test=modshots: the client throws a Smoke Bomb; a picture every second for 16 s (the cloud lasts 10 s and
    # thins away from 8 s to 12 s after it bursts)
    $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'modshots: TP_SmokeBomb ready' 40 'smoke bomb in hand'
    Start-Sleep -Milliseconds 1200; $r = TgP $B rhold 300
    for ($k = 1; $k -le 18; $k++) { Start-Sleep -Milliseconds 1000; Shot $B ("fade{0:D2}" -f $k) | Out-Null }
  } elseif (($args -contains 'modshots2') -or ($args -contains 'modshots2v') -or ($args -contains 'modshots2e') -or ($args -contains 'modshots2g')) {
    # v18, with test=modshots2: the client uses Decoy Bell, Sleep Dart, Marking Dart, Vine Arrow and Glass Eye (TfcModShots2Tick)
    $markA = tgLogSize "tfcoop_$A.log"
    $nPh = if (($args -contains 'modshots2v') -or ($args -contains 'modshots2e') -or ($args -contains 'modshots2g')) { 1 } else { 5 }   # modshots2v / 2e / 2g: one phase alone
    for ($i = 0; $i -lt $nPh; $i++) {
      $markB = tgLogSize "tfcoop_$B.log"
      WaitLog $B $markB "modshots2: phase $i .* ready" 40 "phase $i ready"
      $ln = (CoopLog $B) -split "`n" | Where-Object { $_ -match "modshots2: phase $i .* ready" } | Select-Object -Last 1
      if ($ln -match '\(throw\)') { Start-Sleep -Milliseconds 1200; $r = TgP $B rhold 300 } else { Start-Sleep -Milliseconds 1500; $r = TgP $B lhold 2500 }   # a full draw
      Start-Sleep -Milliseconds 2500; Shot $B "ms2_p${i}_client"; Shot $A "ms2_p${i}_host"
    }
    WaitLog $A $markA 'modshots2: done' 40 'done'
  } elseif ($args -contains 'extras') {
    # with test=extras (v16 polish checks): seven phases, one every 12 s (see TfcExtrasTick); the client's input here
    $markA = tgLogSize "tfcoop_$A.log"
    $acts = @( @('sleep 1900', 'lhold 1400'),                                               # E1 noise arrow (the script puts it on the bow)
               @('key 09', 'sleep 1700', 'lhold 1400'),                                     # E2 rope arrow (stone takes ropes for the test)
               @('key 40', 'sleep 1200', 'rhold 300'),                                      # E3 flash bomb
               @('key 42', 'sleep 1200', 'rhold 300'),                                      # E4 mine
               @('key 2E', 'sleep 900', 'rhold 150', 'sleep 600', 'rhold 150', 'sleep 500', 'key 2E'),   # E5 crouch, pickpocket
               @('key 03', 'sleep 1700', 'lhold 500', 'sleep 700', 'lhold 500', 'wait extras carry: before lifting', 'sleep 900', 'rhold 150', 'sleep 700', 'rhold 150'),   # E6
               @('sleep 800', 'key 3E', 'sleep 1500', 'rhold 4500', 'key 3F', 'sleep 1500', 'rhold 4500') )   # E7 lockpicks at a door
    if ($args -contains 'test=extras2') {   # the three aiming phases alone, with more tries
      $acts = @( @('key 2E', 'sleep 1500', 'rhold 150', 'sleep 900', 'rhold 150', 'sleep 900', 'rhold 150', 'sleep 500', 'key 2E'),   # crouch, pickpocket x3
                 @('wait extras carry: before lifting', 'sleep 900', 'rhold 150', 'sleep 900', 'rhold 150', 'sleep 900', 'rhold 150'),  # the body
                 @('sleep 800', 'key 3E', 'sleep 1500', 'rhold 7000', 'key 3F', 'sleep 1500', 'rhold 7000') )   # both picks, longer
    }
    for ($i = 0; $i -lt $acts.Count; $i++) {
      WaitLog $A $markA "extras test: phase $($i + 1) ready" 60 "phase $($i + 1) ready"
      foreach ($step in $acts[$i]) {   # not $a: PowerShell names ignore case and $A is the host
        $w = $step -split ' ', 2
        switch ($w[0]) {
          'key'   { KeyP $B $w[1] }
          'sleep' { Start-Sleep -Milliseconds ([int]$w[1]) }
          'lhold' { $r = TgP $B lhold ([int]$w[1]) }
          'rhold' { $r = TgP $B rhold ([int]$w[1]) }
          'wait'  { WaitLog $A $markA $w[1] 15 $w[1] }
        }
      }
      Start-Sleep -Milliseconds 400; Shot $B "extras_e$($i + 1)"; Shot $A "extras_host_e$($i + 1)"
    }
    WaitLog $A $markA 'extras test: the host ends the mission' 60 'mission end'
    Start-Sleep -Seconds 5
    DebriefStats $A; Start-Sleep -Milliseconds 2500; Shot $A 'extras_host_page'
    DebriefStats $B; Start-Sleep -Milliseconds 1500; Shot $B 'extras_client_page'
  } elseif ($args -contains 'combat') {
    # with test=combat (v16 checks): five phases, one every 10 s (see TfcCombatTick); the attacker's input here
    $markA = tgLogSize "tfcoop_$A.log"
    $phases = @( @{ id = $A; key = '04'; hold = 1400; n = 1 },   # host broadhead
                 @{ id = $B; key = '04'; hold = 1400; n = 1 },   # client broadhead (guard sees and hears)
                 @{ id = $B; key = '02'; hold = 600; n = 4 },    # client sword, four swings
                 @{ id = $B; key = '06'; hold = 1400; n = 1 },   # client fire arrow
                 @{ id = $B; key = '08'; hold = 1400; n = 1 },   # client gas arrow
                 @{ id = $B; key = '05'; hold = 1400; n = 1 } )  # client water arrow at a torch
    if ($args -contains 'test=combatw') { $phases = @( @{ id = $B; key = '05'; hold = 1400; n = 2 } ) }   # the water phase alone
    for ($i = 0; $i -lt $phases.Count; $i++) {
      $ph = $phases[$i]
      WaitLog $A $markA "combat test: phase $($i + 1) ready" 60 "phase $($i + 1) ready"
      KeyP $ph.id $ph.key; Start-Sleep -Milliseconds 1700
      for ($k = 0; $k -lt $ph.n; $k++) { $r = TgP $ph.id lhold $ph.hold; Start-Sleep -Milliseconds 700 }
      "  phase $($i + 1): $($ph.n) x lhold $($ph.hold) on $($ph.id)"
      Start-Sleep -Milliseconds 600; Shot $ph.id "combat_p$($i + 1)"
    }
    WaitLog $A $markA 'combat test: the host ends the mission' 60 'mission end'
    Start-Sleep -Seconds 5
    DebriefStats $A; Start-Sleep -Milliseconds 2500; Shot $A 'combat_host_page'
    DebriefStats $B; Start-Sleep -Milliseconds 1500; Shot $B 'combat_client_page'
  } elseif ($args -contains 'stats') {
    # with test=stats (v15): the econ loot (the client picks up the test loot, its script adds 400 gold), then the host
    # puts a guard in front of the client and the client knocks it out with its blackjack; the host ends the mission
    # and both debriefs open View Stats
    $markA = tgLogSize "tfcoop_$A.log"; $markB0 = tgLogSize "tfcoop_$B.log"
    Start-Sleep -Seconds 8
    "--- stats: the client picks up the test loot (right click)"
    $r = TgP $B rhold 150; "  $r"
    WaitLog $A $markA 'stats test: guard placed' 20 'guard placed in front of the client'
    Start-Sleep -Milliseconds 700
    Shot $B 'stats_client_guard'; Shot $A 'stats_host_guard'
    "--- stats: the client takes its blackjack (2) and swings"
    $S1 = if (($args -contains 'test=statsh') -or ($args -contains 'test=statssh')) { $A } else { $B }   # test=statsh: the host swings instead
    $wkey = '03'; $hold = 500   # blackjack (2), a short swing
    if ($args -contains 'test=statsa') { $wkey = '04'; $hold = 1400 }   # broadhead (3): held to draw, released to loose
    KeyP $S1 $wkey; Start-Sleep -Milliseconds 1800
    if ($args -contains 'air') {   # with test=statsk: an aerial knockout: wind up, jump (Space), swing in the air
      TgP $S1 ldown | Out-Null; Start-Sleep -Milliseconds 450; KeyP $S1 '39'; Start-Sleep -Milliseconds 120; TgP $S1 lup | Out-Null
      Start-Sleep -Milliseconds 1200; Shot $S1 'stats_swing_air'
    }
    $r = TgP $S1 lhold $hold; "  $r"; Start-Sleep -Milliseconds 400; Shot $S1 'stats_swing1'; Start-Sleep -Milliseconds 800
    $r = TgP $S1 lhold $hold; "  $r"; Start-Sleep -Milliseconds 1500
    Shot $B 'stats_client_ko'; Shot $A 'stats_host_ko'
    "--- stats: waiting for the mission end"
    WaitLog $A $markA 'EndMission allowed|end success|session: .*complete' 30 'mission end'
    Start-Sleep -Seconds 4
    Shot $A 'stats_host_debrief'; Shot $B 'stats_client_debrief'
    # the host's page first, while the client is still on its debrief: the client's numbers must arrive anyway
    DebriefStats $A; Start-Sleep -Milliseconds 2500; Shot $A 'stats_host_page'
    DebriefStats $B; Start-Sleep -Milliseconds 1500; Shot $B 'stats_client_page'
  } elseif ($args -contains 'econ') {
    # econ checks (with test=econ, see TfcEconTick): about 8 s after the load the script holds a loot item in front of
    # both players (they start on the same spot), the client picks it up, the host completes the mission ~14 s later
    Start-Sleep -Seconds 8
    "--- econ: the client picks up the test loot (right click)"
    Shot $B 'econ_client_before'
    $r = TgP $B rhold 150; "  $r"
    Start-Sleep -Seconds 2
    Shot $B 'econ_client_after'; Shot $A 'econ_host_after'
    "--- econ: waiting for the mission end"
    Start-Sleep -Seconds 16
    Shot $A 'econ_host_debrief'; Shot $B 'econ_client_debrief'
    if ($args -contains 'shop=shared') {
      "--- both: Continue -> own briefing, objectives, shop (both shop screens open)"
      DebriefContinue $B; Start-Sleep -Milliseconds 800
      DebriefContinue $A; Start-Sleep -Milliseconds 800
      TgP $B toobj; KeyP $B enter; Start-Sleep -Milliseconds 1500
      TgP $A toobj; KeyP $A enter; Start-Sleep -Milliseconds 1500
      Shot $B 'econ_client_shop'; Shot $A 'econ_host_shop'
      if ($args -contains 'shopsold') {   # batch D: sold out on the host's shelf, then sold back
      "--- client buys the single Tip (2nd row): the host's row goes"
      KeyP $B down 1; KeyP $B enter 1; Start-Sleep -Milliseconds 1800
      Shot $B 'sold_client_tip'; Shot $A 'sold_host_tip'
      "--- client buys both Black Market smoke bombs (now the 2nd row): the host's row goes"
      KeyP $B up 6; KeyP $B down 1; KeyP $B enter 2; Start-Sleep -Milliseconds 1800
      Shot $B 'sold_client_smoke'; Shot $A 'sold_host_smoke'
      "--- client clears its cart (Backspace): both rows come back on the host's shelf"
      KeyP $B '0E' 1; Start-Sleep -Milliseconds 2000
      Shot $B 'sold_client_cleared'; Shot $A 'sold_host_cleared'
      } else {
      "--- client buys two of the 7th item; the host's shop should follow"
      KeyP $B down 6; KeyP $B enter 2; Start-Sleep -Milliseconds 1800
      Shot $B 'econ_client_bought'; Shot $A 'econ_host_after_client'
      "--- host buys one of the 7th item too; the client's shop should follow"
      KeyP $A down 6; KeyP $A enter 1; Start-Sleep -Milliseconds 1800
      Shot $A 'econ_host_bought'; Shot $B 'econ_client_after_host'
      "--- client clears its cart (Backspace); the host's shop should get them back"
      KeyP $B '0E' 1; Start-Sleep -Milliseconds 1800
      Shot $B 'econ_client_cleared'; Shot $A 'econ_host_after_clear'
      }
      KeyP $B esc; Start-Sleep -Milliseconds 800; KeyP $A esc; Start-Sleep -Milliseconds 800
      "--- client: Play before the host (waiting dialog)"
      KeyP $B right 3; KeyP $B enter; Start-Sleep -Milliseconds 1200; Shot $B 'econ_client_waiting'
      $markB = tgLogSize "tfcoop_$B.log"
      "--- host: Play"; TgP $A toplay
    } else {
    "--- client: Continue -> its own briefing, objectives, shop; buys two of the 7th item (and stays in the shop)"
    DebriefContinue $B; Start-Sleep -Milliseconds 800
    TgP $B toobj
    Shot $B 'econ_client_obj'
    KeyP $B enter; Start-Sleep -Milliseconds 1500; Shot $B 'econ_client_shop'
    KeyP $B down 6; KeyP $B enter 2; Start-Sleep -Milliseconds 600; Shot $B 'econ_client_bought'
    "--- host: Continue, objectives, shop, then play (waits for the client, who is still shopping)"
    DebriefContinue $A; Start-Sleep -Milliseconds 800
    TgP $A toobj
    Shot $A 'econ_host_obj'
    KeyP $A enter; Start-Sleep -Milliseconds 1500; Shot $A 'econ_host_shop'
    KeyP $A esc; Start-Sleep -Milliseconds 800
    TgP $A toplay
    Start-Sleep -Milliseconds 1500; Shot $A 'econ_host_waiting'
    "--- client: back from the shop, Play"
    $markB = tgLogSize "tfcoop_$B.log"
    KeyP $B esc; Start-Sleep -Milliseconds 800
    KeyP $B right 3; KeyP $B enter
    }
    "--- client: starts by itself (shop run, black, then the host's mission)"
    WaitLog $B $markB 'kit: pause lifted' 30 'shop run'
    Start-Sleep -Milliseconds 150; Shot $B 'econ_client_shoprun'
    WaitLog $B $markB 'kit: .* own values restored' 30 'host''s mission loaded, own values back'
    Shot $B 'econ_client_loaded'
    WaitLog $B $markB 'hook: synch done' 30 'synched'
    Start-Sleep -Milliseconds 400; Shot $B 'econ_client_fadein'; Shot $A 'econ_host_joined'
    Start-Sleep -Seconds 3
    Shot $A 'econ_host_play'; Shot $B 'econ_client_play'
    if ($args -contains 'restarttest') {
      "--- client: Esc > Restart > Restart (must be refused during a co-op mission)"
      KeyP $B esc; Start-Sleep -Milliseconds 1000
      KeyP $B '150' 4; KeyP $B enter; Start-Sleep -Milliseconds 800   # Save, Load, Options, Restart
      Shot $B 'restart_dialog'
      KeyP $B enter; Start-Sleep -Milliseconds 900; Shot $B 'restart_refused'
      KeyP $B enter; Start-Sleep -Milliseconds 600; KeyP $B esc; Start-Sleep -Milliseconds 1200
      Shot $B 'restart_back'
    }
    if ($args -contains 'quicksave') {
      "--- host: a real quick save (F5); the client's gear goes with it (the user's quick.sav is restored afterwards)"
      Start-Sleep -Seconds 6   # the client reports its gear every 5 s
      $markA = tgLogSize "tfcoop_$A.log"
      TgP $A front | Out-Null; KeyP $A '3F'
      WaitLog $A $markA 'gear: the partner''s gear kept with save 15' 10 'gear kept with the quick save'
      Start-Sleep -Seconds 1
    }
    if ($args -contains 'savegear') {
      "--- host: tfcoop_saved 15 (keeps the client's gear for slot 15, as a real save would)"
      Start-Sleep -Seconds 6   # the client reports its gear every 5 s
      & powershell -NoProfile -File $M console $A | Out-Null; & powershell -NoProfile -File $M cmd $A "tfcoop_saved 15" | Out-Null; & powershell -NoProfile -File $M console $A | Out-Null
      Start-Sleep -Seconds 1
    }
  } elseif (($args -contains 'failrestart') -or ($args -contains 'failload')) {
    # batch D, with test=fail: the host fails the mission ~6 s in; both copies get the failed mission's debrief
    WaitLog $B 0 "the host's mission ended \(failed\)" 40 'host failed the mission'
    Start-Sleep -Seconds 4
    Shot $A 'fail_host_debrief'; Shot $B 'fail_client_debrief'
    if (($args -contains 'failrestart') -and ($args -contains 'hostfirst')) {
      # v38: the host restarts first; the client's Restart then goes to its own briefing and shop
      $markB = tgLogSize "tfcoop_$B.log"
      "--- host: Restart on its debrief first"
      DebriefContinue $A
      WaitLog $B $markB 'reload: the host.s restart, but we aren.t in the mission' 10 'client told on its debrief'
      Start-Sleep -Milliseconds 600
      "--- client: Restart on its debrief: its own briefing and shop, buys, Play"
      DebriefContinue $B; Start-Sleep -Milliseconds 800
      ClientOwnShop $B 'fr'
      "--- host: the restart plays the briefing: skip it, Play"; TgP $A toplay
      WaitLog $B $markB 'kit: own gear' 40 'client shop run'
      WaitLog $B $markB 'kit: .* own values restored' 40 'client: host''s start loaded, own values back'
      "  " + (((CoopLog $B) -split "`n" | Select-String 'kit: own gear' | Select-Object -Last 1).Line)
    } elseif ($args -contains 'failrestart') {
      "--- client: Restart on its debrief (to the Co-op page), then 12 s (longer than the 10 s menus count-out)"
      DebriefContinue $B; Start-Sleep -Seconds 12; Shot $B 'fail_client_page'
      $markB = tgLogSize "tfcoop_$B.log"
      "--- host: Restart on its debrief"
      DebriefContinue $A; Start-Sleep -Seconds 4; Shot $A 'fail_host_restart'
      "--- host: the restart plays the briefing like a new mission: skip it, Play"; TgP $A toplay
    } else {
      "--- host: Load Game on its debrief > File 6 (the test save); the client stays on its debrief"
      $markB = tgLogSize "tfcoop_$B.log"
      DebriefLeft $A; Start-Sleep -Milliseconds 1200; Shot $A 'failload_list'
      TgP $A listload
      WaitLog $B $markB 'received the host''s save' 20 'client got the save'
      Start-Sleep -Seconds 6; Shot $A 'failload_host_wait'; Shot $B 'failload_client_debrief'
      "--- client: Restart on its debrief (its Co-op page loads the host's save)"
      DebriefContinue $B
      $r = TgP $A waitplay 40; "  host: $r"
    }
    WaitLog $B $markB 'hook: synch done' 60 'client synched'
    Start-Sleep -Seconds 3
    Shot $A 'fail_host_again'; Shot $B 'fail_client_again'
    "--- host walks"; TgP $A hold 11 2000 | Out-Null
    Start-Sleep -Seconds 1; Shot $B 'fail_client_sees'
  } elseif ($args -contains 'carryd') {   # batch D, test=carryd: a killed guard; the first put-down has no room
    $markB = tgLogSize "tfcoop_$B.log"; $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $A $markA 'carry test: guard' 40 'guard killed'
    Start-Sleep -Milliseconds 1500; Shot $B 'carryd_0'; Shot $A 'carryd_0host'
    $k = 0
    foreach ($step in 'picks up', 'drops', 'drops', 'picks up', 'drops') {
      WaitLog $B $markB "carry test: client $step" 30 "client $step"; $markB = tgLogSize "tfcoop_$B.log"
      Start-Sleep -Milliseconds 400; $k++; $n = "$k" + ($step -replace ' ', ''); Shot $A "carryd_$($n)_host_a"
      Start-Sleep -Milliseconds 600; Shot $A "carryd_$($n)_host_b"
      Start-Sleep -Milliseconds 1000; Shot $B "carryd_$n"; Shot $A "carryd_$($n)_host"
    }
    foreach ($step in 'picks up', 'drops') {
      WaitLog $A $markA "carry test: host $step" 30 "host $step"; $markA = tgLogSize "tfcoop_$A.log"
      Start-Sleep -Milliseconds 2000; $k++; $n = "$k" + "host" + ($step -replace ' ', ''); Shot $B "carryd_$n"; Shot $A "carryd_$($n)_host"
    }
    WaitLog $A $markA 'carry test: done' 40 'done'
  } elseif ($args -contains 'twinpick') {   # batch D, test=twinpick: pickups of shots at rest (both copies' arrows go)
    $markB = tgLogSize "tfcoop_$B.log"; $markA = tgLogSize "tfcoop_$A.log"
    WaitLog $B $markB 'twinpick: client shoots' 40 'first arrow'; Start-Sleep -Milliseconds 2500
    Shot $B 'tp_client_a'; Shot $A 'tp_host_a'
    WaitLog $B $markB 'twinpick: client picks up' 20 'client picks it up'; Start-Sleep -Milliseconds 1500
    Shot $A 'tp_host_after_a'
    WaitLog $A $markA 'twinpick: host picks up' 30 'host picks up the twin'; Start-Sleep -Milliseconds 1500
    Shot $B 'tp_client_after_b'
    WaitLog $A $markA 'twinpick: done' 20 'done'
  } elseif ($args -contains 'deadload') {
    # with test=die_watch: the client dies ~6 s in and watches the host; the host loads File 6 from the menu while
    # the client is dead. The new mission must start with the client alive, in its own view, its figure standing.
    # (The test kills the client again 6 s into the new mission: the checks come before that.)
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    WaitLog $B $markB 'tfcoop_hold_death 1' 30 'client dead'
    Start-Sleep -Seconds 3; Shot $B 'dl_client_dead'; Shot $A 'dl_host_sees_dead'
    "--- host: Esc > Load Game > File 6 while the client is dead"
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A esc; Start-Sleep -Milliseconds 900; KeyP $A down 2; KeyP $A enter; Start-Sleep -Milliseconds 1200
    $old = $env:TG_PID; $env:TG_PID = "$A"; try { tgFocus; tgTestSaveSelected 'deadload' } finally { $env:TG_PID = $old }
    KeyP $A enter; Start-Sleep -Milliseconds 900; KeyP $A enter
    WaitLog $A $markA 'reload: both players are in the new mission' 60 'host: both in'
    WaitLog $B $markB 'reload: both players are in the new mission' 60 'client: both in'
    Start-Sleep -Seconds 2; Shot $B 'dl_client_after'; Shot $A 'dl_host_after'
    "--- client walks 1 s (alive, own view)"
    TgP $B hold 11 1000 | Out-Null; Start-Sleep -Milliseconds 300; Shot $B 'dl_client_walked'; Shot $A 'dl_host_sees_client'
    ((CoopLog $B) -split "`n" | Select-String 'reload: EndMission|hold_death|revive|unfade' | Select-Object -Last 6) | ForEach-Object { "  client: " + $_.Line.Trim() }
  } elseif ($args -contains 'carryload') {
    # with test=carry: the host quick saves early (F5), the client picks up a knocked-out guard (t14), and the host
    # quick loads (F9) while the client holds him. The new mission must start with empty hands and a normal figure.
    Start-Sleep -Seconds 3
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    TgP $A front | Out-Null; KeyP $A '3F'
    WaitLog $A $markA 'gear: .* save 15' 10 'quick save made (before the knockout)'
    WaitLog $B $markB 'carry test: client picks up' 40 'client picks the guard up'
    Start-Sleep -Milliseconds 1200; Shot $B 'cl_client_holds'; Shot $A 'cl_host_sees_carry'
    "--- host: F9 while the client holds the body"
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    TgP $A front | Out-Null; KeyP $A '43'
    WaitLog $A $markA 'reload: both players are in the new mission' 60 'host: both in'
    WaitLog $B $markB 'reload: both players are in the new mission' 60 'client: both in'
    Start-Sleep -Seconds 2; Shot $B 'cl_client_after'; Shot $A 'cl_host_after'
    "--- client walks 1 s (empty hands, the host sees a normal figure)"
    TgP $B hold 11 1000 | Out-Null; Start-Sleep -Milliseconds 300; Shot $B 'cl_client_walked'; Shot $A 'cl_host_sees_client'
    ((CoopLog $A) -split "`n" | Select-String 'avstyle|carry|body|stand-in|takeover' | Select-Object -Last 8) | ForEach-Object { "  host: " + $_.Line.Trim() }
  } elseif ($args -contains 'coopsave') {
    # v37 check: a save the host made DURING the co-op session (F5), loaded later from the Co-op page (the existing
    # route, no in-mission reload). Which player object does the client get?
    Start-Sleep -Seconds 6
    $markA = tgLogSize "tfcoop_$A.log"
    TgP $A front | Out-Null; KeyP $A '3F'
    WaitLog $A $markA 'gear: .* save 15' 10 'quick save made'
    Start-Sleep -Seconds 2
    "--- both: End Game (to the main menu)"
    $r = TgP $B menu; "  client: $r"; $r = TgP $A menu; "  host: $r"
    "--- client: Co-op page"; OpenCoop $B; Start-Sleep -Milliseconds 600; Shot $B 'cs_client_page'
    "--- host: Co-op page > Load Game > Quick Save (top row)"
    OpenCoop $A; Start-Sleep -Milliseconds 600
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A enter; Start-Sleep -Milliseconds 1200
    KeyP $A up 20; Start-Sleep -Milliseconds 400; Shot $A 'cs_list'
    KeyP $A enter; Start-Sleep -Milliseconds 900; Shot $A 'cs_details'; KeyP $A enter
    Start-Sleep -Milliseconds 1200; LobbyGo $A @($B)   # v43: a choice from the lobby waits for Ready and Start
    WaitLog $A $markA 'hook: synch done' 60 'host synched'
    WaitLog $B $markB 'hook: synch done' 60 'client synched'
    $r = TgP $A waitplay 20; "  host: $r"; $r = TgP $B waitplay 20; "  client: $r"
    Start-Sleep -Seconds 4; Shot $A 'cs_host_after'; Shot $B 'cs_client_after'
    $po = ((CoopLog $B) -split "`n" | Select-String 'playerObj=(\d+)' | Select-Object -Last 1).Matches[0].Groups[1].Value; "  client player object now: $po"
    "--- host walks 2 s: the client should see it move"
    Shot $B 'cs_client_w0'; TgP $A hold 11 2000 | Out-Null; Start-Sleep -Milliseconds 800; Shot $B 'cs_client_w1'; Shot $A 'cs_host_w1'
  } elseif ($args -contains 'reload') {
    # v37: the host loads / quick loads / restarts during the co-op mission; the client's game follows.
    # confirmLoad=on: the menu load asks first, quick load needs a second press.
    $confirm = ($args -contains 'confirmLoad=on')
    function PlayOrContinue([int]$id) {   # a load may stop at Continue Mission: Enter only when not playing
      $r = TgP $id waitplay 8
      if ($TGRC) { "  ($id not playing after 8 s: Enter)"; KeyP $id enter; $r = TgP $id waitplay 30 }
      "  ${id}: $r"
    }
    function BothIn([long]$ma, [long]$mb, [string]$what) {
      WaitLog $A $ma 'reload: both players are in the new mission' 60 "host: both in ($what)"
      WaitLog $B $mb 'reload: both players are in the new mission' 60 "client: both in ($what)"
    }
    Start-Sleep -Seconds 6   # the client reports its gear every 5 s (the save's gear file)
    "--- client: Esc (stays in its game menu while the host loads)"
    KeyP $B esc; Start-Sleep -Milliseconds 900; Shot $B 'rl_client_menu'
    "--- host: Esc > Load Game > File 6, during the mission"
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A esc; Start-Sleep -Milliseconds 900; KeyP $A down 2; KeyP $A enter; Start-Sleep -Milliseconds 1200
    $old = $env:TG_PID; $env:TG_PID = "$A"; try { tgFocus; tgTestSaveSelected 'reload' } finally { $env:TG_PID = $old }
    KeyP $A enter; Start-Sleep -Milliseconds 900; KeyP $A enter; Start-Sleep -Milliseconds 120; Shot $A 'rl_menu_dialog'   # the save's page, then Continue Mission
    if ($confirm) {
      Start-Sleep -Milliseconds 600; Shot $A 'rl_menu_ask'
      "--- host: Load (the ask dialog)"; KeyP $A enter; Start-Sleep -Milliseconds 100; Shot $A 'rl_menu_wait'
    }
    WaitLog $A $markA 'reload: the menu (started|didn''t start) the load' 20 'host load started'
    WaitLog $B $markB 'load: slot 20 -> ' 20 'client load started'
    BothIn $markA $markB 'menu load'
    PlayOrContinue $A; PlayOrContinue $B
    Start-Sleep -Seconds 2; Shot $A 'rl_menu_host_after'; Shot $B 'rl_menu_client_after'

    "--- client: Esc > Load Game > File 6 (must be refused)"
    Start-Sleep -Seconds 2
    KeyP $B esc; Start-Sleep -Milliseconds 900; KeyP $B down 2; KeyP $B enter; Start-Sleep -Milliseconds 1200
    $old = $env:TG_PID; $env:TG_PID = "$B"; try { tgFocus; tgTestSaveSelected 'client reload' } finally { $env:TG_PID = $old }
    KeyP $B enter; Start-Sleep -Milliseconds 900; KeyP $B enter; Start-Sleep -Milliseconds 900; Shot $B 'rl_client_refused'   # the save's page, then Continue Mission
    KeyP $B enter; Start-Sleep -Milliseconds 500   # Back on the notice
    for ($k = 0; $k -lt 4; $k++) { $r = TgP $B waitplay 1; if (-not $TGRC) { break }; KeyP $B esc; Start-Sleep -Milliseconds 700 }
    $r = TgP $B waitplay 5; "  client after the refusal: $r"

    "--- host: F5 (quick save; the user's quick.sav is put back after the run), then F9 (quick load for both)"
    Start-Sleep -Seconds 5
    $markA = tgLogSize "tfcoop_$A.log"
    TgP $A front | Out-Null; KeyP $A '3F'
    WaitLog $A $markA 'gear: .* save 15' 10 'quick save made'
    Start-Sleep -Seconds 2
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A '43'
    if ($confirm) {
      WaitLog $A $markA 'link: .* loadagain' 5 'first press: asked'
      Start-Sleep -Milliseconds 1500; Shot $A 'rl_f9_ask'
      "--- host: F9 again"; KeyP $A '43'
    }
    WaitLog $A $markA 'reload: (the partner|every player still here) has the save' 20 'client has the quick save'
    WaitLog $A $markA 'reload: loading our slot 15' 10 'host quick load started'
    BothIn $markA $markB 'quick load'
    PlayOrContinue $A; PlayOrContinue $B
    Start-Sleep -Seconds 2; Shot $A 'rl_f9_host_after'; Shot $B 'rl_f9_client_after'

    "--- host: Esc > Restart > Restart (v38: both restart, each to their own briefing and shop)"
    Start-Sleep -Seconds 2
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    KeyP $A esc; Start-Sleep -Milliseconds 900; KeyP $A down 4; KeyP $A enter; Start-Sleep -Milliseconds 800
    Shot $A 'rl_restart_dialog'; KeyP $A enter
    WaitLog $B $markB 'restart: the host restarts the mission - ours restarts too' 10 'client restarts too'
    "--- client: its own briefing and shop, buys, Play (waits for the host)"
    ClientOwnShop $B 'rl_restart'
    "--- host: its briefing, Play"
    $r = TgP $A toplay; "  host: $r"
    WaitLog $B $markB 'kit: own gear' 40 'client shop run'
    WaitLog $B $markB 'kit: .* own values restored' 40 'client: host''s start loaded, own values back'
    WaitLog $A $markA 'reload: both players are in the new mission' 60 'host: both in (restart)'
    WaitLog $B $markB 'hook: synch done' 60 'client synched'
    $r = TgP $B waitplay 30; "  client: $r"
    "  " + (((CoopLog $B) -split "`n" | Select-String 'kit: own gear' | Select-Object -Last 1).Line)
    Start-Sleep -Seconds 2; Shot $A 'rl_restart_host_after'; Shot $B 'rl_restart_client_after'

    "--- host walks 2 s: the client should see it move"
    Shot $B 'rl_end_client0'; TgP $A hold 11 2000 | Out-Null; Start-Sleep -Milliseconds 800; Shot $B 'rl_end_client1'; Shot $A 'rl_end_host'
  } elseif ($args -contains 'manual') {
    # hand over to the user: no input from here; wait until both windows are closed (or wait=N seconds)
    $limit = if ($wait -gt 0) { $wait } else { 900 }
    "--- MANUAL: both copies are in the mission. Play, then close both Thief windows (limit $limit s)."
    $t0 = Get-Date; $ms = 0
    while (((Get-Date) - $t0).TotalSeconds -lt $limit) {
      if (-not @($A, $B | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })) { break }
      if ($args -contains 'shots') {   # v30: the host's view every 3 s (v36: never takes focus from the player; a failed picture doesn't end the session)
        $ms++; try { tgp $A wshotq "$Q\$tag`_$('man_{0:D3}' -f $ms).png" $shotW | Out-Null } catch { "shot $ms failed: $($_.Exception.Message)" }
        Start-Sleep -Seconds 3
      } else { Start-Sleep -Seconds 2 }
    }
    "--- manual session ended after $([int]((Get-Date) - $t0).TotalSeconds) s"
    $wait = 0
  } else {
  Shot $A 'host1'; Shot $B 'client1'
  "--- host walks forward 2 s"; TgP $A hold 11 2000 | Out-Null
  Start-Sleep -Milliseconds 500
  Shot $A 'host2'; Shot $B 'client2'
  "--- client walks forward 2 s"; TgP $B hold 11 2000 | Out-Null
  Start-Sleep -Milliseconds 500
  Shot $B 'client3'; Shot $A 'host3'
  # drop=client|host: kill that copy mid-mission, then see whether the other one can still play
  foreach ($opt in $args) { if ("$opt" -match '^drop=(client|host)$') {
    $victim = if ($Matches[1] -eq 'client') { $B } else { $A }; $surv = if ($victim -eq $A) { $B } else { $A }
    "--- killing the $($Matches[1]) ($victim) mid-mission"
    Stop-Process -Id $victim -Force; Start-Sleep -Seconds 8
    Shot $surv 'survivor1'
    TgP $surv hold 11 2000 | Out-Null
    Shot $surv 'survivor2'
    Start-Sleep -Seconds 20
    Shot $surv 'survivor3'
  } }
  # rejoin (v42 late join): the client's game dies mid-mission, the host plays on alone, then a fresh client copy
  # joins the RUNNING mission through the Join page. lateJoin=yes: straight in; otherwise (ask, the default) the host
  # opens the game menu and lets them in (the dialog's first button). rejoinwait=N: seconds before the new copy starts
  # (the dead copy's game node times out on the host after ~30 s; 0 = rejoin while it is still listed).
  if ($args -contains 'rejoin') {
    $B0 = $B; $mkA = tgLogSize "tfcoop_$A.log"
    $rjWait = 0; foreach ($opt in $args) { if ("$opt" -match '^rejoinwait=(\d+)$') { $rjWait = [int]$Matches[1] } }
    "--- rejoin: killing the client ($B) mid-mission"
    Stop-Process -Id $B -Force
    WaitLog $A $mkA 'has lost connection|has left the game|partner is gone' 40 'host noticed the drop'
    Start-Sleep -Seconds 3; Shot $A 'rj_host_alone1'
    TgP $A hold 11 1500 | Out-Null; Start-Sleep -Milliseconds 500; Shot $A 'rj_host_alone2'
    if ($rjWait -gt 0) { "--- rejoin: waiting $rjWait s"; Start-Sleep -Seconds $rjWait }
    "--- rejoin: a fresh client copy"
    $env:TFCOOP_NAME = 'Player Two'
    & powershell -NoProfile -File $M launchB | Out-Null
    $env:TFCOOP_NAME = $null
    $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 40) { $ps = @(Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime); if ($ps.Count -ge 2 -and $ps[-1].MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 200 }
    $B = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -Last 1).Id; "new client B pid $B (was $B0)"
    if ($B -eq $A) { throw "the second copy didn't start" }
    TgP $B waitmenu 30
    $km = [regex]::Matches((CoopLog $A), 'hosting, join key (\S+)'); $raddr = '127.0.0.1'
    if ($km.Count) { $raddr = "127.0.0.1 $($km[$km.Count - 1].Groups[1].Value)" }
    "--- rejoin: client Co-op > Join > $raddr"
    OpenCoop $B; KeyP $B down 1; KeyP $B enter; Start-Sleep -Milliseconds 500
    TgP $B type $raddr | Out-Null
    $markB = tgLogSize "tfcoop_$B.log"; $mkA = tgLogSize "tfcoop_$A.log"
    KeyP $B enter
    if ($args -contains 'lateJoin=no') {   # refused at the hello: the client reads why, the host plays on
      WaitLog $B $markB 'session: failed' 15 'client refused'
      WaitLog $A $mkA 'tried to join our mission - refused' 5 'host refused at the hello'
      Start-Sleep -Seconds 1; Shot $B 'rj_client_refused'; Shot $A 'rj_host_after_refuse'
      TgP $A hold 11 1500 | Out-Null; Shot $A 'rj_host_plays_on'
    } else {
    WaitLog $B $markB 'session: ready - Connected' 15 'client connected'
    WaitLog $A $mkA 'session: ready - .* (joined|wants to join)' 5 'host saw the join'
    Start-Sleep -Milliseconds 1500; Shot $A 'rj_host_asked'; Shot $B 'rj_client_waiting'
    if ($args -contains 'dropask') {   # the joiner's game dies while it waits for the host's answer
      "--- killing the waiting joiner ($B)"; Stop-Process -Id $B -Force
      WaitLog $A $mkA 'has lost connection|has left the game' 10 'host noticed'
      Start-Sleep -Seconds 2; Shot $A 'rj_host_after_dropask'
      TgP $A hold 11 1500 | Out-Null; Shot $A 'rj_host_plays_on'
    } elseif ($args -contains 'refuse') {   # the host says not now
      KeyP $A esc; Start-Sleep -Milliseconds 1500; Shot $A 'rj_host_dialog'
      KeyP $A left 1; Start-Sleep -Milliseconds 300; KeyP $A enter
      WaitLog $A $mkA 'latejoin: stopped' 8 'host refused'
      Start-Sleep -Seconds 2; Shot $B 'rj_client_refused'; Shot $A 'rj_host_after_refuse'
      TgP $A hold 11 1500 | Out-Null; Shot $A 'rj_host_plays_on'
    } else {
      if (-not ($args -contains 'lateJoin=yes')) {   # ask: Esc opens the game menu, the dialog opens over it with "Let them in" focused
        if ($args -contains 'f9ask') { "--- host presses quick load while they wait (refused)"; KeyP $A '43'; Start-Sleep -Milliseconds 1200; Shot $A 'rj_host_f9' }
        KeyP $A esc; Start-Sleep -Milliseconds 1500; Shot $A 'rj_host_dialog'
        KeyP $A enter
        WaitLog $A $mkA 'latejoin: the host answered yes' 5 'host let them in'
      }
      WaitLog $A $mkA 'latejoin: their game joined ours' 25 'client game joined the host game'
      Start-Sleep -Milliseconds 800; Shot $A 'rj_host_joining'
      WaitLog $A $mkA 'latejoin: mission paused and saved' 10 'host paused + saved'
      Shot $A 'rj_host_paused'; Shot $B 'rj_client_xfer'
      WaitLog $A $mkA 'latejoin: done' 60 'both in the mission'
      TgP $B waitplay 30
      Start-Sleep -Seconds 3; Shot $A 'rj_host_in'; Shot $B 'rj_client_in'
      "--- host walks"; TgP $A hold 11 1500 | Out-Null; Start-Sleep -Milliseconds 500; Shot $B 'rj_client_sees_host'
      "--- client walks"; TgP $B hold 11 1500 | Out-Null; Start-Sleep -Milliseconds 500; Shot $A 'rj_host_sees_client'; Shot $B 'rj_client_walked'
      if ($args -contains 'rjreload') {   # 4-player review: after a late join, a load for both still goes to the joiner
        $mkA = tgLogSize "tfcoop_$A.log"
        "--- host: quick save (F5), then quick load (F9)"
        KeyP $A '3F'; Start-Sleep -Seconds 2; KeyP $A '43'
        WaitLog $A $mkA 'reload: both players are in the new mission' 60 'both reloaded'
        Start-Sleep -Seconds 2; Shot $A 'rj_reload_host'; Shot $B 'rj_reload_client'
      }
    }
    }
    $asserts = @(Get-ChildItem $G -Filter 'assert_*.txt' -ErrorAction SilentlyContinue); "assert files: $($asserts.Count)"
    "processes alive: host=$([bool](Get-Process -Id $A -ErrorAction SilentlyContinue)) client=$([bool](Get-Process -Id $B -ErrorAction SilentlyContinue))"
  }
  # v21 closewin=client|host: that copy's window is closed (as the X button / Alt+F4 do); the other should read
  # "<name> has left the game." at once, not after the 30 s timeout
  foreach ($opt in $args) { if ("$opt" -match '^closewin=(client|host)$') {
    $victim = if ($Matches[1] -eq 'client') { $B } else { $A }; $surv = if ($victim -eq $A) { $B } else { $A }
    $mk = tgLogSize "tfcoop_$surv.log"
    "--- closing the $($Matches[1])'s window ($victim)"
    $t0 = Get-Date
    $ok = (Get-Process -Id $victim).CloseMainWindow()
    while (((Get-Date) - $t0).TotalSeconds -lt 10 -and (Get-Process -Id $victim -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 100 }
    "  close sent $ok; the $($Matches[1]) ran for $([int]((Get-Date) - $t0).TotalMilliseconds) ms more; still running = $([bool](Get-Process -Id $victim -ErrorAction SilentlyContinue))"
    WaitLog $surv $mk 'has left the game' 5 'survivor read "left"'
    $lv = "$SG\tfcoop_$victim.log"; if (Test-Path $lv) { Select-String -Path $lv -Pattern 'window:|quitting|left for quit' | ForEach-Object { "  closed copy: " + $_.Line } }
    for ($k = 1; $k -le 5; $k++) { Start-Sleep -Seconds 2; Shot $surv "closewin_survivor$k" }
  } }
  # menupause=client|host: that copy opens the game menu for 10 s; the other should keep playing
  foreach ($opt in $args) { if ("$opt" -match '^menupause=(client|host)$') {
    $pauser = if ($Matches[1] -eq 'client') { $B } else { $A }; $other = if ($pauser -eq $A) { $B } else { $A }
    "--- the $($Matches[1]) ($pauser) opens the game menu"
    KeyP $pauser 01; Start-Sleep -Seconds 2
    Shot $pauser 'pauser_menu'; Shot $other 'other1'
    TgP $other hold 1E 1500 | Out-Null
    Shot $other 'other2'
    Start-Sleep -Seconds 4
    "--- the $($Matches[1]) closes the menu"
    KeyP $pauser 01; Start-Sleep -Seconds 3
    Shot $pauser 'pauser_back'; Shot $other 'other3'
  } }
  # endgame=client|host: that copy leaves the mission through the game's own menu (Esc > End Game)
  foreach ($opt in $args) { if ("$opt" -match '^endgame=(client|host)$') {
    $leaver = if ($Matches[1] -eq 'client') { $B } else { $A }; $stay = if ($leaver -eq $A) { $B } else { $A }
    "--- the $($Matches[1]) ($leaver) ends its game (Esc > End Game)"
    KeyP $leaver 01; Start-Sleep -Milliseconds 1200      # Esc: in-game menu, Continue focused
    KeyP $leaver 150 5; Start-Sleep -Milliseconds 300     # Save, Load, Options, Restart, End Game
    Shot $leaver 'leaver_simmenu'
    KeyP $leaver 1C; Start-Sleep -Milliseconds 800        # End Game? dialog (End Game preselected)
    KeyP $leaver 1C
    Start-Sleep -Seconds 2
    Shot $stay 'stayer1'; Shot $leaver 'leaver_menu'
    TgP $stay hold 1E 1500 | Out-Null
    Shot $stay 'stayer2'
    if ($args -contains 'quittest') {   # v19: the leaver quits the game from the main menu, still in the session
      "--- the leaver quits from the main menu (Quit, then confirm)"
      $mk = tgLogSize "tfcoop_$stay.log"
      KeyP $leaver up 3; KeyP $leaver down 7; Start-Sleep -Milliseconds 300; Shot $leaver 'leaver_quitrow'
      KeyP $leaver enter; Start-Sleep -Milliseconds 900; Shot $leaver 'leaver_quitdialog'
      foreach ($try in @('enter', 'left', 'right')) {
        if (-not (Get-Process -Id $leaver -ErrorAction SilentlyContinue)) { break }
        if ($try -ne 'enter') { KeyP $leaver $try 1; Start-Sleep -Milliseconds 300; KeyP $leaver enter }
        else { KeyP $leaver enter }
        $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 4 -and (Get-Process -Id $leaver -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 200 }
        "  after '$try': leaver running = $([bool](Get-Process -Id $leaver -ErrorAction SilentlyContinue))"
      }
      WaitLog $stay $mk 'session: left - .*has left the game' 5 'stayer read "left"'
      $lv = "$SG\tfcoop_$leaver.log"; if (Test-Path $lv) { Select-String -Path $lv -Pattern 'quitting|left for quit' | ForEach-Object { "  leaver: " + $_.Line } }
      Shot $stay 'stayer_afterquit'
    }
    Start-Sleep -Seconds 15
    Shot $stay 'stayer3'
  } }
  for ($k = 1; $k -le [math]::Floor($wait / 10); $k++) {
    Start-Sleep -Seconds 10
    $alive = @($A, $B | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }); "--- watch $k (+$($k*10) s): alive $($alive -join ',')"
    Shot $A "hostw$k"; Shot $B "clientw$k"; Shot $B "clientw${k}b"
    if ($alive.Count -lt 2) { break }
  }
  }
  # next: after a completed mission (test=win), both press Continue on the debrief and play the next mission
  # ending (with newgame mission=15 test=win): after the campaign's last mission Continue plays the ending on both copies;
  # no keys during the movie at first, then Esc through movie and credits until each copy is back on the Co-op page
  if ($args -contains 'ending') {
    "--- ending: Continue on both debriefs"
    WaitLog $B 0 "the host's mission ended" 60 'host ended the mission'; Start-Sleep -Seconds 2
    $markA = tgLogSize "tfcoop_$A.log"; $markB = tgLogSize "tfcoop_$B.log"
    foreach ($id in @($B, $A)) { DebriefContinue $id; Start-Sleep -Milliseconds 800 }
    WaitLog $A $markA 'partner state \d+ -> 6' 15 'host: the client is watching the ending'
    WaitLog $B $markB 'partner state \d+ -> 6' 15 'client: the host is watching the ending'
    Start-Sleep -Seconds 12; Shot $A 'end_host_movie'; Shot $B 'end_client_movie'
    foreach ($id in @($A, $B)) {
      "--- $id`: Esc until back from the ending"
      $mk = tgLogSize "tfcoop_$id.log"
      for ($k = 0; $k -lt 5; $k++) {
        KeyP $id esc
        if (tgWaitLog "tfcoop_$id.log" 'back from the campaign ending' 4 $mk) { "  (back after $($k + 1) Esc)"; break }
        Shot $id "end_esc$k"
      }
      WaitLog $id $mk 'page opened' 5 'Co-op page'
    }
    Start-Sleep -Seconds 2; Shot $A 'end_host_page'; Shot $B 'end_client_page'
  }
  if ($args -contains 'next') {
    "--- next mission: Continue on both debriefs"
    WaitLog $B 0 "the host's mission ended" 60 'host ended the mission'; Start-Sleep -Seconds 2   # v18: under lag the win comes later
    foreach ($id in @($B, $A)) { DebriefContinue $id; Start-Sleep -Milliseconds 800 }
    Shot $B 'next_client0'; Shot $A 'next_host0'
    if ($args -contains 'shopend') {   # v20: the host waits in its new mission; the client backs out of its briefing (End Game)
      $markA = tgLogSize "tfcoop_$A.log"
      "--- host to play first (waits for the client)"; TgP $A toplay
      WaitLog $A $markA 'calling StartSynch' 30 'host waiting in the mission'
      Start-Sleep -Seconds 2; Shot $A 'shopend_host_wait'
      "--- client: briefing, then Esc and confirm (End Game)"; TgP $B toobj; Shot $B 'shopend_client_obj'
      KeyP $B esc; Start-Sleep -Milliseconds 900; Shot $B 'shopend_client_esc'
      KeyP $B enter; Start-Sleep -Milliseconds 1500; Shot $B 'shopend_client_after'
      WaitLog $A $markA 'synch: the partner went to the menus' 15 'host plays on'
      Start-Sleep -Seconds 3; Shot $A 'shopend_host1'
      TgP $A hold 11 1500 | Out-Null; Start-Sleep -Seconds 1; Shot $A 'shopend_host2'
    } else {
    "--- client: its own briefing, Play (waits for the host)"; TgP $B toobj; KeyP $B right 3; KeyP $B enter
    Start-Sleep -Milliseconds 1500; Shot $B 'next_client_wait'   # v21: the waiting dialog says what the host is doing
    if ($args -contains 'waitleave') {   # v21: the client gives up waiting (Leave co-op) and stays in its own shop
      $mkA = tgLogSize "tfcoop_$A.log"
      Start-Sleep -Seconds 5; Shot $B 'waitleave_timer'
      KeyP $B left 1; Start-Sleep -Milliseconds 300; Shot $B 'waitleave_focus'; KeyP $B enter
      Start-Sleep -Milliseconds 1200; Shot $B 'waitleave_notice'
      WaitLog $A $mkA 'has left the game' 8 'host read "left"'
      Start-Sleep -Seconds 1; Shot $A 'waitleave_host'
      KeyP $B enter; Start-Sleep -Milliseconds 800; KeyP $B enter   # notice closed, then Play alone
      Start-Sleep -Seconds 12; Shot $B 'waitleave_client_alone'
    } else {
    "--- host to play (its fresh start is relayed to the client)"
    $markB = tgLogSize "tfcoop_$B.log"; TgP $A toplay
    WaitLog $B $markB 'hook: synch done' 60 'client synched'
    Start-Sleep -Seconds 3
    Shot $A 'next_host1'; Shot $B 'next_client1'
    "--- host walks"; TgP $A hold 11 2000 | Out-Null
    Start-Sleep -Seconds 2
    Shot $B 'next_client2'; Shot $A 'next_host2'
    }
    }
  }
  "--- run took {0:N0} s (launch to here)" -f $runClock.Elapsed.TotalSeconds
  & powershell -NoProfile -File $M list
  "=== tfcoop host ($A):"; CoopLog $A
  "=== tfcoop client ($B):"; CoopLog $B
  if ($probe) { foreach ($k in 'A','B') { "=== probe ${k}:"; Get-Content "$SG\coop_probe_$k.txt" -ErrorAction SilentlyContinue | Select-Object -First 40 } }
} finally {
  Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.Id -Force; $_.WaitForExit(10000) | Out-Null }   # closed before the files go (the proxy rewrites tfengine\tfcoop)
  Start-Sleep -Milliseconds 300
  Remove-Item "$G\steam_appid.txt", "$G\dxgi.dll", "$SG\tfcoop_nopause.txt", "$SG\tfcoop_latejoin_spike.txt" -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\res", "$G\local", "$G\tfengine" -Recurse -Force -ErrorAction SilentlyContinue   # v53: tfengine = the engine settings page's state (v55: and the co-op page's files)
  if (Test-Path $KPFB) { Remove-Item $KPF -Force -ErrorAction SilentlyContinue; Copy-Item $KPFB $KPF -Force; Remove-Item $KPFB -Force }   # v55: the test copy's own tfcoop.kpf
  elseif (-not $hadKpf) { Remove-Item $KPF -Force -ErrorAction SilentlyContinue }   # it had none: the candidate goes
  Remove-Item "$SG\saves\game0020.sav", "$SG\saves\game0021.sav" -Force -ErrorAction SilentlyContinue   # hidden co-op slots (client's copy, host's relay)
  Remove-Item "$SG\tfcoop_slowsend.txt", "$SG\tfcoop_kit*.txt", "$SG\tfcoop_testlink.txt", "$SG\tfcoop_netsim.txt", "$SG\tfcoop_bmseed.txt" -Force -ErrorAction SilentlyContinue
  if (Test-Path $GEAR) { "gear file at the end:"; Get-Content $GEAR | Select-Object -First 4 }
  if ($hadGear) { Copy-Item $GEARB $GEAR -Force } else { Remove-Item $GEAR -Force -ErrorAction SilentlyContinue }
  if ($hadGearQ) { Copy-Item $GEARQB $GEARQ -Force } else { Remove-Item $GEARQ -Force -ErrorAction SilentlyContinue }
  if ($hadCfg) { Copy-Item $CFGB $CFG -Force } else { Remove-Item $CFG -Force -ErrorAction SilentlyContinue }
  Remove-Item "$SG\tfcoop_recent.txt" -Force -ErrorAction SilentlyContinue   # test hosts only
  if ((Get-FileHash $TS).Hash -ne $tsHash) { Copy-Item $TSB $TS -Force; "WARNING: the test save (game0005.sav) CHANGED during the run - restored from $TSB" } else { "test save unchanged" }
  if ($hadQs) { if ((Get-FileHash $QS).Hash -ne $qsHash) { Copy-Item $QSB $QS -Force; "quick.sav (the user's) put back from $QSB" } }
  elseif (Test-Path $QS) { Remove-Item $QS -Force; "quick.sav made by the run removed" }
  # campaign check: saves subfolders the run made (fan missions'): listed, then removed
  Get-ChildItem "$SG\saves" -Directory -ErrorAction SilentlyContinue | Where-Object { $savesDirs0 -notcontains $_.Name } | ForEach-Object {
    "saves folder made by the run: $($_.Name)"; Get-ChildItem $_.FullName | ForEach-Object { "  $($_.Name) $($_.Length) bytes $($_.LastWriteTime.ToString('HH:mm:ss'))" }
    Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
  }
  foreach ($pair in @(@('A', $A), @('B', $B))) {   # each copy's engine log (TFCOOP_LOGSPLIT) next to the run's pictures
    if (-not $pair[1]) { continue }
    $kl = "$SG\kex_{0:D5}.log" -f ($pair[1] % 100000)
    if (Test-Path $kl) { Move-Item $kl "$Q\$tag`_kex$($pair[0]).log" -Force; "engine log $($pair[0]): $Q\$tag`_kex$($pair[0]).log" }
  }
  $env:TFCOOP_LOGSPLIT = $null
  if ((Get-FileHash $CMI).Hash -ne $cmiHash) { "cam_mod.ini changed during the run:"; Get-Content $CMI | Where-Object { $_ -match '^\s*fm' }; Copy-Item $CMIB $CMI -Force; "cam_mod.ini put back" }
  if ($fmGetAs -and $fmHost -and (Test-Path "$G\fms\$fmGetAs")) {   # byte for byte the host's file?
    $same = (Get-FileHash "$G\fms\$fmGetAs").Hash -eq (Get-FileHash "$G\fms\$fmHost").Hash; "download identical to the host's $fmHost`: $same"
  }
  if ($modMiss) {   # the host's mods: what the run left in the cache (removed) and the client's own-list file
    if (Test-Path "$MGD\own.txt") { "own.txt left by the run:"; Get-Content "$MGD\own.txt"; Remove-Item "$MGD\own.txt" -Force }
    Get-ChildItem $MGD -File -ErrorAction SilentlyContinue | Where-Object { $mgdHad -notcontains $_.Name } | ForEach-Object {
      $orig = "$G\mods\" + ($_.Name -replace '-\d+\.kpf(\.part)?$', '.kpf')
      $same = if ((Test-Path $orig) -and $_.Name -notlike '*.part') { (Get-FileHash $_.FullName).Hash -eq (Get-FileHash $orig).Hash } else { 'n/a' }
      "cache file made by the run: $($_.Name) $($_.Length) bytes (identical to mods\: $same)"; Remove-Item $_.FullName -Force
    }
  }
  if ($plugTest) {   # v58: the client's plugin download cache, and what coop_ping logged on each copy
    Get-ChildItem $PGD -File -ErrorAction SilentlyContinue | Where-Object { $pgdHad -notcontains $_.Name } | ForEach-Object { "plugin cache file made by the run: $($_.Name) $($_.Length) bytes"; Remove-Item $_.FullName -Force }
    Get-ChildItem "$SG\coop_ping_*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 3 | ForEach-Object { "=== $($_.Name):"; Get-Content $_.FullName | Select-Object -Last 12 }
  }
  if ($fmGetAs) {   # the downloaded copy (and an unfinished one)
    foreach ($f in @("$G\fms\$fmGetAs", "$G\fms\$fmGetAs.part")) { if (Test-Path $f) { "download left: $f $((Get-Item $f).Length) bytes"; Remove-Item $f -Force } }
  }
  "cleanup: dxgi.dll=$(Test-Path "$G\dxgi.dll") steam_appid.txt=$(Test-Path "$G\steam_appid.txt") res=$(Test-Path "$G\res") local=$(Test-Path "$G\local")"
}
