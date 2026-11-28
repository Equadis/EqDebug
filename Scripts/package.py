#!/usr/bin/env python3
"""Build EqDebug's release archives, reproducibly.

    python Scripts/package.py [--out dist] [--check]

Writes
    EqDebug.zip            top-level EqDebug/ folder: extract into Interface/AddOns
    EqDebug-Exporter.zip   top-level EqDebug-Exporter/ folder: the standalone exporter
    SHA256SUMS.txt

Archives are byte-for-byte reproducible: entries are sorted, timestamps and
permissions are fixed, and nothing depends on the build machine. `--check`
builds twice and fails if the bytes differ.

Excluded from both: tests, fixtures, caches, version-control data and scripts.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STAMP = (2026, 1, 1, 0, 0, 0)
VERSION_RE = re.compile(r"^## Version:\s*(\S+)", re.M)

SKIP_DIRS = {"__pycache__", ".git", ".pytest_cache", "tests", "Tests", "dist", ".github", "node_modules"}
SKIP_SUFFIX = {".pyc", ".pyo", ".part", ".bak", ".orig", ".log"}


def addon_version() -> str:
    toc = (ROOT / "EqDebug" / "EqDebug.toc").read_text(encoding="utf-8")
    m = VERSION_RE.search(toc)
    return m.group(1) if m else "0"


def wanted(path: Path) -> bool:
    if any(part in SKIP_DIRS for part in path.parts):
        return False
    return path.suffix.lower() not in SKIP_SUFFIX and path.name not in {".DS_Store", "Thumbs.db"}


def collect(base: Path) -> list[Path]:
    return sorted((p for p in base.rglob("*") if p.is_file() and wanted(p.relative_to(base))),
                  key=lambda p: p.relative_to(base).as_posix())


def _add(z: zipfile.ZipFile, arcname: str, data: bytes) -> None:
    info = zipfile.ZipInfo(arcname, date_time=STAMP)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = 0o644 << 16
    info.create_system = 3          # the same on every platform
    z.writestr(info, data, compresslevel=9)


def _text(path: Path) -> bytes:
    """Text files are stored with LF line endings whatever the checkout used."""
    data = path.read_bytes()
    if path.suffix.lower() in {".lua", ".toc", ".md", ".txt", ".py", ".bat", ".json", ".yml", ".pfdebug"} or path.name == "LICENSE" or path.name.startswith("LICENSE"):
        data = data.replace(b"\r\n", b"\n")
    return data


def build_addon() -> bytes:
    buf = io.BytesIO()
    base = ROOT / "EqDebug"
    with zipfile.ZipFile(buf, "w") as z:
        for p in collect(base):
            _add(z, "EqDebug/" + p.relative_to(base).as_posix(), _text(p))
        # licence notices travel with the addon
        _add(z, "EqDebug/LICENSE", _text(ROOT / "LICENSE"))
        _add(z, "EqDebug/THIRD_PARTY_NOTICES.md", _text(ROOT / "THIRD_PARTY_NOTICES.md"))
    return buf.getvalue()


def build_pyz() -> bytes:
    """A runnable archive of the exporter (python eqdebug-exporter.pyz ...)."""
    base = ROOT / "Exporter"
    buf = io.BytesIO()
    buf.write(b"#!/usr/bin/env python3\n")
    with zipfile.ZipFile(buf, "w") as z:
        _add(z, "__main__.py", b"from eqdebug_exporter.cli import main\nraise SystemExit(main())\n")
        for p in collect(base / "eqdebug_exporter"):
            _add(z, "eqdebug_exporter/" + p.relative_to(base / "eqdebug_exporter").as_posix(), _text(p))
    return buf.getvalue()


EXPORTER_README = """# EqDebug Exporter

Turns the report EqDebug leaves in SavedVariables into a diagnostic ZIP.

1. In game: `/eqd export`, then `/reload` (or log out) so the game writes the file.
2. Run the exporter. It needs Python 3.9 or newer.

   Window:        double-click `Run-EqDebug-Exporter.bat`
                  or  python eqdebug-exporter.pyz
   Command line:  python eqdebug-exporter.pyz locate
                  python eqdebug-exporter.pyz export --wow "C:\\Games\\WoW" -o reports
                  python eqdebug-exporter.pyz sessions EqDebug.lua
                  python eqdebug-exporter.pyz extract EqDebug_Report_....zip
                  python eqdebug-exporter.pyz validate EqDebug_Report_....zip
                  python eqdebug-exporter.pyz compare a.zip b.zip

SavedVariables are read as data and never executed. Archives are checked before
they are opened: path traversal, links, duplicate names, oversize files and
decompression bombs are refused. See the repository README for details.
"""

BAT = '@echo off\r\ncd /d "%~dp0"\r\nwhere py >nul 2>nul && (py -3 eqdebug-exporter.pyz %*) || (python eqdebug-exporter.pyz %*)\r\nif errorlevel 1 pause\r\n'


def build_exporter() -> bytes:
    buf = io.BytesIO()
    base = ROOT / "Exporter"
    top = "EqDebug-Exporter/"
    with zipfile.ZipFile(buf, "w") as z:
        _add(z, top + "eqdebug-exporter.pyz", build_pyz())
        for p in collect(base / "eqdebug_exporter"):
            _add(z, top + "eqdebug_exporter/" + p.relative_to(base / "eqdebug_exporter").as_posix(), _text(p))
        _add(z, top + "Run-EqDebug-Exporter.bat", BAT.encode("ascii"))
        _add(z, top + "README.txt", EXPORTER_README.encode("utf-8"))
        _add(z, top + "LICENSE", _text(ROOT / "LICENSE"))
        _add(z, top + "THIRD_PARTY_NOTICES.md", _text(ROOT / "THIRD_PARTY_NOTICES.md"))
    return buf.getvalue()


def verify_addon(data: bytes) -> list[str]:
    """Checks the addon archive is installable as it stands."""
    problems = []
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = z.namelist()
        tops = {n.split("/")[0] for n in names}
        if tops != {"EqDebug"}:
            problems.append(f"top level must be exactly EqDebug/, found {sorted(tops)}")
        toc = z.read("EqDebug/EqDebug.toc").decode("utf-8")
        for line in toc.splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                if "EqDebug/" + line.replace("\\", "/") not in names:
                    problems.append(f"the TOC lists {line}, which is not in the archive")
        for need in ("EqDebug/LICENSE", "EqDebug/LICENSE.pfDebug", "EqDebug/THIRD_PARTY_NOTICES.md"):
            if need not in names:
                problems.append(f"missing {need}")
        for n in names:
            low = n.lower()
            if "/tests/" in low or "/.git" in low or "__pycache__" in low or low.endswith(".pyc") or "/fixtures" in low:
                problems.append(f"development file in package: {n}")
        if not any(n.startswith("EqDebug/Assets/Icons/") and n.endswith(".tga") for n in names):
            problems.append("no icon assets")
    return problems


def build_all(out: Path) -> dict[str, bytes]:
    out.mkdir(parents=True, exist_ok=True)
    artefacts = {"EqDebug.zip": build_addon(), "EqDebug-Exporter.zip": build_exporter()}
    for name, data in artefacts.items():
        (out / name).write_bytes(data)
    sums = "".join(f"{hashlib.sha256(d).hexdigest()}  {n}\n" for n, d in artefacts.items())
    (out / "SHA256SUMS.txt").write_text(sums, encoding="utf-8")
    return artefacts


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "dist"))
    ap.add_argument("--check", action="store_true", help="build twice and require identical bytes")
    a = ap.parse_args(argv)
    out = Path(a.out)
    first = build_all(out)
    problems = verify_addon(first["EqDebug.zip"])
    if a.check:
        second = {"EqDebug.zip": build_addon(), "EqDebug-Exporter.zip": build_exporter()}
        for n in first:
            if first[n] != second[n]:
                problems.append(f"{n} is not reproducible")
    for n, d in first.items():
        print(f"{n}  {len(d):>9} bytes  sha256 {hashlib.sha256(d).hexdigest()}")
    for p in problems:
        print("PROBLEM:", p, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
