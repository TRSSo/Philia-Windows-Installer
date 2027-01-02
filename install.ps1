# --------------------------------------------------------
# 1. 定义要移动的已解压程序文件夹
# 注意：你需要将这个脚本和你的程序文件夹放在同一个目录下
# --------------------------------------------------------
$SourceFolderName = "Philia"

# --------------------------------------------------------
# 2. 加载所需的.NET程序集
# --------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Save shortcuts through the Unicode Shell Link interface. WScript.Shell can
# substitute '?' when a shortcut filename is outside the system code page.
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

public static class Shortcut {
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
  private class ShellLink {}

  [ComImport, Guid("000214F9-0000-0000-C000-000000000046")]
  [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  private interface IShellLinkW {
    void GetPath(IntPtr file, int capacity, IntPtr findData, uint flags);
    void GetIDList(out IntPtr idList);
    void SetIDList(IntPtr idList);
    void GetDescription(IntPtr text, int capacity);
    void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
    void GetWorkingDirectory(IntPtr text, int capacity);
    void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string directory);
    void GetArguments(IntPtr text, int capacity);
    void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string arguments);
    void GetHotkey(out short key);
    void SetHotkey(short key);
    void GetShowCmd(out int command);
    void SetShowCmd(int command);
    void GetIconLocation(IntPtr path, int capacity, out int index);
    void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
    void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
    void Resolve(IntPtr window, uint flags);
    void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
  }

  public static void Save(string file, string target, string arguments, string directory) {
    object link = new ShellLink();
    try {
      var shellLink = (IShellLinkW)link;
      shellLink.SetPath(target);
      if (!string.IsNullOrEmpty(arguments)) shellLink.SetArguments(arguments);
      if (!string.IsNullOrEmpty(directory)) shellLink.SetWorkingDirectory(directory);
      ((IPersistFile)link).Save(file, true);
    } finally {
      Marshal.FinalReleaseComObject(link);
    }
  }
}
'@

# 路径规范化与安全目标目录校验
function Resolve-NormalizedInstallPath {
  param([string]$RawPath)
  if ([string]::IsNullOrWhiteSpace($RawPath)) { return $null }
  $Trimmed = $RawPath.Trim()
  if (-not [System.IO.Path]::IsPathRooted($Trimmed)) { return $null }
  try {
    $Full = [System.IO.Path]::GetFullPath($Trimmed)
  } catch {
    return $null
  }
  $Root = [System.IO.Path]::GetPathRoot($Full)
  if ($Full.Length -gt $Root.Length) {
    $Full = $Full.TrimEnd('\', '/')
  }
  return $Full
}

function Test-IsPhiliaInstallDir {
  param([string]$DirPath)
  if ([string]::IsNullOrWhiteSpace($DirPath)) { return $false }
  foreach ($Marker in @("msys2_shell.cmd", "tui.cmd", "webui.cmd", "app\package.json")) {
    if (Test-Path -LiteralPath (Join-Path $DirPath $Marker)) {
      return $true
    }
  }
  return $false
}

function Test-SafeInstallDestination {
  param([string]$RawPath)
  $Full = Resolve-NormalizedInstallPath $RawPath
  if (-not $Full) {
    return @{ Ok = $false; Reason = "安装路径必须为有效的绝对路径。" }
  }
  $Root = [System.IO.Path]::GetPathRoot($Full)
  if ($Full -ieq $Root) {
    return @{ Ok = $false; Reason = "禁止直接安装到磁盘根目录：$Full" }
  }

  $ProtectedDirs = New-Object System.Collections.Generic.List[string]
  foreach ($Candidate in @(
    $env:SystemRoot,
    $env:WINDIR,
    $env:ProgramFiles,
    ${env:ProgramFiles(x86)},
    $env:ProgramData,
    $env:USERPROFILE,
    $env:APPDATA,
    $env:LOCALAPPDATA,
    $env:OneDrive,
    $env:OneDriveConsumer,
    $env:OneDriveCommercial,
    [System.Environment]::GetFolderPath("Desktop"),
    [System.Environment]::GetFolderPath("MyDocuments"),
    [System.Environment]::GetFolderPath("MyMusic"),
    [System.Environment]::GetFolderPath("MyPictures"),
    [System.Environment]::GetFolderPath("MyVideos"),
    (Join-Path $env:USERPROFILE "Downloads")
  )) {
    $Norm = Resolve-NormalizedInstallPath $Candidate
    if ($Norm) {
      $ProtectedDirs.Add($Norm)
    }
  }

  $FullSep = $Full.TrimEnd('\', '/') + '\'
  foreach ($Prot in $ProtectedDirs) {
    if ($Full -ieq $Prot) {
      return @{ Ok = $false; Reason = "禁止直接安装到系统或个人目录根部：$Full" }
    }
    # 拒绝包含系统关键目录（如 Windows / ProgramFiles / ProgramData）的父目录
    if ($Prot -ieq (Resolve-NormalizedInstallPath $env:SystemRoot) -or
        $Prot -ieq (Resolve-NormalizedInstallPath $env:ProgramFiles) -or
        $Prot -ieq (Resolve-NormalizedInstallPath ${env:ProgramFiles(x86)}) -or
        $Prot -ieq (Resolve-NormalizedInstallPath $env:ProgramData)) {
      if ($Prot.StartsWith($FullSep, [System.StringComparison]::OrdinalIgnoreCase)) {
        return @{ Ok = $false; Reason = "安装路径不能是系统关键目录的父目录：$Full" }
      }
    }
  }

  return @{ Ok = $true; Path = $Full }
}

# 源选择窗口
function Show-SourceSelectionDialog {
  $SourceForm = New-Object System.Windows.Forms.Form
  $SourceForm.Text = "安装项目 - 请选择安装源"
  $SourceForm.Size = New-Object System.Drawing.Size(360, 315)
  $SourceForm.StartPosition = "CenterScreen"
  $SourceForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
  $SourceForm.MaximizeBox = $false
  $SourceForm.MinimizeBox = $false
  $SourceForm.ControlBox = $true
  # 使用 Tag 属性在事件处理程序和函数返回之间传递选定的 URL
  $SourceForm.Tag = $null

  $GroupBox = New-Object System.Windows.Forms.GroupBox
  $GroupBox.Text = "请选择 Git 仓库源"
  $GroupBox.Location = New-Object System.Drawing.Point(20, 10)
  $GroupBox.Size = New-Object System.Drawing.Size(300, 150)
  $SourceForm.Controls.Add($GroupBox)

  $Sources = [ordered]@{
    "GitHub（国外推荐）" = "github.com";
    "Gitee（国内推荐）" = "gitee.com";
    "GitLab" = "gitlab.com";
    "GitCode" = "gitcode.com"
  }
  $RadioButtons = @()
  $Y = 30

  foreach ($Name in $Sources.Keys) {
    $RadioButton = New-Object System.Windows.Forms.RadioButton
    $RadioButton.Text = $Name
    $RadioButton.Tag = $Sources[$Name] # Store URL in Tag
    $RadioButton.Location = New-Object System.Drawing.Point(10, $Y)
    $RadioButton.AutoSize = $true
    $GroupBox.Controls.Add($RadioButton)
    $RadioButtons += $RadioButton
    $Y += 30
  }

  # 默认选择 Gitee
  $RadioButtons[1].Checked = $true

  $WebUiCheckBox = New-Object System.Windows.Forms.CheckBox
  $WebUiCheckBox.Text = "初始化托管 WebUI 默认配置"
  $WebUiCheckBox.Checked = $true
  $WebUiCheckBox.Location = New-Object System.Drawing.Point(24, 168)
  $WebUiCheckBox.AutoSize = $true
  $SourceForm.Controls.Add($WebUiCheckBox)

  $PhiliaRsCheckBox = New-Object System.Windows.Forms.CheckBox
  $PhiliaRsCheckBox.Text = "同时下载 philia-rs 原生运行时（可选）"
  $PhiliaRsCheckBox.Checked = $false
  $PhiliaRsCheckBox.Location = New-Object System.Drawing.Point(24, 194)
  $PhiliaRsCheckBox.AutoSize = $true
  $SourceForm.Controls.Add($PhiliaRsCheckBox)

  # 确认按钮
  $OkButton = New-Object System.Windows.Forms.Button
  $OkButton.Text = "确认"
  $OkButton.Location = New-Object System.Drawing.Point(175, 232)
  $OkButton.Size = New-Object System.Drawing.Size(75, 30)
  $OkButton.Add_Click({
    foreach ($RB in $RadioButtons) {
      if ($RB.Checked) {
        $SourceForm.Tag = @{
          Url = $RB.Tag
          BootstrapWebUi = $WebUiCheckBox.Checked
          DownloadPhiliaRs = $PhiliaRsCheckBox.Checked
        }
        break
      }
    }
    $SourceForm.DialogResult = [System.Windows.Forms.DialogResult]::OK
  })
  $SourceForm.Controls.Add($OkButton)

  # 取消按钮
  $CancelButton = New-Object System.Windows.Forms.Button
  $CancelButton.Text = "取消"
  $CancelButton.Location = New-Object System.Drawing.Point(255, 232)
  $CancelButton.Size = New-Object System.Drawing.Size(75, 30)
  $CancelButton.Add_Click({
    $SourceForm.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
  })
  $SourceForm.Controls.Add($CancelButton)

  $Result = $SourceForm.ShowDialog()

  if ($Result -eq [System.Windows.Forms.DialogResult]::OK) {
    return $SourceForm.Tag
  } else {
    return $null
  }
}

# --------------------------------------------------------
# 3. 创建主窗体 (Form)
# --------------------------------------------------------
$Form = New-Object System.Windows.Forms.Form
$Form.Text = "$SourceFolderName 安装程序"
$Form.Size = New-Object System.Drawing.Size(450, 160)
$Form.StartPosition = "CenterScreen"
$Form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$Form.MaximizeBox = $false

# --------------------------------------------------------
# 4. 添加控件
# --------------------------------------------------------

# 标签
$Label = New-Object System.Windows.Forms.Label
$Label.Text = "请选择程序的安装位置："
$Label.Location = New-Object System.Drawing.Point(10, 20)
$Label.AutoSize = $true
$Form.Controls.Add($Label)

# 文本框（显示和输入路径）
$TextBox = New-Object System.Windows.Forms.TextBox
$DefaultPath = Join-Path (Join-Path ($env:LOCALAPPDATA) "Programs") $SourceFolderName
$TextBox.Text = $DefaultPath
$TextBox.Location = New-Object System.Drawing.Point(10, 45)
$TextBox.Size = New-Object System.Drawing.Size(350, 20)
$Form.Controls.Add($TextBox)

# 浏览按钮
$BrowseButton = New-Object System.Windows.Forms.Button
$BrowseButton.Text = "浏览..."
$BrowseButton.Location = New-Object System.Drawing.Point(370, 43)
$BrowseButton.Size = New-Object System.Drawing.Size(50, 23)
# 绑定点击事件
$BrowseButton.Add_Click({
  $FolderBrowser = New-Object System.Windows.Forms.FolderBrowserDialog
  $FolderBrowser.SelectedPath = $TextBox.Text
  if ($FolderBrowser.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
    # 确保路径以程序文件夹名结尾
    if ((Split-Path -Path $FolderBrowser.SelectedPath -Leaf) -eq $SourceFolderName) {
      $TextBox.Text = $FolderBrowser.SelectedPath
    } else {
      $TextBox.Text = Join-Path $FolderBrowser.SelectedPath $SourceFolderName
    }
  }
})
$Form.Controls.Add($BrowseButton)

# 安装按钮
$InstallButton = New-Object System.Windows.Forms.Button
$InstallButton.Text = "开始安装"
$InstallButton.Location = New-Object System.Drawing.Point(175, 75)
$InstallButton.Size = New-Object System.Drawing.Size(80, 30)

# 绑定点击事件（核心逻辑）
$InstallButton.Add_Click({
  $PathCheck = Test-SafeInstallDestination $TextBox.Text
  if (-not $PathCheck.Ok) {
    [System.Windows.Forms.MessageBox]::Show($PathCheck.Reason, "路径无效", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    return
  }
  $DestinationPath = $PathCheck.Path
  $TextBox.Text = $DestinationPath

  if ($DestinationPath -match '[^\x00-\x7F]')  {
    $MsgResult = [System.Windows.Forms.MessageBox]::Show("路径包含特殊字符，可能会导致问题，是否继续？", "警告", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($MsgResult -eq [System.Windows.Forms.DialogResult]::No) {
      return
    }
  }

  # 检查目标文件夹是否已存在；拒绝覆盖非 Philia 非空目录
  $KeepDataResult = $null
  $HadExistingInstall = $false
  if (Test-Path -LiteralPath $DestinationPath) {
    $ExistingItems = @(Get-ChildItem -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue)
    if ($ExistingItems.Count -gt 0 -and -not (Test-IsPhiliaInstallDir $DestinationPath)) {
      $SuggestedPath = Join-Path $DestinationPath $SourceFolderName
      $SwitchResult = [System.Windows.Forms.MessageBox]::Show(
        "目标目录已存在其他文件，且不是有效的 Philia 安装目录，拒绝直接覆盖。`n是否自动切换到子目录？`n$SuggestedPath",
        "安全警告",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
      )
      if ($SwitchResult -eq [System.Windows.Forms.DialogResult]::Yes) {
        $SuggestedCheck = Test-SafeInstallDestination $SuggestedPath
        if (-not $SuggestedCheck.Ok) {
          [System.Windows.Forms.MessageBox]::Show($SuggestedCheck.Reason, "路径无效", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
          return
        }
        $DestinationPath = $SuggestedCheck.Path
        $TextBox.Text = $DestinationPath
        if (Test-Path -LiteralPath $DestinationPath) {
          $SubItems = @(Get-ChildItem -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue)
          if ($SubItems.Count -gt 0 -and -not (Test-IsPhiliaInstallDir $DestinationPath)) {
            [System.Windows.Forms.MessageBox]::Show("子目录也包含非 Philia 文件，请选择一个空的专用目录：$DestinationPath", "安全警告", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            return
          }
        }
      } else {
        return
      }
    }
  }

  if (Test-Path -LiteralPath $DestinationPath) {
    $HadExistingInstall = $true
    $MsgResult = [System.Windows.Forms.MessageBox]::Show("目标文件夹已存在，是否覆盖？", "警告", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($MsgResult -eq [System.Windows.Forms.DialogResult]::No) {
      return # 用户选择不覆盖，取消操作
    }

    if (Test-Path -LiteralPath (Join-Path $DestinationPath "app") -PathType Container) {
      $KeepDataResult = [System.Windows.Forms.MessageBox]::Show("是否保留数据？", "警告", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
    }
  }

  # 选择仓库源与附加选项
  $SelectedURL = $null
  $BootstrapWebUi = $false
  $DownloadPhiliaRs = $false
  if ($KeepDataResult -ne [System.Windows.Forms.DialogResult]::Yes) {
    $SourceChoice = Show-SourceSelectionDialog
    if (-not $SourceChoice -or -not $SourceChoice.Url) {
      return
    }
    $SelectedURL = $SourceChoice.Url
    $BootstrapWebUi = [bool]$SourceChoice.BootstrapWebUi
    $DownloadPhiliaRs = [bool]$SourceChoice.DownloadPhiliaRs
  }

  # 显示进度条窗体
  $ProgressForm = New-Object System.Windows.Forms.Form
  $ProgressForm.Text = "安装进行中..."
  $ProgressForm.Size = New-Object System.Drawing.Size(340, 150)
  $ProgressForm.StartPosition = "CenterScreen"
  $ProgressForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
  $ProgressForm.ControlBox = $false # 禁用关闭按钮
  $ProgressForm.MinimizeBox = $false

  # 进度条
  $ProgressBar = New-Object System.Windows.Forms.ProgressBar
  $ProgressBar.Location = New-Object System.Drawing.Point(20, 20)
  $ProgressBar.Size = New-Object System.Drawing.Size(280, 20)
  $ProgressBar.Maximum = 100  # 设置最大值（百分比）
  $ProgressBar.Minimum = 0
  $ProgressForm.Controls.Add($ProgressBar)

  # 状态标签
  $StatusLabel = New-Object System.Windows.Forms.Label
  $StatusLabel.Text = "正在准备暂存目录..."
  $StatusLabel.Location = New-Object System.Drawing.Point(20, 60)
  $StatusLabel.Size = New-Object System.Drawing.Size(300, 40)
  $ProgressForm.Controls.Add($StatusLabel)
  $ProgressForm.Show()
  # 刷新进度条窗体，确保它立即显示
  $ProgressForm.Refresh()
  [System.Windows.Forms.Application]::DoEvents()

  $OriginalErrorAction = $ErrorActionPreference
  $ErrorActionPreference = "Stop"
  $StagingPath = "$DestinationPath.installing-$PID"
  $BackupPath = "$DestinationPath.backup-$PID"
  $MovedToBackup = $false
  $MovedAppFromBackup = $false
  $SwappedIn = $false

  # 执行暂存安装与原子切换
  try {
    if (Test-Path -LiteralPath $StagingPath) {
      Remove-Item -LiteralPath $StagingPath -Recurse -Force
    }
    if (Test-Path -LiteralPath $BackupPath) {
      Remove-Item -LiteralPath $BackupPath -Recurse -Force
    }

    $StatusLabel.Text = "正在释放文件..."
    $ProgressBar.Value = 10
    $ProgressForm.Refresh()
    & (Join-Path . 7z.exe) x ("-o" + $StagingPath) pkg.7z | Write-Host
    if ($LASTEXITCODE -ne 0) {
      throw "释放错误 ($LASTEXITCODE) 请检查控制台"
    }

    # 保留数据模式下不递归复制 app/node_modules（避免破坏 pnpm NTFS 目录联接），在最终原子切换阶段直接移动保留

    $StatusLabel.Text = "正在安装程序..."
    $ProgressBar.Value = 40
    $ProgressForm.Refresh()
    $Msys2Command = '"pacman -Scc --noconfirm"'
    & (Join-Path $StagingPath "msys2_shell.cmd") -defterm -here -no-start -ucrt64 -c $Msys2Command | Write-Host

    $StatusLabel.Text = "正在安装项目..."
    $ProgressBar.Value = 70
    $ProgressForm.Refresh()
    if ($SelectedURL) {
      $Msys2Shell = Join-Path $StagingPath "msys2_shell.cmd"
      $AppDir = Join-Path $StagingPath "app"
      $AppTmpDir = Join-Path $StagingPath "app.cloning"
      if (Test-Path -LiteralPath $AppTmpDir) {
        Remove-Item -LiteralPath $AppTmpDir -Recurse -Force
      }
      Write-Host "正在从 https://$SelectedURL/TRSSo/Philia 克隆 (分支: lib)..."
      & $Msys2Shell -defterm -here -no-start -ucrt64 -c "git clone --depth 1 -b lib https://$SelectedURL/TRSSo/Philia /app.cloning" | Write-Host
      if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $AppTmpDir)) {
        if (Test-Path -LiteralPath $AppTmpDir) {
          Remove-Item -LiteralPath $AppTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw "克隆 Philia 失败（源: $SelectedURL，退出码: $LASTEXITCODE）"
      }
      if (Test-Path -LiteralPath $AppDir) {
        Remove-Item -LiteralPath $AppDir -Recurse -Force
      }
      Move-Item -LiteralPath $AppTmpDir -Destination $AppDir

      $PluginDir = Join-Path $AppDir "plugin"
      $WebUiDir = Join-Path $PluginDir "Philia-WebUI"
      $WebUiTmpDir = Join-Path $PluginDir "Philia-WebUI.cloning"
      New-Item -Path $PluginDir -ItemType Directory -Force | Out-Null
      if (Test-Path -LiteralPath $WebUiTmpDir) {
        Remove-Item -LiteralPath $WebUiTmpDir -Recurse -Force
      }
      Write-Host "正在从 https://$SelectedURL/TRSSo/Philia-WebUI 克隆 (分支: lib)..."
      & $Msys2Shell -defterm -here -no-start -ucrt64 -c "git clone --depth 1 -b lib https://$SelectedURL/TRSSo/Philia-WebUI /app/plugin/Philia-WebUI.cloning" | Write-Host
      if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $WebUiTmpDir)) {
        if (Test-Path -LiteralPath $WebUiDir) {
          Remove-Item -LiteralPath $WebUiDir -Recurse -Force
        }
        Move-Item -LiteralPath $WebUiTmpDir -Destination $WebUiDir
      } else {
        if (Test-Path -LiteralPath $WebUiTmpDir) {
          Remove-Item -LiteralPath $WebUiTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        $LogDir = Join-Path $AppDir "Log"
        New-Item -Path $LogDir -ItemType Directory -Force | Out-Null
        $LogLine = "[$(Get-Date -Format 'o')] Philia-WebUI clone failed from https://$SelectedURL/TRSSo/Philia-WebUI (exit $LASTEXITCODE)`n"
        [System.IO.File]::AppendAllText((Join-Path $LogDir "install.log"), $LogLine, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host -Foreground Yellow "警告: 无法从 $SelectedURL 克隆 Philia-WebUI，已保留 Philia 目录并记录日志。"
      }

      $StatusLabel.Text = "正在安装依赖..."
      $ProgressBar.Value = 76
      $ProgressForm.Refresh()
      & $Msys2Shell -defterm -here -no-start -ucrt64 -c "cd /app && pnpm i" | Write-Host
      if ($LASTEXITCODE -ne 0) {
        throw "安装依赖失败 (退出码: $LASTEXITCODE) 请检查控制台"
      }
    }

    if ($BootstrapWebUi -and (Test-Path -LiteralPath (Join-Path $StagingPath "app\plugin\Philia-WebUI\package.json"))) {
      $WebUiConfigDir = Join-Path $StagingPath "app\Project\WebUI"
      $WebUiConfigPath = Join-Path $WebUiConfigDir "config.yml"
      $LegacyWebUiConfigPath = Join-Path $StagingPath "app\Project\App\WebUI\config.yml"
      if (-not (Test-Path -LiteralPath $WebUiConfigPath) -and -not (Test-Path -LiteralPath $LegacyWebUiConfigPath)) {
        New-Item -Path $WebUiConfigDir -ItemType Directory -Force | Out-Null
        $Rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try {
          $TokenBytes = New-Object byte[] 16
          $Rng.GetBytes($TokenBytes)
          $UlidRand = New-Object byte[] 10
          $Rng.GetBytes($UlidRand)
        } finally {
          if ($Rng -is [System.IDisposable]) { $Rng.Dispose() }
        }
        $RandomToken = -join ($TokenBytes | ForEach-Object { $_.ToString("x2") })
        $Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
        $NowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $UlidBytes = New-Object byte[] 16
        $UlidBytes[0] = [byte](($NowMs -shr 40) -band 0xFF)
        $UlidBytes[1] = [byte](($NowMs -shr 32) -band 0xFF)
        $UlidBytes[2] = [byte](($NowMs -shr 24) -band 0xFF)
        $UlidBytes[3] = [byte](($NowMs -shr 16) -band 0xFF)
        $UlidBytes[4] = [byte](($NowMs -shr 8) -band 0xFF)
        $UlidBytes[5] = [byte]($NowMs -band 0xFF)
        [Array]::Copy($UlidRand, 0, $UlidBytes, 6, 10)
        $UlidChars = New-Object System.Text.StringBuilder
        $BitBuf = 0
        $BitLen = 0
        for ($i = 0; $i -lt 16; $i++) {
          if ($i -eq 0) {
            $BitBuf = [int]$UlidBytes[$i]
            $BitLen = 10
          } else {
            $BitBuf = ($BitBuf -shl 8) -bor [int]$UlidBytes[$i]
            $BitLen += 8
          }
          while ($BitLen -ge 5) {
            $BitLen -= 5
            $null = $UlidChars.Append($Alphabet[($BitBuf -shr $BitLen) -band 0x1F])
          }
        }
        $GeneratedUlid = $UlidChars.ToString()
        $WebUiYaml = @(
          "id: $GeneratedUlid",
          "name: Philia-WebUI",
          "host: 127.0.0.1",
          "port: 2530",
          "access_token: $RandomToken",
          "trust_proxy: false",
          "auto_restart: true",
          ""
        ) -join "`n"
        [System.IO.File]::WriteAllText($WebUiConfigPath, $WebUiYaml, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "已生成托管 WebUI 配置: $WebUiConfigPath"
      }
    }

    if ($DownloadPhiliaRs -and $SelectedURL) {
      $StatusLabel.Text = "正在下载 philia-rs..."
      $ProgressBar.Value = 82
      $ProgressForm.Refresh()
      $RsDest = Join-Path $StagingPath "philia-rs.exe"
      if ($SelectedURL -eq "gitlab.com") {
        $RsUrl = "https://gitlab.com/TRSSo/philia-rs/-/releases/permalink/latest/downloads/philia-rs-windows-x64.exe"
      } else {
        $RsUrl = "https://$SelectedURL/TRSSo/philia-rs/releases/latest/download/philia-rs-windows-x64.exe"
      }
      try {
        Write-Host "正在下载: $RsUrl"
        Invoke-WebRequest -Uri $RsUrl -OutFile $RsDest -TimeoutSec 60 -UseBasicParsing
        Write-Host "philia-rs 已保存至: $RsDest"
      } catch {
        Write-Host -Foreground Yellow "警告: 无法从 $SelectedURL 下载 philia-rs.exe ($($_.Exception.Message))，可稍后前往 Releases 页面手动下载。"
      }
    }

    $StatusLabel.Text = "正在切换安装目录..."
    $ProgressBar.Value = 86
    $ProgressForm.Refresh()
    if (Test-Path -LiteralPath $DestinationPath) {
      Move-Item -LiteralPath $DestinationPath -Destination $BackupPath
      $MovedToBackup = $true
    }
    if ($MovedToBackup -and ($KeepDataResult -eq [System.Windows.Forms.DialogResult]::Yes)) {
      $BackupAppDir = Join-Path $BackupPath "app"
      if (Test-Path -LiteralPath $BackupAppDir -PathType Container) {
        $StagedAppDir = Join-Path $StagingPath "app"
        if (Test-Path -LiteralPath $StagedAppDir) {
          Remove-Item -LiteralPath $StagedAppDir -Recurse -Force
        }
        Move-Item -LiteralPath $BackupAppDir -Destination $StagedAppDir
        $MovedAppFromBackup = $true
      }
    }
    Move-Item -LiteralPath $StagingPath -Destination $DestinationPath
    $SwappedIn = $true

    $StatusLabel.Text = "正在创建快捷方式..."
    $ProgressBar.Value = 90
    $ProgressForm.Refresh()
    $DestinationName = Split-Path -Path $DestinationPath -Leaf
    $StartMenu = Join-Path (Join-Path ([System.Environment]::GetFolderPath("StartMenu")) "Programs") $DestinationName
    $Desktop = [System.Environment]::GetFolderPath("Desktop")
    New-Item -Path $StartMenu -ItemType Directory -Force
    $UninstallCommand = "/c (if exist ""$DestinationPath\msys2_shell.cmd"" (rd /s ""$DestinationPath"") else if exist ""$DestinationPath\app\package.json"" (rd /s ""$DestinationPath"") else (exit /b 1))||exit&rd /s /q ""$StartMenu"""

    $File = Join-Path $Desktop ($DestinationName + " TUI.lnk")
    [Shortcut]::Save($File, (Join-Path $DestinationPath "tui.cmd"), $null, $null)
    $UninstallCommand += "&del /f /s /q ""$File"""
    Copy-Item -LiteralPath $File -Destination $StartMenu

    if (Test-Path -LiteralPath (Join-Path $DestinationPath "webui.cmd")) {
      $WebUiLink = Join-Path $Desktop ($DestinationName + " WebUI.lnk")
      [Shortcut]::Save($WebUiLink, (Join-Path $DestinationPath "webui.cmd"), $null, $null)
      $UninstallCommand += " ""$WebUiLink"""
      Copy-Item -LiteralPath $WebUiLink -Destination $StartMenu
    }

    if (Test-Path -LiteralPath (Join-Path $DestinationPath "update.cmd")) {
      $UpdateLink = Join-Path $StartMenu ($DestinationName + " 更新.lnk")
      [Shortcut]::Save($UpdateLink, (Join-Path $DestinationPath "update.cmd"), $null, $DestinationPath)
    }

    $File = Join-Path $Desktop ($DestinationName + " 命令行.lnk")
    [Shortcut]::Save($File, (Join-Path $DestinationPath "msys2_shell.cmd"),
      "-defterm -here -no-start -ucrt64 -c fish", (Join-Path $DestinationPath "app"))
    $UninstallCommand += " ""$File"""
    Copy-Item -LiteralPath $File -Destination $StartMenu

    $File = Join-Path $StartMenu ("卸载 " + $DestinationName + ".lnk")
    [Shortcut]::Save($File, (Join-Path $env:SystemRoot "System32\cmd.exe"), $UninstallCommand, $null)

    if ($MovedToBackup -and (Test-Path -LiteralPath $BackupPath)) {
      Remove-Item -LiteralPath $BackupPath -Recurse -Force -ErrorAction Continue
    }

    $ProgressForm.Text = "安装成功"
    $StatusLabel.Text = "程序已成功安装到：$DestinationPath"
    $ProgressBar.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
    $ProgressBar.Value = 100

    # 添加一个“完成”按钮让用户点击后关闭
    $DoneButton = New-Object System.Windows.Forms.Button
    $DoneButton.Text = "完成"
  } catch {
    $StatusLabel.Text = "正在回滚文件..."
    $ProgressForm.Refresh()
    if ($MovedToBackup -and $MovedAppFromBackup -and (Test-Path -LiteralPath $BackupPath)) {
      $BackupAppRestore = Join-Path $BackupPath "app"
      $ActiveOrStagedApp = if ($SwappedIn) { Join-Path $DestinationPath "app" } else { Join-Path $StagingPath "app" }
      if (-not (Test-Path -LiteralPath $BackupAppRestore) -and (Test-Path -LiteralPath $ActiveOrStagedApp)) {
        Move-Item -LiteralPath $ActiveOrStagedApp -Destination $BackupAppRestore -ErrorAction Continue
      }
    }
    if (Test-Path -LiteralPath $StagingPath) {
      Remove-Item -LiteralPath $StagingPath -Recurse -Force -ErrorAction Continue
    }
    if ($MovedToBackup -and (Test-Path -LiteralPath $BackupPath)) {
      if ($SwappedIn -and (Test-Path -LiteralPath $DestinationPath)) {
        Remove-Item -LiteralPath $DestinationPath -Recurse -Force -ErrorAction Continue
      }
      if (-not (Test-Path -LiteralPath $DestinationPath)) {
        Move-Item -LiteralPath $BackupPath -Destination $DestinationPath -ErrorAction Continue
      }
    } elseif (-not $HadExistingInstall -and $SwappedIn -and (Test-Path -LiteralPath $DestinationPath)) {
      Remove-Item -LiteralPath $DestinationPath -Recurse -Force -ErrorAction Continue
    }

    # 捕获错误并显示
    $ProgressForm.Text = "安装失败"
    $StatusLabel.Text = $_.Exception.Message
    Write-Host -Foreground Red $_.Exception
    $DoneButton = New-Object System.Windows.Forms.Button
    $DoneButton.Text = "关闭"
  }

  $ErrorActionPreference = $OriginalErrorAction
  # 启用关闭按钮，允许用户自行关闭窗口
  $ProgressForm.ControlBox = $true 
  $DoneButton.Location = New-Object System.Drawing.Point(120, 120)
  $DoneButton.Size = New-Object System.Drawing.Size(80, 30)
  $DoneButton.Add_Click({ $Form.Close() })
  $ProgressForm.Controls.Add($DoneButton)
  $ProgressForm.Size = New-Object System.Drawing.Size(340, 200)
  $ProgressForm.Refresh()
})
$Form.Controls.Add($InstallButton)

# --------------------------------------------------------
# 5. 显示窗体
# --------------------------------------------------------
Write-Host "请查看弹出的安装程序窗口。"
$Form.ShowDialog() | Out-Null