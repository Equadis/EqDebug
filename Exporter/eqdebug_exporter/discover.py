"""Finding a WoW installation and EqDebug's SavedVariables.

Only reads directory listings and file timestamps. The account folder name in a
SavedVariables path is shown to the person using the tool but is never written
into a report.
"""
from __future__ import annotations

import os
import sys
from dataclasses import dataclass
from pathlib import Path


@dataclass
class SavedFile:
    path: Path
    scope: str              # "account" or "character"
    owner: str              # account folder, or account/realm/character
    modified: float

    def __str__(self) -> str:
        return str(self.path)


def is_wow_dir(p: Path) -> bool:
    """A folder that looks like a Vanilla client: a WoW executable and Data."""
    try:
        if not p.is_dir():
            return False
        has_exe = any((p / n).is_file() for n in ("WoW.exe", "wow.exe", "Wow.exe"))
        return has_exe and (p / "Data").is_dir()
    except OSError:
        return False


def _candidates() -> list[Path]:
    out: list[Path] = []
    env = os.environ.get("EQDEBUG_WOW_DIR")
    if env:
        out.append(Path(env))
    # the folder this tool sits in, and its parents (the exporter can live in the game folder)
    here = Path(sys.argv[0]).resolve().parent if sys.argv and sys.argv[0] else Path.cwd()
    out.extend([Path.cwd(), *Path.cwd().parents, here, *here.parents])
    roots = []
    for var in ("ProgramFiles(x86)", "ProgramFiles", "SystemDrive"):
        v = os.environ.get(var)
        if v:
            roots.append(Path(v))
    if os.name == "nt":
        for letter in "CDEFGH":
            roots.append(Path(f"{letter}:/"))
    for root in roots:
        for name in ("World of Warcraft", "WoW", "Octowow", "OctoWoW", "Games/World of Warcraft", "Games/WoW", "Games/Octowow"):
            out.append(root / name)
    return out


def find_wow_dirs(extra: list[Path] | None = None) -> list[Path]:
    seen, found = set(), []
    for p in list(extra or []) + _candidates():
        try:
            rp = p.resolve()
        except OSError:
            continue
        if rp in seen:
            continue
        seen.add(rp)
        if is_wow_dir(rp):
            found.append(rp)
    return found


def find_saved_variables(wow: Path) -> list[SavedFile]:
    """EqDebug.lua files under WTF, newest first."""
    out: list[SavedFile] = []
    base = Path(wow) / "WTF" / "Account"
    if not base.is_dir():
        return out
    try:
        for acct in base.iterdir():
            if not acct.is_dir():
                continue
            sv = acct / "SavedVariables" / "EqDebug.lua"
            if sv.is_file():
                out.append(SavedFile(sv, "account", acct.name, sv.stat().st_mtime))
            # per-character files, one level of realm, one of character
            for realm in acct.iterdir():
                if not realm.is_dir() or realm.name == "SavedVariables":
                    continue
                for char in realm.iterdir():
                    f = char / "SavedVariables" / "EqDebug.lua"
                    if f.is_file():
                        out.append(SavedFile(f, "character", f"{acct.name}/{realm.name}/{char.name}", f.stat().st_mtime))
    except OSError:
        pass
    out.sort(key=lambda s: -s.modified)
    return out


def open_in_file_manager(path: Path) -> bool:
    """Open a folder in the system file manager. Returns False if it could not."""
    path = Path(path)
    try:
        if sys.platform.startswith("win"):
            os.startfile(str(path))          # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            import subprocess
            subprocess.Popen(["open", str(path)])
        else:
            import subprocess
            subprocess.Popen(["xdg-open", str(path)])
        return True
    except OSError:
        return False
