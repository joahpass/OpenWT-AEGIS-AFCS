# -*- coding: utf-8 -*-
r"""Maintainer helper: bump version, build release ZIP + SHA256SUMS.txt + latest.json,
commit, tag, push, create a GitHub Release, and purge jsDelivr cache.

Usage:
    python .\scripts\publish_release.py --version 4.1.0 --notes "更新说明" --build-only
    python .\scripts\publish_release.py --version 4.1.0 --notes "更新说明"
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.request
import zipfile

PACK_DIR = Path(__file__).resolve().parents[1]
MOD_JSON = PACK_DIR / "mods" / "autonomous_fcs_computer" / "mod.json"
VER_JSON = PACK_DIR / "version.json"
LATEST_JSON = PACK_DIR / "latest.json"
DEFAULT_REPO = "joahpass/OpenWT-AEGIS-AFCS"

DEFAULT_MIRRORS = [
    "https://gh-proxy.org/",
    "https://gh-proxy.com/",
    "https://ghproxy.net/",
    "https://ghfast.top/",
    "https://edgeone.gh-proxy.com/",
]

EXCLUDE_DIRS = {".git", "__pycache__"}
EXCLUDE_FILES = {"user_prefs.json", "SHA256SUMS.txt", "latest.json", ".DS_Store", "Thumbs.db"}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def run(cmd: list[str], cwd: Path) -> None:
    print("+", " ".join(cmd), flush=True)
    subprocess.run(cmd, cwd=str(cwd), check=True)


def build_zip(version: str, out_dir: Path) -> tuple[Path, Path, str, int]:
    tag = f"v{version}"
    asset_name = f"OpenWT_AEGIS_AFCS_{tag}.zip"
    top_name = f"OpenWT_AEGIS_AFCS_{tag}"
    out_dir.mkdir(parents=True, exist_ok=True)
    zip_path = out_dir / asset_name
    tmp_zip = zip_path.with_suffix(".zip.tmp")
    if tmp_zip.exists():
        tmp_zip.unlink()

    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for p in sorted(PACK_DIR.rglob("*")):
            if not p.is_file():
                continue
            rel = p.relative_to(PACK_DIR)
            if any(part in EXCLUDE_DIRS for part in rel.parts):
                continue
            if p.name in EXCLUDE_FILES or p.suffix.lower() in {".zip", ".tmp"}:
                continue
            zf.write(p, f"{top_name}/{rel.as_posix()}")
    os.replace(tmp_zip, zip_path)

    digest = sha256_file(zip_path)
    asset_size = zip_path.stat().st_size
    sums_path = out_dir / "SHA256SUMS.txt"
    sums_path.write_text(f"{digest}  {asset_name}\n", encoding="utf-8")
    return zip_path, sums_path, digest, asset_size


def purge_jsdelivr(repo: str) -> None:
    for fname in ("latest.json", "version.json"):
        url = f"https://purge.jsdelivr.net/gh/{repo}@main/{fname}"
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "OpenWT-AEGIS-AFCS-Publisher/4.1"})
            with urllib.request.urlopen(req, timeout=10) as resp:
                print(f"[CDN] purge {fname}: HTTP {resp.status}", flush=True)
        except Exception as exc:
            print(f"[CDN] purge {fname} skipped: {exc}", flush=True)


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(description="Build & publish a new GitHub Release for OpenWT AEGIS AFCS")
    ap.add_argument("--version", required=True, help="Semver without v prefix, e.g. 4.1.0")
    ap.add_argument("--notes", required=True, help="Release notes text")
    ap.add_argument("--repo", default=DEFAULT_REPO, help=f"GitHub repo (default {DEFAULT_REPO})")
    ap.add_argument("--out-dir", default=str(PACK_DIR.parent / "release_out"), help="Output directory for zip + checksum")
    ap.add_argument("--build-only", action="store_true", help="仅本地构建 ZIP、SHA256SUMS.txt 与 latest.json，不执行 git/gh 发布")
    args = ap.parse_args()

    ver = args.version.strip().lstrip("vV")
    if not re.fullmatch(r"\d+\.\d+\.\d+", ver):
        raise RuntimeError(f"版本号必须符合 X.Y.Z 格式，当前输入：{args.version!r}")
    tag = f"v{ver}"
    asset_name = f"OpenWT_AEGIS_AFCS_{tag}.zip"
    out_dir = Path(args.out_dir).resolve()

    mod_doc = json.loads(MOD_JSON.read_text(encoding="utf-8-sig"))
    mod_doc["version"] = ver
    MOD_JSON.write_text(json.dumps(mod_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    # version.json stays inside the ZIP (no zip sha256 to avoid circular hashing)
    ver_doc = {
        "mod_id": "autonomous_fcs_computer",
        "version": ver,
        "tag": tag,
        "repo": args.repo,
        "asset_name": asset_name,
        "checksum_asset": "SHA256SUMS.txt",
        "notes": args.notes,
    }
    VER_JSON.write_text(json.dumps(ver_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    zip_path, sums_path, digest, asset_size = build_zip(ver, out_dir)

    # latest.json is excluded from the ZIP so it can safely embed the exact ZIP sha256 & size
    latest_doc = {
        "mod_id": "autonomous_fcs_computer",
        "version": ver,
        "tag": tag,
        "repo": args.repo,
        "asset_name": asset_name,
        "asset_size": asset_size,
        "sha256": digest,
        "checksum_asset": "SHA256SUMS.txt",
        "mirrors": DEFAULT_MIRRORS,
        "notes": args.notes,
    }
    LATEST_JSON.write_text(json.dumps(latest_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"Built : {zip_path} ({asset_size} bytes)")
    print(f"SHA256: {digest}")
    print(f"Sums  : {sums_path}")
    print(f"Latest: {LATEST_JSON}")

    if args.build_only:
        print("[build-only] 跳过 git 提交、推送与 GitHub Release 创建。")
        return 0

    # Push tag & publish Release assets FIRST so main/latest.json never advertises an unuploaded asset
    run(["git", "add", "-A"], PACK_DIR)
    run(["git", "commit", "-m", f"Release {tag}: {args.notes}"], PACK_DIR)
    run(["git", "tag", tag], PACK_DIR)
    run(["git", "push", "origin", tag], PACK_DIR)
    run([
        "gh", "release", "create", tag,
        str(zip_path), str(sums_path),
        "--repo", args.repo,
        "--title", f"AEGIS 全自动火控电脑 {tag}",
        "--notes", args.notes,
    ], PACK_DIR)
    run(["git", "push", "origin", "main"], PACK_DIR)
    purge_jsdelivr(args.repo)
    print(f"Published: https://github.com/{args.repo}/releases/tag/{tag}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
