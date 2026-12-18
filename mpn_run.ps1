# 3 or 4 copies in one co-op session (research for 4-player co-op, phase 0): console session, no Co-op page.
# usage: mpn_run.ps1 <tag> [n=3|4] [quiet] [wait=N] [menu] [test=<name>] [ko]
#   ko (with menu test=stats3): engine player 3 knocks out a guard with the blackjack (the host has to tell whose damage it is)
#   4-player batch (all with menu):
#   <setting>=<value>: written to tp_coop.json for the run (onDeath, watchView, respawnAt, respawnDelay, lateJoin, gold,
#     shop, confirmLoad), put back afterwards
#   late (with lateJoin=yes): the last copy joins only once the others play the mission (a late join for everyone)
#   leave=<player number> [leaveat=<s>]: that player's game is killed <s> s (default 8) after all play; the others go on
#   reload [restart]: the host quick saves and quick loads (every copy reloads); restart: then Esc > Restart (each
#     client its own briefing and shop, buys, Play)
#   mods: the Tools bundle (tptools) staged too, so its parts run this branch's code, not the installed tptools.kpf
#   eyes (with mods test=eyes3): players 2 and 3 each throw a Glass Eye
#   ms2 (with mods test=modshots2): player 2 uses the mod items (as coop_run modshots2); every copy logs what it sees
#   pick (with test=econ): player 2 picks up the test loot (right click)
#   next (with test=econ or win): every debrief Continue, each client its own briefing and shop, buys, Play; the host Play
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
  WaitLog $id $mark 'session: page key' 5 'co-op page' | Out-Null; Start-Sleep -Milliseconds 300
}
function DebriefContinue([int]$id) {   # as coop_run.ps1: Enter only on a highlighted Continue button (the first one is Save Game)
  for ($k = 0; $k -lt 16; $k++) {
    $old = $env:TG_PID; $env:TG_PID = "$id"
    try { $n = tgBox 795 590 1075 630 'green' } finally { $env:TG_PID = $old }
    if ($n -gt 340) { KeyP $id enter; "  (debrief $id`: Continue highlighted ($n), Enter)"; return }
    KeyP $id right 1; Start-Sleep -Milliseconds 300
  }
  throw "debrief $id`: Continue never highlighted - nothing confirmed"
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
# v55: the candidate tfcoop.kpf replaces the test copy's for the run (restored after): only in a test copy, and never over
# a backup a killed run left behind
$KPF = "$G\mods\tfcoop.kpf"; $KPFB = "$Q\tfcoop.kpf.$tag.bak"; $hadKpf = Test-Path $KPF
if ($G -eq $SRC) { "no test copy (D:\ThiefTest) - co-op runs swap tfcoop.kpf, so they only run in one: python -I mods-src/_coop/make_testgame.py"; exit 1 }
if (Test-Path $KPFB) { "a tfcoop.kpf backup from an earlier run is still there ($KPFB) - put it back in $G\mods first"; exit 1 }
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
$TS = "$SG\saves\game0005.sav"; $TSB = "$Q\game0005.sav.$tag.bak"; Copy-Item $TS $TSB -Force; $tsHash = (Get-FileHash $TS).Hash
$QS = "$SG\saves\quick.sav"; $QSB = "$Q\quick.sav.$tag.bak"; $hadQs = Test-Path $QS; if ($hadQs) { Copy-Item $QS $QSB -Force; $qsHash = (Get-FileHash $QS).Hash }
$GEAR = "$SG\tfcoop_gear_5.txt"; $GEARB = "$Q\tfcoop_gear_5.$tag.bak"; $hadGear = Test-Path $GEAR; if ($hadGear) { Copy-Item $GEAR $GEARB -Force }
Copy-Item "$SRC\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
New-Item -ItemType Directory "$G\tfengine\plugins" -Force | Out-Null; Copy-Item "$SRC\mods-src\_coop\tfcoop.dll" "$G\tfengine\plugins\tfcoop.dll" -Force   # v54: dxgi.dll = Taffer's Engine, co-op = its plugin
[System.IO.File]::WriteAllText("$G\steam_appid.txt", "4200960")
& python -I "$SRC\mods-src\build.py" stage _coop/tfcoop "$G\res" | Out-Null
& python -I -c "import sys; sys.path.insert(0, sys.argv[1]); import build; open(sys.argv[3], 'wb').write(build.content(sys.argv[2]))" "$SRC\mods-src" "$SRC\mods-src\_coop\tests\zz_coop_tests.nut" "$G\res\sq_scripts\zz_coop_tests.nut"
[System.IO.File]::WriteAllText("$G\res\sq_scripts\zz_coop_testcfg.nut", "::TFC_TEST <- `"$test`";`r`n")
# v55: the co-op pages are in tfcoop.kpf: the candidate kpf goes into the test copy's mods\ for the run (its own copy back
# afterwards; deleted first, never written into: test-copy files may be hardlinks), and the staged res\menu goes, so the
# pages and their pictures come from mods/tfcoop as in a player's game
if ($hadKpf) {
  Copy-Item $KPF $KPFB -Force
  if (-not (Test-Path $KPFB)) { "the test copy's tfcoop.kpf couldn't be backed up - abort"; exit 1 }
  Remove-Item $KPF -Force
  if (Test-Path $KPF) { "the test copy's tfcoop.kpf couldn't be removed (in use?) - abort"; exit 1 }
}
& python -I "$SRC\mods-src\_coop\package.py" --kpf $KPF | Out-Null
Remove-Item "$G\res\menu" -Recurse -Force -ErrorAction SilentlyContinue
$CFG = "$SG\tp_coop.json"; $CFGB = "$Q\tp_coop.json.$tag.bak"; $hadCfg = Test-Path $CFG; if ($hadCfg) { Copy-Item $CFG $CFGB -Force }
$sets = @(); foreach ($opt in $args) { if ("$opt" -match '^(gold|shop|confirmLoad|lateJoin|onDeath|watchView|respawnAt|respawnDelay)=(\w+)$') {
  $sk = $Matches[1]; $sv = $Matches[2]   # (a second -match below would overwrite $Matches)
  $v = if ($sv -match '^\d+$') { $sv } else { "`"$sv`"" }; $sets += "`"$sk`": $v"; "setting $sk = $sv" } }
if ($sets.Count) { [System.IO.File]::WriteAllText($CFG, "{ `"settings`": { " + ($sets -join ", ") + " } }`r`n") }
if ($args -contains 'mods') { & python -I "$SRC\mods-src\build.py" stage tptools "$G\res" | Out-Null; "mods: tptools staged (this branch's tools)" }
$late = $menu -and ($args -contains 'late')
$leaveN = 0; $leaveAt = 8
foreach ($opt in $args) { if ("$opt" -match '^leave=(\d)$') { $leaveN = [int]$Matches[1] }; if ("$opt" -match '^leaveat=(\d+)$') { $leaveAt = [int]$Matches[1] } }
function Marks { $h = @{}; foreach ($id in $pids) { $h[$id] = tgLogSize "tfcoop_$id.log" }; return $h }
function ClientShopPlay([int]$id, [string]$tag2) {   # as coop_run ClientOwnShop: briefing, shop, buy one, back, Play
  TgP $id toobj | Out-Null; KeyP $id enter; Start-Sleep -Milliseconds 1500; Shot $id "$tag2`_shop"
  KeyP $id down 6; KeyP $id enter 2; Start-Sleep -Milliseconds 600; Shot $id "$tag2`_bought"
  KeyP $id esc; Start-Sleep -Milliseconds 800; KeyP $id right 3; KeyP $id enter; Start-Sleep -Milliseconds 1200; Shot $id "$tag2`_play"
}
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
    if ($late -and $k -eq $N) { break }   # it joins the running mission (below)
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
    KeyP $A 1F; Start-Sleep -Seconds 1; Shot $A 'host_settings'   # v43: S opens Settings
    KeyP $A 01; Start-Sleep -Seconds 1
  }
  if ($menu) {
    "--- host: Load Game > File 6 (sent to every client)"
    KeyP $A 1C; Start-Sleep -Milliseconds 300
    TgP $A listload
    Start-Sleep -Milliseconds 1200; $i = 0; foreach ($id in $pids) { Shot $id "lobby_$i"; $i++ }
    LobbyGo $A @($pids | Where-Object { $_ -ne $A })   # v43: Ready, then Start
    foreach ($id in $pids) { TgP $id waitplay 90 | Out-Null }
  } else {
    "--- every copy loads File 6 (host first)"
    foreach ($id in $pids) { "load $id"; TgP $id load; Start-Sleep -Seconds 2 }
  }
  foreach ($id in $pids) { WaitLog $id 0 'hook: synch done' 40 "$id synch done" }
  Start-Sleep -Seconds 3
  $i = 0; foreach ($id in $pids) { Shot $id "in_$i"; $i++ }
  if ($late) {
    $mk = Marks; $k = $N
    "--- copy $k joins the running mission"
    $env:TFCOOP_NAME = "Player $k"; & powershell -NoProfile -File $MP launchB | Out-Null; $env:TFCOOP_NAME = $null
    $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 40) { $ps = @(Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime); if ($ps.Count -ge $k -and $ps[-1].MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 500 }
    $id = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -Last 1).Id
    if ($pids -contains $id) { throw "copy $k didn't start" }
    "copy $k pid $id"; $pids += $id
    TgP $id waitmenu 30
    $addr = if ($link) { 'TEST-1234-5678' } else { "127.0.0.1 $key" }
    OpenCoop $id; KeyP $id down 1; KeyP $id enter; Start-Sleep -Milliseconds 500
    TgP $id type $addr | Out-Null; KeyP $id enter
    WaitLog $id 0 'session: ready - Connected' 25 "copy $k connected"
    WaitLog $A $mk[$A] 'latejoin: their game joined ours' 30 'its game joined the host game'
    WaitLog $A $mk[$A] 'latejoin: done' 90 'host: everyone in the mission again'
    foreach ($o in $pids) { if ($mk.ContainsKey($o)) { WaitLog $o $mk[$o] 'hook: synch done' 60 "$o synched again" } else { WaitLog $o 0 'hook: synch done' 60 "$o (new) synched" } }
    $r = TgP $id waitplay 30; "  new copy: $r"
    Start-Sleep -Seconds 4; $i = 0; foreach ($o in $pids) { Shot $o "late_$i"; $i++ }
  }
  if ($leaveN -ge 2) {
    $V = $pids[$leaveN - 1]
    Start-Sleep -Seconds $leaveAt
    $mk = Marks
    "--- player $leaveN's game ($V) is killed"
    Stop-Process -Id $V -Force
    WaitLog $A $mk[$A] 'has lost connection|has left the game' 40 'host noticed'
    foreach ($o in $pids) { if ($o -ne $V) { WaitLog $o $mk[$o] "player $leaveN away" 40 "$o hid player $leaveN" } }
    Start-Sleep -Seconds 15
    foreach ($o in $pids) { if ($o -ne $V) {
      $r = TgP $o waitplay 5
      $tx = CoopLog $o; $tx = $tx.Substring([Math]::Min([int]$mk[$o], $tx.Length))   # what it wrote since the kill
      $ended = @($tx -split "`n" | Where-Object { $_ -match 'EndMission|mission ended|ends the mission' }).Count
      "  $o after the leave: $r (mission-end lines since the kill: $ended)"
    } }
    $i = 0; foreach ($o in $pids) { Shot $o "leave_$i"; $i++ }
  }
  if ($args -contains 'pick') {   # with test=econ: player 2 picks up the test loot
    Start-Sleep -Seconds 6
    "--- player 2 picks up the test loot (right click)"; $r = TgP $pids[1] rhold 150; "  $r"
    Start-Sleep -Seconds 2; Shot $pids[1] 'pick'
  }
  if ($args -contains 'reload') {
    Start-Sleep -Seconds 6   # the clients report their gear every 5 s
    $mk = Marks
    "--- host: quick save (F5), then quick load (F9) for everyone"
    TgP $A front | Out-Null; KeyP $A '3F'; Start-Sleep -Seconds 2; KeyP $A '43'
    foreach ($o in $pids) { WaitLog $o $mk[$o] 'reload: both players are in the new mission' 60 "$o in the reloaded mission" }
    foreach ($o in $pids) { $r = TgP $o waitplay 10; if ($TGRC) { KeyP $o enter; $r = TgP $o waitplay 20 }; "  ${o}: $r" }
    Start-Sleep -Seconds 2; $i = 0; foreach ($o in $pids) { Shot $o "f9_$i"; $i++ }
    if ($args -contains 'restart') {
      Start-Sleep -Seconds 2
      $mk = Marks
      "--- host: Esc > Restart > Restart (each client restarts to its own briefing and shop)"
      KeyP $A esc; Start-Sleep -Milliseconds 900; KeyP $A down 4; KeyP $A enter; Start-Sleep -Milliseconds 800
      Shot $A 'restart_dialog'; KeyP $A enter
      foreach ($o in $pids[1..($pids.Count - 1)]) { WaitLog $o $mk[$o] 'restart: the host restarts the mission - ours restarts too' 15 "$o restarts too" }
      $j = 1; foreach ($o in $pids[1..($pids.Count - 1)]) { "--- copy $o`: its briefing and shop, buys, Play"; ClientShopPlay $o "restart_c$j"; $j++ }
      "--- host: its briefing, Play"; $r = TgP $A toplay; "  host: $r"
      foreach ($o in $pids[1..($pids.Count - 1)]) { WaitLog $o $mk[$o] 'kit: .* own values restored' 60 "$o host's start loaded, own values back" }
      WaitLog $A $mk[$A] 'reload: both players are in the new mission' 90 'host: everyone in the restarted mission'
      foreach ($o in $pids[1..($pids.Count - 1)]) { WaitLog $o $mk[$o] 'hook: synch done' 60 "$o synched in the restarted mission" }   # (a client's restart is a new mission start)
      foreach ($o in $pids[1..($pids.Count - 1)]) { "  $o " + (((CoopLog $o) -split "`n" | Select-String 'kit: own gear' | Select-Object -Last 1).Line) }
      Start-Sleep -Seconds 3; $i = 0; foreach ($o in $pids) { Shot $o "restart_$i"; $i++ }
    }
  }
  if ($args -contains 'eyes') {   # with test=eyes3: players 2 and 3 each throw a Glass Eye
    foreach ($o in @($pids[1], $pids[2])) { WaitLog $o 0 'eyes3: ready' 40 "$o ready" }
    Start-Sleep -Milliseconds 800
    foreach ($o in @($pids[1], $pids[2])) { $r = TgP $o rhold 300; "  $o throws: $r" }
    Start-Sleep -Seconds 3; $i = 0; foreach ($o in $pids) { Shot $o "eyes_$i"; $i++ }
    WaitLog $A 0 'eyes3: done' 40 'host logged its stand-ins'
  }
  if ($args -contains 'ms2') {   # with test=modshots2: player 2 uses the mod items; every copy logs what it sees of them
    $P2 = $pids[1]; $mkA = tgLogSize "tfcoop_$A.log"
    $nPh = if (@('modshots2g', 'modshots2v', 'modshots2e') -contains $test) { 1 } else { 5 }   # 2g / 2v / 2e: one phase alone
    for ($ph = 0; $ph -lt $nPh; $ph++) {
      $mk2 = tgLogSize "tfcoop_$P2.log"
      WaitLog $P2 $mk2 "modshots2: phase $ph .* ready" 40 "phase $ph ready"
      $ln = (CoopLog $P2) -split "`n" | Where-Object { $_ -match "modshots2: phase $ph .* ready" } | Select-Object -Last 1
      # fire: 2.5 s for the bow to come up after the selection (and the vine phase's teleport), then a full 2.5 s draw
      if ($ln -match '\(throw\)') { Start-Sleep -Milliseconds 1200; $r = TgP $P2 rhold 300 } else { Start-Sleep -Milliseconds 2500; $r = TgP $P2 lhold 2500 }
      "  phase $ph input: $r"
      if ($test -eq 'modshots2g') {   # what the others see at the hit: a burst from player 3, then the host
        TgP $pids[2] front | Out-Null   # to watch live (user): player 3's window in front the moment player 2 has fired
        "--- player 3's window in front for 8 s"
        for ($b = 0; $b -lt 6; $b++) { Shot $pids[2] ("g3_{0:D2}" -f $b) }
        Start-Sleep -Seconds 7
      }
      Start-Sleep -Milliseconds 2500; $i = 0; foreach ($o in $pids) { Shot $o "ms2_p${ph}_$i"; $i++ }
    }
    WaitLog $A $mkA 'modshots2: done' 40 'done'
  }
  if ($args -contains 'next') {   # with test=econ or win: on to the next mission, each client through its own shop
    WaitLog $A 0 'told the clients the mission ended' 60 'host won'
    foreach ($o in $pids[1..($pids.Count - 1)]) { WaitLog $o 0 "the host's mission ended" 60 "$o told" }
    Start-Sleep -Seconds 3
    $i = 0; foreach ($o in $pids) { Shot $o "debrief_$i"; $i++ }
    foreach ($o in @($pids[1..($pids.Count - 1)]) + @($A)) { DebriefContinue $o; Start-Sleep -Milliseconds 800 }
    $mk = Marks
    $j = 1; foreach ($o in $pids[1..($pids.Count - 1)]) { "--- copy $o`: its briefing and shop, buys, Play"; ClientShopPlay $o "next_c$j"; $j++ }
    if ($args -contains 'hostshop') {   # the host's own shop too (a picture), then Play
      "--- host: its briefing and shop (picture), Play"
      TgP $A toobj | Out-Null; KeyP $A enter; Start-Sleep -Milliseconds 1500; Shot $A 'next_host_shop'
      KeyP $A esc; Start-Sleep -Milliseconds 800; KeyP $A right 3; KeyP $A enter; $r = TgP $A waitplay 60; "  host: $r"
    } else { "--- host: its briefing, Play"; $r = TgP $A toplay; "  host: $r" }
    foreach ($o in $pids[1..($pids.Count - 1)]) { WaitLog $o $mk[$o] 'kit: .* own values restored' 60 "$o host's start loaded, own values back" }
    foreach ($o in $pids) { WaitLog $o $mk[$o] 'hook: synch done' 90 "$o synched in the next mission" }
    foreach ($o in $pids[1..($pids.Count - 1)]) { "  $o " + (((CoopLog $o) -split "`n" | Select-String 'kit: own gear' | Select-Object -Last 1).Line) }
    Start-Sleep -Seconds 3; $i = 0; foreach ($o in $pids) { Shot $o "next_$i"; $i++ }
  }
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
      $txt -split "`n" | Where-Object { $_ -match 'tunnel: (link|test|game bridge|.*turned)|players=[0-9]|synch done|Kick|kick|limit|ERROR|np:|np peers t(4|12|20)|forwarded damage|damage from|knockout on|credit|sender|seat|engine player|latejoin|reload:|restart|kit:|shop money|away|eyes3|modshots2: phase . .* in the world|watching|respawn|death:|joined|has the save|READY|gone|left|crash|assert' } | Select-Object -First 70
    }
    $i++
  }
  if (Test-Path "$SG\kexengine.log") { Copy-Item "$SG\kexengine.log" "$Q\$tag`_kexengine.log" -Force }
  if (Test-Path "$SG\darkscript.log") { Copy-Item "$SG\darkscript.log" "$Q\$tag`_darkscript.log" -Force }
  if ($hadCfg) { Copy-Item $CFGB $CFG -Force } else { Remove-Item $CFG -Force -ErrorAction SilentlyContinue }
  Remove-Item "$G\steam_appid.txt", "$G\dxgi.dll" -Force -ErrorAction SilentlyContinue
  Remove-Item "$G\res", "$G\tfengine" -Recurse -Force -ErrorAction SilentlyContinue   # v54: tfengine\plugins\tfcoop.dll
  if ($menu) { Remove-Item "$SG\tfcoop_recent.txt" -Force -ErrorAction SilentlyContinue }
  if (Test-Path $KPFB) { Remove-Item $KPF -Force -ErrorAction SilentlyContinue; Copy-Item $KPFB $KPF -Force; Remove-Item $KPFB -Force }   # v55: the test copy's own tfcoop.kpf
  elseif (-not $hadKpf) { Remove-Item $KPF -Force -ErrorAction SilentlyContinue }   # it had none: the candidate goes
  Remove-Item "$SG\tfcoop_testlink.txt" -Force -ErrorAction SilentlyContinue
  Remove-Item "$SG\saves\game0020.sav", "$SG\saves\game0021.sav", "$SG\tfcoop_kit*.txt" -Force -ErrorAction SilentlyContinue
  if ($hadGear) { Copy-Item $GEARB $GEAR -Force } else { Remove-Item $GEAR -Force -ErrorAction SilentlyContinue }
  if ((Get-FileHash $TS).Hash -ne $tsHash) { Copy-Item $TSB $TS -Force; "WARNING: the test save CHANGED - restored" } else { "test save unchanged" }
  if ($hadQs) { if ((Get-FileHash $QS).Hash -ne $qsHash) { Copy-Item $QSB $QS -Force; "quick.sav put back" } }
  elseif (Test-Path $QS) { Remove-Item $QS -Force; "quick.sav made by the run removed" }
  "cleanup: dxgi.dll=$(Test-Path "$G\dxgi.dll") steam_appid.txt=$(Test-Path "$G\steam_appid.txt") res=$(Test-Path "$G\res") local=$(Test-Path "$G\local")"
}
