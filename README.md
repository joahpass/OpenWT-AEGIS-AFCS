# OpenWT 2.63 · AEGIS 全自动火控电脑 (`autonomous_fcs_computer`)

适用于 **OpenWT 1.0.1（客户端 2.63.x）** 的信息化火炮指挥系统模组，附带跨语言 Windows 安全安装器与支持国内镜像加速的 GitHub Releases 联网自动更新工具。

> 不适用于 WOP/WTO 或官方在线客户端。

## 核心功能（v4.1.0）

- **突击虎与有动力火箭精确刚体弹道**：对齐客户端 `aces.exe` 马赫阻力曲线与 2D 刚体俯仰积分（17 字段 `crawled_ballistics.json`），大幅提升突击虎（`380mm_sprgr4581`）等有动力火箭命中精度。
- **瞄准稳定与制动优化**：引入条件积分防饱和、机械限位防卡滞、静止速度死区与无炮塔突击炮临界阻尼 PD 转向/停稳制动，消除瞄准来回摇摆。
- **统计与校准分离及防漏计**：修复命中事件乱序竞争，分离「清统计」与「清校准」，对称 4 列统计卡片展示清晰直观。
- **帧率与 2D/3D 渲染优化**：弹道解算/武器状态缓存、飞行弹药增量 RK2、单遍 M 地图快照、拖拽降采样防闪烁 3D RLE 渲染、2D 飞行弹药真实高度与 M 地图 22px 精准点选。
- **界面与操控升级**：LOS 核验的精细「瞄准我」威胁圈、真实 `aimState` 提示与自动淡出 Toast、可折叠 Aegis v3.2 设置抽屉（齿轮按钮，3 大分组 + 重置窗口位置）、0 延迟 WASD/刹车手动接管。
- **国内镜像加速自动更新**：纯 Python 标准库多源并发测速更新器，内置 `gh-proxy.org`、`gh-proxy.com`、`ghproxy.net`、`ghfast.top`、`edgeone.gh-proxy.com` 与 jsDelivr CDN，支持自动绕过失效本地代理、防过期 CDN、ZIP 魔数与双重 SHA-256 校验，以及安全原地自更新。

## 下载与安装

1. 前往 [Releases](https://github.com/joahpass/OpenWT-AEGIS-AFCS/releases/latest) 下载最新的 `OpenWT_AEGIS_AFCS_v*.zip` 并解压到任意目录。
2. 确保已完全退出游戏（`aces.exe`）与 OpenWT 启动器（`OpenWT.exe` / `启动器.exe`）。
3. 双击 `一键安装.bat`：
   - 安装器采用 **纯 ASCII `.bat` + UTF-8 BOM PowerShell** 架构，兼容中文/英文/其他区域 Windows，会自动扫描所有盘符前两层查找 OpenWT 目录。
   - 如未自动找到，将自动弹出文件选择框选中 `OpenWT.exe`，也可将游戏根目录拖入窗口回车。
   - 选择 `[1]`（默认回车）一键安装/更新；`[2]` 干跑校验；`[3]` 卸载还原；`[4]` 联网自动更新（支持国内镜像加速）。
4. 无需安装 Python 或第三方库，直接使用游戏自带的 `runtime\python\python.exe`。

## 联网自动更新（兼顾国内网络）

以后无需手动重下压缩包，任选其一即可更新至 GitHub 最新版（自动多镜像测速、校验 `SHA256SUMS.txt` 与 `latest.json` 双重 SHA-256，并保留个人设置 `user_prefs.json`）：

- 双击解压包里的 `一键联网更新.bat`
- 双击 `一键安装.bat` 并选 `[4]`
- 安装后即使删掉解压包，也可直接双击游戏目录下的 `Mod\autonomous_fcs_computer\一键联网更新.bat`

命令行用法：

```powershell
# 仅检查是否有新版本
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --check-only

# 探测所有版本源与国内下载镜像延迟
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --list-mirrors

# 自动多镜像竞速下载校验并更新
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>"

# 指定镜像 / 仅直连 / 指定代理 / 忽略系统代理
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --mirror https://gh-proxy.org/
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --mirror direct
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --proxy http://127.0.0.1:7890
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --no-proxy

# 干跑测试（下载+校验+重打包测试，不修改游戏文件）
.\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\update_openwt_afcs.py --root "<OpenWT目录>" --force --dry-run
```

## 卸载与恢复

退出游戏与启动器后，双击 `一键卸载恢复.bat`（或在 `一键安装.bat` 中选 `[3]`），工具会校验 SHA-256 后从 `work\afcs-backups\` 还原原版封包，并从 `Mod\config.json` 移除本模组项（保留其他模组设置）。

> 在安装 OpenWT 官方 `.openwt` 差分更新包前，请先卸载还原原版封包，更新完成后再重新安装即可。

## 发布新版本（维护者）

```powershell
# 仅本地构建 ZIP + SHA256SUMS.txt + latest.json
python .\scripts\publish_release.py --version 4.1.0 --notes "更新说明" --build-only

# 构建并推送 GitHub Release + 刷新 jsDelivr 缓存
python .\scripts\publish_release.py --version 4.1.0 --notes "更新说明"
```
