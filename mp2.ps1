# Two-instance co-op test helper.
# usage: mp2.ps1 <cmd> [args]
#   list                      Thief pids (oldest first) + window titles
#   launchB                   start a 2nd Thief directly from the exe (needs steam_appid.txt)
#   front <pid>               bring that instance to the front (prints ok/FAIL)
#   console <pid>             toggle its console (Ctrl+Alt+`)
#   cmd <pid> <text>          type text + Enter into that instance (only if it is in front)
#   type <pid> <text>         type text only (no Enter), e.g. into a menu text field
#   ports                     UDP endpoints per Thief pid
#   shot <png> [w]            screenshot of the primary screen
#   kill                      close all Thief instances
$cmd = $args[0]; $a1 = $args[1]; $a2 = $args[2]
$G = 'd:\SteamLibrary\steamapps\common\Thief The Dark Project Remastered'; if ($env:TFCOOP_GAME) { $G = $env:TFCOOP_GAME }   # a test copy of the game
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class MP {
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct INPUT { [FieldOffset(0)] public uint type; [FieldOffset(8)] public MOUSEINPUT mi; [FieldOffset(8)] public KEYBDINPUT ki; }
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte sc, uint flags, UIntPtr extra);
  public static uint FgPid() { uint p; GetWindowThreadProcessId(GetForegroundWindow(), out p); return p; }
  public static bool ForceFront(IntPtr h, uint pid) {
    if (FgPid() == pid) return true;
    uint dummy; uint fg = GetWindowThreadProcessId(GetForegroundWindow(), out dummy), me = GetCurrentThreadId();
    AttachThreadInput(me, fg, true);
    ShowWindow(h, 9); BringWindowToTop(h); SetForegroundWindow(h);
    AttachThreadInput(me, fg, false);
    if (FgPid() == pid) return true;
    keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
    SetForegroundWindow(h);
    return FgPid() == pid;
  }
  public static void Key(ushort sc, bool up) {
    var i = new INPUT(); i.type = 1; i.ki.wScan = (ushort)(sc & 0xFF);
    i.ki.dwFlags = 0x0008u | (up ? 0x0002u : 0u) | (sc > 0xFF ? 0x0001u : 0u);
    SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void Uni(char c) {
    foreach (bool up in new[] { false, true }) {
      var i = new INPUT(); i.type = 1; i.ki.wScan = (ushort)c; i.ki.dwFlags = 0x0004u | (up ? 0x0002u : 0u);
      SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT)));
      System.Threading.Thread.Sleep(15);
    }
  }
}
"@
[MP]::SetProcessDPIAware() | Out-Null
function Thieves { Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Sort-Object StartTime }
function Front([int]$id) {
  $p = Get-Process -Id $id -ErrorAction SilentlyContinue
  if (-not $p -or $p.MainWindowHandle -eq 0) { return $false }
  return [MP]::ForceFront($p.MainWindowHandle, [uint32]$id)
}
function Tap([int]$sc, [int]$ms = 60) { [MP]::Key($sc, $false); Start-Sleep -Milliseconds $ms; [MP]::Key($sc, $true); Start-Sleep -Milliseconds 100 }
switch ($cmd) {
  'list' { Thieves | ForEach-Object { "{0} {1} '{2}'" -f $_.Id, $_.StartTime.ToString('HH:mm:ss'), $_.MainWindowTitle } }
  'launchB' {
    $la = @('-skipmovies','-multiplayer','-lg-set','enable_cheats=1')   # no Steam achievements from test copies
    if ($env:TFCOOP_FM_ARG) { $la += "-fm=$($env:TFCOOP_FM_ARG)" }   # campaign check: this copy plays a fan mission (coop_run fmB=<name>)
    Start-Process -FilePath (Join-Path $G 'Thief1Remastered.exe') -WorkingDirectory $G -ArgumentList $la
    "launched"
  }
  'front' { if (Front ([int]$a1)) { "ok" } else { "FAIL" } }
  'console' {
    if (-not (Front ([int]$a1))) { "FAIL: not in front"; exit 1 }
    [MP]::Key(0x1D, $false); [MP]::Key(0x38, $false); Tap 0x29 80; [MP]::Key(0x38, $true); [MP]::Key(0x1D, $true)
    Start-Sleep -Milliseconds 600; "console toggled"
  }
  'cmd' {
    if (-not (Front ([int]$a1))) { "FAIL: not in front"; exit 1 }
    foreach ($ch in ([string]$a2).ToCharArray()) { [MP]::Uni($ch) }
    if ([MP]::FgPid() -ne [uint32]$a1) { "FAIL: lost focus before Enter"; exit 1 }
    Tap 0x1C; Start-Sleep -Milliseconds 1200; "sent: $a2"
  }
  'type' {
    if (-not (Front ([int]$a1))) { "FAIL: not in front"; exit 1 }
    foreach ($ch in ([string]$a2).ToCharArray()) { [MP]::Uni($ch) }
    "typed: $a2"
  }
  'ports' { Thieves | ForEach-Object { $id = $_.Id; Get-NetUDPEndpoint -OwningProcess $id -ErrorAction SilentlyContinue | ForEach-Object { "{0} UDP {1}:{2}" -f $id, $_.LocalAddress, $_.LocalPort } } }
  'shot' {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.X, $b.Y, 0, 0, $bmp.Size)
    $w = if ($a2) { [int]$a2 } else { 1600 }; $h = [int]($b.Height * $w / $b.Width)
    $out = New-Object System.Drawing.Bitmap $w, $h; $g2 = [System.Drawing.Graphics]::FromImage($out); $g2.DrawImage($bmp, 0, 0, $w, $h)
    $out.Save($a1, [System.Drawing.Imaging.ImageFormat]::Png); "saved $a1"
  }
  'kill' { Thieves | ForEach-Object { Stop-Process -Id $_.Id -Force; "killed $($_.Id)" } }
  default { "unknown command" }
}
