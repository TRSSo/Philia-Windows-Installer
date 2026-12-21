param(
  [Parameter(Mandatory)][ValidateSet('sfx','win-appimg')][string]$Kind,
  [Parameter(Mandatory)][string]$Package
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class SmokeDialog {
  [DllImport("user32.dll")]
  public static extern IntPtr GetDlgItem(IntPtr dialog, int id);
  [DllImport("user32.dll", SetLastError = true)]
  public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
}
'@


$root = [Windows.Automation.AutomationElement]::RootElement
$children = [Windows.Automation.TreeScope]::Children
$descendants = [Windows.Automation.TreeScope]::Descendants
$all = [Windows.Automation.Condition]::TrueCondition
$invoke = [Windows.Automation.InvokePattern]::Pattern

function Get-Window([string]$Title, [string]$ProcessName) {
  $condition = New-Object Windows.Automation.PropertyCondition(
    [Windows.Automation.AutomationElement]::ControlTypeProperty,
    [Windows.Automation.ControlType]::Window)
  foreach ($window in $root.FindAll($children, $all)) {
    $windowPid = $window.Current.ProcessId
    if (!$windowPid) { continue } # Window disappeared during enumeration.
    $owner = Get-Process -Id $windowPid -ErrorAction SilentlyContinue
    if (!$owner -or $owner.ProcessName -notmatch $ProcessName) { continue }
    if ($window.Current.Name -match $Title) { $window; continue }
    foreach ($dialog in $window.FindAll($descendants, $condition)) {
      if ($dialog.Current.Name -match $Title) { $dialog }
    }
  }
}
function Wait-For([string]$Stage, [int]$Seconds, [scriptblock]$Probe) {
  Write-Host "Waiting for $Stage (up to $Seconds s)"
  $timer = [Diagnostics.Stopwatch]::StartNew()
  while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
    try { $result = & $Probe } catch [Windows.Automation.ElementNotAvailableException] { $result = $null }
    if ($result) {
      Write-Host "Ready: $Stage ($([math]::Round($timer.Elapsed.TotalSeconds, 1)) s)"
      return $result
    }
    Start-Sleep -Milliseconds 300
  }
  throw "Timed out waiting for $Stage"
}
function Press-Button([string]$Stage, [int]$Seconds, [string]$Title, [string]$ProcessName, [string]$Name) {
  $control = Wait-For $Stage $Seconds {
    $window = Get-Window $Title $ProcessName | Select-Object -First 1
    Get-Control $window $button $Name
  }
  $control.GetCurrentPattern($invoke).Invoke()
}
function Press-DialogControl([string]$Stage, [int]$Seconds, [string]$Title, [string]$ProcessName, [string]$Name, [int]$Id) {
  $hit = Wait-For $Stage $Seconds {
    $window = Get-Window $Title $ProcessName | Select-Object -First 1
    if (!$window) { return }
    foreach ($control in $window.FindAll($descendants, $all)) {
      if ($control.Current.Name -match $Name -and $control.Current.IsEnabled) {
        return @{ Window = $window; Control = $control }
      }
    }
  }
  $pattern = $null
  if ($hit.Control.TryGetCurrentPattern($invoke, [ref]$pattern)) {
    $pattern.Invoke()
    return
  }
  $handle = [IntPtr]$hit.Control.Current.NativeWindowHandle
  if ($handle -eq [IntPtr]::Zero -and $Id -gt 0) {
    $handle = [SmokeDialog]::GetDlgItem([IntPtr]$hit.Window.Current.NativeWindowHandle, $Id)
  }
  if ($handle -eq [IntPtr]::Zero -or ![SmokeDialog]::PostMessage($handle, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)) {
    throw "Unable to click TaskDialog button: $Stage"
  }
}
function Start-Package {
  $process = Start-Process -FilePath $script:packagePath -WorkingDirectory $script:work -PassThru
  $null = $script:launched.Add($process)
  Write-Host "Started package PID $($process.Id)"
}
function Test-RunningTui([int]$Seconds) {
  Wait-For 'Philia TUI' $Seconds {
    $processes = Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
      Where-Object {
        $_.CommandLine -match 'node(\.exe)?\s+\.\s+tui' -and
        $_.CommandLine -notmatch 'installer-smoke'
      }
    $processes | Select-Object -First 1
  }
}
function Assert-Install([string]$Directory) {
  foreach ($entry in @('package.json','lib\\bin\\tui.js','node_modules\\.pnpm')) {
    if (!(Test-Path -LiteralPath (Join-Path $Directory $entry))) { throw "Missing installed entry: $entry" }
  }
  $manifest = Get-Content -Raw -LiteralPath (Join-Path $Directory 'package.json') | ConvertFrom-Json
  if ($manifest.name -ne 'philia') { throw "The installed package is not Philia" }
  Write-Host "Verified installed files and pnpm dependencies for $($manifest.name) $($manifest.version)"
}

$packagePath = (Resolve-Path -LiteralPath $Package).Path
$work = Join-Path $env:RUNNER_TEMP "PhiliaSmoke-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $work
$launched = New-Object 'System.Collections.Generic.List[System.Diagnostics.Process]'
$nodePid = $null
$mountPid = $null
try {
  Write-Host "Windows session $((Get-Process -Id $PID).SessionId); testing $Kind in $work"
    Start-Package
  if ($Kind -eq 'sfx') {
    $installDir = Join-Path $env:LOCALAPPDATA 'Programs\Philia'
    $appDir = Join-Path $installDir 'app'
    if (Test-Path -LiteralPath $installDir) { throw 'The default SFX install directory is already occupied' }
    $installer = '^Philia 安装程序$'
    $psProcess = '^powershell$'
    Press-DialogControl 'SFX install button' 60 $installer $psProcess '开始安装' 0
    Press-DialogControl 'SFX GitHub source choice' 30 '请选择安装源' $psProcess '^GitHub' 0
    Press-DialogControl 'SFX confirm source' 20 '请选择安装源' $psProcess '^确认$' 0
    $finished = Wait-For 'SFX installer result' 600 {
      Get-Window '^安装(成功|失败)$' $psProcess | Select-Object -First 1
    }
    if ($finished.Current.Name -ne '安装成功') { throw 'SFX reported an installation failure' }
    if ($Kind -eq 'sfx') { Assert-Install $appDir }
    Press-DialogControl 'SFX finish button' 20 '^安装成功$' $psProcess '^完成$' 0
    $startMenu = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs\Philia'
    foreach ($link in @(
      (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Philia TUI.lnk'),
      (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Philia 命令行.lnk'),
      (Join-Path $startMenu 'Philia 命令行.lnk'),
      (Join-Path $startMenu '卸载 Philia.lnk')
    )) {
      if (!(Test-Path -LiteralPath $link -PathType Leaf)) { throw "Missing Unicode shortcut: $link" }
    }
    $shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Philia TUI.lnk'
    if ((New-Object -ComObject WScript.Shell).CreateShortcut($shortcut).TargetPath -ne (Join-Path $installDir 'tui.cmd')) {
      throw 'SFX TUI shortcut has an unexpected target'
    }
    $start = Start-Process -FilePath (Join-Path $installDir 'tui.cmd') -WorkingDirectory $appDir -PassThru
    $null = $launched.Add($start)
  } else {
    $appDir = Join-Path $work 'Philia'
    $stage = Wait-For 'WinAppImg dependency prompt or Philia installer' 120 {
      $native = Get-Window '^安装( - runner .*)?$' '^run(ner)?$' | Select-Object -First 1
      if ($native) { return 'Philia' }
      $dep = Get-Window '^(Install dependency|依赖安装提示)( - win-appimg .*)?$' '^Philia-.+\.win-appimg$' | Select-Object -First 1
      if ($dep) { return 'Dependency' }
    }
    if ($stage -eq 'Dependency') {
      Press-DialogControl 'WinAppImg dependency install' 20 '^(Install dependency|依赖安装提示)( - win-appimg .*)?$' '^Philia-.+\.win-appimg$' '^(OK|确定)$' 1
    }
    Press-DialogControl 'WinAppImg confirm Philia installation' 180 '^安装( - runner .*)?$' '^run(ner)?$' '^(OK|确定)$' 1
    Press-DialogControl 'WinAppImg GitHub source choice' 30 '^安装( - runner .*)?$' '^run(ner)?$' '^GitHub$' 10
    # Let the packaged runner's default countdown start the real application.
  }

  $seconds = if ($Kind -eq 'sfx') { 180 } else { 660 }
  $tui = Test-RunningTui $seconds
  $nodePid = $tui.ProcessId
  $node = Get-Process -Id $nodePid -ErrorAction Stop
  if ($node.HasExited) { throw "Philia TUI Node 进程已退出: PID $nodePid" }
  $nodeInfo = Get-CimInstance Win32_Process -Filter "ProcessId=$nodePid"
  if (!$nodeInfo -or $nodeInfo.CommandLine -notmatch 'node(\.exe)?\s+\.\s+tui') {
    throw "Philia TUI 进程命令行不正确: $($nodeInfo.CommandLine)"
  }
  Write-Host "Philia TUI Node: PID=$nodePid, Path=$($nodeInfo.ExecutablePath), CommandLine=$($nodeInfo.CommandLine)"
  if ($Kind -eq 'sfx') { Assert-Install $appDir }
  if ($Kind -eq 'win-appimg') {
    $mount = Wait-For 'WinAppImg DwarFS mount process' 10 {
      Get-CimInstance Win32_Process -Filter "Name='dwarfs.exe'" |
        Where-Object { $_.CommandLine -like "*$packagePath*" } |
        Select-Object -First 1
    }
    $mountPid = $mount.ProcessId
    Write-Host "DwarFS mount PID $mountPid"
  }
  Write-Host "PASS ${Kind}: Philia TUI Node PID $nodePid, $appDir"
  if ($env:GITHUB_STEP_SUMMARY) {
    "PASS: $Kind installed and Philia TUI started (Node PID $nodePid)." >> $env:GITHUB_STEP_SUMMARY
  }
} catch {
  Write-Host "=== Visible windows and controls ==="
  foreach ($window in $root.FindAll($children, $all)) {
    try {
      if (!$window.Current.Name) { continue }
      Write-Host "PID $($window.Current.ProcessId): $($window.Current.Name)"
      $window.FindAll($descendants, $all) | Select-Object -First 40 | ForEach-Object {
        if ($_.Current.Name) { Write-Host "  $($_.Current.ControlType.ProgrammaticName): $($_.Current.Name)" }
      }
    } catch { Write-Host "Window disappeared while logging" }
  }
  Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match 'Philia|runner|^run\.exe|bash|node|redis|dwarfs|pacman|7z|git'
  } | Format-Table ProcessId, ParentProcessId, Name, CommandLine -AutoSize | Out-String -Width 500 | Write-Host
  throw
} finally {
  # WinAppImg 启动后宿主进程可能已经退出，但 DwarFS 子进程仍在；优先按 PID 清理挂载。
  foreach ($processId in @($mountPid, $nodePid)) {
    if (!$processId) { continue }
    try {
      $target = Get-Process -Id $processId -ErrorAction SilentlyContinue
      if ($target) {
        $cleanup = Start-Process -FilePath taskkill.exe -ArgumentList "/PID $processId /T /F" -Wait -PassThru -WindowStyle Hidden
        Write-Host "Cleanup PID $processId (exit $($cleanup.ExitCode))"
      }
    } catch { Write-Warning "Cleanup PID ${processId}: $_" }
  }
  foreach ($process in $launched) {
    try {
      if (!$process.HasExited) {
        $cleanup = Start-Process -FilePath taskkill.exe -ArgumentList "/PID $($process.Id) /T /F" -Wait -PassThru -WindowStyle Hidden
        Write-Host "Cleanup package PID $($process.Id) (exit $($cleanup.ExitCode))"
      }
    } catch { Write-Warning "Cleanup package PID $($process.Id): $_" }
  }
  $global:LASTEXITCODE = 0
}
