# -*- coding: utf-8 -*-
r"""Standalone one-click installer & restorer for OpenWT 2.63 AEGIS AFCS mod:
  - autonomous_fcs_computer v4.1.0 (AEGIS 全自动火控电脑)

Uses only the target OpenWT installation's bundled runtime/python/python.exe
and tools/wtvromfs.py + tools/mod_native_builder.py.

Usage:
    .\runtime\python\python.exe -B -X utf8 .\installer\install_openwt_afcs.py --root <OpenWT目录>
    .\runtime\python\python.exe -B -X utf8 .\installer\install_openwt_afcs.py --root <OpenWT目录> --dry-run
    .\runtime\python\python.exe -B -X utf8 .\installer\install_openwt_afcs.py --root <OpenWT目录> --uninstall
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

PACK_DIR = Path(__file__).resolve().parents[1]
MOD_ID = "autonomous_fcs_computer"
MOD_SRC_DIR = PACK_DIR / "mods" / MOD_ID
MOD_PAYLOAD_SRC = MOD_SRC_DIR / "src"

GUI_NAME = "gui.vromfs.bin"
GAME_NAME = "game.vromfs.bin"

GUI_FILES = {
    b"reactivegui/hud/offlineafcs.nut": "offlineafcs.nut",
    b"reactivegui/hud/offlineafcs_canvas.das": "offlineafcs_canvas.das",
    b"reactivegui/hud/offlineafcs_model3d.das": "offlineafcs_model3d.das",
    b"reactivegui/hud/offlineafcs_traj.das": "offlineafcs_traj.das",
    b"scripts/offline/afcs_controller.nut": "afcs_controller.nut",
    b"scripts/offline/lunamaptransform.nut": "lunamaptransform.nut",
}

GAME_FILES = {
    b"game/es/offline_afcs_core.das": "offline_afcs_core.das",
    b"game/es/offline_afcs_nav.das": "offline_afcs_nav.das",
}

ROOT_PAYLOAD_FILES = (
    "mod.json",
    "crawl_ballistics.py",
    "crawled_ballistics.json",
    "deploy_openwt.py",
)

BLOCKED_PROCESSES = (
    "aces.exe",
    "OpenWT.exe",
    "启动器.exe",
    "LocalAccountBridge.exe",
)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_openwt_root(root: Path) -> None:
    if not root.is_dir():
        raise RuntimeError(f"游戏目录不存在：{root}")
    required = [
        root / "client" / GUI_NAME,
        root / "client" / GAME_NAME,
        root / "tools" / "wtvromfs.py",
        root / "tools" / "mod_native_builder.py",
        root / "runtime" / "python" / "python.exe",
    ]
    missing = [str(p.relative_to(root)) for p in required if not p.is_file()]
    if missing:
        raise RuntimeError(
            "目标目录不是有效的 OpenWT 安装目录（可能误选了 WOP/WTO 或其他目录），"
            f"缺少必要文件：{', '.join(missing)}"
        )
    if not ((root / "OpenWT.exe").is_file() or (root / "manifests" / "client.json").is_file()):
        raise RuntimeError(
            "目标目录未检测到 OpenWT.exe 或 manifests/client.json，"
            "请确认选择的是 OpenWT 2.63 根目录。"
        )


def load_openwt_tools(root: Path):
    tools_dir = str(root / "tools")
    if tools_dir not in sys.path:
        sys.path.insert(0, tools_dir)
    import wtvromfs  # type: ignore
    import mod_native_builder as builder  # type: ignore
    return wtvromfs, builder


def check_idle() -> None:
    tasklist = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "tasklist.exe"
    proc = subprocess.run(
        [str(tasklist), "/FO", "CSV", "/NH"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=True,
    )
    text = proc.stdout.decode("utf-8", "replace")
    if "\ufffd" in text:
        text = proc.stdout.decode("gbk", "replace")
    lower_names = {p.lower() for p in BLOCKED_PROCESSES}
    running: list[str] = []
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith('"'):
            continue
        name = line.split('","', 1)[0].lstrip('"')
        if name.lower() in lower_names and name not in running:
            running.append(name)
    if running:
        raise RuntimeError("请先退出以下程序后再操作：" + "、".join(running))


def detect_newline(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def insert_after_once(text: str, anchor: str, addition: str, label: str, nl: str) -> tuple[str, bool]:
    if addition in text:
        return text, False
    needle = anchor + nl
    count = text.count(needle)
    if count != 1:
        if text.endswith(anchor) and text.count(anchor) == 1:
            return text + nl + addition, True
        raise RuntimeError(f"{label}: 锚点匹配数量异常（期望 1，实际 {count}）: {anchor!r}")
    return text.replace(needle, needle + addition + nl, 1), True


def replace_once(text: str, old: str, new: str, label: str) -> tuple[str, bool]:
    if new in text:
        return text, False
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"{label}: 替换锚点匹配数量异常（期望 1，实际 {count}）: {old!r}")
    return text.replace(old, new, 1), True


def patch_battlescene(raw: bytes) -> tuple[bytes, bool]:
    text = raw.decode("utf-8")
    nl = detect_newline(text)
    text, c1 = insert_after_once(
        text,
        'import "%rGui/tacticalMap/tacticalMapScreen.nut" as tacticalMapScreen',
        'import "%rGui/hud/offlineafcs.nut" as offlineAfcs',
        "battlescene.nut import",
        nl,
    )
    text, c2 = replace_once(
        text,
        "children = [tacticalMapBackdrop, tacticalMapScreen]",
        "children = [tacticalMapBackdrop, tacticalMapScreen, offlineAfcs.mapOverlay]",
        "battlescene.nut tacticalMapScene",
    )
    text, c3 = replace_once(
        text,
        "respawn = respawnScreen",
        'respawn = { key = "respawnBattleScene", size = FLEX, children = [respawnScreen, offlineAfcs.mapOverlay] }',
        "battlescene.nut respawn",
    )
    return text.encode("utf-8"), (c1 or c2 or c3)


def patch_main_nut(raw: bytes) -> tuple[bytes, bool]:
    text = raw.decode("utf-8")
    nl = detect_newline(text)
    text, c1 = insert_after_once(
        text,
        'let offlineTacticalPings = require("%rGui/hud/offlinetacticalpings.nut")',
        'let offlineAfcs = require("%rGui/hud/offlineafcs.nut")',
        "main.nut require",
        nl,
    )
    text, c2 = insert_after_once(
        text,
        "  offlineTacticalPings.mapInput",
        "  offlineAfcs.rootView",
        "main.nut children",
        nl,
    )
    return text.encode("utf-8"), (c1 or c2)


def patch_battle_nut(raw: bytes) -> tuple[bytes, bool]:
    text = raw.decode("utf-8")
    nl = detect_newline(text)
    text, c1 = insert_after_once(
        text,
        'require("%scripts/offline/battleawards.nut")',
        'try { require("%scripts/offline/afcs_controller.nut") } catch (e) { log($"OpenWT afcs error: {e}") }',
        "battle.nut require",
        nl,
    )
    return text.encode("utf-8"), c1


HOOK_PATCHERS = {
    b"reactivegui/battle/battlescene.nut": patch_battlescene,
    b"reactivegui/main.nut": patch_main_nut,
    b"scripts/offline/battle.nut": patch_battle_nut,
}


def atomic_write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    tmp = path.parent / f".{path.name}.{os.getpid()}.tmp"
    try:
        tmp.write_bytes(raw)
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def load_mod_config(root: Path) -> dict:
    cfg_path = root / "Mod" / "config.json"
    if not cfg_path.is_file():
        return {"apiVersion": 1, "enabled": {}}
    doc = json.loads(cfg_path.read_text(encoding="utf-8-sig"))
    if not isinstance(doc, dict):
        raise RuntimeError(f"Mod/config.json 格式无效：{cfg_path}")
    doc.setdefault("apiVersion", 1)
    if not isinstance(doc.get("enabled"), dict):
        doc["enabled"] = {}
    return doc


def get_mod_version() -> str:
    try:
        doc = json.loads((MOD_SRC_DIR / "mod.json").read_text(encoding="utf-8-sig"))
        ver = str(doc.get("version") or "").strip()
        if ver:
            return ver
    except Exception:
        pass
    return "4.1.0"


@contextlib.contextmanager
def install_lock(root: Path):
    """Simple per-OpenWT-root exclusive lockfile to prevent concurrent install/uninstall."""
    lock_dir = root / "work"
    lock_dir.mkdir(parents=True, exist_ok=True)
    lock_path = lock_dir / ".afcs_op.lock"
    fd = None
    try:
        try:
            fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, f"{os.getpid()}\n".encode("ascii"))
        except FileExistsError as exc:
            raise RuntimeError(
                f"检测到另一个安装/更新/卸载操作正在进行（锁文件：{lock_path}）。"
                "若确认无其他窗口在运行，可手动删除该锁文件后重试。"
            ) from exc
        yield
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
            try:
                lock_path.unlink(missing_ok=True)
            except OSError:
                pass


def _atomic_copy(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.parent / f".{dst.name}.{os.getpid()}.tmp"
    try:
        shutil.copy2(src, tmp)
        os.replace(tmp, dst)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def sync_mod_payload(root: Path, *, write_version: bool = True) -> Path:
    dst = root / "Mod" / MOD_ID
    dst_src = dst / "src"
    dst.mkdir(parents=True, exist_ok=True)
    dst_src.mkdir(parents=True, exist_ok=True)

    # Preserve user_prefs.json and avoid rmtree(dst) so running 一键联网更新.bat from dst is safe
    for fname in ROOT_PAYLOAD_FILES:
        src_file = MOD_SRC_DIR / fname
        if not src_file.is_file():
            raise RuntimeError(f"安装包缺少文件：{src_file}")
        _atomic_copy(src_file, dst / fname)

    expected_src_names = set((*GUI_FILES.values(), *GAME_FILES.values()))
    for src_name in expected_src_names:
        src_file = MOD_PAYLOAD_SRC / src_name
        if not src_file.is_file():
            raise RuntimeError(f"安装包缺少源码文件：{src_file}")
        _atomic_copy(src_file, dst_src / src_name)

    for existing in list(dst_src.iterdir()):
        if existing.is_file() and existing.name not in expected_src_names:
            try:
                existing.unlink()
            except OSError:
                pass

    # Install in-place GitHub auto-updater so players can update after deleting the zip
    upd_src = PACK_DIR / "installer" / "update_openwt_afcs.py"
    ver_src = PACK_DIR / "version.json"
    if upd_src.is_file():
        _atomic_copy(upd_src, dst / "update_openwt_afcs.py")
    if write_version and ver_src.is_file():
        _atomic_copy(ver_src, dst / "version.json")

    in_place_bat = (
        "@echo off\r\n"
        "setlocal\r\n"
        'set "PY=%~dp0..\\..\\runtime\\python\\python.exe"\r\n'
        'if not exist "%PY%" (\r\n'
        "  echo [ERROR] runtime\\python\\python.exe not found.\r\n"
        "  pause\r\n"
        "  exit /b 1\r\n"
        ")\r\n"
        '"%PY%" -B -X utf8 "%~dp0update_openwt_afcs.py" --root "%~dp0..\\.."\r\n'
        "echo.\r\n"
        "pause\r\n"
        "endlocal\r\n"
    ).encode("ascii")
    bat_path = dst / "一键联网更新.bat"
    if not bat_path.is_file() or bat_path.read_bytes() != in_place_bat:
        tmp_bat = dst / f".update_bat.{os.getpid()}.tmp"
        try:
            tmp_bat.write_bytes(in_place_bat)
            os.replace(tmp_bat, bat_path)
        except BaseException:
            tmp_bat.unlink(missing_ok=True)
            raise
    return dst


def ensure_backups(root: Path) -> dict:
    backup_dir = root / "work" / "afcs-backups"
    manifest_path = backup_dir / "backup-manifest.json"
    client = root / "client"
    if manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for name, info in manifest["files"].items():
            orig = backup_dir / f"{name}.orig"
            if not orig.is_file():
                raise RuntimeError(f"备份文件缺失：{orig}")
            actual = sha256_file(orig)
            if actual != info["sha256"]:
                raise RuntimeError(f"备份文件校验失败：{orig} ({actual} != {info['sha256']})")
        return manifest

    backup_dir.mkdir(parents=True, exist_ok=True)
    manifest: dict = {"files": {}}
    for name in (GUI_NAME, GAME_NAME):
        src = client / name
        dst = backup_dir / f"{name}.orig"
        shutil.copy2(src, dst)
        src_sha = sha256_file(src)
        dst_sha = sha256_file(dst)
        if src_sha != dst_sha:
            raise RuntimeError(f"备份复制校验失败：{name}")
        manifest["files"][name] = {"sha256": src_sha, "size": dst.stat().st_size}
    atomic_write_json(manifest_path, manifest)
    return manifest


def build_and_verify_archive(wtvromfs, builder, src_path: Path, updates: dict[bytes, bytes], out_path: Path, zstd_level: int) -> dict:
    archive = wtvromfs.load_archive(src_path)
    if archive.warnings or wtvromfs.checksum_problems(archive):
        raise RuntimeError(f"{src_path.name} 基线校验失败：warnings={archive.warnings}")
    table = builder.members(archive)
    added, replaced, unchanged = [], [], []
    for member, data in updates.items():
        key_str = member.decode("utf-8")
        if member not in table:
            table[member] = data
            added.append(key_str)
        elif table[member] != data:
            table[member] = data
            replaced.append(key_str)
        else:
            unchanged.append(key_str)

    builder.repack(archive, table, out_path, zstd_level=zstd_level)
    rebuilt = wtvromfs.load_archive(out_path)
    if rebuilt.warnings or wtvromfs.checksum_problems(rebuilt):
        raise RuntimeError(f"{src_path.name} 重打包校验失败：warnings={rebuilt.warnings}")
    if builder.members(rebuilt) != table:
        raise RuntimeError(f"{src_path.name} 重打包成员回读不一致")
    if rebuilt.outer.packed_size > wtvromfs.MAX_PACKED:
        raise RuntimeError(f"{src_path.name} packed_size 超出 MAX_PACKED: {rebuilt.outer.packed_size}")

    return {
        "file": src_path.name,
        "zstdLevel": zstd_level,
        "packedSize": rebuilt.outer.packed_size,
        "maxPacked": wtvromfs.MAX_PACKED,
        "sha256": sha256_file(out_path),
        "added": added,
        "replaced": replaced,
        "unchanged": unchanged,
    }


def prepare_updates(wtvromfs, builder, root: Path) -> tuple[dict[bytes, bytes], dict[bytes, bytes], dict[str, bool]]:
    gui_path = root / "client" / GUI_NAME
    gui_archive = wtvromfs.load_archive(gui_path)
    if gui_archive.warnings or wtvromfs.checksum_problems(gui_archive):
        raise RuntimeError(f"{GUI_NAME} 基线校验失败：warnings={gui_archive.warnings}")
    gui_table = builder.members(gui_archive)

    gui_updates: dict[bytes, bytes] = {}
    for member, src_name in GUI_FILES.items():
        src_file = MOD_PAYLOAD_SRC / src_name
        if not src_file.is_file():
            raise RuntimeError(f"安装包缺少源文件：{src_file}")
        gui_updates[member] = src_file.read_bytes()

    hooks_changed: dict[str, bool] = {}
    for member, patcher in HOOK_PATCHERS.items():
        if member not in gui_table:
            raise RuntimeError(f"OpenWT {GUI_NAME} 缺少钩子目标文件：{member.decode('utf-8')}")
        patched, changed = patcher(gui_table[member])
        gui_updates[member] = patched
        hooks_changed[member.decode("utf-8")] = changed
    del gui_archive, gui_table

    game_updates: dict[bytes, bytes] = {}
    for member, src_name in GAME_FILES.items():
        src_file = MOD_PAYLOAD_SRC / src_name
        if not src_file.is_file():
            raise RuntimeError(f"安装包缺少源文件：{src_file}")
        game_updates[member] = src_file.read_bytes()

    return gui_updates, game_updates, hooks_changed


def run_install(root: Path, dry_run: bool) -> int:
    validate_openwt_root(root)
    if not dry_run:
        check_idle()

    wtvromfs, builder = load_openwt_tools(root)
    gui_path = root / "client" / GUI_NAME
    game_path = root / "client" / GAME_NAME

    if dry_run:
        print(f"[干跑校验] 目标目录：{root}")
    else:
        print(f"[安装] 目标目录：{root}")

    gui_updates, game_updates, hooks_changed = prepare_updates(wtvromfs, builder, root)

    if dry_run:
        with tempfile.TemporaryDirectory(prefix="openwt_afcs_dry_") as tmpdir:
            tmp = Path(tmpdir)
            gui_info = build_and_verify_archive(wtvromfs, builder, gui_path, gui_updates, tmp / GUI_NAME, zstd_level=3)
            game_info = build_and_verify_archive(wtvromfs, builder, game_path, game_updates, tmp / GAME_NAME, zstd_level=12)
        report = {
            "mode": "dry-run",
            "ok": True,
            "root": str(root),
            "hooksChanged": hooks_changed,
            "archives": [gui_info, game_info],
        }
        print("[干跑校验] 全部封包重打包与成员回读校验通过（未修改任何文件）。")
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return 0

    with install_lock(root):
        print("[1/4] 备份原版 gui.vromfs.bin / game.vromfs.bin（若已存在则保留最初备份）...")
        ensure_backups(root)

        print("[2/4] 重打包并回读校验客户端封包（game.vromfs.bin 使用 zstd=12，约需 15–30 秒）...")
        client = root / "client"
        tmp_gui = client / f".{GUI_NAME}.afcs.{os.getpid()}.tmp"
        tmp_game = client / f".{GAME_NAME}.afcs.{os.getpid()}.tmp"
        rollback_gui = client / f".{GUI_NAME}.rollback.{os.getpid()}.tmp"
        rollback_game = client / f".{GAME_NAME}.rollback.{os.getpid()}.tmp"
        replaced_gui = False
        replaced_game = False
        try:
            gui_info = build_and_verify_archive(wtvromfs, builder, gui_path, gui_updates, tmp_gui, zstd_level=3)
            game_info = build_and_verify_archive(wtvromfs, builder, game_path, game_updates, tmp_game, zstd_level=12)

            # Re-check game is still closed right before swapping live archives
            check_idle()

            # Save pre-swap rollback copies for transactional failure recovery
            shutil.copy2(gui_path, rollback_gui)
            shutil.copy2(game_path, rollback_game)

            os.replace(tmp_gui, gui_path)
            replaced_gui = True
            os.replace(tmp_game, game_path)
            replaced_game = True

            print("[3/4] 安装模组源码与配置文件到 Mod\\autonomous_fcs_computer ...")
            dst_mod = sync_mod_payload(root, write_version=False)

            print("[4/4] 在 Mod\\config.json 中启用 autonomous_fcs_computer（保留其他模组设置）...")
            cfg = load_mod_config(root)
            cfg["enabled"][MOD_ID] = True
            atomic_write_json(root / "Mod" / "config.json", cfg)

            # Commit version.json last so failed installs never claim the new version
            ver_src = PACK_DIR / "version.json"
            if ver_src.is_file():
                _atomic_copy(ver_src, dst_mod / "version.json")
        except BaseException:
            if replaced_gui and rollback_gui.is_file():
                try:
                    os.replace(rollback_gui, gui_path)
                except OSError:
                    pass
            if replaced_game and rollback_game.is_file():
                try:
                    os.replace(rollback_game, game_path)
                except OSError:
                    pass
            tmp_gui.unlink(missing_ok=True)
            tmp_game.unlink(missing_ok=True)
            raise
        finally:
            rollback_gui.unlink(missing_ok=True)
            rollback_game.unlink(missing_ok=True)

    ver = get_mod_version()
    report = {
        "mode": "install",
        "ok": True,
        "version": ver,
        "root": str(root),
        "backupDir": str(root / "work" / "afcs-backups"),
        "hooksChanged": hooks_changed,
        "archives": [gui_info, game_info],
    }
    print(f"[完成] AEGIS 全自动火控电脑 v{ver} 已安装并启用。")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


def run_uninstall(root: Path) -> int:
    validate_openwt_root(root)
    check_idle()

    backup_dir = root / "work" / "afcs-backups"
    manifest_path = backup_dir / "backup-manifest.json"
    if not manifest_path.is_file():
        raise RuntimeError(f"未找到原始备份清单，无法安全还原：{manifest_path}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    client = root / "client"

    with install_lock(root):
        print(f"[卸载] 目标目录：{root}")
        print("[1/3] 校验所有原始备份并准备还原临时文件 ...")
        staged: list[tuple[str, Path, Path, str]] = []
        try:
            for name in (GUI_NAME, GAME_NAME):
                info = manifest.get("files", {}).get(name)
                if not isinstance(info, dict) or "sha256" not in info:
                    raise RuntimeError(f"备份清单缺少 {name} 记录。")
                orig = backup_dir / f"{name}.orig"
                if not orig.is_file():
                    raise RuntimeError(f"备份文件缺失：{orig}")
                orig_sha = sha256_file(orig)
                if orig_sha != info["sha256"]:
                    raise RuntimeError(f"备份文件哈希校验失败：{orig}")
                target = client / name
                tmp = client / f".{name}.restore.{os.getpid()}.tmp"
                shutil.copy2(orig, tmp)
                if sha256_file(tmp) != info["sha256"]:
                    tmp.unlink(missing_ok=True)
                    raise RuntimeError(f"还原临时文件校验失败：{name}")
                staged.append((name, tmp, target, info["sha256"]))

            restored: dict[str, str] = {}
            for name, tmp, target, expected_sha in staged:
                os.replace(tmp, target)
                actual = sha256_file(target)
                if actual != expected_sha:
                    raise RuntimeError(f"还原后目标文件校验失败：{target}")
                restored[name] = actual
        except BaseException:
            for _n, tmp, _t, _s in staged:
                tmp.unlink(missing_ok=True)
            raise

        print("[2/3] 从 Mod\\config.json 移除 autonomous_fcs_computer 启用项（保留其他设置）...")
        cfg_path = root / "Mod" / "config.json"
        removed_cfg_key = False
        if cfg_path.is_file():
            cfg = load_mod_config(root)
            if MOD_ID in cfg["enabled"]:
                del cfg["enabled"][MOD_ID]
                atomic_write_json(cfg_path, cfg)
                removed_cfg_key = True

        print("[3/3] 移除 Mod\\autonomous_fcs_computer 与原始备份 ...")
        mod_dst = root / "Mod" / MOD_ID
        removed_mod_dir = False
        if mod_dst.exists():
            shutil.rmtree(mod_dst)
            removed_mod_dir = True

        # Remove backup dir LAST so interrupted uninstalls can be retried cleanly
        shutil.rmtree(backup_dir)

    report = {
        "mode": "uninstall",
        "ok": True,
        "root": str(root),
        "restored": restored,
        "removedModDir": removed_mod_dir,
        "removedConfigKey": removed_cfg_key,
    }
    print("[完成] 已卸载 AEGIS 全自动火控电脑并还原原版封包。")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(description="OpenWT 2.63 AEGIS 全自动火控电脑一键安装/卸载工具")
    ap.add_argument("--root", required=True, help="OpenWT 游戏根目录路径")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--install", action="store_true", help="安装/更新模组（默认）")
    mode.add_argument("--dry-run", action="store_true", help="仅做干跑校验，不改动游戏文件")
    mode.add_argument("--uninstall", action="store_true", help="卸载模组并恢复原版封包")
    args = ap.parse_args()

    try:
        root = Path(args.root.strip().strip('"').strip("'")).resolve()
        if args.uninstall:
            return run_uninstall(root)
        return run_install(root, dry_run=args.dry_run)
    except Exception as exc:
        print(f"[错误] {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
