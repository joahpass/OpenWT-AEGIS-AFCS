"""Crawl real projectile & rocket drag/ballistic data directly from client/aces.vromfs.bin.

Usage:
    D:\\WT\\runtime\\python\\python.exe crawl_ballistics.py
    D:\\WT\\runtime\\python\\python.exe crawl_ballistics.py --update-controller
"""
from __future__ import annotations

import argparse
import io
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ACES_VROM = ROOT / "client" / "aces.vromfs.bin"
CONTROLLER_NUT = HERE / "src" / "afcs_controller.nut"
CACHE_JSON = HERE / "crawled_ballistics.json"

MARKER_START = "// <CRAWLED_BALLISTICS_START>"
MARKER_END = "// <CRAWLED_BALLISTICS_END>"


def _load_decoders():
    sys.path.insert(0, str(ROOT / "tools"))
    import extract_resources  # noqa: F401 - ensures blk-tool, construct, zstandard on sys.path
    import blk.binary.constructor as bc
    import zstandard as zstd

    sys.path.insert(0, str(ROOT / "Mod" / "luna_263_bugfixes"))
    from apply_client_patches import Archive

    arc = Archive(ACES_VROM)
    nm_raw = arc.items["nm"]
    dict_key = next(k for k in arc.items if k.endswith(".dict"))
    dict_raw = arc.items[dict_key]
    plain_dctx = zstd.ZstdDecompressor()
    dict_dctx = zstd.ZstdDecompressor(dict_data=zstd.ZstdCompressionDict(dict_raw))
    names = bc.compose_names(io.BytesIO(nm_raw), plain_dctx).names

    def decode_blk(path: str):
        raw = arc.items[path]
        tag = raw[0]
        if tag == bc.BlkType.SLIM_ZST_DICT:
            return bc.compose_slim_zst_dict(names, io.BytesIO(raw), dict_dctx)
        if tag == bc.BlkType.SLIM:
            return bc.compose_slim(names, io.BytesIO(raw))
        if tag == bc.BlkType.FAT:
            return bc.compose_fat(io.BytesIO(raw))
        return None

    return arc, decode_blk


def _iter_entries(section):
    for k, v in section.items():
        if isinstance(v, list):
            for it in v:
                yield str(k), it
        else:
            yield str(k), v


def _to_float(val, default: float = 0.0) -> float:
    if val is None:
        return default
    try:
        return float(val)
    except (TypeError, ValueError):
        return default


def _to_str(val, default: str = "") -> str:
    if val is None:
        return default
    return str(val).strip()


def _fmt_num(x: float, ndigits: int = 5) -> str:
    r = round(float(x), ndigits)
    if r == 0.0:
        return "0"
    s = f"{r:.{ndigits}f}".rstrip("0").rstrip(".")
    return "0" if s in ("", "-0") else s


def _sq_key(s: str) -> str:
    escaped = s.replace("\\", "\\\\").replace('"', '\\"')
    return f'["{escaped}"]'


def crawl() -> dict:
    arc, decode_blk = _load_decoders()

    type_cx_samples: dict[str, list[float]] = defaultdict(list)
    shell_cx_votes: dict[str, list[float]] = defaultdict(list)
    shell_bcal_votes: dict[str, list[float]] = defaultdict(list)
    shell_cal_votes: dict[str, list[float]] = defaultdict(list)
    rocket_db: dict[str, list[float]] = {}

    gm_files = sorted(
        k for k in arc.items if k.startswith("gamedata/weapons/groundmodels_weapons/") and k.endswith(".blk")
    )

    def extract_rocket(rsec, parent_params: dict, fallback_name: str):
        rparams = {pk: pv for pk, pv in _iter_entries(rsec) if not hasattr(pv, "items")}
        name = _to_str(rparams.get("bulletName") or parent_params.get("bulletName") or fallback_name)
        if not name:
            return
        cal = _to_float(rparams.get("caliber") or parent_params.get("caliber"))
        mass = _to_float(rparams.get("mass") or parent_params.get("mass"))
        mass_end = _to_float(rparams.get("massEnd"), mass)
        start_spd = _to_float(rparams.get("startSpeed") or rparams.get("speed") or parent_params.get("speed"))
        end_spd = _to_float(rparams.get("endSpeed") or rparams.get("maxSpeed"), start_spd)
        max_spd = _to_float(rparams.get("maxSpeed"), end_spd)
        force = _to_float(rparams.get("force"))
        time_fire = _to_float(rparams.get("timeFire"))
        cxk = _to_float(rparams.get("CxK"))
        cx = _to_float(rparams.get("Cx"))
        drag_cx = _to_float(rparams.get("dragCx"))
        eff_cx = cxk if cxk > 0.005 else (cx if cx > 0.005 else (drag_cx if drag_cx > 0.005 else 0.0))
        if eff_cx <= 0.005 and force <= 10.0 and max_spd <= 15.0:
            return
        if cal <= 0.005:
            cal = 0.125
        if mass <= 0.05:
            mass = 25.0
        if mass_end <= 0.05:
            mass_end = mass
        entry = [
            round(eff_cx, 5),
            round(cal, 5),
            round(mass, 4),
            round(mass_end, 4),
            round(start_spd, 3),
            round(max(max_spd, end_spd, start_spd), 3),
            round(force, 2),
            round(time_fire, 4),
        ]
        # Prefer entry with explicit CxK > 0 and motor thrust data
        prev = rocket_db.get(name)
        if prev is None or (prev[0] <= 0.005 and eff_cx > 0.005) or (prev[6] <= 10.0 and force > 10.0):
            rocket_db[name] = entry

    def walk(sec, fallback_name: str = ""):
        for ks, v in _iter_entries(sec):
            if not hasattr(v, "items"):
                continue
            if ks == "bullet":
                params = {pk: pv for pk, pv in _iter_entries(v) if not hasattr(pv, "items")}
                bname = _to_str(params.get("bulletName") or fallback_name)
                btype = _to_str(params.get("bulletType"))
                has_rocket = False
                for pk, pv in _iter_entries(v):
                    if pk == "rocket" and hasattr(pv, "items"):
                        has_rocket = True
                        extract_rocket(pv, params, bname)
                if not has_rocket:
                    cx = _to_float(params.get("Cx") or params.get("dragCx"))
                    cal = _to_float(params.get("caliber"))
                    bcal = _to_float(params.get("ballisticCaliber"))
                    if cx > 0.005 and cx < 5.0:
                        if btype:
                            type_cx_samples[btype].append(cx)
                        if bname:
                            shell_cx_votes[bname].append(cx)
                    if bname and cal > 0.005:
                        shell_cal_votes[bname].append(cal)
                    if bname and bcal > 0.005 and cal > 0.005 and abs(bcal - cal) > 1e-4:
                        shell_bcal_votes[bname].append(bcal)
            elif ks == "rocket":
                extract_rocket(v, {}, fallback_name)
            else:
                walk(v, fallback_name or ks)

    decoded_gm = 0
    for f in gm_files:
        sc = decode_blk(f)
        if sc is not None:
            decoded_gm += 1
            walk(sc)

    # Also scan rocketguns/*.blk for any ground rocket name not already present
    rg_files = sorted(k for k in arc.items if k.startswith("gamedata/weapons/rocketguns/") and k.endswith(".blk"))
    decoded_rg = 0
    for f in rg_files:
        sc = decode_blk(f)
        if sc is None:
            continue
        decoded_rg += 1
        stem = Path(f).stem
        for ks, v in _iter_entries(sc):
            if ks == "rocket" and hasattr(v, "items"):
                rparams = {pk: pv for pk, pv in _iter_entries(v) if not hasattr(pv, "items")}
                rname = _to_str(rparams.get("bulletName") or stem)
                if rname not in rocket_db:
                    btype = _to_str(rparams.get("bulletType")).lower()
                    if any(tag in btype for tag in ("tank", "atgm", "rocket", "missile", "sam")) or "ground" in f.lower():
                        extract_rocket(v, {}, stem)

    type_cx = {bt: round(float(median(vals)), 4) for bt, vals in sorted(type_cx_samples.items()) if vals}

    shell_db: dict[str, list[float]] = {}
    all_shell_names = sorted(set(shell_cx_votes.keys()) | set(shell_bcal_votes.keys()))
    for bname in all_shell_names:
        cxs = shell_cx_votes.get(bname)
        bcals = shell_bcal_votes.get(bname)
        cx_val = round(float(median(cxs)), 5) if cxs else 0.0
        if bcals:
            bcal_val = round(float(median(bcals)), 5)
            shell_db[bname] = [cx_val, bcal_val]
        elif cx_val > 0.005:
            shell_db[bname] = [cx_val]

    return {
        "meta": {
            "gm_files": decoded_gm,
            "rg_files": decoded_rg,
            "type_cx_count": len(type_cx),
            "shell_db_count": len(shell_db),
            "rocket_db_count": len(rocket_db),
        },
        "type_cx": type_cx,
        "shell_db": shell_db,
        "rocket_db": dict(sorted(rocket_db.items())),
    }


def format_squirrel_block(data: dict) -> str:
    lines: list[str] = [MARKER_START]
    lines.append(
        "// Auto-generated by crawl_ballistics.py from client/aces.vromfs.bin "
        f"(gm={data['meta']['gm_files']}, rg={data['meta']['rg_files']}, "
        f"types={data['meta']['type_cx_count']}, shells={data['meta']['shell_db_count']}, "
        f"rockets={data['meta']['rocket_db_count']})"
    )

    lines.append("let CRAWLED_TYPE_CX = {")
    t_items = [f"{_sq_key(k)}={_fmt_num(v, 4)}" for k, v in data["type_cx"].items()]
    for i in range(0, len(t_items), 6):
        lines.append("  " + ", ".join(t_items[i : i + 6]) + ",")
    lines.append("}")

    lines.append("let CRAWLED_SHELL_DB = {")
    s_items = []
    for k, arr in data["shell_db"].items():
        if len(arr) == 1:
            s_items.append(f"{_sq_key(k)}=[{_fmt_num(arr[0], 5)}]")
        else:
            s_items.append(f"{_sq_key(k)}=[{_fmt_num(arr[0], 5)},{_fmt_num(arr[1], 5)}]")
    for i in range(0, len(s_items), 6):
        lines.append("  " + ", ".join(s_items[i : i + 6]) + ",")
    lines.append("}")

    lines.append("let CRAWLED_ROCKET_DB = {")
    r_items = []
    for k, arr in data["rocket_db"].items():
        vals = ",".join(_fmt_num(x, 5) for x in arr)
        r_items.append(f"{_sq_key(k)}=[{vals}]")
    for i in range(0, len(r_items), 3):
        lines.append("  " + ", ".join(r_items[i : i + 3]) + ",")
    lines.append("}")

    lines.append(MARKER_END)
    return "\n".join(lines)


def update_controller(data: dict) -> None:
    txt = CONTROLLER_NUT.read_text(encoding="utf-8")
    block = format_squirrel_block(data)
    pat = re.compile(re.escape(MARKER_START) + r".*?" + re.escape(MARKER_END), re.DOTALL)
    if pat.search(txt):
        new_txt = pat.sub(lambda _m: block, txt, count=1)
    else:
        raise RuntimeError(f"Markers {MARKER_START} .. {MARKER_END} not found in {CONTROLLER_NUT}")
    CONTROLLER_NUT.write_text(new_txt, encoding="utf-8", newline="\n")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--update-controller", action="store_true")
    ap.add_argument("--write-json", action="store_true")
    args = ap.parse_args()

    data = crawl()
    print("META:", json.dumps(data["meta"], ensure_ascii=False))
    for k in ("100mm_3of_32", "100mm_3of70", "100mm_m1000a1", "152mm_of_540", "152mm_3of25"):
        print(f"  shell[{k}] = {data['shell_db'].get(k)}")
    for k in ("130mm_type75", "100mm_9m_117m1"):
        print(f"  rocket[{k}] = {data['rocket_db'].get(k)}")

    if args.write_json:
        CACHE_JSON.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")
        print(f"Wrote {CACHE_JSON}")

    if args.update_controller:
        update_controller(data)
        print(f"Updated {CONTROLLER_NUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
