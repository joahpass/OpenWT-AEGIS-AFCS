# -*- coding: utf-8 -*-
r"""GitHub Releases online auto-updater for OpenWT 2.63 AEGIS AFCS.

Uses ONLY Python standard library so it runs directly on OpenWT's bundled
runtime\python\python.exe with zero third-party dependencies.

Usage:
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录>
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录> --check-only
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录> --force --dry-run
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

DEFAULT_REPO = "joahpass/OpenWT-AEGIS-AFCS"
MOD_ID = "autonomous_fcs_computer"
USER_AGENT = "OpenWT-AEGIS-AFCS-Updater/4.0"
CHECKSUM_ASSET = "SHA256SUMS.txt"


def parse_version(ver: str) -> tuple[int, ...]:
    cleaned = ver.strip().lstrip("vV")
    nums = [int(x) for x in re.findall(r"\d+", cleaned)]
    return tuple(nums) if nums else (0,)


def is_newer(remote_ver: str, local_ver: str) -> bool:
    rv = list(parse_version(remote_ver))
    lv = list(parse_version(local_ver))
    n = max(len(rv), len(lv))
    rv.extend([0] * (n - len(rv)))
    lv.extend([0] * (n - len(lv)))
    return tuple(rv) > tuple(lv)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_local_version(root: Path | None) -> tuple[str, str]:
    """Returns (version, repo)."""
    here = Path(__file__).resolve().parent
    candidates: list[Path] = []
    if root is not None:
        candidates.extend([
            root / "Mod" / MOD_ID / "version.json",
            root / "Mod" / MOD_ID / "mod.json",
        ])
    candidates.extend([
        here / "version.json",
        here.parent / "version.json",
        here / "mod.json",
        here.parent / "mods" / MOD_ID / "mod.json",
    ])
    ver = ""
    repo = ""
    for p in candidates:
        if not p.is_file():
            continue
        try:
            doc = json.loads(p.read_text(encoding="utf-8-sig"))
        except Exception:
            continue
        if not isinstance(doc, dict):
            continue
        if not ver and isinstance(doc.get("version"), str) and doc["version"].strip():
            ver = doc["version"].strip()
        if not repo and isinstance(doc.get("repo"), str) and doc["repo"].strip():
            repo = doc["repo"].strip()
        if ver and repo:
            break
    return (ver or "0.0.0", repo or DEFAULT_REPO)


def http_get_bytes(url: str, timeout: int = 25, accept: str | None = None) -> bytes:
    headers = {"User-Agent": USER_AGENT}
    if accept:
        headers["Accept"] = accept
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def download_file(url: str, dest: Path, label: str, timeout: int = 60) -> None:
    headers = {"User-Agent": USER_AGENT}
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp, dest.open("wb") as out:
        total_hdr = resp.headers.get("Content-Length")
        total = int(total_hdr) if total_hdr and total_hdr.isdigit() else 0
        done = 0
        last_pct = -10
        while True:
            chunk = resp.read(256 * 1024)
            if not chunk:
                break
            out.write(chunk)
            done += len(chunk)
            if total > 0:
                pct = int(done * 100 / total)
                if pct >= last_pct + 20 or pct == 100:
                    last_pct = pct
                    print(f"[下载] {label}: {pct}% ({done}/{total} bytes)", flush=True)
        if total == 0:
            print(f"[下载] {label}: {done} bytes", flush=True)


def fetch_latest_release(repo: str) -> dict:
    api_url = f"https://api.github.com/repos/{repo}/releases/latest"
    try:
        raw = http_get_bytes(api_url, timeout=20, accept="application/vnd.github+json")
        rel = json.loads(raw.decode("utf-8"))
        tag = str(rel.get("tag_name") or "").strip()
        version = tag.lstrip("vV")
        notes = str(rel.get("body") or "").strip()
        assets = rel.get("assets") or []
        zip_url = ""
        zip_name = ""
        sums_url = ""
        for a in assets:
            aname = str(a.get("name") or "")
            aurl = str(a.get("browser_download_url") or "")
            if not aurl:
                continue
            if aname.lower().endswith(".zip") and not zip_url:
                zip_name = aname
                zip_url = aurl
            elif aname.lower() == CHECKSUM_ASSET.lower():
                sums_url = aurl
        if not tag or not zip_url:
            raise RuntimeError(f"GitHub Release {tag or '(unknown)'} 缺少可下载的 .zip 资源。")
        return {
            "source": "github_api",
            "repo": repo,
            "tag": tag,
            "version": version,
            "notes": notes,
            "asset_name": zip_name,
            "zip_url": zip_url,
            "checksum_url": sums_url,
            "html_url": str(rel.get("html_url") or f"https://github.com/{repo}/releases/tag/{tag}"),
        }
    except urllib.error.HTTPError as exc:
        if exc.code not in (403, 429):
            raise RuntimeError(f"查询 GitHub 最新版本失败：HTTP {exc.code} {exc.reason}") from exc
        print(f"[提示] GitHub API 限流 (HTTP {exc.code})，改用 raw version.json 回退查询...", flush=True)

    raw_url = f"https://raw.githubusercontent.com/{repo}/main/version.json"
    doc = json.loads(http_get_bytes(raw_url, timeout=20).decode("utf-8-sig"))
    tag = str(doc.get("tag") or f"v{doc['version']}").strip()
    version = str(doc.get("version") or tag.lstrip("vV")).strip()
    asset_name = str(doc.get("asset_name") or f"OpenWT_AEGIS_AFCS_{tag}.zip").strip()
    checksum_name = str(doc.get("checksum_asset") or CHECKSUM_ASSET).strip()
    base = f"https://github.com/{repo}/releases/download/{tag}"
    return {
        "source": "raw_fallback",
        "repo": repo,
        "tag": tag,
        "version": version,
        "notes": str(doc.get("notes") or "").strip(),
        "asset_name": asset_name,
        "zip_url": f"{base}/{asset_name}",
        "checksum_url": f"{base}/{checksum_name}",
        "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
    }


def parse_expected_sha256(sums_text: str, asset_name: str) -> str:
    target_low = asset_name.lower()
    for line in sums_text.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest, fname = parts[0].strip().lower(), parts[1].strip().lstrip("*").strip()
        if fname.lower() == target_low and re.fullmatch(r"[0-9a-f]{64}", digest):
            return digest
    return ""


def safe_extract_zip(zip_path: Path, dst_dir: Path) -> None:
    dst_resolved = dst_dir.resolve()
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            norm_name = info.filename.replace("\\", "/")
            if norm_name.startswith("/") or ".." in Path(norm_name).parts:
                raise RuntimeError(f"压缩包包含不安全路径：{info.filename}")
            target = (dst_resolved / norm_name).resolve()
            if dst_resolved not in target.parents and target != dst_resolved:
                raise RuntimeError(f"压缩包路径越界：{info.filename}")
        zf.extractall(dst_resolved)


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")

    ap = argparse.ArgumentParser(description="OpenWT 2.63 AEGIS AFCS GitHub 联网自动更新工具")
    ap.add_argument("--root", default="", help="OpenWT 游戏根目录路径")
    ap.add_argument("--repo", default="", help=f"GitHub 仓库（默认 {DEFAULT_REPO}）")
    ap.add_argument("--check-only", action="store_true", help="仅检查是否有新版本")
    ap.add_argument("--force", action="store_true", help="即使已是最新版本也强制下载重装")
    ap.add_argument("--dry-run", action="store_true", help="下载校验后仅干跑测试，不修改游戏文件")
    args = ap.parse_args()

    try:
        root = Path(args.root.strip().strip('"').strip("'")).resolve() if args.root.strip() else None
        local_ver, detected_repo = read_local_version(root)
        repo = args.repo.strip() or detected_repo or DEFAULT_REPO

        print(f"[更新] 仓库：https://github.com/{repo}")
        print(f"[更新] 本地版本：{local_ver}")
        rel = fetch_latest_release(repo)
        remote_ver = rel["version"]
        has_update = is_newer(remote_ver, local_ver)
        print(f"[更新] 最新版本：{remote_ver} ({rel['tag']})  来源：{rel['source']}")
        if rel["notes"]:
            print(f"[更新说明]\n{rel['notes']}\n")

        if args.check_only:
            print(json.dumps({
                "ok": True,
                "repo": repo,
                "localVersion": local_ver,
                "latestVersion": remote_ver,
                "tag": rel["tag"],
                "updateAvailable": has_update,
                "assetName": rel["asset_name"],
                "releaseUrl": rel["html_url"],
                "source": rel["source"],
            }, ensure_ascii=False, indent=2))
            return 0

        if root is None:
            raise RuntimeError("执行更新时必须提供 --root <OpenWT目录>。")

        if not has_update and not args.force:
            print(f"[已是最新] 当前已安装 {local_ver}，无需更新（如需强制重装可加 --force）。")
            return 0

        if not (root / "OpenWT.exe").is_file() and not (root / "manifests" / "client.json").is_file():
            raise RuntimeError(f"目标目录不是有效的 OpenWT 根目录：{root}")

        if not rel["checksum_url"]:
            raise RuntimeError(f"Release {rel['tag']} 缺少 {CHECKSUM_ASSET}，出于安全考虑已中止更新。")

        with tempfile.TemporaryDirectory(prefix="openwt_afcs_upd_") as tmpdir:
            tmp = Path(tmpdir)
            sums_path = tmp / CHECKSUM_ASSET
            zip_path = tmp / rel["asset_name"]

            download_file(rel["checksum_url"], sums_path, CHECKSUM_ASSET)
            expected_sha = parse_expected_sha256(sums_path.read_text(encoding="utf-8-sig"), rel["asset_name"])
            if not expected_sha:
                raise RuntimeError(f"{CHECKSUM_ASSET} 中未找到 {rel['asset_name']} 的有效 SHA-256 校验值。")

            download_file(rel["zip_url"], zip_path, rel["asset_name"])
            actual_sha = sha256_file(zip_path)
            if actual_sha != expected_sha:
                raise RuntimeError(f"下载文件 SHA-256 校验失败！期望 {expected_sha}，实际 {actual_sha}")
            print(f"[校验通过] SHA-256: {actual_sha}", flush=True)

            extract_dir = tmp / "extracted"
            extract_dir.mkdir(parents=True, exist_ok=True)
            safe_extract_zip(zip_path, extract_dir)

            installers = list(extract_dir.rglob("installer/install_openwt_afcs.py"))
            if not installers:
                raise RuntimeError("更新包中未找到 installer/install_openwt_afcs.py。")
            new_installer = installers[0]

            action_flag = "--dry-run" if args.dry_run else "--install"
            print(f"[执行] 调用新版安装器 ({action_flag}) ...", flush=True)
            proc = subprocess.run(
                [sys.executable, "-B", "-X", "utf8", str(new_installer), "--root", str(root), action_flag],
                check=False,
            )
            return proc.returncode
    except Exception as exc:
        print(f"[错误] {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
