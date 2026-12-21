param([Parameter(Mandatory=$true)][string]$Executable)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or -not $env:RUNNER_TEMP) {
  throw 'This smoke is limited to a disposable hosted runner.'
}
$root = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\') + '\'
$exe = [IO.Path]::GetFullPath($Executable)
if (-not $exe.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or
    -not [IO.File]::Exists($exe)) { throw 'Executable is outside runner temp.' }

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TraceSmoke {
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, UIntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int command);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", SetLastError=true)] public static extern IntPtr OpenInputDesktop(uint f, bool i, uint a);
  [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr h);
}
'@
function Report([string]$message) {
  Write-Output $message
  if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message }
}
function Wait-Ack([string]$path, [Diagnostics.Process]$process) {
  $until = [DateTime]::UtcNow.AddSeconds(45)
  do {
    if ($process.HasExited) { throw 'Smoke process exited.' }
    if ([IO.File]::Exists($path)) {
      try { $value = [IO.File]::ReadAllText($path) } catch { $value = '' }
      if ($value -match '^\d+ \d+ 1 \d+\s*$') { return }
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  throw 'No initial frame acknowledgment.'
}
function Wait-Trace([string]$directory, [Diagnostics.Process]$process) {
  $until = [DateTime]::UtcNow.AddSeconds(20)
  do {
    if ($process.HasExited) { throw 'Smoke process exited before trace.' }
    $files = @(Get-ChildItem -LiteralPath $directory -File -Filter 'Conest-wake-*.txt')
    if ($files.Count -gt 1) { throw 'Unexpected trace count.' }
    if ($files.Count -eq 1 -and $files[0].Length -gt 0) {
      if ($files[0].Length -gt 512) { throw 'Oversized trace.' }
      try {
        $bytes = [IO.File]::ReadAllBytes($files[0].FullName)
        if ($bytes.Length -le 512 -and ([Text.Encoding]::ASCII.GetString($bytes).Split("`n").Count -eq 3)) {
          return $files[0].FullName
        }
      } catch [IO.IOException] {}
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  throw 'No complete diagnostic trace.'
}

$desktop = [TraceSmoke]::OpenInputDesktop(0, $false, 0x0001)
if ($desktop -eq [IntPtr]::Zero) {
  Report 'INCONCLUSIVE: no interactive input desktop for native trace; deterministic controls ran separately.'
  return
}
[void][TraceSmoke]::CloseDesktop($desktop)
foreach ($scenario in @('off', 'responsive', 'hidden', 'blocked')) {
  $scratch = Join-Path $env:RUNNER_TEMP ('wake-trace-' + [Guid]::NewGuid().ToString('N'))
  if ([IO.Directory]::Exists($scratch)) { throw 'Scratch already exists.' }
  [void][IO.Directory]::CreateDirectory($scratch)
  $ack = Join-Path $scratch 'frame-ack'
  $process = $null
  try {
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.WorkingDirectory = [IO.Path]::GetDirectoryName($exe)
    $start.UseShellExecute = $false
    $start.EnvironmentVariables['CONEST_RESUME_SMOKE_ACK'] = $ack
    $start.EnvironmentVariables['CONEST_WAKE_SMOKE_ROOT'] = $scratch
    if ($scenario -ne 'off') { $start.ArgumentList.Add('--debug-wake-trace') }
    $process = [Diagnostics.Process]::Start($start)
    if ($null -eq $process) { throw 'Smoke process did not start.' }
    Wait-Ack $ack $process
    $until = [DateTime]::UtcNow.AddSeconds(15)
    $window = [IntPtr]::Zero
    do {
      if ($process.HasExited) { throw 'Smoke process exited before display.' }
      $process.Refresh()
      $window = $process.MainWindowHandle
      if ($window -ne [IntPtr]::Zero -and [TraceSmoke]::IsWindowVisible($window)) { break }
      Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $until)
    if ($window -eq [IntPtr]::Zero -or -not [TraceSmoke]::IsWindowVisible($window)) {
      Report 'INCONCLUSIVE: no interactive window for native trace; deterministic controls ran separately.'
      return
    }
    if ($scenario -eq 'hidden') {
      [void][TraceSmoke]::ShowWindow($window, 0)
      if ([TraceSmoke]::IsWindowVisible($window)) { throw 'Could not hide smoke window.' }
    }
    $until = [DateTime]::UtcNow.AddSeconds(5)
    $beforeRequests = $null
    do {
      try { $baseline = [IO.File]::ReadAllText($ack) } catch { $baseline = '' }
      if ($baseline -match '^(\d+) (\d+) 1 (\d+)\s*$') {
        $beforeRequests = [int]$Matches[3]
        break
      }
      Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $until)
    if ($null -eq $beforeRequests) { throw 'Invalid frame acknowledgment.' }
    $signal = if ($scenario -eq 'blocked') { [IntPtr]0xC057 } else { [IntPtr]::Zero }
    if (-not [TraceSmoke]::PostMessage($window, 0x218, [UIntPtr]18, $signal)) { throw 'Synthetic resume failed.' }
    if ($scenario -eq 'off') {
      $until = [DateTime]::UtcNow.AddSeconds(15)
      $handled = $false
      do {
        if ($process.HasExited) { throw 'Smoke process exited during opt-out control.' }
        try { $value = [IO.File]::ReadAllText($ack) } catch { $value = '' }
        if ($value -match '^(\d+) (\d+) 1 (\d+)\s*$' -and [int]$Matches[3] -gt $beforeRequests) {
          $handled = $true
          break
        }
        Start-Sleep -Milliseconds 100
      } while ([DateTime]::UtcNow -lt $until)
      if (-not $handled) { throw 'Opt-out resume was not handled.' }
      Start-Sleep -Seconds 8
      if ($process.HasExited) { throw 'Smoke process exited during opt-out control.' }
      if (@(Get-ChildItem -LiteralPath $scratch -File -Filter 'Conest-wake-*.txt').Count -ne 0) {
        throw 'Trace appeared without opt-in.'
      }
      Report 'PASS: no diagnostic record without explicit opt-in.'
    } else {
      $trace = Wait-Trace $scratch $process
      python tool/windows_wake_trace_verify.py $trace $scenario
      if ($LASTEXITCODE -ne 0) { throw 'Diagnostic trace did not match scenario.' }
      Report "PASS: diagnostic trace $scenario."
    }
  } finally {
    if ($null -ne $process) {
      if (-not $process.HasExited) {
        $process.Kill()
        if (-not $process.WaitForExit(5000)) { throw 'Smoke process did not exit.' }
      }
      $process.Dispose()
    }
    # This scratch was created exclusively for this process on this runner.
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
  }
}
