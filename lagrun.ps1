# Runs coop_run.ps1 with the installed co-op (dxgi.dll, local\, recent hosts, logs) kept aside and put back after.
# usage: lagrun.ps1 <tag> <coop_run args...>
$tag = $args[0]
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'
$SG = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$K = "C:\Users\Ian_G\AppData\Local\Temp\claude\s\221450352793\scratchpad\keep"
$OUT = "C:\Users\Ian_G\AppData\Local\Temp\claude\s\221450352793\scratchpad\runs\$tag"
New-Item -ItemType Directory -Force $K, $OUT | Out-Null
if (-not (Test-Path "$K\local")) {   # first wrapper run: take the install aside (later runs: already aside)
  Copy-Item "$G\dxgi.dll" "$K\dxgi.dll" -Force
  Move-Item "$G\local" "$K\local"
  New-Item -ItemType Directory -Force "$K\sg" | Out-Null
  Copy-Item "$SG\tfcoop_*.log", "$SG\tfcoop_recent.txt", "$SG\tfcoop_last.txt" "$K\sg\" -Force -ErrorAction SilentlyContinue
  "install kept aside in $K"
}
try {
  & "$G\mods-src\_coop\coop_run.ps1" @args 2>&1 | Out-String -Width 220
} finally {
  Copy-Item "$SG\tfcoop_*.log" $OUT -Force -ErrorAction SilentlyContinue
  if (-not (Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue)) {
    if (Test-Path "$G\local") { Remove-Item "$G\local" -Recurse -Force }
    Move-Item "$K\local" "$G\local"
    Copy-Item "$K\dxgi.dll" "$G\dxgi.dll" -Force
    Copy-Item "$K\sg\*" "$SG\" -Force -ErrorAction SilentlyContinue
    Remove-Item $K -Recurse -Force
    "install restored (dxgi.dll, local\, recent hosts, old logs); run logs in $OUT"
  } else { "Thief still running - install NOT restored yet (kept in $K)" }
}
