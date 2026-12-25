r"""Deploy or restore AEGIS AFCS (autonomous_fcs_computer) for OpenWT 2.63.

Usage (game and launcher must be closed when applying or restoring):
    .\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\deploy_openwt.py --dry-run
    .\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\deploy_openwt.py
    .\runtime\python\python.exe -B -X utf8 .\Mod\autonomous_fcs_computer\deploy_openwt.py --restore
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SRC = HERE / "src"
CLIENT = ROOT / "client"
BACKUP_DIR = ROOT / "work" / "afcs-backups"
BACKUP_MANIFEST = BACKUP_DIR / "backup-manifest.json"

sys.path.insert(0, str(ROOT / "tools"))
import wtvromfs  # noqa: E402
import mod_native_builder as builder  # noqa: E402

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

BLOCKED_PROCESSES = ("aces.exe", "OpenWT.exe", "启动器.exe")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_idle() -> None:
    proc = subprocess.run(
        ["tasklist", "/FO", "CSV", "/NH"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=True,
    )
    text = proc.stdout.decode("utf-8", "replace")
    if "\ufffd" in text:
        text = proc.stdout.decode("gbk", "replace")
    running = []
    lower_names = {p.lower() for p in BLOCKED_PROCESSES}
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
        # Also allow EOF anchor without trailing newline
        if text.endswith(anchor) and text.count(anchor) == 1:
            return text + nl + addition, True
        raise RuntimeError(f"{label}: 锚点匹配数量异常 (期望 1, 实际 {count}): {anchor!r}")
    return text.replace(needle, needle + addition + nl, 1), True


def replace_once(text: str, old: str, new: str, label: str) -> tuple[str, bool]:
    if new in text:
        return text, False
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"{label}: 替换锚点匹配数量异常 (期望 1, 实际 {count}): {old!r}")
    return text.replace(old, new, 1), True


def patch_battlescene(raw: bytes) -> tuple[bytes, bool]:
    text = raw.decode("utf-8")
    nl = detect_newline(text)
    changed = False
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
    changed = c1 or c2 or c3
    return text.encode("utf-8"), changed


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


def build_and_verify_archive(src_path: Path, updates: dict[bytes, bytes], out_path: Path, zstd_level: int) -> dict:
    archive = wtvromfs.load_archive(src_path)
    if archive.warnings or wtvromfs.checksum_problems(archive):
        raise RuntimeError(f"{src_path.name} 基线校验失败: warnings={archive.warnings}")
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
        raise RuntimeError(f"{src_path.name} 重打包校验失败: warnings={rebuilt.warnings}")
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


def ensure_backups() -> dict:
    if BACKUP_MANIFEST.is_file():
        manifest = json.loads(BACKUP_MANIFEST.read_text(encoding="utf-8"))
        for name, info in manifest["files"].items():
            orig = BACKUP_DIR / f"{name}.orig"
            if not orig.is_file():
                raise RuntimeError(f"备份文件缺失: {orig}")
            actual = sha256_file(orig)
            if actual != info["sha256"]:
                raise RuntimeError(f"备份文件哈希不符: {orig} ({actual} != {info['sha256']})")
        return manifest

    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    manifest = {"files": {}}
    for name in (GUI_NAME, GAME_NAME):
        src = CLIENT / name
        dst = BACKUP_DIR / f"{name}.orig"
        shutil.copy2(src, dst)
        src_sha = sha256_file(src)
        dst_sha = sha256_file(dst)
        if src_sha != dst_sha:
            raise RuntimeError(f"备份复制校验失败: {name}")
        manifest["files"][name] = {"sha256": src_sha, "size": dst.stat().st_size}
    tmp = BACKUP_MANIFEST.with_suffix(".tmp")
    tmp.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, BACKUP_MANIFEST)
    return manifest


def restore() -> int:
    check_idle()
    if not BACKUP_MANIFEST.is_file():
        raise RuntimeError(f"未找到备份清单: {BACKUP_MANIFEST}")
    manifest = json.loads(BACKUP_MANIFEST.read_text(encoding="utf-8"))
    restored = {}
    for name, info in manifest["files"].items():
        orig = BACKUP_DIR / f"{name}.orig"
        if not orig.is_file():
            raise RuntimeError(f"备份文件缺失: {orig}")
        orig_sha = sha256_file(orig)
        if orig_sha != info["sha256"]:
            raise RuntimeError(f"备份文件校验失败: {orig}")
        target = CLIENT / name
        tmp = CLIENT / f".{name}.restore.{os.getpid()}.tmp"
        shutil.copy2(orig, tmp)
        if sha256_file(tmp) != info["sha256"]:
            tmp.unlink(missing_ok=True)
            raise RuntimeError(f"还原临时文件校验失败: {name}")
        os.replace(tmp, target)
        restored[name] = sha256_file(target)
    print(json.dumps({"mode": "restore", "ok": True, "restored": restored}, ensure_ascii=False, indent=2))
    return 0


def apply(dry_run: bool) -> int:
    if not dry_run:
        check_idle()

    gui_path = CLIENT / GUI_NAME
    game_path = CLIENT / GAME_NAME

    # Prepare GUI updates (6 module files + 3 hook patches)
    gui_archive = wtvromfs.load_archive(gui_path)
    gui_table = builder.members(gui_archive)
    gui_updates: dict[bytes, bytes] = {}
    for member, src_name in GUI_FILES.items():
        src_file = SRC / src_name
        if not src_file.is_file():
            raise RuntimeError(f"缺少源文件: {src_file}")
        gui_updates[member] = src_file.read_bytes()
    hooks_changed = {}
    for member, patcher in HOOK_PATCHERS.items():
        if member not in gui_table:
            raise RuntimeError(f"OpenWT gui.vromfs.bin 缺少钩子目标文件: {member.decode()}")
        patched, ch = patcher(gui_table[member])
        gui_updates[member] = patched
        hooks_changed[member.decode()] = ch
    del gui_archive, gui_table

    # Prepare GAME updates (2 ECS files)
    game_updates: dict[bytes, bytes] = {}
    for member, src_name in GAME_FILES.items():
        src_file = SRC / src_name
        if not src_file.is_file():
            raise RuntimeError(f"缺少源文件: {src_file}")
        game_updates[member] = src_file.read_bytes()

    if dry_run:
        with tempfile.TemporaryDirectory(prefix="openwt_afcs_dry_") as tmpdir:
            tmp = Path(tmpdir)
            gui_info = build_and_verify_archive(gui_path, gui_updates, tmp / GUI_NAME, zstd_level=3)
            game_info = build_and_verify_archive(game_path, game_updates, tmp / GAME_NAME, zstd_level=12)
        print(json.dumps({
            "mode": "dry-run",
            "ok": True,
            "hooksChanged": hooks_changed,
            "archives": [gui_info, game_info],
        }, ensure_ascii=False, indent=2))
        return 0

    ensure_backups()
    tmp_gui = CLIENT / f".{GUI_NAME}.afcs.{os.getpid()}.tmp"
    tmp_game = CLIENT / f".{GAME_NAME}.afcs.{os.getpid()}.tmp"
    try:
        gui_info = build_and_verify_archive(gui_path, gui_updates, tmp_gui, zstd_level=3)
        game_info = build_and_verify_archive(game_path, game_updates, tmp_game, zstd_level=12)
        os.replace(tmp_gui, gui_path)
        os.replace(tmp_game, game_path)
    except BaseException:
        tmp_gui.unlink(missing_ok=True)
        tmp_game.unlink(missing_ok=True)
        raise

    print(json.dumps({
        "mode": "apply",
        "ok": True,
        "backupDir": str(BACKUP_DIR),
        "hooksChanged": hooks_changed,
        "archives": [gui_info, game_info],
    }, ensure_ascii=False, indent=2))
    return 0


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(description=__doc__)
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--dry-run", action="store_true", help="验证并重打包到临时目录，不改动游戏文件")
    group.add_argument("--restore", action="store_true", help="从备份还原原版 gui/game.vromfs.bin")
    args = ap.parse_args()
    return restore() if args.restore else apply(args.dry_run)


if __name__ == "__main__":
    raise SystemExit(main())
