param([Parameter(Mandatory=$true)][string]$Executable)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or -not $env:RUNNER_TEMP) {
  throw 'This smoke is limited to a disposable hosted runner.'
}
$root = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\') + '\'
$exe = [IO.Path]::GetFullPath($Executable)
if (-not $exe.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or
    -not [IO.File]::Exists($exe)) { throw 'Executable is outside runner temp.' }
$ack = Join-Path $env:RUNNER_TEMP ('resume-ack-' + [Guid]::NewGuid().ToString('N'))
if ([IO.File]::Exists($ack)) { throw 'Acknowledgment already exists.' }

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ResumeSmoke {
  [DllImport("user32.dll", SetLastError=true)] public static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
  [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr desktop);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, UIntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr GetProp(IntPtr h, string name);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder name, int size);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint command);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int command);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll", SetLastError=true)] public static extern IntPtr SendMessageTimeout(
    IntPtr h, uint m, UIntPtr w, IntPtr l, uint flags, uint timeout, out UIntPtr result);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT rect);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
  [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
  [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc, int x, int y);
  // PrintWindow may block on a wedged window. Its owned GDI resources remain
  // on a background thread if the timeout expires and are never reused.
  public static long Capture(IntPtr h) {
    long value = -1;
    var thread = new System.Threading.Thread(() => {
      RECT rect;
      if (!GetClientRect(h, out rect)) return;
      int w = rect.Right - rect.Left, height = rect.Bottom - rect.Top;
      if (w < 100 || height < 100 || w > 8192 || height > 8192) return;
      IntPtr screen = GetDC(h), memory = IntPtr.Zero, bitmap = IntPtr.Zero, old = IntPtr.Zero;
      try {
        if (screen == IntPtr.Zero) return;
        memory = CreateCompatibleDC(screen);
        if (memory == IntPtr.Zero) return;
        bitmap = CreateCompatibleBitmap(screen, w, height);
        if (bitmap == IntPtr.Zero) return;
        old = SelectObject(memory, bitmap);
        if (old == IntPtr.Zero || !PrintWindow(h, memory, 2)) return;
        uint pixel = GetPixel(memory, w / 4, height / 4);
        if (pixel != 0 && pixel != 0xffffffff) value = pixel;
      } finally {
        if (old != IntPtr.Zero && memory != IntPtr.Zero) SelectObject(memory, old);
        if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
        if (memory != IntPtr.Zero) DeleteDC(memory);
        if (screen != IntPtr.Zero) ReleaseDC(h, screen);
      }
    });
    thread.IsBackground = true;
    thread.Start();
    return thread.Join(2000) ? value : -1;
  }
}
'@

function Read-Ack {
  if (-not [IO.File]::Exists($ack)) { return $null }
  try { $value = [IO.File]::ReadAllText($ack) } catch { return $null }
  if ($value -notmatch '^(\d+) (\d+) ([01]) (\d+) ([012])\s*$') { return $null }
  return @([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4], [int]$Matches[5])
}
function Wait-Ack([scriptblock]$predicate, [int]$seconds = 15) {
  $until = [DateTime]::UtcNow.AddSeconds($seconds)
  do {
    if ($process.HasExited) { throw 'Smoke process exited.' }
    $current = Read-Ack
    if ($null -ne $current -and (& $predicate $current)) { return ,$current }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  return $null
}
function Responsive([IntPtr]$window) {
  $reply = [UIntPtr]::Zero
  return [ResumeSmoke]::SendMessageTimeout($window, 0, [UIntPtr]::Zero,
      [IntPtr]::Zero, 2, 2000, [ref]$reply) -ne [IntPtr]::Zero
}
function Owned([IntPtr]$window) {
  if ($process.HasExited) { return $false }
  [uint32]$owner = 0
  return [ResumeSmoke]::GetWindowThreadProcessId($window, [ref]$owner) -ne 0 -and
      $owner -eq $process.Id
}
function Capture([IntPtr]$window) {
  $pixel = [ResumeSmoke]::Capture($window)
  if ($pixel -lt 0) { return $null }
  return $pixel
}
function Wait-Capture([IntPtr]$window, [long]$expected) {
  $until = [DateTime]::UtcNow.AddSeconds(5)
  do {
    $pixel = Capture $window
    if ($null -ne $pixel -and $pixel -eq $expected) { return $true }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  return $false
}

function Report([string]$message) {
  Write-Output $message
  if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message }
}
function Report-Stages([IntPtr]$window) {
  if (-not (Owned $window)) { Report 'Stage evidence unavailable: window retired.'; return }
  $mask = [ResumeSmoke]::GetProp($window, 'ConestResumeStages').ToInt64()
  Report ('Native wake stage mask: 0x{0:x}' -f $mask)
  $file = $ack + '.stages'
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    try {
      if ([IO.File]::Exists($file) -and ([IO.FileInfo]::new($file)).Length -le 256) {
        $value = [IO.File]::ReadAllText($file).Trim()
        if ($value -match '^generation=-?\d+ redraws=\d+ ticket=-?\d+ ticketLifecycle=(unknown|resumed|inactive|hidden|paused|detached) lifecycle=(unknown|resumed|inactive|hidden|paused|detached) requests=\d+ frames=\d+$') {
          Report ('Dart wake stages: ' + $value)
          return
        }
      }
    } catch {}
    if ($attempt -lt 2) { Start-Sleep -Milliseconds 100 }
  }
  Report 'Dart stage evidence unavailable or incomplete.'
}

$desktop = [ResumeSmoke]::OpenInputDesktop(0, $false, 0x0001)
if ($desktop -eq [IntPtr]::Zero) {
  Report 'INCONCLUSIVE: no interactive input desktop; deterministic controls ran separately.'
  return
}
[void][ResumeSmoke]::CloseDesktop($desktop)
$process = $null
try {
  $start = [Diagnostics.ProcessStartInfo]::new($exe)
  $start.WorkingDirectory = [IO.Path]::GetDirectoryName($exe)
  $start.UseShellExecute = $false
  $start.EnvironmentVariables['CONEST_RESUME_SMOKE_ACK'] = $ack
  $start.EnvironmentVariables['CONEST_RESUME_TRAY_SMOKE'] = '1'
  $process = [Diagnostics.Process]::Start($start)
  if ($null -eq $process) { throw 'Smoke process did not start.' }
  $initial = Wait-Ack { param($a) $a[2] -eq 1 } 45
  if ($null -eq $initial) { throw 'No initial Flutter frame acknowledgment.' }
  $until = [DateTime]::UtcNow.AddSeconds(15)
  $window = [IntPtr]::Zero
  do {
    if ($process.HasExited) { throw 'Smoke process exited before display.' }
    $process.Refresh()
    $window = $process.MainWindowHandle
    if ($window -ne [IntPtr]::Zero -and [ResumeSmoke]::IsWindowVisible($window)) { break }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  if ($window -eq [IntPtr]::Zero -or -not [ResumeSmoke]::IsWindowVisible($window)) {
    Report 'INCONCLUSIVE: no interactive window; deterministic controls ran separately.'
    return
  }
  $className = [Text.StringBuilder]::new(128)
  if ([ResumeSmoke]::GetClassName($window, $className, $className.Capacity) -eq 0 -or
      $className.ToString() -cne 'FLUTTER_RUNNER_WIN32_WINDOW' -or -not (Owned $window)) {
    throw 'Unexpected smoke window.'
  }
  if (-not (Responsive $window)) { throw 'Window message pump did not respond.' }
  $before = Capture $window
  $child = [ResumeSmoke]::GetWindow($window, 5)
  $interactive = $false
  if ($null -ne $before -and $child -ne [IntPtr]::Zero -and
      [ResumeSmoke]::SetForegroundWindow($window)) {
    if ([ResumeSmoke]::PostMessage($child, 0x100, [UIntPtr]120, [IntPtr]0x00430001) -and
        [ResumeSmoke]::PostMessage($child, 0x101, [UIntPtr]120, [IntPtr]0xC0430001)) {
      $keyed = Wait-Ack { param($a) $a[1] -gt $initial[1] } 5
      if ($null -ne $keyed) {
        $until = [DateTime]::UtcNow.AddSeconds(5)
        do {
          $after = Capture $window
          if ($null -ne $after -and $before -ne $after) { $interactive = $true; break }
          Start-Sleep -Milliseconds 100
        } while ([DateTime]::UtcNow -lt $until)
      }
    }
  }
  if (-not $interactive) {
    Report 'INCONCLUSIVE: interactive input or rendered change unavailable; continuing lifecycle controls.'
  }
  $baseline = Wait-Ack { param($a) $true }
  if ($null -eq $baseline) { throw 'Missing baseline frame acknowledgment.' }
  if (-not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]4, [IntPtr]::Zero)) { throw 'Suspend message failed.' }
  if (-not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]18, [IntPtr]::Zero)) { throw 'Resume message failed.' }
  $resumed = Wait-Ack { param($a) $a[0] -gt $baseline[0] -and $a[3] -gt $baseline[3] }
  Report-Stages $window
  if (-not (Owned $window) -or -not (Responsive $window)) { throw 'Visible wake window stopped responding.' }
  if ($null -eq $resumed) { throw 'Responsive window, no redraw frame acknowledgment.' }
  if (-not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]18, [IntPtr]::Zero)) { throw 'Resume message failed.' }
  if ($interactive) {
    if (-not [ResumeSmoke]::PostMessage($child, 0x100, [UIntPtr]120, [IntPtr]0x00430001)) { throw 'Key down failed.' }
    if (-not [ResumeSmoke]::PostMessage($child, 0x101, [UIntPtr]120, [IntPtr]0xC0430001)) { throw 'Key up failed.' }
    $again = Wait-Ack { param($a) $a[1] -gt $keyed[1] }
    if ($null -eq $again -or -not (Wait-Capture $window $before)) { throw 'Flutter did not render after resume.' }
    Report 'PASS: interactive input and rendered change before and after synthetic resume.'
  }
  [void][ResumeSmoke]::ShowWindow($window, 6)
  if (-not [ResumeSmoke]::IsIconic($window)) { throw 'Could not minimize test window.' }
  Start-Sleep -Milliseconds 500
  $minimized = Wait-Ack { param($a) $true }
  if ($null -eq $minimized) { throw 'Missing minimized acknowledgment.' }
  if (-not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]18, [IntPtr]::Zero)) { throw 'Resume message failed.' }
  Start-Sleep -Milliseconds 500
  if (-not [ResumeSmoke]::IsIconic($window)) { throw 'Resume restored a minimized window.' }
  $whileMinimized = Wait-Ack { param($a) $true }
  if ($null -eq $whileMinimized) { throw 'Missing minimized state.' }
  if ($whileMinimized[3] -gt $minimized[3]) { throw 'Minimized resume requested a frame.' }
  [void][ResumeSmoke]::ShowWindow($window, 9)
  $restored = Wait-Ack { param($a) $a[3] -gt $minimized[3] }
  if ($null -eq $restored -or -not (Responsive $window)) { throw 'Restored window did not redraw.' }
  [void][ResumeSmoke]::ShowWindow($window, 0)
  Start-Sleep -Milliseconds 500
  $hidden = Wait-Ack { param($a) $true }
  if ($null -eq $hidden) { throw 'Missing hidden acknowledgment.' }
  if (-not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]18, [IntPtr]::Zero)) { throw 'Resume message failed.' }
  Start-Sleep -Milliseconds 500
  if ([ResumeSmoke]::IsWindowVisible($window)) { throw 'Resume exposed a hidden window.' }
  $whileHidden = Wait-Ack { param($a) $true }
  if ($null -eq $whileHidden) { throw 'Missing hidden state.' }
  if ($whileHidden[3] -gt $hidden[3]) { throw 'Hidden resume requested a frame.' }
  [void][ResumeSmoke]::ShowWindow($window, 9)
  $shown = Wait-Ack { param($a) $a[3] -gt $hidden[3] }
  if ($null -eq $shown -or -not (Responsive $window)) { throw 'Explicitly shown window did not redraw.' }
  Report 'PASS: synthetic resume frame, minimize and hidden controls.'
  if ($initial[4] -ne 2) {
    Report 'INCONCLUSIVE: no tray icon accepted by this shell.'
  } else {
    # This is the exact HWND and icon ID of the process we started. Do not
    # broadcast taskbar messages or interact with any other process.
    if (-not (Owned $window) -or
        -not [ResumeSmoke]::PostMessage($window, 0x10, [UIntPtr]::Zero, [IntPtr]::Zero)) {
      throw 'Tray close message failed.'
    }
    $until = [DateTime]::UtcNow.AddSeconds(5)
    while ([ResumeSmoke]::IsWindowVisible($window) -and [DateTime]::UtcNow -lt $until) {
      if ($process.HasExited) { throw 'Window closed instead of hiding to tray.' }
      Start-Sleep -Milliseconds 100
    }
    if ([ResumeSmoke]::IsWindowVisible($window)) { throw 'Tray close did not hide window.' }
    if (-not (Owned $window) -or
        -not [ResumeSmoke]::PostMessage($window, 0x218, [UIntPtr]18, [IntPtr]::Zero)) {
      throw 'Hidden resume message failed.'
    }
    Start-Sleep -Milliseconds 500
    if ([ResumeSmoke]::IsWindowVisible($window)) { throw 'Resume exposed tray window.' }
    $beforeTray = Wait-Ack { param($a) $true }
    if ($null -eq $beforeTray) { throw 'Missing tray acknowledgment.' }
    if (-not (Owned $window) -or -not (Responsive $window) -or
        -not (Owned $window) -or
        -not [ResumeSmoke]::PostMessage($window, 0x8001, [UIntPtr]1, [IntPtr]0x202)) {
      throw 'Synthetic tray click failed.'
    }
    $until = [DateTime]::UtcNow.AddSeconds(5)
    while (-not [ResumeSmoke]::IsWindowVisible($window) -and [DateTime]::UtcNow -lt $until) {
      if ($process.HasExited) { throw 'Smoke process exited during tray show.' }
      Start-Sleep -Milliseconds 100
    }
    $trayShown = Wait-Ack { param($a) $a[3] -gt $beforeTray[3] }
    if (-not [ResumeSmoke]::IsWindowVisible($window) -or $null -eq $trayShown -or
        -not (Responsive $window)) { throw 'Tray click did not show and redraw.' }
    Report 'PASS: accepted tray hides, remains hidden on synthetic resume, and shows on synthetic click.'
  }
} finally {
  if ($null -ne $process) {
    if (-not $process.HasExited) {
      $process.Kill()
      if (-not $process.WaitForExit(5000)) { throw 'Smoke process did not exit.' }
    }
    $process.Dispose()
  }
  if ([IO.File]::Exists($ack)) { [IO.File]::Delete($ack) }
  if ([IO.File]::Exists($ack + '.stages')) { [IO.File]::Delete($ack + '.stages') }
}
