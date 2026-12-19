# Fast game harness: waits on what's on screen instead of fixed sleeps.
#
# Command line (one process per command):   powershell -NoProfile -File tg.ps1 <cmd> [args]
# In-process (no process start per command): . tg.ps1   then   tg <cmd> [args]   or   tgp <pid> <cmd> [args]
#   In-process, a failed command prints its message and sets $global:TGRC (0 = ok); "input not sent"
#   failures (code 3: the game isn't in front) THROW, so a driving script stops instead of typing elsewhere.
#
#   start                 launch (if not running) and wait until the main menu is on screen
#   waitmenu [s]          wait (no input) until the main menu shows, up to s seconds (default 45)
#   load                  main menu -> Load Game -> File 6, the test save (checked on screen; refuses otherwise) -> playing
#   listload              Load Game list already open: File 6 (checked) -> Enter -> Continue; doesn't wait
#   mission <N> [png] [stop]  New Game -> mission N in campaign order (needs developer 1) -> playing
#                         (stop: stay on the objectives screen)
#   toobj / toplay        after a mission start: skip movies to the objectives screen (/ then play)
#   waitplay [s]          wait (no input) until the HUD shows, up to s seconds (default 45)
#   menu                  back to the main menu (from play, objectives, shop or the End Game? dialog)
#   qload                 in game: pause menu > Load > File 6 (checked) and wait until playing again
#   run <secs> [regex]    let the game run, close it, print this run's darkscript.log lines (matching regex)
#   log [regex]           print this run's darkscript.log lines (only readable while the game is closed)
#   waitlog <file> <regex> [s]  wait until a line in Saved Games\<file> matches (logs the game shares)
#   key <name|hex> [n]    press a key n times (names: up down left right enter esc tab pgdn pgup space)
#   move <dx> <dy> / hold <scHex> <ms> / down|up <scHex> / click / rhold <ms> / type <text> / front
#   sleep <secs>
#   shot <out.png> [w]    screenshot of the primary screen (what the user sees), downscaled to width w
#   wshot <out.png> [w]   screenshot of the game window itself: no focus change, works when covered
#   shots / books         timed screenshot series / book pages
#   quit                  close the game
# Target one of several copies: $env:TG_PID (command line) or tgp <pid> (in-process).
# Signals: main menu = green "Load Game" text; playing = the HUD's red health shields.
# The game locks its logs while a mission runs, so results are read after closing it. Each load
# writes a run token to Saved Games/tg_run.txt; the dev tools print "[DEV] tg: playing run <token>"
# so this run's lines can be found even though the game recreates the log.
# NEVER sends F5/F9 (quick save/load: quick.sav is the user's own). Never loads anything but File 6 (game0005.sav).

$TG_LIB = ($MyInvocation.InvocationName -eq '.')
$TG_S = $PSScriptRoot
$TG_DIR = Join-Path $env:USERPROFILE 'Saved Games\Nightdive Studios\Thief Remastered'
$TG_SCR = Join-Path $TG_DIR 'darkscript.log'
$TG_TOK = Join-Path $TG_DIR 'tg_run.txt'

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
$TG_SRC = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public class TGFail : Exception { public int Code; public TGFail(int code, string msg) : base(msg) { Code = code; } }

// A capture of (part of) the game image, addressed in 1280x720 coordinates.
public sealed class TGFrame : IDisposable {
  public Bitmap Bmp; public int W, H; public string Source;
  public int X0, Y0; public double SX, SY;   // 1280-space origin of the capture; capture pixels per 1280-space unit
  byte[] buf; int stride;
  public TGFrame(Bitmap b, int x0, int y0, double sx, double sy, string source) {
    Bmp = b; W = b.Width; H = b.Height; X0 = x0; Y0 = y0; SX = sx; SY = sy; Source = source;
    var d = b.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
    stride = d.Stride; buf = new byte[stride * H]; Marshal.Copy(d.Scan0, buf, 0, buf.Length); b.UnlockBits(d);
  }
  // pixels in a box passing a colour test; each 1280-space pixel is the average of its block (like a downscale)
  // kind: 0 red, 1 green, 2 dimgreen, 3 paper, 4 white
  public int Count(int x0, int y0, int x1, int y1, int kind, int step) {
    int n = 0;
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x += step) {
      int px0 = (int)((x - X0) * SX), py0 = (int)((y - Y0) * SY);
      if (px0 < 0 || py0 < 0) continue;
      int px1 = Math.Min(W, Math.Max(px0 + 1, (int)((x - X0 + 1) * SX)));
      int py1 = Math.Min(H, Math.Max(py0 + 1, (int)((y - Y0 + 1) * SY)));
      int r = 0, g = 0, b = 0, c = 0;
      for (int yy = py0; yy < py1; yy++) for (int xx = px0; xx < px1; xx++) {
        int o = yy * stride + xx * 4; b += buf[o]; g += buf[o + 1]; r += buf[o + 2]; c++;
      }
      if (c == 0) continue;
      r /= c; g /= c; b /= c;
      bool hit;
      if (kind == 2) hit = g > 70 && g > r * 1.4 && g > b * 1.6;
      else if (kind == 3) hit = r > 110 && g > 95 && b < r && b < 175;
      else if (kind == 1) hit = g > 110 && g > r * 1.4 && g > b * 1.6;
      else if (kind == 4) hit = r > 160 && g > 160 && b > 160;
      else hit = r > 150 && g < 90 && b < 90;
      if (hit) n++;
    }
    return n;
  }
  public bool IsBlack() {
    int dy = Math.Max(1, H / 24), dx = Math.Max(1, W / 32);
    for (int y = 0; y < H; y += dy) for (int x = 0; x < W; x += dx) {
      int o = y * stride + x * 4; if (buf[o] > 12 || buf[o + 1] > 12 || buf[o + 2] > 12) return false;
    }
    return true;
  }
  public void Save(string path, int w) {
    if (w <= 0 || w >= W) { Bmp.Save(path, ImageFormat.Png); return; }
    int h = (int)Math.Round(H * (double)w / W);
    using (var o = new Bitmap(w, h, PixelFormat.Format32bppRgb)) {
      using (var g = Graphics.FromImage(o)) { g.InterpolationMode = InterpolationMode.HighQualityBicubic; g.DrawImage(Bmp, 0, 0, w, h); }
      o.Save(path, ImageFormat.Png);
    }
  }
  public void Dispose() { if (Bmp != null) { Bmp.Dispose(); Bmp = null; } }
}

public static class TG {
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct INPUT { [FieldOffset(0)] public uint type; [FieldOffset(8)] public MOUSEINPUT mi; [FieldOffset(8)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint WindowPid(IntPtr h, out uint pid);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte sc, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);

  // physical pixels on every monitor (per-monitor aware v2), else system aware
  public static void DpiAware() {
    try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch (Exception) { }
    SetProcessDPIAware();
  }
  // Windows refuses SetForegroundWindow from a background process (another app - e.g. an editor that just opened
  // a file - keeps the focus and gets every key we send). Attach to the foreground thread's input first; tap Alt
  // as a fallback. Returns true when the window really is in front.
  public static bool ForceFront(IntPtr h) {
    if (GetForegroundWindow() == h) return true;
    uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero), me = GetCurrentThreadId();
    AttachThreadInput(me, fg, true);
    ShowWindow(h, 9); BringWindowToTop(h); SetForegroundWindow(h);
    AttachThreadInput(me, fg, false);
    if (GetForegroundWindow() == h) return true;
    keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
    SetForegroundWindow(h);
    return GetForegroundWindow() == h;
  }
  public static bool IsFront(IntPtr h) { return h != IntPtr.Zero && GetForegroundWindow() == h; }
  // Mouse buttons go to whatever window is under the cursor: put the cursor in the middle of the game
  // window and confirm the game is both in front and under it. False = do not click.
  public static bool CursorOnGame(IntPtr h, uint gamePid) {
    RECT r; if (!GetWindowRect(h, out r)) return false;
    SetCursorPos((r.L + r.R) / 2, (r.T + r.B) / 2);
    POINT p; p.X = (r.L + r.R) / 2; p.Y = (r.T + r.B) / 2;
    uint under, front;
    WindowPid(WindowFromPoint(p), out under); WindowPid(GetForegroundWindow(), out front);
    return under == gamePid && front == gamePid;
  }
  public static void Mouse(int dx, int dy) { var i = new INPUT(); i.type = 0; i.mi.dx = dx; i.mi.dy = dy; i.mi.dwFlags = 0x0001u; SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT))); }
  public static void Mouse2(uint flags) { var i = new INPUT(); i.type = 0; i.mi.dwFlags = flags; SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT))); }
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

  static bool ClientOnScreen(IntPtr h, out int x, out int y, out int w, out int hh) {
    x = y = w = hh = 0; RECT r;
    if (h == IntPtr.Zero || IsIconic(h) || !GetClientRect(h, out r)) return false;
    POINT p; p.X = 0; p.Y = 0; if (!ClientToScreen(h, ref p)) return false;
    x = p.X; y = p.Y; w = r.R - r.L; hh = r.B - r.T;
    return w >= 64 && hh >= 36;
  }
  static TGFrame FromScreen(int sx, int sy, int sw, int sh, int x0, int y0, int x1, int y1, string src) {
    double kx = sw / 1280.0, ky = sh / 720.0;
    int px = (int)(x0 * kx), py = (int)(y0 * ky);
    int pw = Math.Max(1, Math.Min(sw - px, (int)Math.Ceiling((x1 - x0) * kx) + 1));
    int ph = Math.Max(1, Math.Min(sh - py, (int)Math.Ceiling((y1 - y0) * ky) + 1));
    var bmp = new Bitmap(pw, ph, PixelFormat.Format32bppRgb);
    using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(sx + px, sy + py, 0, 0, new Size(pw, ph));
    return new TGFrame(bmp, x0, y0, kx, ky, src);
  }
  // The game window's own image, even when another window covers it (PW_CLIENTONLY | PW_RENDERFULLCONTENT).
  public static TGFrame GrabWindow(IntPtr h) {
    int x, y, w, hh; if (!ClientOnScreen(h, out x, out y, out w, out hh)) return null;
    var bmp = new Bitmap(w, hh, PixelFormat.Format32bppRgb);
    using (var g = Graphics.FromImage(bmp)) { IntPtr dc = g.GetHdc(); try { PrintWindow(h, dc, 3); } finally { g.ReleaseHdc(dc); } }
    return new TGFrame(bmp, 0, 0, w / 1280.0, hh / 720.0, "window");
  }
  // The part of the game image in a 1280-space box. Game in front: copy just that box from the screen (fast).
  // Covered (e.g. by the other co-op copy) or allowScreen false: the whole window via PrintWindow.
  // No game window: the primary screen.
  public static TGFrame Grab(IntPtr h, int x0, int y0, int x1, int y1, bool allowScreen) {
    int x, y, w, hh;
    if (ClientOnScreen(h, out x, out y, out w, out hh)) {
      if (allowScreen && GetForegroundWindow() == h) return FromScreen(x, y, w, hh, x0, y0, x1, y1, "screen");
      var f = GrabWindow(h); if (f != null) return f;
    }
    var b = System.Windows.Forms.Screen.PrimaryScreen.Bounds;
    return FromScreen(b.X, b.Y, b.Width, b.Height, x0, y0, x1, y1, "primary");
  }
  public static TGFrame GrabPrimary() {
    var b = System.Windows.Forms.Screen.PrimaryScreen.Bounds;
    return FromScreen(b.X, b.Y, b.Width, b.Height, 0, 0, 1280, 720, "primary");
  }
}
'@
if (-not ('TG' -as [type])) {
  # compiled once and cached next to this script (the name changes with the source, so edits recompile)
  $md5 = New-Object Security.Cryptography.MD5CryptoServiceProvider
  $h8 = [BitConverter]::ToString($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($TG_SRC))).Replace('-', '').Substring(0, 8)
  $TG_DLL = Join-Path $TG_S "tg_native_$h8.dll"
  if (-not (Test-Path $TG_DLL)) {
    $tmp = Join-Path $TG_S "tg_native_${h8}_$PID.dll"   # build under a private name: two harness processes may start at once
    Add-Type -TypeDefinition $TG_SRC -ReferencedAssemblies System.Drawing, System.Windows.Forms -OutputAssembly $tmp -OutputType Library
    try { Move-Item $tmp $TG_DLL -ErrorAction Stop } catch { $TG_DLL = $tmp }
    Get-ChildItem $TG_S -Filter 'tg_native_*.dll' | Where-Object { $_.FullName -ne $TG_DLL } | ForEach-Object { try { Remove-Item $_.FullName -ErrorAction Stop } catch { } }
  }
  Add-Type -Path $TG_DLL
}
[TG]::DpiAware()
$script:TG_t0 = [Diagnostics.Stopwatch]::StartNew()
$TG_KINDS = @{ red = 0; green = 1; dimgreen = 2; paper = 3; white = 4 }
$TG_KEYS = @{ up = 0x148; down = 0x150; left = 0x14B; right = 0x14D; enter = 0x1C; esc = 0x01; tab = 0x0F; pgdn = 0x151; pgup = 0x149; space = 0x39 }

function tgFail([int]$code, [string]$msg) { throw (New-Object TGFail $code, $msg) }
function tgTook { "{0:N1}s" -f $script:TG_t0.Elapsed.TotalSeconds }
function tgGame { if ($env:TG_PID) { return Get-Process -Id ([int]$env:TG_PID) -ErrorAction SilentlyContinue }; Get-Process -Name Thief1Remastered -ErrorAction SilentlyContinue | Select-Object -First 1 }
function tgHwnd { $p = tgGame; if ($p) { return $p.MainWindowHandle }; return [IntPtr]::Zero }
# scan code from a name, a hex string ("14D", "1C") or a number written as hex digits (11 = W, 150 = Down)
function tgSc($k) { $s = "$k".ToLower(); if ($TG_KEYS.ContainsKey($s)) { return [int]$TG_KEYS[$s] }; return [int][Convert]::ToUInt16($s, 16) }
function tgFocus {
  $p = tgGame; if (-not $p) { return }
  for ($i = 0; $i -lt 5; $i++) { if ([TG]::ForceFront($p.MainWindowHandle)) { return }; Start-Sleep -Milliseconds 300 }
  Add-Content -Path (Join-Path $TG_S 'tg_focus.log') -Value ("{0} focus FAILED (foreground is not the game) - input NOT sent" -f (Get-Date -Format 'HH:mm:ss'))
  tgFail 3 "focus FAILED: the game is not in front - input not sent"   # never send keys or clicks to another application
}
# mouse buttons: focus, then cursor on the game window, else refuse
function tgFocusMouse {
  tgFocus
  $p = tgGame; if (-not $p) { tgFail 3 "no game - click not sent" }
  if (-not [TG]::CursorOnGame($p.MainWindowHandle, [uint32]$p.Id)) {
    Add-Content -Path (Join-Path $TG_S 'tg_focus.log') -Value ("{0} click refused: game not under the cursor" -f (Get-Date -Format 'HH:mm:ss'))
    tgFail 3 "click refused: the game is not in front / under the cursor"
  }
}
# keys only reach the game while it's in front: check before every press (a focus change mid-sequence stops it)
function tgPress([int]$sc, [int]$ms = 50, [int]$gap = 90) {
  if (-not [TG]::IsFront((tgHwnd))) { tgFocus }
  [TG]::Key($sc, $false); Start-Sleep -Milliseconds $ms; [TG]::Key($sc, $true); Start-Sleep -Milliseconds $gap
}
function tgGrab([int]$x0 = 0, [int]$y0 = 0, [int]$x1 = 1280, [int]$y1 = 720) { return [TG]::Grab((tgHwnd), $x0, $y0, $x1, $y1, $true) }
function tgBox([int]$x0, [int]$y0, [int]$x1, [int]$y1, [string]$kind, [int]$step = 1) {
  $f = tgGrab $x0 $y0 $x1 $y1; try { return $f.Count($x0, $y0, $x1, $y1, $TG_KINDS[$kind], $step) } finally { $f.Dispose() }
}
# main menu: green "Load Game"; 2nd box = the menu with the co-op link (one row more, shifted up)
function tgMenuCount { $f = tgGrab 895 276 1025 342; try { return [math]::Max($f.Count(895, 312, 1025, 342, 1, 1), $f.Count(895, 276, 1025, 306, 1, 1)) } finally { $f.Dispose() } }
function tgAtMenu { return ((tgMenuCount) -gt 150) }
function tgPlaying { return ((tgBox 10 683 545 712 'red' 2) -gt 70) }
function tgAtObjectives { return ((tgBox 890 592 1050 625 'dimgreen') -gt 120) }
function tgEndDialog { return ((tgBox 700 452 870 478 'dimgreen') -gt 100) }
function tgWaitFor([scriptblock]$cond, [double]$secs, [int]$poll = 100) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $secs) { if (& $cond) { return $true }; Start-Sleep -Milliseconds $poll }
  return $false
}
# the main menu slides/fades in: wait until it's on screen and its text has stopped changing
function tgMenuSettled([double]$secs = 3) {
  $sw = [Diagnostics.Stopwatch]::StartNew(); $last = -1
  while ($sw.Elapsed.TotalSeconds -lt $secs) {
    $n = tgMenuCount
    if ($n -gt 150 -and [math]::Abs($n - $last) -le 3) { return $true }
    $last = $n; Start-Sleep -Milliseconds 120
  }
  return (tgAtMenu)
}
function tgNewToken { $k = "r" + (Get-Date -Format 'HHmmssfff'); Set-Content -Path $TG_TOK -Value $k -NoNewline -Encoding ascii; return $k }
function tgRunLines([string]$re) {
  if (tgGame) { try { [System.IO.File]::Open($TG_SCR, 'Open', 'Read', 'ReadWrite').Close() } catch { "log: locked while the game runs - use run/quit first"; return } }
  $tok = if (Test-Path $TG_TOK) { (Get-Content $TG_TOK -Raw).Trim() } else { '' }
  $l = Get-Content $TG_SCR
  $from = -1
  for ($i = 0; $i -lt $l.Count; $i++) { if ($l[$i] -match "tg: playing run $tok") { if ($from -lt 0) { $from = $i } } }
  if ($from -lt 0) { "log: run $tok not found in darkscript.log"; return }
  # the run's lines start a little before the marker (scripts log while the mission loads)
  for ($j = $from; $j -gt 0; $j--) { if ($l[$j - 1] -match 'tg: playing run') { break }; }
  for ($i = $j; $i -lt $l.Count; $i++) { if (-not $re -or $l[$i] -match $re) { $l[$i] -replace '^.*SQUIRREL> ', '' } }
}
# logs the game keeps open with read sharing (the co-op proxy logs): size now, to wait only for later lines
function tgLogSize([string]$file) { $p = if ([IO.Path]::IsPathRooted($file)) { $file } else { Join-Path $TG_DIR $file }; if (Test-Path $p) { return (Get-Item $p).Length }; return 0 }
# first line (after byte offset $from) matching $re, waiting up to $secs; $null if none
function tgWaitLog([string]$file, [string]$re, [double]$secs = 30, [long]$from = 0) {
  $p = if ([IO.Path]::IsPathRooted($file)) { $file } else { Join-Path $TG_DIR $file }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  do {
    if (Test-Path $p) {
      try {
        $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite')
        try { if ($fs.Length -gt $from) { [void]$fs.Seek($from, 'Begin'); $t = (New-Object IO.StreamReader $fs).ReadToEnd()
          foreach ($ln in ($t -split "`r?`n")) { if ($ln -match $re) { return $ln } } } } finally { $fs.Close() }
      } catch { }
    }
    Start-Sleep -Milliseconds 100
  } while ($sw.Elapsed.TotalSeconds -lt $secs)
  return $null
}
# skip movies until the objectives screen (an "End Game?" dialog gets Back)
function tgToObjectives([double]$secs = 60) {
  $lastEsc = -9; $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $secs) {
    Start-Sleep -Milliseconds 300
    $f = tgGrab 700 452 1050 625
    try { $n = $f.Count(890, 592, 1050, 625, 2, 1); $m = $f.Count(700, 452, 870, 478, 2, 1) } finally { $f.Dispose() }
    if ($m -gt 100) { tgPress 0x01; $lastEsc = $sw.Elapsed.TotalSeconds; continue }
    if ($n -gt 120) { return $true }
    if ($sw.Elapsed.TotalSeconds - $lastEsc -gt 1.2) { tgPress 0x01; $lastEsc = $sw.Elapsed.TotalSeconds }   # skip a movie
  }
  return $false
}
# THE TEST SAVE is File 6 (saves\game0005.sav: the Bafford save that used to be the Quick Save). quick.sav is the
# user's own (F5/F9) and tests never load or write it. In an open Load Game list: Up to the top (the list stops
# there), Down x6, then on screen: the highlighted row (y 372-440, the list scrolls to centre it) holds a save
# (green title and date) and the rows just above and below show no date (empty). File 6 is the only save between
# two empty slots, so File 1/File 2 (the user's) can't pass. Refuses otherwise and saves tg_list.png.
function tgTestSaveSelected([string]$who) {
  for ($i = 0; $i -lt 20; $i++) { tgPress 0x148 20 40 }
  for ($i = 0; $i -lt 6; $i++) { tgPress 0x150 }
  Start-Sleep -Milliseconds 300
  $f = tgGrab 220 290 1060 520
  try {
    $title = $f.Count(300, 398, 640, 430, 1, 1); $date = $f.Count(880, 380, 1040, 432, 1, 1)
    $above = $f.Count(880, 305, 1040, 357, 4, 1); $below = $f.Count(880, 455, 1040, 507, 4, 1)
  } finally { $f.Dispose() }
  if ($title -lt 400 -or $date -lt 250 -or $above -gt 40 -or $below -gt 40) {
    $png = Join-Path $TG_S 'tg_list.png'; $f = tgGrab; try { $f.Save($png, 1280) } finally { $f.Dispose() }
    tgFail 1 "${who}: REFUSED - File 6 (test save) not clearly selected (title $title, date $date, above $above, below $below); see $png"
  }
}
# Enter on the selected save, then Continue Mission once the load has finished
function tgLoadSelected {
  tgPress 0x1C; Start-Sleep -Milliseconds 900; tgPress 0x1C
  if (tgWaitFor { tgPlaying } 4) { return $true }
  if (-not (tgPlaying)) { tgPress 0x1C }                            # Continue Mission wasn't up yet
  return (tgWaitFor { tgPlaying } 45)
}
function tgWindowShot([string]$png, [int]$w = 1280) {
  $h = tgHwnd; if ($h -eq [IntPtr]::Zero) { tgFail 1 "wshot: no game window" }
  $f = [TG]::GrabWindow($h)
  if ($f -eq $null -or $f.IsBlack()) {   # some modes can't be captured covered: focus and copy the screen instead
    if ($f) { $f.Dispose() }
    tgFocus; Start-Sleep -Milliseconds 300; $f = [TG]::Grab($h, 0, 0, 1280, 720, $true)
  }
  try { $f.Save($png, $w); "saved $png ($($f.Source))" } finally { $f.Dispose() }
}

function tgCmd {
  $cmd = $args[0]; $a1 = $args[1]; $a2 = $args[2]
  $script:TG_t0 = [Diagnostics.Stopwatch]::StartNew()
  switch ($cmd) {
    'start' {
      if (-not (tgGame)) {   # $env:TG_ARGS: extra launch options, space separated (e.g. "-local"). enable_cheats=1: test copies never unlock Steam achievements
        $la = @('-applaunch', '4200960', '-skipmovies', '-lg-set', 'enable_cheats=1'); if ($env:TG_ARGS) { $la += ($env:TG_ARGS -split ' ' | Where-Object { $_ }) }
        if ($env:TFCOOP_GAME) {   # a test copy of the game: started from its exe (steam_appid.txt there), never through Steam
          Start-Process -FilePath (Join-Path $env:TFCOOP_GAME 'Thief1Remastered.exe') -WorkingDirectory $env:TFCOOP_GAME -ArgumentList ($la | Select-Object -Skip 2)
        } else {
          Start-Process "c:/program files (x86)/steam/steam.exe" -ArgumentList $la
        }
      }
      $esc = $false
      while ($script:TG_t0.Elapsed.TotalSeconds -lt 90) {
        if ((tgHwnd) -ne [IntPtr]::Zero) {   # the window exists
          tgFocus
          if (tgAtMenu) { [void](tgMenuSettled); "menu ready ($(tgTook))"; return }
          if (-not $esc -and $script:TG_t0.Elapsed.TotalSeconds -gt 25) { tgPress 0x01; $esc = $true }   # stuck on a movie?
        }
        Start-Sleep -Milliseconds 150
      }
      tgFail 1 "start: menu not seen after $(tgTook)"
    }
    'waitmenu' {
      $lim = if ($a1) { [double]$a1 } else { 45 }
      if ((tgWaitFor { (tgGame) -and (tgAtMenu) } $lim) -and (tgMenuSettled)) { "menu ready ($(tgTook))" } else { tgFail 1 "menu not seen after $(tgTook)" }
    }
    'load' {
      tgFocus
      if (-not (tgMenuSettled)) { tgFail 1 "load: not at the main menu" }
      $opened = $false
      for ($try = 0; $try -lt 2 -and -not $opened; $try++) {
        if ($try -gt 0) { if (-not (tgAtMenu)) { $opened = $true; break }; [void](tgMenuSettled) }   # the list opened late: press nothing more
        for ($i = 0; $i -lt 10; $i++) { tgPress 0x148 20 40 }   # up to Continue, from any row (the menu stops at the top; mods add rows)
        for ($i = 0; $i -lt 2; $i++) { tgPress 0x150 }      # New Game, Load Game
        tgPress 0x1C
        $opened = tgWaitFor { -not (tgAtMenu) } 4
      }
      if (-not $opened) { tgFail 1 "load: the save list didn't open" }
      Start-Sleep -Milliseconds 400
      tgTestSaveSelected 'load'
      $tok = tgNewToken
      if (-not (tgLoadSelected)) { tgFail 1 "load: not playing after $(tgTook)" }
      "playing ($(tgTook)), run $tok"
    }
    'listload' {
      # The Load Game list is already open (e.g. from the co-op page): select File 6, the test save (checked on
      # screen, refuses otherwise), Enter, then Continue Mission. Doesn't wait for play (co-op loads after the partner).
      tgFocus
      Start-Sleep -Milliseconds 500
      tgTestSaveSelected 'listload'
      tgPress 0x1C; Start-Sleep -Milliseconds 900; tgPress 0x1C
      "listload: File 6 confirmed"
    }
    'mission' {
      # main menu -> New Game -> (S) stats dialog -> PgDn to mission N -> Esc -> Start Mission -> skip movies -> Play Mission.
      # Needs developer 1 in kexengine.cfg (all missions listed). N counts from A Keeper's Training (campaign order).
      # a2 = path: saves a screenshot of the stats dialog (mission title) for checking. args[3] = stop: stay on objectives.
      tgFocus
      if (-not (tgMenuSettled)) { tgFail 1 "mission: not at the main menu" }
      for ($i = 0; $i -lt 10; $i++) { tgPress 0x148 20 40 }; tgPress 0x150; tgPress 0x1C      # New Game (up to Continue from any row first)
      Start-Sleep -Milliseconds 1200
      tgPress 0x1F; Start-Sleep -Milliseconds 700                                       # S = stats dialog
      # The list starts at Training when the game launches, then remembers the last pick and wraps
      # around (16 missions; Home/PgUp don't reset it). So keep the last pick per game process.
      $PICK = Join-Path $TG_S 'tg_pick.txt'; $gid = (tgGame).Id; $cur = 0
      if (Test-Path $PICK) { $p = (Get-Content $PICK -Raw).Trim() -split ':'; if ($p.Count -eq 2 -and [int]$p[0] -eq $gid) { $cur = [int]$p[1] } }
      $steps = (([int]$a1 - $cur) % 16 + 16) % 16
      for ($i = 0; $i -lt $steps; $i++) { tgPress 0x151 50 150 }
      Set-Content -Path $PICK -Value "${gid}:$([int]$a1)" -NoNewline -Encoding ascii
      Start-Sleep -Milliseconds 300
      if ($a2) { $f = tgGrab; try { $f.Save($a2, 1280) } finally { $f.Dispose() } }
      tgPress 0x01; Start-Sleep -Milliseconds 400; tgPress 0x1C                         # back, Start Mission
      if (-not (tgToObjectives 60)) { tgFail 1 "mission: objectives screen not seen after $(tgTook)" }
      if ($args[3] -eq 'stop') { $tok = tgNewToken; "at objectives ($(tgTook)), run $tok"; return }
      for ($i = 0; $i -lt 3; $i++) { tgPress 0x14D }; $tok = tgNewToken; tgPress 0x1C
      if (-not (tgWaitFor { tgPlaying } 60)) { tgFail 1 "mission: not playing after $(tgTook)" }
      "playing ($(tgTook)), run $tok"
    }
    'toobj' {
      tgFocus
      if (tgToObjectives 60) { "at objectives ($(tgTook))" } else { tgFail 1 "toobj: objectives not seen after $(tgTook)" }
    }
    'toplay' {
      # A mission was started (New Game, or Continue after a debrief): skip movies until the objectives screen,
      # then Play Mission, and wait until playing.
      tgFocus
      if (-not (tgToObjectives 60)) { tgFail 1 "toplay: objectives screen not seen after $(tgTook)" }
      for ($i = 0; $i -lt 3; $i++) { tgPress 0x14D }; tgPress 0x1C
      if (-not (tgWaitFor { tgPlaying } 60)) { tgFail 1 "toplay: not playing after $(tgTook)" }
      "playing ($(tgTook))"
    }
    'waitplay' {
      # wait until the HUD shows (playing), up to a1 seconds (default 45)
      $lim = if ($a1) { [double]$a1 } else { 45 }
      if (tgWaitFor { tgPlaying } $lim) { "playing ($(tgTook))" } else { tgFail 1 "not playing after $(tgTook)" }
    }
    'menu' {
      # back to the main menu without restarting: in play Esc opens the pause menu (End Game = 6th item);
      # objectives/shop: Esc leads to the "End Game?" dialog (End Game preselected).
      tgFocus
      if (tgAtMenu) { "main menu ($(tgTook))"; return }
      if (tgPlaying) {
        tgPress 0x01; Start-Sleep -Milliseconds 900                # pause menu, Continue focused
        for ($i = 0; $i -lt 5; $i++) { tgPress 0x150 }; tgPress 0x1C   # Save, Load, Options, Restart, End Game
        [void](tgWaitFor { tgEndDialog } 3)
      }
      for ($i = 0; $i -lt 4; $i++) {
        if (tgAtMenu) { [void](tgMenuSettled); "main menu ($(tgTook))"; return }
        if (tgEndDialog) { tgPress 0x1C; if (tgWaitFor { tgAtMenu } 10) { [void](tgMenuSettled); "main menu ($(tgTook))"; return } }
        else { tgPress 0x01; [void](tgWaitFor { (tgEndDialog) -or (tgAtMenu) } 1.5) }
      }
      tgFail 1 "menu: main menu not reached"
    }
    'qload' {
      # in a mission: load the test save again (pause menu > Load > File 6, checked on screen) - not F9, which
      # loads the user's own quick save. Like any load it re-reads edited sq_scripts from res\.
      tgFocus
      if (-not (tgPlaying)) { tgFail 1 "qload: not in a mission" }
      tgPress 0x01; Start-Sleep -Milliseconds 900                       # pause menu, Continue focused
      for ($i = 0; $i -lt 2; $i++) { tgPress 0x150 }; tgPress 0x1C      # Save, Load
      Start-Sleep -Milliseconds 1200
      tgTestSaveSelected 'qload'
      $tok = tgNewToken
      if (-not (tgLoadSelected)) { tgFail 1 "qload: not playing after $(tgTook)" }
      "playing ($(tgTook)), run $tok"
    }
    'shots' {
      # shots <n> <prefix> [first] [step]: n screenshots (full res), the first at `first` s from now, then every `step` s
      $n = [int]$a1; $first = if ($args[3]) { [double]$args[3] } else { 3.2 }; $step = if ($args[4]) { [double]$args[4] } else { 2.5 }
      $sw = [Diagnostics.Stopwatch]::StartNew()
      for ($i = 0; $i -lt $n; $i++) {
        $due = $first + $i * $step
        while ($sw.Elapsed.TotalSeconds -lt $due) { Start-Sleep -Milliseconds 20 }
        $f = tgGrab; try { $f.Save(("{0}{1:D2}.png" -f $a2, $i), 2560) } finally { $f.Dispose() }
      }
      "took $n shots"
    }
    'books' {
      # books <n> <prefix>: n times - wait for a book page on screen, screenshot it (full res), Esc to close it
      $n = [int]$a1; tgFocus
      for ($i = 0; $i -lt $n; $i++) {
        if (-not (tgWaitFor { (tgBox 520 280 760 440 'paper' 4) -gt 1500 } 10)) { "books: book $i not seen"; break }
        Start-Sleep -Milliseconds 500
        $f = tgGrab; try { $f.Save(("{0}{1:D2}.png" -f $a2, $i), 2560) } finally { $f.Dispose() }
        tgPress 0x01
        [void](tgWaitFor { (tgBox 520 280 760 440 'paper' 4) -lt 600 } 5)
      }
      "books: $i shots"
    }
    'run' {
      $secs = if ($a1) { [double]$a1 } else { 10 }
      Start-Sleep -Milliseconds ([int]($secs * 1000))
      $p = tgGame; if ($p) { Stop-Process -Id $p.Id -Force; $p.WaitForExit(10000) | Out-Null }
      Start-Sleep -Milliseconds 300
      tgRunLines $a2
    }
    'log' { tgRunLines $a1 }
    'waitlog' {
      $lim = if ($args[3]) { [double]$args[3] } else { 30 }
      $ln = tgWaitLog $a1 $a2 $lim
      if ($ln) { $ln } else { tgFail 1 "waitlog: no line matching '$a2' in $a1 after $(tgTook)" }
    }
    'key' {
      $sc = tgSc $a1; $n = if ($a2) { [int]$a2 } else { 1 }
      tgFocus; for ($i = 0; $i -lt $n; $i++) { tgPress $sc 50 130 }
      "key $a1 x$n"
    }
    'type' { tgFocus; foreach ($ch in ([string]$a1).ToCharArray()) { if (-not [TG]::IsFront((tgHwnd))) { tgFail 3 "type: lost focus - input stopped" }; [TG]::Uni($ch) }; "typed: $a1" }
    'front' { tgFocus; "front" }
    'move' { tgFocus; $n = 10; for ($i = 0; $i -lt $n; $i++) { [TG]::Mouse([int]([int]$a1 / $n), [int]([int]$a2 / $n)); Start-Sleep -Milliseconds 15 }; "moved $a1,$a2" }
    'down' { tgFocus; [TG]::Key((tgSc $a1), $false); "down $a1" }
    'up' { [TG]::Key((tgSc $a1), $true); "up $a1" }
    'hold' { tgFocus; $sc = tgSc $a1; [TG]::Key($sc, $false); Start-Sleep -Milliseconds ([int]$a2); [TG]::Key($sc, $true); "held $a1" }
    'rhold' { tgFocusMouse; [TG]::Mouse2(0x0008); Start-Sleep -Milliseconds ([int]$a1); [TG]::Mouse2(0x0010); "rheld $a1" }
    'lhold' { tgFocusMouse; [TG]::Mouse2(0x0002); Start-Sleep -Milliseconds ([int]$a1); [TG]::Mouse2(0x0004); "lheld $a1" }
    'ldown' { tgFocusMouse; [TG]::Mouse2(0x0002); "ldown" }   # left button pressed (release with lup); for pictures mid-hold
    'lup' { tgFocusMouse; [TG]::Mouse2(0x0004); "lup" }
    'rdown' { tgFocusMouse; [TG]::Mouse2(0x0008); "rdown" }   # right button (Use) pressed (release with rup); for pictures mid-hold
    'rup' { tgFocusMouse; [TG]::Mouse2(0x0010); "rup" }
    'click' { tgFocusMouse; [TG]::Mouse2(0x0002); Start-Sleep -Milliseconds 60; [TG]::Mouse2(0x0004); "click" }
    'sleep' { Start-Sleep -Milliseconds ([int]([double]$a1 * 1000)); "slept $a1" }
    'shot' { $w = if ($a2) { [int]$a2 } else { 1280 }; $f = [TG]::GrabPrimary(); try { $f.Save($a1, $w) } finally { $f.Dispose() }; "saved $a1" }
    'wshot' { $w = if ($a2) { [int]$a2 } else { 1280 }; tgWindowShot $a1 $w }
    'wshotq' {   # the window's own image, never touching focus (hands-on sessions): skipped when it comes back black
      $w = if ($a2) { [int]$a2 } else { 1280 }; $h = tgHwnd; if ($h -eq [IntPtr]::Zero) { 'wshotq: no window' } else {
        $f = [TG]::GrabWindow($h); if ($f -eq $null -or $f.IsBlack()) { if ($f) { $f.Dispose() }; 'wshotq: black (covered), skipped' } else { try { $f.Save($a1, $w); "saved $a1" } finally { $f.Dispose() } } } }
    'quit' { $p = tgGame; if ($p) { Stop-Process -Id $p.Id -Force; $p.WaitForExit(10000) | Out-Null; "closed" } else { "not running" } }
    default { tgFail 2 "unknown command '$cmd'" }
  }
}

# in-process entry points
function tg {
  $global:TGRC = 0
  try { tgCmd @args }
  catch [TGFail] { $global:TGRC = $_.Exception.Code; $_.Exception.Message; if ($_.Exception.Code -eq 3) { throw } }
}
function tgp([int]$id) { $old = $env:TG_PID; $env:TG_PID = "$id"; try { tg @args } finally { $env:TG_PID = $old } }

if (-not $TG_LIB) {
  try { tgCmd @args } catch [TGFail] { $_.Exception.Message; exit $_.Exception.Code }
  exit 0
}
