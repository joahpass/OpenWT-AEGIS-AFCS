param(
  [ValidateSet('install', 'update', 'uninstall')]
  [string]$Mode = 'install',
  [string]$PresetRoot = '',
  [string]$AutoChoice = '',
  [switch]$NoPause
)

try {
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  [Console]::InputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$PackDir = Split-Path -Parent $PSScriptRoot
$InstallerPy = Join-Path $PSScriptRoot 'install_openwt_afcs.py'
$UpdaterPy = Join-Path $PSScriptRoot 'update_openwt_afcs.py'
$RequireGui = ($Mode -ne 'uninstall')

$PackVersion = '4.1.0'
foreach ($vp in @((Join-Path $PackDir 'version.json'), (Join-Path $PackDir 'mods\autonomous_fcs_computer\mod.json'))) {
  if (Test-Path -LiteralPath $vp -PathType Leaf) {
    try {
      $vd = Get-Content -LiteralPath $vp -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($vd.version) { $PackVersion = [string]$vd.version; break }
    } catch {}
  }
}

if ($Mode -eq 'uninstall') {
  $Host.UI.RawUI.WindowTitle = "OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion 一键卸载恢复工具"
} elseif ($Mode -eq 'update') {
  $Host.UI.RawUI.WindowTitle = "OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion 联网自动更新工具"
} else {
  $Host.UI.RawUI.WindowTitle = "OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion 一键安装工具"
}

function Normalize-RootPath {
  param([string]$Raw)
  if ([string]::IsNullOrWhiteSpace($Raw)) { return '' }
  $p = $Raw.Trim()
  while ($p.Length -ge 2 -and (($p.StartsWith('"') -and $p.EndsWith('"')) -or ($p.StartsWith("'") -and $p.EndsWith("'")))) {
    $p = $p.Substring(1, $p.Length - 2).Trim()
  }
  $p = $p.TrimEnd('\', '/')
  if ($p -match '^[A-Za-z]:$') { $p = "$p\" }
  if ($p -ne '' -and (Test-Path -LiteralPath $p -PathType Leaf)) {
    $p = Split-Path -Parent $p
  }
  return $p
}

function Get-OpenWtMissing {
  param([string]$Dir, [bool]$NeedGui)
  $missing = @()
  if ([string]::IsNullOrWhiteSpace($Dir) -or -not (Test-Path -LiteralPath $Dir -PathType Container)) {
    return @('目录不存在')
  }
  if (-not (Test-Path -LiteralPath (Join-Path $Dir 'OpenWT.exe') -PathType Leaf)) {
    $missing += 'OpenWT.exe'
  }
  if (-not (Test-Path -LiteralPath (Join-Path $Dir 'runtime\python\python.exe') -PathType Leaf)) {
    $missing += 'runtime\python\python.exe'
  }
  if ($NeedGui -and -not (Test-Path -LiteralPath (Join-Path $Dir 'client\gui.vromfs.bin') -PathType Leaf)) {
    $missing += 'client\gui.vromfs.bin'
  }
  if (-not (Test-Path -LiteralPath (Join-Path $Dir 'tools\wtvromfs.py') -PathType Leaf)) {
    $missing += 'tools\wtvromfs.py'
  }
  return $missing
}

function Test-OpenWtRoot {
  param([string]$Dir, [bool]$NeedGui)
  $norm = Normalize-RootPath $Dir
  if ($norm -eq '') { return $false }
  return ((Get-OpenWtMissing -Dir $norm -NeedGui $NeedGui).Count -eq 0)
}

function Find-OpenWtRoot {
  param([bool]$NeedGui)
  $checked = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

  $tryDir = {
    param([string]$Cand)
    $norm = Normalize-RootPath $Cand
    if ($norm -eq '' -or -not $checked.Add($norm)) { return '' }
    if (Test-OpenWtRoot -Dir $norm -NeedGui $NeedGui) { return $norm }
    return ''
  }

  # 1. Preset or pack relative directories
  foreach ($rel in @($PresetRoot, $PackDir, (Split-Path -Parent $PackDir), (Split-Path -Parent (Split-Path -Parent $PackDir)))) {
    $hit = & $tryDir $rel
    if ($hit -ne '') { return $hit }
  }

  # 2. Scan ALL non-system folders up to 2 levels deep on every ready fixed drive
  $skipNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($s in @(
    'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users',
    '$Recycle.Bin', 'System Volume Information', 'Recovery', 'PerfLogs',
    'MSOCache', 'Config.Msi', 'Intel', 'AMD', 'NVIDIA', 'WindowsApps', 'OneDriveTemp'
  )) { [void]$skipNames.Add($s) }

  $drives = [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }
  foreach ($drv in $drives) {
    $lvl1 = Get-ChildItem -LiteralPath $drv.RootDirectory.FullName -Directory -ErrorAction SilentlyContinue
    foreach ($d1 in $lvl1) {
      if ($skipNames.Contains($d1.Name) -or $d1.Name.StartsWith('$')) { continue }
      $hit = & $tryDir $d1.FullName
      if ($hit -ne '') { return $hit }
      $lvl2 = Get-ChildItem -LiteralPath $d1.FullName -Directory -ErrorAction SilentlyContinue
      foreach ($d2 in $lvl2) {
        if ($d2.Name.StartsWith('$')) { continue }
        $hit = & $tryDir $d2.FullName
        if ($hit -ne '') { return $hit }
      }
    }
  }

  # 3. Also check Desktop and Downloads (1 level deep)
  if ($env:USERPROFILE) {
    foreach ($uf in @('Desktop', 'Downloads')) {
      $up = Join-Path $env:USERPROFILE $uf
      if (-not (Test-Path -LiteralPath $up -PathType Container)) { continue }
      $subs = Get-ChildItem -LiteralPath $up -Directory -ErrorAction SilentlyContinue
      foreach ($sd in $subs) {
        $hit = & $tryDir $sd.FullName
        if ($hit -ne '') { return $hit }
      }
    }
  }

  return ''
}

function Pick-OpenWtDialog {
  try {
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = '请选择 OpenWT 游戏目录中的 OpenWT.exe'
    $dlg.Filter = 'OpenWT 主程序 (OpenWT.exe)|OpenWT.exe|所有文件 (*.*)|*.*'
    $dlg.FileName = 'OpenWT.exe'
    $dlg.CheckFileExists = $true
    $dlg.Multiselect = $false
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      return $dlg.FileName
    }
  } catch {
    Write-Host '[提示] 无法弹出文件选择窗口，请直接拖入目录或粘贴路径。' -ForegroundColor Yellow
  }
  return ''
}

if (-not (Test-Path -LiteralPath $InstallerPy -PathType Leaf)) {
  Write-Host "[错误] 找不到安装脚本：$InstallerPy" -ForegroundColor Red
  if (-not $NoPause) { Read-Host '按回车键退出' | Out-Null }
  exit 1
}

if (-not [string]::IsNullOrWhiteSpace($PresetRoot)) {
  $presetNorm = Normalize-RootPath $PresetRoot
  $presetMiss = Get-OpenWtMissing -Dir $presetNorm -NeedGui $RequireGui
  if ($presetMiss.Count -gt 0) {
    Write-Host ("[错误] 指定的目录无效：{0}（缺少：{1}）" -f $presetNorm, ($presetMiss -join ', ')) -ForegroundColor Red
    if (-not $NoPause) { Read-Host '按回车键退出' | Out-Null }
    exit 1
  }
  $GameRoot = $presetNorm
} else {
  $GameRoot = Find-OpenWtRoot -NeedGui $RequireGui
}
$autoOpenedDialog = $false

while ([string]::IsNullOrWhiteSpace($GameRoot)) {
  if (-not $autoOpenedDialog -and [Environment]::UserInteractive -and $AutoChoice -eq '') {
    $autoOpenedDialog = $true
    Write-Host '未能自动找到 OpenWT 目录，正在弹出选择窗口，请选中 OpenWT.exe ...' -ForegroundColor Yellow
    $picked = Pick-OpenWtDialog
    if (-not [string]::IsNullOrWhiteSpace($picked)) {
      $cand = Normalize-RootPath $picked
      $miss = Get-OpenWtMissing -Dir $cand -NeedGui $RequireGui
      if ($miss.Count -eq 0) {
        $GameRoot = $cand
        break
      }
      Write-Host ("[错误] 所选位置无效：{0}（缺少：{1}）" -f $cand, ($miss -join ', ')) -ForegroundColor Red
    }
  }

  Write-Host ''
  Write-Host '未能自动找到 OpenWT 游戏目录。' -ForegroundColor Yellow
  Write-Host '请将含 OpenWT.exe 的游戏根目录（或 OpenWT.exe 本身）拖入此窗口后按回车；'
  Write-Host '也可以输入 B 并按回车以弹出窗口选择 OpenWT.exe：'
  $rawInput = Read-Host '>'
  if ($null -eq $rawInput) { exit 1 }
  $trimmed = $rawInput.Trim()
  if ($trimmed -ieq 'b') {
    $trimmed = Pick-OpenWtDialog
    if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
  }
  $cand = Normalize-RootPath $trimmed
  $miss = Get-OpenWtMissing -Dir $cand -NeedGui $RequireGui
  if ($miss.Count -eq 0) {
    $GameRoot = $cand
  } else {
    Write-Host ("[错误] 目录无效：{0}（缺少：{1}）" -f $cand, ($miss -join ', ')) -ForegroundColor Red
  }
}

$Py = Join-Path $GameRoot 'runtime\python\python.exe'
$exitCode = 0

if ($Mode -eq 'uninstall') {
  Write-Host ''
  Write-Host '================================================================='
  Write-Host "  OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion 一键卸载恢复"
  Write-Host "  目标目录：$GameRoot"
  Write-Host '================================================================='
  Write-Host '  卸载前请确保已退出游戏与启动器！'
  Write-Host ''
  & $Py -B -X utf8 $InstallerPy --root $GameRoot --uninstall
  $exitCode = $LASTEXITCODE
  Write-Host ''
  if ($exitCode -eq 0) {
    Write-Host '[完成] 已按原始备份恢复所有受影响文件并卸载模组。' -ForegroundColor Green
  } else {
    Write-Host "[失败] 错误代码 $exitCode，请查看上方提示信息。" -ForegroundColor Red
  }
} elseif ($Mode -eq 'update') {
  Write-Host ''
  Write-Host '================================================================='
  Write-Host "  OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion GitHub 联网自动更新"
  Write-Host "  目标目录：$GameRoot"
  Write-Host '================================================================='
  Write-Host '  更新前请确保已退出游戏与启动器！'
  Write-Host ''
  & $Py -B -X utf8 $UpdaterPy --root $GameRoot
  $exitCode = $LASTEXITCODE
  Write-Host ''
  if ($exitCode -eq 0) {
    Write-Host '[完成] 联网检查/更新完成！' -ForegroundColor Green
  } else {
    Write-Host "[失败] 错误代码 $exitCode，请查看上方提示信息。" -ForegroundColor Red
  }
} else {
  Write-Host ''
  Write-Host '================================================================='
  Write-Host "  OpenWT 2.63 AEGIS 全自动火控电脑 v$PackVersion 一键安装工具"
  Write-Host "  包含：autonomous_fcs_computer v$PackVersion（支持 GitHub 联网更新）"
  Write-Host "  目标目录：$GameRoot"
  Write-Host '================================================================='
  Write-Host '  安装或卸载前请确保已退出游戏与启动器！'
  Write-Host ''
  Write-Host '  [1] 一键安装 / 更新（默认，直接回车）'
  Write-Host '  [2] 干跑校验（仅检查与测试重打包，不改动游戏文件）'
  Write-Host '  [3] 卸载并恢复安装前原版文件'
  Write-Host '  [4] 联网检查并自动更新（支持国内镜像加速）'
  Write-Host ''
  if ($AutoChoice -ne '') {
    $choice = $AutoChoice.Trim()
    if ($choice -notin @('1', '2', '3', '4')) {
      Write-Host "[错误] 无效的操作选项：$choice（仅支持 1/2/3/4）" -ForegroundColor Red
      if (-not $NoPause) { Read-Host '按回车键退出' | Out-Null }
      exit 1
    }
  } else {
    $choice = ''
    while ($choice -notin @('1', '2', '3', '4')) {
      $rawChoice = Read-Host '请选择操作 [1/2/3/4] (默认 1)'
      if ([string]::IsNullOrWhiteSpace($rawChoice)) {
        $choice = '1'
      } else {
        $choice = $rawChoice.Trim()
      }
      if ($choice -notin @('1', '2', '3', '4')) {
        Write-Host "[提示] 无效选项：$choice，请输入 1、2、3 或 4。" -ForegroundColor Yellow
      }
    }
  }
  if ($choice -eq '4') {
    & $Py -B -X utf8 $UpdaterPy --root $GameRoot
  } else {
    $actionArg = switch ($choice) {
      '3' { '--uninstall' }
      '2' { '--dry-run' }
      '1' { '--install' }
    }
    & $Py -B -X utf8 $InstallerPy --root $GameRoot $actionArg
  }
  $exitCode = $LASTEXITCODE
  Write-Host ''
  if ($exitCode -eq 0) {
    Write-Host '[完成] 操作成功！' -ForegroundColor Green
  } else {
    Write-Host "[失败] 错误代码 $exitCode，请查看上方提示信息。" -ForegroundColor Red
  }
}

Write-Host ''
if (-not $NoPause) {
  Read-Host '按回车键退出' | Out-Null
}
exit $exitCode