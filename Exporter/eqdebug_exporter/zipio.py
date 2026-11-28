"""Writing, validating and safely extracting diagnostic ZIP archives.

Reading an archive is treated as handling untrusted input. Extraction refuses
path traversal (`..`, absolute paths, drive letters, backslash tricks), links,
duplicate names, names outside the report's file list, oversize archives and
decompression bombs. Sizes are enforced on the bytes actually read, never on the
sizes an archive claims for itself.
"""
from __future__ import annotations

import io
import json
import os
import re
import stat
import zipfile
import zlib
from pathlib import Path
from typing import Iterable

from . import REPORT_SCHEMA
from .report import FILES

MAX_ENTRIES = 64
MAX_FILE_BYTES = 64 * 1024 * 1024          # one extracted file
MAX_TOTAL_BYTES = 256 * 1024 * 1024        # everything extracted
MAX_RATIO = 400                            # uncompressed / compressed, per file
MAX_ZIP_BYTES = 128 * 1024 * 1024          # the archive itself
CHUNK = 64 * 1024

_NAME_OK = re.compile(r"^[A-Za-z0-9_.\-]{1,64}$")


class UnsafeArchive(ValueError):
    """The archive is malformed or would write outside the target directory."""


# [[ writing ]]

def write_zip(path, files: dict[str, bytes], timestamp: tuple = (2026, 1, 1, 0, 0, 0)) -> Path:
    """Write the report files. Names must be on the report's list."""
    path = Path(path)
    for name in files:
        if name not in FILES:
            raise ValueError(f"not a report file: {name}")
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".part")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for name in FILES:
            if name in files:
                info = zipfile.ZipInfo(name, date_time=timestamp)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (0o644 & 0xFFFF) << 16
                z.writestr(info, files[name])
    os.replace(tmp, path)
    return path


# [[ checking names ]]

def check_name(name: str) -> str:
    """Return the safe file name or raise UnsafeArchive."""
    if not name or name != name.strip():
        raise UnsafeArchive(f"bad entry name {name!r}")
    if "\\" in name or name.startswith("/") or re.match(r"^[A-Za-z]:", name):
        raise UnsafeArchive(f"absolute or backslash path: {name!r}")
    parts = name.split("/")
    if len(parts) != 1:
        raise UnsafeArchive(f"entry is not a top-level file: {name!r}")
    if parts[0] in (".", ".."):
        raise UnsafeArchive(f"path traversal: {name!r}")
    if not _NAME_OK.match(parts[0]):
        raise UnsafeArchive(f"unexpected characters in entry name {name!r}")
    if any(ord(c) < 32 for c in name):
        raise UnsafeArchive("control character in entry name")
    return parts[0]


def _entries(z: zipfile.ZipFile) -> list[zipfile.ZipInfo]:
    infos = z.infolist()
    if len(infos) > MAX_ENTRIES:
        raise UnsafeArchive(f"too many entries ({len(infos)})")
    seen = set()
    for info in infos:
        # Python <= 3.10 raises IndexError from is_dir() on an empty name
        if info.filename.endswith("/"):
            raise UnsafeArchive(f"directory entry {info.filename!r}")
        name = check_name(info.filename)
        if name in seen:
            raise UnsafeArchive(f"duplicate entry {name!r}")
        seen.add(name)
        mode = (info.external_attr >> 16) & 0xFFFF
        if mode and stat.S_ISLNK(mode):
            raise UnsafeArchive(f"symbolic link {name!r}")
        if info.flag_bits & 0x1:
            raise UnsafeArchive(f"encrypted entry {name!r}")
        if name not in FILES:
            raise UnsafeArchive(f"unexpected file {name!r}")
    return infos


def read_limited(z: zipfile.ZipFile, info: zipfile.ZipInfo, limit: int | None = None) -> bytes:
    """Read one entry, counting the bytes really produced."""
    if limit is None:
        limit = MAX_FILE_BYTES
    out = io.BytesIO()
    got = 0
    try:
        with z.open(info) as fh:
            while True:
                chunk = fh.read(CHUNK)
                if not chunk:
                    break
                got += len(chunk)
                if got > limit:
                    raise UnsafeArchive(f"{info.filename!r} expands past {limit} bytes")
                if got > MAX_RATIO * max(info.compress_size, 1024):
                    raise UnsafeArchive(f"{info.filename!r} compresses suspiciously well (possible decompression bomb)")
                out.write(chunk)
    except (zipfile.BadZipFile, zlib.error, EOFError, NotImplementedError, RuntimeError) as exc:
        raise UnsafeArchive(f"{info.filename!r} cannot be read safely: {exc}") from exc
    return out.getvalue()


def open_zip(path) -> zipfile.ZipFile:
    path = Path(path)
    size = path.stat().st_size
    if size > MAX_ZIP_BYTES:
        raise UnsafeArchive("archive is too large")
    try:
        return zipfile.ZipFile(path)
    except zipfile.BadZipFile as exc:
        raise UnsafeArchive(f"not a valid ZIP archive: {exc}") from exc


# [[ reading and extracting ]]

def read_report_files(path) -> dict[str, bytes]:
    """All files of an archive, name -> bytes, after every safety check."""
    total = 0
    out: dict[str, bytes] = {}
    with open_zip(path) as z:
        for info in _entries(z):
            data = read_limited(z, info)
            total += len(data)
            if total > MAX_TOTAL_BYTES:
                raise UnsafeArchive("archive expands past the total size limit")
            out[info.filename] = data
    return out


def extract(path, dest) -> list[Path]:
    """Extract into `dest` (created). Returns the written paths."""
    files = read_report_files(path)
    dest = Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    root = dest.resolve()
    written = []
    for name, data in files.items():
        target = (root / name).resolve()
        if root != target.parent:
            raise UnsafeArchive(f"{name!r} would be written outside {dest}")
        if target.exists() and target.is_symlink():
            raise UnsafeArchive(f"{name!r} would follow a link")
        with open(target, "wb") as fh:
            fh.write(data)
        written.append(target)
    return written


# [[ validation ]]

def validate_files(files: dict[str, bytes]) -> list[str]:
    """Problems with a set of report files; an empty list means valid."""
    problems: list[str] = []
    for name in FILES:
        if name not in files:
            problems.append(f"missing {name}")
    for name in files:
        if name not in FILES:
            problems.append(f"unexpected {name}")
    mf = files.get("manifest.json")
    if mf is not None:
        try:
            m = json.loads(mf.decode("utf-8"))
        except (ValueError, UnicodeDecodeError) as exc:
            problems.append(f"manifest.json is not valid JSON ({exc})")
        else:
            if not isinstance(m, dict):
                problems.append("manifest.json is not an object")
            else:
                if m.get("schema") != REPORT_SCHEMA:
                    problems.append(f"unsupported schema {m.get('schema')!r} (this exporter reads {REPORT_SCHEMA})")
                if m.get("tool") != "EqDebug":
                    problems.append("manifest.json does not come from EqDebug")
    for name in ("session.json", "spikes.json", "diagnostics.json", "system.json"):
        data = files.get(name)
        if data is None:
            continue
        try:
            json.loads(data.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            problems.append(f"{name} is not valid JSON")
    for name in FILES:
        if name.endswith(".csv") and name in files:
            try:
                head = files[name].decode("utf-8").split("\n", 1)[0]
            except UnicodeDecodeError:
                problems.append(f"{name} is not UTF-8")
                continue
            if not head.strip():
                problems.append(f"{name} has no header row")
    return problems


def validate_zip(path) -> list[str]:
    try:
        files = read_report_files(path)
    except UnsafeArchive as exc:
        return [f"unsafe or malformed archive: {exc}"]
    except OSError as exc:
        return [f"cannot read the archive: {exc}"]
    return validate_files(files)
