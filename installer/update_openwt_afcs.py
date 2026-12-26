# -*- coding: utf-8 -*-
r"""GitHub Releases online auto-updater for OpenWT 2.63 AEGIS AFCS.

Uses ONLY Python standard library so it runs directly on OpenWT's bundled
runtime\python\python.exe with zero third-party dependencies.

Features:
- China-friendly multi-mirror & jsDelivr CDN concurrent probing
- Anti-stale-CDN manifest selection (fresh authoritative sources preferred)
- Automatic local proxy fallback (handles stale Clash/v2ray system proxies)
- Concurrent SHA256SUMS.txt benchmark & cross-verification against latest.json
- Streaming ZIP download with magic-byte check, size check, SHA-256 check,
  and automatic fallback across mirrors
- Pre-flight game process check before downloading

Usage:
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录>
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录> --check-only
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --list-mirrors
    .\runtime\python\python.exe -B -X utf8 update_openwt_afcs.py --root <OpenWT目录> --force --dry-run
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import queue
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

DEFAULT_REPO = "joahpass/OpenWT-AEGIS-AFCS"
MOD_ID = "autonomous_fcs_computer"
USER_AGENT = "OpenWT-AEGIS-AFCS-Updater/4.1"
CHECKSUM_ASSET = "SHA256SUMS.txt"
DEFAULT_PROBE_TIMEOUT = 8.0
DEFAULT_DOWNLOAD_TIMEOUT = 25.0
MAX_MANIFEST_BYTES = 128 * 1024
MAX_SUMS_BYTES = 8 * 1024

BUILTIN_MIRRORS: tuple[tuple[str, str], ...] = (
    ("gh-proxy.org", "https://gh-proxy.org/"),
    ("gh-proxy.com", "https://gh-proxy.com/"),
    ("ghproxy.net", "https://ghproxy.net/"),
    ("ghfast.top", "https://ghfast.top/"),
    ("edgeone.gh-proxy.com", "https://edgeone.gh-proxy.com/"),
)

JSDELIVR_CDNS: tuple[tuple[str, str], ...] = (
    ("jsdelivr-cdn", "https://cdn.jsdelivr.net/gh/{repo}@main/{path}"),
    ("jsdelivr-gcore", "https://gcore.jsdelivr.net/gh/{repo}@main/{path}"),
    ("jsdelivr-fastly", "https://fastly.jsdelivr.net/gh/{repo}@main/{path}"),
)

BLOCKED_PROCESSES = (
    "aces.exe",
    "OpenWT.exe",
    "启动器.exe",
    "LocalAccountBridge.exe",
)

HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
SAFE_ASSET_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$")


def parse_version(ver: str) -> tuple[int, ...]:
    cleaned = ver.strip().lstrip("vV")
    nums = [int(x) for x in re.findall(r"\d+", cleaned)]
    return tuple(nums) if nums else (0,)


def normalize_version_tuple(ver: str, width: int) -> tuple[int, ...]:
    nums = list(parse_version(ver))
    nums.extend([0] * max(0, width - len(nums)))
    return tuple(nums[:width])


def compare_versions(a: str, b: str) -> int:
    va = parse_version(a)
    vb = parse_version(b)
    n = max(len(va), len(vb))
    na = normalize_version_tuple(a, n)
    nb = normalize_version_tuple(b, n)
    return (na > nb) - (na < nb)


def is_newer(remote_ver: str, local_ver: str) -> bool:
    return compare_versions(remote_ver, local_ver) > 0


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def format_size(num: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if num < 1024.0 or unit == "GB":
            if unit == "B":
                return f"{int(num)}{unit}"
            return f"{num:.1f}{unit}"
        num /= 1024.0
    return f"{num:.1f}GB"


def is_safe_asset_name(name: str) -> bool:
    if not name or "/" in name or "\\" in name or ".." in name:
        return False
    return bool(SAFE_ASSET_RE.fullmatch(name))


def normalize_mirror_prefix(raw: str) -> str:
    text = str(raw or "").strip()
    if not text or any(ch.isspace() or ord(ch) < 32 for ch in text):
        return ""
    if not text.lower().startswith("https://"):
        return ""
    parsed = urllib.parse.urlsplit(text)
    if (
        parsed.scheme.lower() != "https"
        or not parsed.hostname
        or parsed.query
        or parsed.fragment
        or parsed.username is not None
        or parsed.password is not None
    ):
        return ""
    if not text.endswith("/"):
        text += "/"
    return text


def mirror_display_name(prefix: str) -> str:
    parsed = urllib.parse.urlsplit(prefix)
    return parsed.netloc or prefix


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


def _run_daemon_tasks(tasks: list[tuple[str, object]], timeout_budget: float, on_result) -> None:
    """Runs callables in daemon threads so stalled sockets never block interpreter exit."""
    if not tasks:
        return
    q: queue.Queue = queue.Queue()
    for key, fn in tasks:
        def _worker(k=key, f=fn) -> None:
            try:
                q.put((k, True, f()))
            except Exception as exc:
                q.put((k, False, exc))
        threading.Thread(target=_worker, daemon=True).start()

    remaining = len(tasks)
    deadline = time.monotonic() + max(0.5, timeout_budget)
    while remaining > 0:
        wait_left = deadline - time.monotonic()
        if wait_left <= 0:
            break
        try:
            key, ok, payload = q.get(timeout=wait_left)
        except queue.Empty:
            break
        remaining -= 1
        new_deadline = on_result(key, ok, payload)
        if new_deadline is not None:
            deadline = min(deadline, new_deadline)


def read_local_version(root: Path | None) -> tuple[str, str, bool]:
    """Returns (version, repo, installed_in_root).
    When root is provided, installed version is read ONLY from root/Mod/<MOD_ID>
    so an uninstalled target game is never mistaken for the unpacked zip's version.
    """
    here = Path(__file__).resolve().parent
    if root is not None:
        mod_candidates = [
            root / "Mod" / MOD_ID / "version.json",
            root / "Mod" / MOD_ID / "mod.json",
        ]
        ver = ""
        repo = ""
        for p in mod_candidates:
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
        if not repo:
            for p in (here / "version.json", here.parent / "version.json"):
                if not p.is_file():
                    continue
                try:
                    doc = json.loads(p.read_text(encoding="utf-8-sig"))
                    if isinstance(doc, dict) and isinstance(doc.get("repo"), str) and doc["repo"].strip():
                        repo = doc["repo"].strip()
                        break
                except Exception:
                    continue
        return (ver or "0.0.0", repo or DEFAULT_REPO, bool(ver))

    candidates = [
        here / "version.json",
        here.parent / "version.json",
        here / "mod.json",
        here.parent / "mods" / MOD_ID / "mod.json",
    ]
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
    return (ver or "0.0.0", repo or DEFAULT_REPO, bool(ver))


class OpenerBundle:
    """Manages primary (system or explicit proxy) and optional direct fallback opener."""

    def __init__(self, proxy_url: str = "", no_proxy: bool = False) -> None:
        self.explicit_proxy = proxy_url.strip()
        self.no_proxy = bool(no_proxy)
        self.direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        self.has_system_proxy = False

        if self.explicit_proxy:
            if not re.match(r"^https?://", self.explicit_proxy, re.IGNORECASE):
                raise RuntimeError(f"无效的代理地址（需以 http:// 或 https:// 开头）：{self.explicit_proxy}")
            self.primary = urllib.request.build_opener(
                urllib.request.ProxyHandler({
                    "http": self.explicit_proxy,
                    "https": self.explicit_proxy,
                })
            )
            self.fallback: urllib.request.OpenerDirector | None = None
        elif self.no_proxy:
            self.primary = self.direct
            self.fallback = None
        else:
            proxies = urllib.request.getproxies()
            self.has_system_proxy = any(k.lower() in ("http", "https", "all") for k in proxies)
            self.primary = urllib.request.build_opener()
            self.fallback = self.direct if self.has_system_proxy else None

    @staticmethod
    def _looks_like_proxy_error(exc: BaseException) -> bool:
        if isinstance(exc, urllib.error.HTTPError):
            return exc.code == 407
        reason = getattr(exc, "reason", exc)
        if isinstance(reason, ConnectionRefusedError):
            return True
        winerr = getattr(reason, "winerror", None)
        if winerr in (10061, 10054):
            return True
        msg = str(reason).lower()
        return (
            "proxy" in msg
            or "10061" in msg
            or "actively refused" in msg
            or "connection refused" in msg
        )

    def open(self, url: str, headers: dict[str, str], timeout: float):
        # Always construct a fresh Request so fallback never inherits mutated proxy state
        req = urllib.request.Request(url, headers=dict(headers))
        try:
            return self.primary.open(req, timeout=timeout)
        except Exception as exc:
            if self.fallback is not None and self._looks_like_proxy_error(exc):
                fresh_req = urllib.request.Request(url, headers=dict(headers))
                return self.fallback.open(fresh_req, timeout=timeout)
            raise


def short_error(exc: BaseException) -> str:
    if isinstance(exc, urllib.error.HTTPError):
        return f"HTTP {exc.code} {exc.reason}"
    if isinstance(exc, (TimeoutError, socket.timeout)):
        return "超时"
    reason = getattr(exc, "reason", None)
    if reason is not None:
        return f"{type(exc).__name__}: {str(reason)[:70]}"
    return f"{type(exc).__name__}: {str(exc)[:70]}"


def http_get_bytes(
    openers: OpenerBundle,
    url: str,
    timeout: float,
    max_bytes: int,
    accept: str | None = None,
) -> bytes:
    headers = {
        "User-Agent": USER_AGENT,
        "Cache-Control": "no-cache",
    }
    if accept:
        headers["Accept"] = accept
    with openers.open(url, headers=headers, timeout=timeout) as resp:
        data = resp.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise RuntimeError(f"响应体积超出限制 ({max_bytes} bytes)")
    return data


def _extract_valid_mirrors(raw_mirrors: object) -> list[str]:
    if not isinstance(raw_mirrors, list):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for item in raw_mirrors:
        if not isinstance(item, str):
            continue
        norm = normalize_mirror_prefix(item)
        if norm and norm.lower() not in seen:
            seen.add(norm.lower())
            out.append(norm)
    return out


def parse_manifest_doc(doc: object, expected_repo: str, source_name: str, kind: str, mirror_prefix: str = "") -> dict:
    if not isinstance(doc, dict):
        raise ValueError("manifest 不是 JSON 对象")
    doc_repo = doc.get("repo")
    if doc_repo is not None:
        if not isinstance(doc_repo, str) or doc_repo.strip().lower() != expected_repo.lower():
            raise ValueError(f"仓库不匹配: {doc_repo!r}")
    tag = str(doc.get("tag") or "").strip()
    version = str(doc.get("version") or "").strip()
    if not version and tag:
        version = tag.lstrip("vV")
    if not tag and version:
        tag = version if version.startswith(("v", "V")) else f"v{version}"
    if not tag or not version or not re.search(r"\d", version):
        raise ValueError("缺少有效版本号或 tag")
    asset_name = str(doc.get("asset_name") or f"OpenWT_AEGIS_AFCS_{tag}.zip").strip()
    if not is_safe_asset_name(asset_name):
        raise ValueError(f"不安全的 asset_name: {asset_name!r}")
    checksum_asset = str(doc.get("checksum_asset") or CHECKSUM_ASSET).strip()
    if not checksum_asset or "/" in checksum_asset or "\\" in checksum_asset or ".." in checksum_asset:
        checksum_asset = CHECKSUM_ASSET

    sha256_val = ""
    raw_sha = doc.get("sha256")
    if isinstance(raw_sha, str) and raw_sha.strip():
        cand = raw_sha.strip().lower()
        if not HEX64_RE.fullmatch(cand):
            raise ValueError("sha256 格式无效")
        sha256_val = cand

    asset_size = 0
    raw_size = doc.get("asset_size")
    if raw_size is not None:
        if isinstance(raw_size, bool) or not isinstance(raw_size, int) or raw_size <= 0:
            raise ValueError("asset_size 无效")
        asset_size = raw_size

    mirrors = _extract_valid_mirrors(doc.get("mirrors"))
    return {
        "source": source_name,
        "kind": kind,
        "mirror_prefix": mirror_prefix,
        "repo": expected_repo,
        "tag": tag,
        "version": version,
        "notes": str(doc.get("notes") or "").strip(),
        "asset_name": asset_name,
        "checksum_asset": checksum_asset,
        "sha256": sha256_val,
        "asset_size": asset_size,
        "mirrors": mirrors,
        "html_url": f"https://github.com/{expected_repo}/releases/tag/{tag}",
    }


def parse_github_api_release(doc: object, expected_repo: str) -> dict:
    if not isinstance(doc, dict):
        raise ValueError("GitHub API 返回格式无效")
    tag = str(doc.get("tag_name") or "").strip()
    version = tag.lstrip("vV")
    if not tag or not version or not re.search(r"\d", version):
        raise ValueError("GitHub Release 缺少有效 tag_name")
    notes = str(doc.get("body") or "").strip()
    assets = doc.get("assets") or []
    zip_name = ""
    checksum_asset = CHECKSUM_ASSET
    for a in assets:
        if not isinstance(a, dict):
            continue
        aname = str(a.get("name") or "").strip()
        if aname.lower().endswith(".zip") and not zip_name:
            if is_safe_asset_name(aname):
                zip_name = aname
        elif aname.lower() == CHECKSUM_ASSET.lower():
            checksum_asset = aname
    if not zip_name:
        raise ValueError(f"GitHub Release {tag} 缺少有效的 .zip 资源")
    return {
        "source": "github-api",
        "kind": "fresh",
        "mirror_prefix": "",
        "repo": expected_repo,
        "tag": tag,
        "version": version,
        "notes": notes,
        "asset_name": zip_name,
        "checksum_asset": checksum_asset,
        "sha256": "",
        "asset_size": 0,
        "mirrors": [],
        "html_url": str(doc.get("html_url") or f"https://github.com/{expected_repo}/releases/tag/{tag}"),
    }


def build_manifest_candidates(repo: str, mirror_mode: str) -> list[dict]:
    """Builds concurrent manifest probe descriptors."""
    candidates: list[dict] = []
    raw_latest = f"https://raw.githubusercontent.com/{repo}/main/latest.json"
    raw_version = f"https://raw.githubusercontent.com/{repo}/main/version.json"
    api_url = f"https://api.github.com/repos/{repo}/releases/latest"

    mode = (mirror_mode or "auto").strip()
    if mode.lower() == "direct":
        candidates.extend([
            {"name": "github-api", "url": api_url, "kind": "fresh", "parser": "api", "mirror_prefix": ""},
            {"name": "github-raw/latest", "url": raw_latest, "kind": "fresh", "parser": "manifest", "mirror_prefix": ""},
            {"name": "github-raw/version", "url": raw_version, "kind": "fresh", "parser": "manifest", "mirror_prefix": ""},
        ])
        return candidates

    custom_prefix = ""
    if mode.lower() != "auto":
        custom_prefix = normalize_mirror_prefix(mode)
        if not custom_prefix:
            raise RuntimeError(f"无效的 --mirror 参数：{mode}（可选 auto、direct 或 https:// 开头的镜像前缀）")
        cname = mirror_display_name(custom_prefix)
        candidates.append({
            "name": f"{cname}/latest",
            "url": f"{custom_prefix}{raw_latest}",
            "kind": "fresh",
            "parser": "manifest",
            "mirror_prefix": custom_prefix,
        })
        candidates.append({
            "name": f"{cname}/version",
            "url": f"{custom_prefix}{raw_version}",
            "kind": "fresh",
            "parser": "manifest",
            "mirror_prefix": custom_prefix,
        })

    # Fresh authoritative GitHub sources
    candidates.append({"name": "github-api", "url": api_url, "kind": "official", "parser": "api", "mirror_prefix": ""})
    for name, prefix in BUILTIN_MIRRORS:
        if custom_prefix and prefix.lower() == custom_prefix.lower():
            continue
        candidates.append({
            "name": f"{name}/latest",
            "url": f"{prefix}{raw_latest}",
            "kind": "mirror",
            "parser": "manifest",
            "mirror_prefix": prefix,
        })
    candidates.append({"name": "github-raw/latest", "url": raw_latest, "kind": "official", "parser": "manifest", "mirror_prefix": ""})
    for name, prefix in BUILTIN_MIRRORS[:2]:
        if custom_prefix and prefix.lower() == custom_prefix.lower():
            continue
        candidates.append({
            "name": f"{name}/version",
            "url": f"{prefix}{raw_version}",
            "kind": "mirror",
            "parser": "manifest",
            "mirror_prefix": prefix,
        })
    candidates.append({"name": "github-raw/version", "url": raw_version, "kind": "official", "parser": "manifest", "mirror_prefix": ""})

    # China-friendly jsDelivr CDN sources
    for name, tpl in JSDELIVR_CDNS:
        candidates.append({
            "name": f"{name}/latest",
            "url": tpl.format(repo=repo, path="latest.json"),
            "kind": "cdn",
            "parser": "manifest",
            "mirror_prefix": "",
        })
    candidates.append({
        "name": f"{JSDELIVR_CDNS[0][0]}/version",
        "url": JSDELIVR_CDNS[0][1].format(repo=repo, path="version.json"),
        "kind": "cdn",
        "parser": "manifest",
        "mirror_prefix": "",
    })
    return candidates


def _probe_manifest_one(openers: OpenerBundle, cand: dict, repo: str, timeout: float) -> dict:
    t0 = time.perf_counter()
    accept = "application/vnd.github+json" if cand["parser"] == "api" else "application/json"
    raw = http_get_bytes(openers, cand["url"], timeout=timeout, max_bytes=MAX_MANIFEST_BYTES, accept=accept)
    doc = json.loads(raw.decode("utf-8-sig"))
    if cand["parser"] == "api":
        info = parse_github_api_release(doc, repo)
    else:
        info = parse_manifest_doc(doc, repo, cand["name"], cand["kind"], cand["mirror_prefix"])
    info["latency_ms"] = (time.perf_counter() - t0) * 1000.0
    info["url"] = cand["url"]
    return info


def _kind_priority(kind: str) -> int:
    if kind == "official":
        return 3
    if kind in ("fresh", "mirror"):
        return 2
    return 1


def _pick_best_manifest(results: list[dict]) -> dict:
    max_w = max(len(parse_version(r["version"])) for r in results)

    def rank(item: dict) -> tuple:
        return (
            normalize_version_tuple(item["version"], max_w),
            1 if item.get("sha256") else 0,
            _kind_priority(str(item.get("kind") or "")),
            -float(item.get("latency_ms") or 999999.0),
        )

    return max(results, key=rank)


def fetch_latest_release(
    openers: OpenerBundle,
    repo: str,
    mirror_mode: str,
    probe_timeout: float,
    local_ver: str = "0.0.0",
) -> dict:
    candidates = build_manifest_candidates(repo, mirror_mode)
    results: list[dict] = []
    errors: list[str] = []
    seen_official = False
    seen_mirror_newer = False
    seen_any = False

    def on_result(cand: dict, ok: bool, payload: object) -> float | None:
        nonlocal seen_official, seen_mirror_newer, seen_any
        if not ok:
            errors.append(f"{cand['name']}: {short_error(payload)}")  # type: ignore[arg-type]
            return None
        info = payload  # type: ignore[assignment]
        results.append(info)
        kind = str(info.get("kind") or "")
        is_higher = is_newer(str(info.get("version") or "0"), local_ver)
        now = time.monotonic()
        if kind == "official" and not seen_official:
            seen_official = True
            return now + 0.35
        if kind in ("mirror", "fresh") and is_higher and not seen_mirror_newer:
            seen_mirror_newer = True
            return now + 0.6
        if not seen_any:
            seen_any = True
            # Give official GitHub sources extra time so stale proxy/CDN caches don't hide a new release
            return now + (1.8 if kind in ("mirror", "fresh") else 2.5)
        return None

    tasks = [
        (c, lambda cand=c: _probe_manifest_one(openers, cand, repo, probe_timeout))
        for c in candidates
    ]
    _run_daemon_tasks(tasks, timeout_budget=probe_timeout + 1.5, on_result=on_result)

    if not results:
        sample = "; ".join(errors[:5])
        raise RuntimeError(f"所有版本源均无法连接（共 {len(errors)} 个失败）：{sample}")

    best = _pick_best_manifest(results)
    # Merge verified dynamic mirrors from results matching the winning version
    merged_mirrors: list[str] = []
    seen_m: set[str] = set()
    for item in [best, *results]:
        if compare_versions(item["version"], best["version"]) != 0:
            continue
        if not best.get("sha256") and item.get("sha256"):
            best["sha256"] = item["sha256"]
        if not best.get("asset_size") and item.get("asset_size"):
            best["asset_size"] = item["asset_size"]
        if not best.get("notes") and item.get("notes"):
            best["notes"] = item["notes"]
        for m in item.get("mirrors") or []:
            if m.lower() not in seen_m:
                seen_m.add(m.lower())
                merged_mirrors.append(m)
    best["mirrors"] = merged_mirrors
    return best


def build_release_channels(
    mirror_mode: str,
    manifest_mirrors: list[str],
    preferred_prefix: str = "",
) -> list[tuple[str, str]]:
    """Returns ordered list of (display_name, prefix). Empty prefix means direct GitHub."""
    mode = (mirror_mode or "auto").strip()
    if mode.lower() == "direct":
        return [("github-direct", "")]

    channels: list[tuple[str, str]] = []
    seen: set[str] = set()

    def add(name: str, prefix: str) -> None:
        key = prefix.lower()
        if key in seen:
            return
        seen.add(key)
        channels.append((name, prefix))

    if mode.lower() != "auto":
        custom_prefix = normalize_mirror_prefix(mode)
        if custom_prefix:
            add(mirror_display_name(custom_prefix), custom_prefix)

    if preferred_prefix:
        norm = normalize_mirror_prefix(preferred_prefix)
        if norm:
            add(mirror_display_name(norm), norm)

    for mp in manifest_mirrors:
        norm = normalize_mirror_prefix(mp)
        if norm:
            add(mirror_display_name(norm), norm)

    for name, prefix in BUILTIN_MIRRORS:
        add(name, prefix)

    add("github-direct", "")
    return channels


def parse_expected_sha256(sums_text: str, asset_name: str) -> str:
    if len(sums_text) > MAX_SUMS_BYTES:
        return ""
    lowered_head = sums_text.lstrip()[:64].lower()
    if lowered_head.startswith(("<!doctype", "<html", "<?xml")):
        return ""
    target_low = asset_name.lower()
    for line in sums_text.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest, fname = parts[0].strip().lower(), parts[1].strip().lstrip("*").strip()
        if fname.lower() == target_low and HEX64_RE.fullmatch(digest):
            return digest
    return ""


def _probe_sums_one(
    openers: OpenerBundle,
    name: str,
    prefix: str,
    raw_sums_url: str,
    asset_name: str,
    timeout: float,
) -> tuple[str, str, str, float]:
    url = f"{prefix}{raw_sums_url}" if prefix else raw_sums_url
    t0 = time.perf_counter()
    data = http_get_bytes(openers, url, timeout=timeout, max_bytes=MAX_SUMS_BYTES)
    text = data.decode("utf-8-sig")
    digest = parse_expected_sha256(text, asset_name)
    if not digest:
        raise ValueError("未找到有效 SHA-256 或返回了非校验文本")
    dt = (time.perf_counter() - t0) * 1000.0
    return (name, prefix, digest, dt)


def fetch_checksum_concurrent(
    openers: OpenerBundle,
    channels: list[tuple[str, str]],
    raw_sums_url: str,
    asset_name: str,
    timeout: float,
) -> tuple[str, str, str, float] | None:
    """Races SHA256SUMS.txt across release channels. Returns (name, prefix, sha256, ms) or None."""
    winner: list[tuple[str, str, str, float]] = []

    def on_result(_key, ok: bool, payload: object) -> float | None:
        if ok and not winner:
            winner.append(payload)  # type: ignore[arg-type]
            return time.monotonic()  # stop waiting immediately
        return None

    tasks = [
        (name, lambda n=name, p=prefix: _probe_sums_one(openers, n, p, raw_sums_url, asset_name, timeout))
        for name, prefix in channels
    ]
    _run_daemon_tasks(tasks, timeout_budget=timeout + 1.5, on_result=on_result)
    return winner[0] if winner else None


def download_zip_with_checks(
    openers: OpenerBundle,
    url: str,
    part_path: Path,
    label: str,
    timeout: float,
    expected_size: int,
    expected_sha: str,
) -> str:
    headers = {"User-Agent": USER_AGENT}
    h = hashlib.sha256()
    t0 = time.perf_counter()
    deadline = time.monotonic() + max(45.0, timeout * 2.5)
    done = 0
    last_report = t0
    magic_buf = bytearray()
    magic_checked = False
    max_allowed = expected_size if expected_size > 0 else 64 * 1024 * 1024

    if part_path.exists():
        part_path.unlink()

    with openers.open(url, headers=headers, timeout=timeout) as resp, part_path.open("wb") as out:
        total_hdr = resp.headers.get("Content-Length")
        total = int(total_hdr) if total_hdr and total_hdr.isdigit() else expected_size
        while True:
            if time.monotonic() > deadline:
                raise RuntimeError("单节点下载总耗时超时")
            chunk = resp.read(64 * 1024)
            if not chunk:
                break
            if not magic_checked:
                magic_buf.extend(chunk[: max(0, 4 - len(magic_buf))])
                if len(magic_buf) >= 4:
                    if bytes(magic_buf) != b"PK\x03\x04":
                        raise RuntimeError("返回内容不是有效 ZIP 文件（可能为镜像限流/错误页）")
                    magic_checked = True
            done += len(chunk)
            if done > max_allowed:
                raise RuntimeError(f"下载体积超出限制（最大 {max_allowed} bytes，当前 {done} bytes）")
            out.write(chunk)
            h.update(chunk)
            now = time.perf_counter()
            if now - last_report >= 0.4:
                elapsed = max(0.001, now - t0)
                speed = format_size(done / elapsed) + "/s"
                if total > 0:
                    pct = min(100, int(done * 100 / total))
                    print(f"[下载] {label} {pct}% ({format_size(done)}/{format_size(total)}, {speed})", flush=True)
                else:
                    print(f"[下载] {label} {format_size(done)} ({speed})", flush=True)
                last_report = now

    if not magic_checked or bytes(magic_buf) != b"PK\x03\x04":
        raise RuntimeError("下载内容为空或不是有效 ZIP 文件")

    elapsed = max(0.001, time.perf_counter() - t0)
    speed = format_size(done / elapsed) + "/s"
    if expected_size > 0 and done != expected_size:
        raise RuntimeError(f"文件大小不符（期望 {expected_size} bytes，实际 {done} bytes）")

    actual_sha = h.hexdigest()
    if actual_sha != expected_sha:
        raise RuntimeError(f"SHA-256 校验不匹配（期望 {expected_sha[:12]}...，实际 {actual_sha[:12]}...）")

    print(f"[下载] {label} 100% ({format_size(done)}, {speed})", flush=True)
    return actual_sha


def list_mirrors(openers: OpenerBundle, repo: str, mirror_mode: str, probe_timeout: float) -> int:
    print(f"[诊断] 仓库：https://github.com/{repo}")
    if openers.explicit_proxy:
        print(f"[诊断] 代理：手动指定 {openers.explicit_proxy}")
    elif openers.no_proxy:
        print("[诊断] 代理：已禁用 (--no-proxy)")
    elif openers.has_system_proxy:
        print("[诊断] 代理：检测到系统代理（若本地代理不可用将自动回退直连）")
    else:
        print("[诊断] 代理：直连")

    manifest_cands = build_manifest_candidates(repo, mirror_mode)
    print(f"\n=== 版本清单通道探测（timeout={probe_timeout:.0f}s）===")
    manifest_rows: list[tuple[bool, float, str, str]] = []
    manifest_results: list[dict] = []

    def on_manifest(cand: dict, ok: bool, payload: object) -> float | None:
        if ok:
            info = payload  # type: ignore[assignment]
            manifest_results.append(info)
            lat = float(info["latency_ms"])
            detail = f"version={info['version']} ({info['kind']})"
            if info.get("sha256"):
                detail += " sha256=OK"
            manifest_rows.append((True, lat, cand["name"], detail))
        else:
            manifest_rows.append((False, 99999.0, cand["name"], short_error(payload)))  # type: ignore[arg-type]
        return None

    m_tasks = [
        (c, lambda cand=c: _probe_manifest_one(openers, cand, repo, probe_timeout))
        for c in manifest_cands
    ]
    _run_daemon_tasks(m_tasks, timeout_budget=probe_timeout + 1.5, on_result=on_manifest)
    seen_m_names = {r[2] for r in manifest_rows}
    for c in manifest_cands:
        if c["name"] not in seen_m_names:
            manifest_rows.append((False, 99999.0, c["name"], "整体探测超时"))

    for ok, lat, name, detail in sorted(manifest_rows, key=lambda r: (not r[0], r[1], r[2])):
        status = "OK  " if ok else "FAIL"
        lat_s = f"{lat:6.0f}ms" if ok else "     -  "
        print(f"  {status} {name:28s} {lat_s}  {detail}")

    if not manifest_results:
        print("\n[诊断] 未能获取到有效版本信息，跳过 Release 镜像探测。")
        return 1

    best = _pick_best_manifest(manifest_results)
    manifest_tag = best["tag"]
    manifest_asset = best["asset_name"]
    checksum_asset = best.get("checksum_asset") or CHECKSUM_ASSET
    manifest_mirrors = best.get("mirrors") or []

    channels = build_release_channels(mirror_mode, manifest_mirrors)
    raw_sums_url = f"https://github.com/{repo}/releases/download/{manifest_tag}/{checksum_asset}"
    print(f"\n=== Release 下载镜像探测（{manifest_tag} / {checksum_asset}）===")
    rel_rows: list[tuple[bool, float, str, str]] = []
    rel_ok_count = 0

    def on_rel(name: str, ok: bool, payload: object) -> float | None:
        nonlocal rel_ok_count
        if ok:
            rel_ok_count += 1
            _n, _p, digest, lat = payload  # type: ignore[misc]
            rel_rows.append((True, lat, name, f"sha256={digest[:16]}..."))
        else:
            rel_rows.append((False, 99999.0, name, short_error(payload)))  # type: ignore[arg-type]
        return None

    r_tasks = [
        (name, lambda n=name, p=prefix: _probe_sums_one(openers, n, p, raw_sums_url, manifest_asset, probe_timeout))
        for name, prefix in channels
    ]
    _run_daemon_tasks(r_tasks, timeout_budget=probe_timeout + 1.5, on_result=on_rel)
    seen_r_names = {r[2] for r in rel_rows}
    for name, _prefix in channels:
        if name not in seen_r_names:
            rel_rows.append((False, 99999.0, name, "整体探测超时"))

    for ok, lat, name, detail in sorted(rel_rows, key=lambda r: (not r[0], r[1], r[2])):
        status = "OK  " if ok else "FAIL"
        lat_s = f"{lat:6.0f}ms" if ok else "     -  "
        print(f"  {status} {name:28s} {lat_s}  {detail}")

    return 0 if rel_ok_count > 0 else 1


def safe_extract_zip(zip_path: Path, dst_dir: Path) -> None:
    dst_resolved = dst_dir.resolve()
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            norm_name = info.filename.replace("\\", "/")
            if (
                norm_name.startswith("/")
                or re.match(r"^[A-Za-z]:", norm_name)
                or ".." in Path(norm_name).parts
            ):
                raise RuntimeError(f"压缩包包含不安全路径：{info.filename}")
            # Reject symlinks in zip
            if ((info.external_attr >> 16) & 0o170000) == 0o120000:
                raise RuntimeError(f"压缩包包含不支持的符号链接：{info.filename}")
            target = (dst_resolved / norm_name).resolve()
            if dst_resolved not in target.parents and target != dst_resolved:
                raise RuntimeError(f"压缩包路径越界：{info.filename}")
        zf.extractall(dst_resolved)


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")

    ap = argparse.ArgumentParser(description="OpenWT 2.63 AEGIS AFCS GitHub 联网自动更新工具（支持国内镜像加速）")
    ap.add_argument("--root", default="", help="OpenWT 游戏根目录路径")
    ap.add_argument("--repo", default="", help=f"GitHub 仓库（默认 {DEFAULT_REPO}）")
    ap.add_argument("--check-only", action="store_true", help="仅检查是否有新版本")
    ap.add_argument("--force", action="store_true", help="即使已是最新版本也强制下载重装")
    ap.add_argument("--dry-run", action="store_true", help="下载校验后仅干跑测试，不修改游戏文件")
    ap.add_argument("--mirror", default=os.environ.get("OPENWT_AFCS_MIRROR", "auto"),
                    help="镜像模式：auto（默认，自动多镜像竞速）、direct（仅直连 GitHub）或自定义 https:// 前缀")
    ap.add_argument("--proxy", default=os.environ.get("OPENWT_AFCS_PROXY", ""),
                    help="手动指定 HTTP/HTTPS 代理，如 http://127.0.0.1:7890")
    ap.add_argument("--no-proxy", action="store_true", help="忽略系统代理并强制直连（含镜像）")
    ap.add_argument("--timeout", type=float, default=DEFAULT_PROBE_TIMEOUT,
                    help=f"节点探测超时秒数（默认 {DEFAULT_PROBE_TIMEOUT:.0f}s）")
    ap.add_argument("--list-mirrors", action="store_true", help="探测并列出所有版本源与下载镜像延迟")
    args = ap.parse_args()

    try:
        probe_timeout = max(2.0, min(60.0, float(args.timeout)))
        download_timeout = max(DEFAULT_DOWNLOAD_TIMEOUT, probe_timeout * 2.0)
        root = Path(args.root.strip().strip('"').strip("'")).resolve() if args.root.strip() else None
        local_ver, detected_repo, installed_in_root = read_local_version(root)
        repo = args.repo.strip() or detected_repo or DEFAULT_REPO
        if not REPO_RE.fullmatch(repo):
            raise RuntimeError(f"无效的 GitHub 仓库名：{repo}")

        # --no-proxy takes precedence over OPENWT_AFCS_PROXY environment variable
        effective_proxy = "" if args.no_proxy else args.proxy
        openers = OpenerBundle(proxy_url=effective_proxy, no_proxy=args.no_proxy)

        if args.list_mirrors:
            return list_mirrors(openers, repo, args.mirror, probe_timeout)

        print(f"[更新] 仓库：https://github.com/{repo}")
        if root is not None and not installed_in_root:
            print("[更新] 本地版本：未安装")
        else:
            print(f"[更新] 本地版本：{local_ver}")
        rel = fetch_latest_release(openers, repo, args.mirror, probe_timeout, local_ver=local_ver)
        remote_ver = rel["version"]
        has_update = (root is not None and not installed_in_root) or is_newer(remote_ver, local_ver)
        print(
            f"[更新] 最新版本：{remote_ver} ({rel['tag']})  "
            f"来源：{rel['source']} ({rel['latency_ms']:.0f}ms)"
        )
        if rel["notes"]:
            print(f"[更新说明]\n{rel['notes']}\n")

        if args.check_only:
            print(json.dumps({
                "ok": True,
                "repo": repo,
                "localVersion": local_ver,
                "installed": installed_in_root,
                "latestVersion": remote_ver,
                "tag": rel["tag"],
                "updateAvailable": has_update,
                "assetName": rel["asset_name"],
                "assetSize": rel.get("asset_size") or 0,
                "releaseUrl": rel["html_url"],
                "source": rel["source"],
                "latencyMs": round(float(rel.get("latency_ms") or 0.0), 1),
            }, ensure_ascii=False, indent=2))
            return 0

        if root is None:
            raise RuntimeError("执行更新时必须提供 --root <OpenWT目录>。")

        if not (root / "OpenWT.exe").is_file() and not (root / "manifests" / "client.json").is_file():
            raise RuntimeError(f"目标目录不是有效的 OpenWT 根目录：{root}")

        if not has_update and not args.force:
            print(f"[已是最新] 当前已安装 {local_ver}，无需更新（如需强制重装可加 --force）。")
            return 0

        if not args.dry_run:
            check_idle()

        channels = build_release_channels(
            args.mirror,
            rel.get("mirrors") or [],
            preferred_prefix=rel.get("mirror_prefix") or "",
        )
        base_release_url = f"https://github.com/{repo}/releases/download/{rel['tag']}"
        raw_sums_url = f"{base_release_url}/{rel['checksum_asset']}"
        raw_zip_url = f"{base_release_url}/{rel['asset_name']}"

        manifest_sha = rel.get("sha256") or ""
        expected_size = int(rel.get("asset_size") or 0)

        print(f"[校验] 正在并发测速并获取 {rel['checksum_asset']} ...", flush=True)
        sums_hit = fetch_checksum_concurrent(openers, channels, raw_sums_url, rel["asset_name"], probe_timeout)
        winning_sums_name = ""
        verify_mode = "none"
        if sums_hit is not None:
            winning_sums_name, _wp, sums_sha, sums_ms = sums_hit
            print(f"[校验] 校验文件来源：{winning_sums_name} ({sums_ms:.0f}ms)", flush=True)
            if manifest_sha and manifest_sha != sums_sha:
                raise RuntimeError(
                    f"安全校验失败：latest.json SHA-256 ({manifest_sha[:12]}...) "
                    f"与 {rel['checksum_asset']} ({sums_sha[:12]}...) 不一致！"
                )
            expected_sha = sums_sha
            verify_mode = "双重交叉校验(latest.json+SHA256SUMS)" if manifest_sha else "SHA256SUMS单源校验"
        elif manifest_sha:
            print(
                f"[警告] 所有镜像获取 {rel['checksum_asset']} 失败，改用版本清单中的 SHA-256 继续校验。",
                flush=True,
            )
            expected_sha = manifest_sha
            verify_mode = "latest.json清单单源校验"
        else:
            raise RuntimeError(f"无法从任何镜像获取 {rel['checksum_asset']} 或有效 SHA-256，出于安全考虑已中止更新。")

        # Prioritize the channel that responded fastest for SHA256SUMS.txt
        ordered_channels = list(channels)
        if winning_sums_name:
            ordered_channels.sort(key=lambda item: (0 if item[0] == winning_sums_name else 1))

        with tempfile.TemporaryDirectory(prefix="openwt_afcs_upd_") as tmpdir:
            tmp = Path(tmpdir)
            part_path = tmp / "download.part"
            zip_path = tmp / rel["asset_name"]

            dl_errors: list[str] = []
            actual_sha = ""
            used_channel = ""
            for ch_name, prefix in ordered_channels:
                dl_url = f"{prefix}{raw_zip_url}" if prefix else raw_zip_url
                try:
                    print(f"[下载] 尝试节点：{ch_name} ...", flush=True)
                    actual_sha = download_zip_with_checks(
                        openers=openers,
                        url=dl_url,
                        part_path=part_path,
                        label=ch_name,
                        timeout=download_timeout,
                        expected_size=expected_size,
                        expected_sha=expected_sha,
                    )
                    os.replace(part_path, zip_path)
                    used_channel = ch_name
                    break
                except Exception as exc:
                    part_path.unlink(missing_ok=True)
                    err_s = short_error(exc)
                    dl_errors.append(f"{ch_name}: {err_s}")
                    print(f"[跳过] {ch_name} 下载失败：{err_s}", flush=True)

            if not used_channel:
                raise RuntimeError("所有下载镜像均失败：" + "；".join(dl_errors[:6]))

            print(f"[校验通过] 方式={verify_mode}  节点={used_channel}  SHA-256={actual_sha}", flush=True)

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
