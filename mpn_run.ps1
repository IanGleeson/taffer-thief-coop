# 3 or 4 copies in one co-op session (research for 4-player co-op, phase 0): console session, no Co-op page.
# usage: mpn_run.ps1 <tag> [n=3|4] [quiet] [wait=N] [menu] [test=<name>] [ko]
#   ko (with menu test=stats3): engine player 3 knocks out a guard with the blackjack (the host has to tell whose damage it is)
#   menu (phase 2): the session through the Co-op pages instead: the host hosts, each copy joins with the address and the
#   host's join key, the host loads File 6 from the page (its save goes to every client). test=<name>: another driven test.
#   link (with menu, phase 3): the clients join through the tunnel's test link (one PC: loopback instead of Steam), with
#   its code; each has its own link and game bridge on the host.
#   pages (with menu): pictures of every copy's Co-op page once all have joined, and the host's Settings page.
#   stats (with menu test=win): once the host wins, View Stats on every copy and a picture of each stats page.
#   The host (Steam launch) runs net_host, every other copy (started from the exe) net_client 127.0.0.1:5069, then
#   each copy loads File 6 itself. test=nplayers (tests\zz_coop_tests.nut): engine player 2 walks, 3 steps aside,
#   each copy logs every player's object + position and three guards to its proxy log ("np t..." lines).
#   quiet: mission AIs blind, deaf and Neutral. wait=N: seconds to watch once all are playing (default 40).
# Installs for the run only, removed afterwards: dxgi.dll, steam_appid.txt, res\. Never touches the real install
# when D:\ThiefTest exists (same rule as coop_run.ps1). The test save (File 6) and quick.sav are checked/restored.
$tag = $args[0]; if (-not $tag) { "usage: mpn_run.ps1 <tag> [n=3|4] [quiet] [wait=N]"; exit 1 }
$N = 3; $wait = 40; $menu = $args -contains 'menu'; $test = 'nplayers'
foreach ($opt in $args) { if ("$opt" -match '^test=(\w+)$') { $test = $Matches[1] } }
foreach ($opt in $args) { if ("$opt" -match '^n=(\d)$') { $N = [int]$Matches[1] }; if ("$opt" -match '^wait=(\d+)$') { $wait = [int]$Matches[1] } }
$SRC = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$G = if ($env:TFCOOP_GAME) { $env:TFCOOP_GAME } elseif (Test-Path 'D:\ThiefTest\Thief1Remastered.exe') { 'D:\ThiefTest' } else { $SRC }
if ($G -ne $SRC) { $env:TFCOOP_GAME = $G }
"game folder for this run: $G, $N copies"
$T = "$SRC\mods-src\_coop\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$MP = "$SRC\mods-src\_coop\mp2.ps1"   # PowerShell names ignore case: not $m/$q/$g/$t
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
. $T
function Shot([int]$id, [string]$name) { if (Get-Process -Id $id -ErrorAction SilentlyContinue) { $r = tgp $id wshot "$Q\$tag`_$name.png" 1280; "shot $name" + $(if ($TGRC) { " ($r)" } else { '' }) } }
function CoopLog([int]$id) { $f = "$SG\tfcoop_$id.log"; if (Test-Path $f) { $fs = [System.IO.File]::Open($f, 'Open', 'Read', 'ReadWrite'); $sr = New-Object System.IO.StreamReader -ArgumentList $fs; $x = $sr.ReadToEnd(); $sr.Close(); $x } }
function KeyP([int]$id, [string]$sc, [int]$n = 1) { tgp $id key $sc $n | Out-Null }
function OpenCoop([int]$id) {
  $mark = tgLogSize "tfcoop_$id.log"
  KeyP $id up 3; KeyP $id down 3; KeyP $id enter
  WaitLog $id $mark 'session: page key' 5 'co-op page' | Out-Null; Start-Sleep -Milliseconds 300
}
function DebriefStats([int]$id) {   # as coop_run.ps1: Enter only on a highlighted middle button
  for ($k = 0; $k -lt 6; $k++) {
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $n = tgBox 505 590 785 630 'green' } finally { $env:TG_PID = $old }
    if ($n -gt 340) { KeyP $id enter; "  (debrief $id`: View Stats highlighted, Enter)"; return }
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $c = tgBox 795 590 1075 630 'green' } finally { $env:TG_PID = $old }
    if ($c -gt 340) { KeyP $id left 1 } else { KeyP $id right 1 }
    Start-Sleep -Milliseconds 300
  }
  "  (debrief $id`: View Stats never highlighted)"
}
function WaitLog([int]$id, [long]$mark, [string]$re, [double]$secs, [string]$what) {
  $sw = [Diagnostics.Stopwatch]::StartNew(); $ln = tgWaitLog "tfcoop_$id.log" $re $secs $mark
  if ($ln) { "  ($what after {0:N1} s)" -f $sw.Elapsed.TotalSeconds } else { "  ($what NOT seen in $secs s)" }
}

if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
if (Test-Path "$G\res") { "res\ already exists - abort"; exit 1 }
if ($menu -and (Test-Path "$G\local")) { "local\ already exists - abort"; exit 1 }
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
$TS = "$SG\saves\game0005.sav"; $TSB = "$Q\game0005.sav.$tag.bak"; Copy-Item $TS $TSB -Force; $tsHash = (Get-FileHash $TS).Hash
$QS = "$SG\saves\quick.sav"; $QSB = "$Q\quick.sav.$tag.bak"; $hadQs = Test-Path $QS; if ($hadQs) { Copy-Item $QS $QSB -Force; $qsHash = (Get-FileHash $QS).Hash }
$GEAR = "$SG\tfcoop_gear_5.txt"; $GEARB = "$Q\tfcoop_gear_5.$tag.bak"; $hadGear = Test-Path $GEAR; if ($hadGear) { Copy-Item $GEAR $GEARB -Force }
Copy-Item "$SRC\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
[System.IO.File]::WriteAllText("$G\steam_appid.txt", "4200960")
& python -I "$SRC\mods-src\build.py" stage _coop/tfcoop "$G\res" | Out-Null
& python -I -c "import sys; sys.path.insert(0, sys.argv[1]); import build; open(sys.argv[3], 'wb').write(build.content(sys.argv[2]))" "$SRC\mods-src" "$SRC\mods-src\_coop\tests\zz_coop_tests.nut" "$G\res\sq_scripts\zz_coop_tests.nut"
[System.IO.File]::WriteAllText("$G\res\sq_scripts\zz_coop_testcfg.nut", "::TFC_TEST <- `"$test`";`r`n")
if ($menu) { Copy-Item "$SRC\mods-src\_coop\tfcoop\local" "$G\local" -Recurse }
$link = $menu -and ($args -contains 'link')
if ($link) { [System.IO.File]::WriteAllText("$SG\tfcoop_testlink.txt", "test"); "link: the tunnel's test link" } else { Remove-Item "$SG\tfcoop_testlink.txt" -ErrorAction SilentlyContinue }
if ($args -contains 'quiet') {
  Copy-Item "$SRC\mods-src\_devtools\sq_scripts\tp_devquiet.nut" "$G\res\sq_scripts\" -Force
  Copy-Item "$SRC\mods-src\_devtools\dbmods\zz_tp_devquiet.dml" "$G\res\dbmods\" -Force
  "quiet: mission AIs blind, deaf and Neutral"
}
$pids = @()
try {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $env:TG_ARGS = '-multiplayer'; tg start; $env:TG_ARGS = $null
  if ($TGRC) { throw "host didn't reach the main menu" }
  $A = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -First 1).Id; "host pid $A"; $pids += $A
  $key = ''
  if ($menu) {
    "--- host: Co-op > Host"
    OpenCoop $A; KeyP $A enter
    WaitLog $A 0 'session: hosting, join key' 10 'host listening'
    $km = [regex]::Match((CoopLog $A), 'hosting, join key (\S+)'); if ($km.Success) { $key = $km.Groups[1].Value }
    "host key $key"
  } else {
    & powershell -NoProfile -File $MP console $A; & powershell -NoProfile -File $MP cmd $A "net_host"; & powershell -NoProfile -File $MP console $A
    WaitLog $A 0 'players=1' 10 'host session'
  }
  for ($k = 2; $k -le $N; $k++) {
    $env:TFCOOP_NAME = "Player $k"   # one Steam account: each copy gets its own name
    & powershell -NoProfile -File $MP launchB | Out-Null
    $env:TFCOOP_NAME = $null
    $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 40) { $ps = @(Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime); if ($ps.Count -ge $k -and $ps[-1].MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 200 }
    $id = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -Last 1).Id
    if ($pids -contains $id) { throw "copy $k didn't start" }
    "copy $k pid $id"; $pids += $id
    TgP $id waitmenu 30
    if ($menu) {
      $addr = if ($link) { 'TEST-1234-5678' } else { "127.0.0.1 $key" }
      "--- copy $k`: Co-op > Join > $addr"
      OpenCoop $id; KeyP $id down 1; KeyP $id enter; Start-Sleep -Milliseconds 500
      TgP $id type $addr | Out-Null
      $markA = tgLogSize "tfcoop_$A.log"; KeyP $id enter
      WaitLog $id 0 'session: ready - Connected' 25 "copy $k connected"
      WaitLog $A $markA 'session: ready - .* joined' 8 "host saw copy $k join"
      WaitLog $A 0 "players=$k" 20 "host's game counts $k players"
    } else {
      & powershell -NoProfile -File $MP console $id; & powershell -NoProfile -File $MP cmd $id "net_client 127.0.0.1:5069"; & powershell -NoProfile -File $MP console $id
      WaitLog $A 0 "players=$k" 15 "host counts $k players"
    }
  }
  Shot $A 'menu_host'
  if ($menu -and ($args -contains 'pages')) {
    Start-Sleep -Seconds 2   # the pages take the roster and pings
    $i = 0; foreach ($id in $pids) { Shot $id "page_$i"; $i++ }
    "--- host: Settings, then back"
    KeyP $A 150 2; KeyP $A 1C; Start-Sleep -Seconds 1; Shot $A 'host_settings'
    KeyP $A 01; Start-Sleep -Seconds 1
  }
  if ($menu) {
    "--- host: Load Game > File 6 (sent to every client)"
    KeyP $A 1C; Start-Sleep -Milliseconds 300
    TgP $A listload
    foreach ($id in $pids) { TgP $id waitplay 90 | Out-Null }
  } else {
    "--- every copy loads File 6 (host first)"
    foreach ($id in $pids) { "load $id"; TgP $id load; Start-Sleep -Seconds 2 }
  }
  foreach ($id in $pids) { WaitLog $id 0 'hook: synch done' 40 "$id synch done" }
  Start-Sleep -Seconds 3
  $i = 0; foreach ($id in $pids) { Shot $id "in_$i"; $i++ }
  if ($args -contains 'ko') {   # with test=stats3: engine player 3 (the third copy) knocks out the guard the host put in front of it
    $K = $pids[2]
    WaitLog $A 0 'stats test: guard placed' 40 'guard placed in front of player 3' | Out-Host
    Start-Sleep -Milliseconds 700
    Shot $K 'ko_guard'
    "--- player 3 takes its blackjack (2) and swings twice"
    KeyP $K '03'; Start-Sleep -Milliseconds 1800
    $r = TgP $K lhold 500; "  $r"; Start-Sleep -Milliseconds 1200
    $r = TgP $K lhold 500; "  $r"; Start-Sleep -Milliseconds 1500
    Shot $K 'ko_after'; Shot $A 'ko_host'
  }
  if ($args -contains 'stats') {
    WaitLog $A 0 'told the clients the mission ended' 60 'host won' | Out-Host
    Start-Sleep -Seconds 4
    foreach ($id in $pids) { DebriefStats $id | Out-Host }
    Start-Sleep -Seconds 6
    $i = 0; foreach ($id in $pids) { Shot $id "stats_$i"; $i++ }
  }
  for ($s = 10; $s -le $wait; $s += 10) {
    Start-Sleep -Seconds 10
    $i = 0; foreach ($id in $pids) { Shot $id "t$s`_$i"; $i++ }
  }
  "--- run took {0:N0} s" -f $clock.Elapsed.TotalSeconds
  & powershell -NoProfile -File $MP list
  & powershell -NoProfile -File $MP ports
} finally {
  Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.Id -Force; $_.WaitForExit(10000) | Out-Null }
  Start-Sleep -Milliseconds 300
  $i = 0
  foreach ($id in $pids) {
    $txt = CoopLog $id
    if ($txt) {
      [System.IO.File]::WriteAllText("$Q\$tag`_proxy$i`_$id.log", $txt)
      "=== copy $i ($id): key lines (full log $Q\$tag`_proxy$i`_$id.log)"
      $txt -split "`n" | Where-Object { $_ -match 'tunnel: (link|test|game bridge|.*turned)|players=[0-9]|synch done|Kick|kick|limit|ERROR|np:|np peers t(4|12|20)|forwarded damage|damage from|knockout on|credit|sender|seat|engine player|joined|has the save|READY|gone|left|crash|assert' } | Select-Object -First 70
    }
    $i++
  }
  if (Test-Path "$SG\kexengine.log") { Copy-Item "$SG\kexengine.log" "$Q\$tag`_kexengine.log" -Force }
  Remove-Item "$G\steam_appid.txt", "$G\dxgi.dll" -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\res" -Recurse -Force -ErrorAction SilentlyContinue
  if ($menu) { Remove-Item "$G\local" -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item "$SG\tfcoop_recent.txt" -Force -ErrorAction SilentlyContinue }
  Remove-Item "$SG\tfcoop_testlink.txt" -Force -ErrorAction SilentlyContinue
  Remove-Item "$SG\saves\game0020.sav", "$SG\saves\game0021.sav", "$SG\tfcoop_kit*.txt" -Force -ErrorAction SilentlyContinue
  if ($hadGear) { Copy-Item $GEARB $GEAR -Force } else { Remove-Item $GEAR -Force -ErrorAction SilentlyContinue }
  if ((Get-FileHash $TS).Hash -ne $tsHash) { Copy-Item $TSB $TS -Force; "WARNING: the test save CHANGED - restored" } else { "test save unchanged" }
  if ($hadQs) { if ((Get-FileHash $QS).Hash -ne $qsHash) { Copy-Item $QSB $QS -Force; "quick.sav put back" } }
  elseif (Test-Path $QS) { Remove-Item $QS -Force; "quick.sav made by the run removed" }
  "cleanup: dxgi.dll=$(Test-Path "$G\dxgi.dll") steam_appid.txt=$(Test-Path "$G\steam_appid.txt") res=$(Test-Path "$G\res") local=$(Test-Path "$G\local")"
}
