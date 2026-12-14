# Driven co-op test: no user input needed.
# usage: coop_drive.ps1 <tag> <test> [waitAfterHandover=25] [frob=client|host|none] [shots=0]
#   shots N: then N more host screenshots 1.5 s apart (watch the other player's avatar move)
#   Starts coop_run.ps1 <tag> probe manual test=<test>, waits until both copies are in the mission and the
#   test's placement has happened, screenshots both, frobs (right mouse) in the chosen window, screenshots
#   again, closes both copies (coop_run then cleans up) and prints the [COOP] log lines.
param([string]$Tag = 'd1', [string]$Test = 'lever', [int]$Wait = 25, [string]$Frob = 'client', [int]$Shots = 0, [string]$ShotsOf = 'host')
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$C = "$G\mods-src\_coop"
$T = "$G\mods-src\_coop\tools\tg.ps1"
$Q = Join-Path $env:TEMP 'tfcoop_runs'; New-Item -ItemType Directory -Force $Q | Out-Null
$out = "$Q\$Tag`_run.txt"; Remove-Item $out -ErrorAction SilentlyContinue
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'

$run = Start-Process powershell -ArgumentList "-NoProfile -File `"$C\coop_run.ps1`" $Tag probe manual test=$Test wait=600" -RedirectStandardOutput $out -WindowStyle Hidden -PassThru
$t0 = Get-Date
while (((Get-Date) - $t0).TotalSeconds -lt 180) { if ((Test-Path $out) -and (Select-String -Path $out -Pattern 'MANUAL' -Quiet)) { break }; Start-Sleep -Seconds 2 }
if (-not (Select-String -Path $out -Pattern 'MANUAL' -Quiet)) { "no handover after 180 s"; Get-Content $out; exit 1 }
"handover after $([int]((Get-Date) - $t0).TotalSeconds) s; waiting $Wait s for the test placement"
Start-Sleep -Seconds $Wait
$ps = @(Get-Process Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime)
if ($ps.Count -lt 2) { "a copy is gone (crash?)"; exit 1 }
$A = $ps[0].Id; $B = $ps[-1].Id
function Shot([int]$id, [string]$name) { $env:TG_PID = "$id"; & powershell -NoProfile -File $T shot "$Q\$Tag`_$name.png" 1280 | Out-Null; $env:TG_PID = $null; "shot $name" }
function Front([int]$id) { & powershell -NoProfile -File "$C\mp2.ps1" front $id | Out-Null; Start-Sleep -Milliseconds 700 }
Front $B; Shot $B 'client_before'; Front $A; Shot $A 'host_before'
if ($ShotsOf -eq 'client') { Front $B }
for ($i = 1; $i -le $Shots; $i++) { Start-Sleep -Milliseconds 1500; if ($ShotsOf -eq 'client') { Shot $B "client_$i" } else { Shot $A "host_$i" } }
if ($Frob -ne 'none') {
    $id = if ($Frob -eq 'host') { $A } else { $B }
    Front $id; $env:TG_PID = "$id"; $r = & powershell -NoProfile -File $T rhold 120; $env:TG_PID = $null; "frob in the $Frob window: $r"
    Start-Sleep -Seconds 4
}
Front $B; Shot $B 'client_after'; Front $A; Shot $A 'host_after'
& powershell -NoProfile -File "$C\mp2.ps1" kill | Out-Null
$run.WaitForExit(60000) | Out-Null
Get-Content $out | Select-String 'manual session|cleanup|removed'
"=== [COOP] lines:"
Get-Content "$SG\darkscript.log" | Select-String -Pattern '\[COOP\]' | Where-Object { $_.Line -notmatch 'net: (watch|marking \d)|DL t|AI:|^.*COOP\] t\d' } |
    Select-Object -First 60 | ForEach-Object { $_.Line.Substring([Math]::Min(48, $_.Line.Length)) }
