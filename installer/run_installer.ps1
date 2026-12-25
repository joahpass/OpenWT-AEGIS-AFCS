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

if ($Mode -eq 'uninstall') {
  $Host.UI.RawUI.WindowTitle = 'OpenWT 2.63 AEGIS 全自动火控电脑 一键卸载恢复工具'
} elseif ($Mode -eq 'update') {
  $Host.UI.RawUI.WindowTitle = 'OpenWT 2.63 AEGIS 全自动火控电脑 联网自动更新工具'
} else {
  $Host.UI.RawUI.WindowTitle = 'OpenWT 2.63 AEGIS 全自动火控电脑 一键安装工具'
}

$PackDir = Split-Path -Parent $PSScriptRoot
$InstallerPy = Join-Path $PSScriptRoot 'install_openwt_afcs.py'
$UpdaterPy = Join-Path $PSScriptRoot 'update_openwt_afcs.py'
$RequireGui = ($Mode -ne 'uninstall')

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

  foreach ($rel in @($PresetRoot, $PackDir, (Split-Path -Parent $PackDir), (Split-Path -Parent (Split-Path -Parent $PackDir)))) {
    $hit = & $tryDir $rel
    if ($hit -ne '') { return $hit }
  }

  $drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' }
  foreach ($drv in $drives) {
    $lvl1 = Get-ChildItem -LiteralPath $drv.Root -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match 'OpenWT|WarThunderOffline' }
    foreach ($d1 in $lvl1) {
      $hit = & $tryDir $d1.FullName
      if ($hit -ne '') { return $hit }
      $lvl2 = Get-ChildItem -LiteralPath $d1.FullName -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match 'OpenWT|WarThunderOffline' }
      foreach ($d2 in $lvl2) {
        $hit = & $tryDir $d2.FullName
        if ($hit -ne '') { return $hit }
      }
    }
  }
  return ''
}

function Pick-FolderDialog {
  try {
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '请选择包含 OpenWT.exe 的 OpenWT 游戏根目录'
    $dlg.ShowNewFolderButton = $false
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      return $dlg.SelectedPath
    }
  } catch {
    Write-Host '[提示] 无法打开文件夹选择窗口，请直接拖入目录或粘贴路径。' -ForegroundColor Yellow
  }
  return ''
}

if (-not (Test-Path -LiteralPath $InstallerPy -PathType Leaf)) {
  Write-Host "[错误] 找不到安装脚本：$InstallerPy" -ForegroundColor Red
  if (-not $NoPause) { Read-Host '按回车键退出' | Out-Null }
  exit 1
}

$GameRoot = Find-OpenWtRoot -NeedGui $RequireGui

while ([string]::IsNullOrWhiteSpace($GameRoot)) {
  Write-Host ''
  Write-Host '未能自动找到 OpenWT 游戏目录。' -ForegroundColor Yellow
  Write-Host '请将含 OpenWT.exe 的游戏根目录（或 OpenWT.exe 本身）拖入此窗口后按回车；'
  Write-Host '也可以输入 B 并按回车以弹出文件夹选择窗口：'
  $rawInput = Read-Host '>'
  if ($null -eq $rawInput) { exit 1 }
  $trimmed = $rawInput.Trim()
  if ($trimmed -ieq 'b') {
    $trimmed = Pick-FolderDialog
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
  Write-Host '  OpenWT 2.63 AEGIS 全自动火控电脑 一键卸载恢复'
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
  Write-Host '  OpenWT 2.63 AEGIS 全自动火控电脑 GitHub 联网自动更新'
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
  Write-Host '  OpenWT 2.63 AEGIS 全自动火控电脑 v4.0.1 一键安装工具'
  Write-Host '  包含：autonomous_fcs_computer v4.0.1（支持 GitHub 联网更新）'
  Write-Host "  目标目录：$GameRoot"
  Write-Host '================================================================='
  Write-Host '  安装或卸载前请确保已退出游戏与启动器！'
  Write-Host ''
  Write-Host '  [1] 一键安装 / 更新（默认，直接回车）'
  Write-Host '  [2] 干跑校验（仅检查与测试重打包，不改动游戏文件）'
  Write-Host '  [3] 卸载并恢复安装前原版文件'
  Write-Host '  [4] 联网检查并自动更新到 GitHub 最新版'
  Write-Host ''
  if ($AutoChoice -ne '') {
    $choice = $AutoChoice
  } else {
    $choice = Read-Host '请选择操作 [1/2/3/4] (默认 1)'
    if ([string]::IsNullOrWhiteSpace($choice)) { $choice = '1' }
    $choice = $choice.Trim()
  }
  if ($choice -eq '4') {
    & $Py -B -X utf8 $UpdaterPy --root $GameRoot
  } else {
    $actionArg = switch ($choice) {
      '3' { '--uninstall' }
      '2' { '--dry-run' }
      default { '--install' }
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