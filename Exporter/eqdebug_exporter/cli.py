"""Command-line interface.

    python -m eqdebug_exporter                    # opens the window
    python -m eqdebug_exporter locate
    python -m eqdebug_exporter sessions [FILE]
    python -m eqdebug_exporter export [FILE] [--session KEY] [-o DIR]
    python -m eqdebug_exporter extract REPORT.zip [-o DIR]
    python -m eqdebug_exporter validate REPORT.zip
    python -m eqdebug_exporter summary REPORT.zip|FILE
    python -m eqdebug_exporter compare A B

Exit status: 0 success, 1 failure (nothing found, unsafe archive...), 2 bad usage.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from . import __version__, luadata, report
from .compare import compare, format_comparison, report_from_zip
from .discover import find_saved_variables, find_wow_dirs, open_in_file_manager
from .zipio import UnsafeArchive, extract, read_report_files, validate_files, validate_zip, write_zip


def _out(text: str = "") -> None:
    sys.stdout.write(text + "\n")


def _err(text: str) -> None:
    sys.stderr.write(text + "\n")


def resolve_saved_variables(path: str | None, wow: str | None) -> Path:
    if path:
        p = Path(path)
        if not p.is_file():
            raise FileNotFoundError(f"no such file: {p}")
        return p
    dirs = [Path(wow)] if wow else find_wow_dirs()
    for d in dirs:
        files = find_saved_variables(d)
        if files:
            return files[0].path
    raise FileNotFoundError("no EqDebug SavedVariables file found; pass the path, or --wow with the game folder")


def load_db(p: Path) -> dict:
    data = luadata.load(p)
    db = data.get("EqDebugDB")
    if not isinstance(db, dict):
        raise luadata.LuaParseError("the file does not contain EqDebugDB")
    return db


def load_report_any(spec: str, session: str | None = None) -> dict:
    """A ZIP or a SavedVariables file (optionally FILE::KEY) as a report dict."""
    key = session
    if "::" in spec:
        spec, key = spec.split("::", 1)
    p = Path(spec)
    if p.suffix.lower() == ".zip":
        return report_from_zip(p)
    return report.pick(load_db(p), key)


# [[ commands ]]

def cmd_locate(a) -> int:
    dirs = find_wow_dirs([Path(a.wow)] if a.wow else None)
    if not dirs:
        _err("no WoW installation found; pass --wow DIR")
        return 1
    for d in dirs:
        _out(str(d))
        for f in find_saved_variables(d):
            _out(f"  {f.scope:<9} {f.path}")
    return 0


def cmd_sessions(a) -> int:
    p = resolve_saved_variables(a.file, a.wow)
    items = report.sessions_in(load_db(p))
    if a.json:
        _out(json.dumps(items, indent=2, default=str))
        return 0
    if not items:
        _err("the file holds no report and no saved session")
        return 1
    for it in items:
        dur = it["duration"]
        _out(f"{it['key']:<12} {it['kind']:<16} {it['name']}  ({dur:.0f}s, {it['mode']}, {it['incidents']} incidents)" if isinstance(dur, (int, float))
             else f"{it['key']:<12} {it['kind']:<16} {it['name']}")
    return 0


def cmd_export(a) -> int:
    p = resolve_saved_variables(a.file, a.wow)
    rep = report.pick(load_db(p), a.session)
    out_dir = Path(a.output or ".")
    name = report.default_zip_name(rep)
    path = write_zip(out_dir / name, report.render_files(rep))
    problems = validate_zip(path)
    if problems:
        _err("the report was written but does not validate: " + "; ".join(problems))
        return 1
    _out(str(path))
    if a.open:
        open_in_file_manager(path.parent)
    return 0


def cmd_extract(a) -> int:
    dest = Path(a.output) if a.output else Path(a.zip).with_suffix("")
    written = extract(a.zip, dest)
    for w in written:
        _out(str(w))
    return 0


def cmd_validate(a) -> int:
    problems = validate_zip(a.zip)
    if problems:
        for pr in problems:
            _err("invalid: " + pr)
        return 1
    _out("valid")
    return 0


def cmd_summary(a) -> int:
    spec = a.source
    if spec.lower().endswith(".zip"):
        _out(read_report_files(spec)["summary.txt"].decode("utf-8").rstrip())
    else:
        _out(report.summary_text(load_report_any(spec, a.session)))
    return 0


def cmd_compare(a) -> int:
    ra, rb = load_report_any(a.a), load_report_any(a.b)
    result = compare(ra, rb)
    _out(json.dumps(result, indent=2, default=str) if a.json else format_comparison(result))
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="eqdebug-exporter", description="Turn EqDebug SavedVariables into a diagnostic ZIP.")
    ap.add_argument("--version", action="version", version="EqDebug Exporter " + __version__)
    sub = ap.add_subparsers(dest="cmd")

    p = sub.add_parser("locate", help="find WoW installations and EqDebug SavedVariables")
    p.add_argument("--wow", help="the game folder")
    p.set_defaults(fn=cmd_locate)

    p = sub.add_parser("sessions", help="list the report and saved sessions in a SavedVariables file")
    p.add_argument("file", nargs="?"); p.add_argument("--wow"); p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_sessions)

    p = sub.add_parser("export", help="write a diagnostic ZIP")
    p.add_argument("file", nargs="?"); p.add_argument("--wow"); p.add_argument("--session", help="key from `sessions`, a session id or its name")
    p.add_argument("-o", "--output", help="output folder (default: current)"); p.add_argument("--open", action="store_true", help="open the folder afterwards")
    p.set_defaults(fn=cmd_export)

    p = sub.add_parser("extract", help="safely extract a report ZIP")
    p.add_argument("zip"); p.add_argument("-o", "--output")
    p.set_defaults(fn=cmd_extract)

    p = sub.add_parser("validate", help="check a report ZIP's structure")
    p.add_argument("zip")
    p.set_defaults(fn=cmd_validate)

    p = sub.add_parser("summary", help="print the diagnostic summary")
    p.add_argument("source", help="a report ZIP, or a SavedVariables file (FILE or FILE::KEY)"); p.add_argument("--session")
    p.set_defaults(fn=cmd_summary)

    p = sub.add_parser("compare", help="compare two reports (ZIP, or SavedVariables FILE::KEY)")
    p.add_argument("a"); p.add_argument("b"); p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_compare)
    return ap


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv:
        try:
            from .gui import run
        except ImportError as exc:
            _err(f"the window needs tkinter ({exc}); use a subcommand, see --help")
            return 2
        return run()
    ap = build_parser()
    a = ap.parse_args(argv)
    if not getattr(a, "fn", None):
        ap.print_help()
        return 2
    try:
        return a.fn(a)
    except (FileNotFoundError, KeyError, luadata.LuaParseError, UnsafeArchive, ValueError, OSError) as exc:
        _err(f"error: {exc}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
