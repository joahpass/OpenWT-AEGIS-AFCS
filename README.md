# OpenWT 2.63 · AEGIS 全自动火控电脑 (`autonomous_fcs_computer`)

适用于 **OpenWT 1.0.1（客户端 2.63.x）** 的信息化火炮指挥系统模组，附带跨语言 Windows 安全安装器与 GitHub Releases 联网自动更新工具。

> 不适用于 WOP/WTO 或官方在线客户端。

## 核心功能（v4.0.1）

- **160×112 渐进式原生 BVH 3D 建模**：轮廓/折痕 CAD 描边、X 光内构透视、**鼠标滚轮无级缩放**（`0.65× ~ 2.80×`，点击右下角倍率一键复原）。
- **智能弱点选位与记忆**：沿点击射线精准选取最近存活内构；提供「智能 / 车顶 / 弹药 / 炮闩 / 首下 / 动力」6 枚快捷选位按钮；选位偏好自动写入 `user_prefs.json`，跨目标、跨重启自动沿用（新目标无对应存活部件时平滑回退到智能弱点）。
- **持续开火与连发控制**：默认单发，支持可编辑连发数与「持续」开火切换按钮（`F10` 快捷开火/停火）；自动跟踪装填与损坏恢复后继续射击。
- **FSR / DLSS 炮镜标记自校准**：每帧反测 `world_to_screen` 与 GUI 视口比例，修正开启超分时的世界标记偏移。
- **实时通视扫描与热区规划**：敌军红/黄/绿通视染色、可攻击阵位热区、M 地图左键锁敌（含炮镜 `IRST/雷达锁定键` 锁敌与去抖）/ 右键自动驾驶（含起步防误接管保护）。
- **菜单选项持久化记忆**：18 项开关与偏好（含面板折叠状态、连发数、武器模式、选位偏好等）自动保存，更新模组时自动保留 `user_prefs.json`。
- **GitHub 联网自动更新**：内置纯 Python 标准库更新器，通过 GitHub Releases（及 `SHA256SUMS.txt` 哈希校验）安全更新。

## 下载与安装

1. 前往 [Releases](https://github.com/joahpass/OpenWT-AEGIS-AFCS/releases/latest) 下载最新的 `OpenWT_AEGIS_AFCS_v*.zip` 并解压到任意目录。
2. 确保已完全退出游戏（`aces.exe`）与 OpenWT 启动器（`OpenWT.exe` / `启动器.exe`）。
3. 双击 `一键安装.bat`：
   - 安装器采用 **纯 ASCII `.bat` + UTF-8 BOM PowerShell** 架构，兼容中文/英文/其他区域 Windows，会自动扫描所有盘符前两层查找 OpenWT 目录。
   - 如未自动找到，可将含 `OpenWT.exe` 的游戏根目录（或 `OpenWT.exe` 本身）拖入窗口回车，或输入 `B` 弹出文件夹选择框。
   - 选择 `[1]`（默认回车）一键安装/更新；`[2]` 干跑校验；`[3]` 卸载还原；`[4]` 联网自动更新。
4. 无需安装 Python 或第三方库，直接使用游戏自带的 `runtime\python\python.exe`。

## 联网自动更新

以后无需手动重下压缩包，任选其一即可更新至 GitHub 最新版（自动校验 `SHA256SUMS.txt` 并保留个人设置 `user_prefs.json`）：

- 双击解压包里的 `一键联网更新.bat`
- 双击 `一键安装.bat` 并选 `[4]`
- 安装后即使删掉解压包，也可直接双击游戏目录下的 `Mod\autonomous_fcs_computer\一键联网更新.bat`

命令行用法：

```powershell
# 仅检查是否有新版本
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --check-only

# 自动下载校验并更新
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>"

# 干跑测试（下载+校验+重打包测试，不修改游戏文件）
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --force --dry-run
```

## 卸载与恢复

退出游戏与启动器后，双击 `一键卸载恢复.bat`（或在 `一键安装.bat` 中选 `[3]`），工具会校验 SHA-256 后从 `work\afcs-backups\` 还原原版封包，并从 `Mod\config.json` 移除本模组项（保留其他模组设置）。

> 在安装 OpenWT 官方 `.openwt` 差分更新包前，请先卸载还原原版封包，更新完成后再重新安装即可。

## 发布新版本（维护者）

```powershell
python .\scripts\publish_release.py --version 4.0.2 --notes "更新说明"
```
