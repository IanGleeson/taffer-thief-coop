# One co-op test run on this PC: host via Steam, client from the exe, both join, both load the Quick Save.
# usage: coop_run.ps1 <tag> [nopause] [probe] [aighost] [manual] [test=<name>] [wait=N]   (probe: temporarily install the probe\ scripts into res\)
# Installs dxgi.dll + steam_appid.txt only for the run and removes them (and the nopause flag) at the end.
$tag = $args[0]; $nopause = ($args -contains 'nopause'); $probe = ($args -contains 'probe')
$wait = 0; foreach ($opt in $args) { if ("$opt" -match '^wait=(\d+)$') { $wait = [int]$Matches[1] } }   # wait=N: watch both copies N more seconds (shots every 10 s)
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$T = "$G\_dromed\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'          # screenshots
New-Item -ItemType Directory -Force $Q | Out-Null
$M = "$G\mods-src\_coop\mp2.ps1"
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
function Ps([string]$file) { & powershell -NoProfile -File $file @args }
function Shot([int]$id, [string]$name) { if (Get-Process -Id $id -ErrorAction SilentlyContinue) { & powershell -NoProfile -File $M front $id | Out-Null; Start-Sleep -Milliseconds 800; & powershell -NoProfile -File $M shot "$Q\$tag`_$name.png" 1280 | Out-Null; "shot $name" } }
function CoopLog([int]$id) { $f = "$SG\tfcoop_$id.log"; if (Test-Path $f) { $fs = [System.IO.File]::Open($f, 'Open', 'Read', 'ReadWrite'); $sr = New-Object System.IO.StreamReader -ArgumentList $fs; $t = $sr.ReadToEnd(); $sr.Close(); $t } }

if (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue) { "Thief already running - abort"; exit 1 }
Copy-Item "$G\mods-src\_coop\dxgi.dll" "$G\dxgi.dll" -Force
[System.IO.File]::WriteAllText("$G\steam_appid.txt", "4200960")
Remove-Item "$SG\tfcoop_*.log" -ErrorAction SilentlyContinue
$resMade = $false
if ($probe) {
  if (Test-Path "$G\res") { "res\ already exists - abort (probe needs a clean res\)"; exit 1 }
  Copy-Item "$G\mods-src\_coop\probe" "$G\res" -Recurse; $resMade = $true
  # settings reader for config\tp_coop.json (build.py fills in the version; 0 lets an installed mod's newer copy win)
  [System.IO.File]::WriteAllText("$G\res\sq_scripts\tp_config.nut", ([System.IO.File]::ReadAllText("$G\mods-src\_shared\sq\tp_config.nut") -replace '__SHARED_VERSION__', '0'))
  Remove-Item "$SG\coop_probe_*.txt" -ErrorAction SilentlyContinue
  # test=<name>: tell the probe scripts which driven test to run (::TFC_TEST)
  foreach ($opt in $args) { if ("$opt" -match '^test=(\w+)$') { [System.IO.File]::WriteAllText("$G\res\sq_scripts\zz_coop_testcfg.nut", "::TFC_TEST <- `"$($Matches[1])`";`r`n"); "test: $($Matches[1])" } }
}
if ($nopause) { [System.IO.File]::WriteAllText("$SG\tfcoop_nopause.txt", "test") } else { Remove-Item "$SG\tfcoop_nopause.txt" -ErrorAction SilentlyContinue }
# aighost: the proxy registers every AI with the ghost system after the synch (v5)
if ($args -contains 'aighost') { [System.IO.File]::WriteAllText("$SG\tfcoop_aighost.txt", "test") } else { Remove-Item "$SG\tfcoop_aighost.txt" -ErrorAction SilentlyContinue }
try {
  Start-Process "c:/program files (x86)/steam/steam.exe" -ArgumentList '-applaunch','4200960','-skipmovies','-multiplayer','-lg-unset','no_network','-lg-set','net_media=lan'
  & powershell -NoProfile -File $T start
  $A = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -First 1).Id; "host A pid $A"
  & powershell -NoProfile -File $M console $A; & powershell -NoProfile -File $M cmd $A "net_host"; & powershell -NoProfile -File $M console $A
  & powershell -NoProfile -File $M launchB | Out-Null
  $t0 = Get-Date; while (((Get-Date) - $t0).TotalSeconds -lt 40) { $ps = @(Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime); if ($ps.Count -ge 2 -and $ps[-1].MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 500 }
  Start-Sleep -Seconds 6
  $B = (Get-Process -Name Thief1Remastered | Sort-Object StartTime | Select-Object -Last 1).Id; "client B pid $B"
  & powershell -NoProfile -File $M console $B; & powershell -NoProfile -File $M cmd $B "net_client 127.0.0.1:5069"; & powershell -NoProfile -File $M console $B
  Start-Sleep -Seconds 3
  "--- host loads"; $env:TG_PID = "$A"; & powershell -NoProfile -File $T load; $env:TG_PID = $null
  Start-Sleep -Seconds 2
  "--- client loads"; $env:TG_PID = "$B"; & powershell -NoProfile -File $T load; $env:TG_PID = $null
  Start-Sleep -Seconds 6
  if ($args -contains 'manual') {
    # hand over to the user: no input from here; wait until both windows are closed (or wait=N seconds)
    $limit = if ($wait -gt 0) { $wait } else { 900 }
    "--- MANUAL: both copies are in the mission. Play, then close both Thief windows (limit $limit s)."
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $limit) {
      if (-not @($A, $B | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })) { break }
      Start-Sleep -Seconds 2
    }
    "--- manual session ended after $([int]((Get-Date) - $t0).TotalSeconds) s"
    $wait = 0
  } else {
  Shot $A 'host1'; Shot $B 'client1'
  "--- host walks forward 2 s"; & powershell -NoProfile -File $M front $A | Out-Null; $env:TG_PID = "$A"; & powershell -NoProfile -File $T hold 11 2000 | Out-Null; $env:TG_PID = $null
  Start-Sleep -Milliseconds 500
  Shot $A 'host2'; Shot $B 'client2'
  "--- client walks forward 2 s"; & powershell -NoProfile -File $M front $B | Out-Null; $env:TG_PID = "$B"; & powershell -NoProfile -File $T hold 11 2000 | Out-Null; $env:TG_PID = $null
  Start-Sleep -Milliseconds 500
  Shot $B 'client3'; Shot $A 'host3'
  for ($k = 1; $k -le [math]::Floor($wait / 10); $k++) {
    Start-Sleep -Seconds 10
    $alive = @($A, $B | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }); "--- watch $k (+$($k*10) s): alive $($alive -join ',')"
    Shot $A "hostw$k"; Shot $B "clientw$k"; Shot $B "clientw${k}b"
    if ($alive.Count -lt 2) { break }
  }
  }
  & powershell -NoProfile -File $M list
  "=== tfcoop host ($A):"; CoopLog $A
  "=== tfcoop client ($B):"; CoopLog $B
  if ($probe) { foreach ($k in 'A','B') { "=== probe ${k}:"; Get-Content "$SG\coop_probe_$k.txt" -ErrorAction SilentlyContinue | Select-Object -First 40 } }
} finally {
  & powershell -NoProfile -File $M kill | Out-Null
  Start-Sleep -Seconds 1
  Remove-Item "$G\steam_appid.txt", "$G\dxgi.dll", "$SG\tfcoop_nopause.txt", "$SG\tfcoop_aighost.txt" -Force -ErrorAction SilentlyContinue
  if ($resMade) { Remove-Item "$G\res" -Recurse -Force -ErrorAction SilentlyContinue; "res\ removed: $(-not (Test-Path "$G\res"))" }
  "cleanup: dxgi.dll present=$(Test-Path "$G\dxgi.dll") steam_appid.txt present=$(Test-Path "$G\steam_appid.txt") nopause flag present=$(Test-Path "$SG\tfcoop_nopause.txt")"
}
