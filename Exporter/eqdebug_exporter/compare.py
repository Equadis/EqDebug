"""Compare two diagnostic reports (for example with and without an addon)."""
from __future__ import annotations

import json
from typing import Any

from .luadata import as_dict, as_list
from .zipio import read_report_files, validate_files

METRICS = [
    ("fpsAvg", "Average fps", True), ("fpsMedian", "Median fps", True), ("fps1Low", "1% low fps", True),
    ("frameMsAvg", "Average frame time (ms)", False), ("frameMsMax", "Longest frame (ms)", False),
    ("incidents", "Frame-time incidents", False), ("luaCpuAvgMsPerSec", "Lua CPU (ms/s)", False),
    ("errors", "Lua errors", False), ("gcCount", "Garbage collections", False),
]


def report_from_zip(path) -> dict[str, Any]:
    """Load a report ZIP into a dict keyed by file stem (after validation)."""
    files = read_report_files(path)
    problems = validate_files(files)
    if problems:
        raise ValueError("; ".join(problems))
    out: dict[str, Any] = {}
    for name in ("manifest.json", "session.json", "spikes.json", "diagnostics.json", "system.json"):
        out[name[:-5]] = json.loads(files[name].decode("utf-8"))
    out["summary"] = files["summary.txt"].decode("utf-8").splitlines()
    return out


def _normalise(rep: dict) -> dict:
    """Accept either a ZIP-loaded dict or a report dict from SavedVariables."""
    return {
        "session": as_dict(rep.get("session")),
        "diagnostics": as_dict(rep.get("diagnostics")),
        "spikes": as_dict(rep.get("spikes")),
        "manifest": as_dict(rep.get("manifest")),
    }


def compare(a: dict, b: dict) -> dict:
    """A is the baseline. Reports differences without claiming cause."""
    A, B = _normalise(a), _normalise(b)
    result: dict[str, Any] = {"metrics": [], "rows": {"new": [], "resolved": [], "changed": []}, "verdict": [], "caution": []}
    for key, label, higher_better in METRICS:
        x, y = A["session"].get(key), B["session"].get(key)
        delta = (y - x) if isinstance(x, (int, float)) and isinstance(y, (int, float)) else None
        pct = (delta / x * 100) if delta is not None and x else None
        result["metrics"].append({"key": key, "label": label, "a": x, "b": y, "delta": delta, "pct": pct, "higherIsBetter": higher_better})

    rows_a = {r.get("id"): r for r in as_list(A["diagnostics"].get("rows")) if isinstance(r, dict)}
    rows_b = {r.get("id"): r for r in as_list(B["diagnostics"].get("rows")) if isinstance(r, dict)}
    for rid, r in rows_b.items():
        if rid not in rows_a and (r.get("severity") or 0) >= 1:
            result["rows"]["new"].append(r)
    for rid, r in rows_a.items():
        if rid not in rows_b and (r.get("severity") or 0) >= 1:
            result["rows"]["resolved"].append(r)
        elif rid in rows_b and rows_b[rid].get("severity") != r.get("severity"):
            result["rows"]["changed"].append({"id": rid, "source": r.get("source"), "issue": r.get("issue"),
                                              "from": r.get("severity"), "to": rows_b[rid].get("severity")})

    v = result["verdict"]
    fa, fb = A["session"].get("fpsAvg"), B["session"].get("fpsAvg")
    if isinstance(fa, (int, float)) and isinstance(fb, (int, float)) and fa:
        p = (fb - fa) / fa * 100
        v.append(f"Average fps differs by {p:+.1f}% ({fa:.0f} to {fb:.0f})." if abs(p) >= 5 else f"Average fps is within 5% ({fa:.0f} and {fb:.0f}).")
    if result["rows"]["resolved"]:
        v.append("No longer reported: " + ", ".join(sorted({f"{r.get('source')}" for r in result["rows"]["resolved"]})) + ".")
    if result["rows"]["new"]:
        v.append("Newly reported: " + ", ".join(sorted({f"{r.get('source')}" for r in result["rows"]["new"]})) + ".")
    da, db = A["session"].get("durationSeconds"), B["session"].get("durationSeconds")
    if isinstance(da, (int, float)) and isinstance(db, (int, float)):
        if min(da, db) < 120:
            result["caution"].append("At least one recording is shorter than two minutes; differences may be noise.")
        if max(da, db) and abs(da - db) > max(da, db) * 0.5:
            result["caution"].append("The recordings differ greatly in length.")
    if A["session"].get("mode") != B["session"].get("mode"):
        result["caution"].append("The recordings used different modes; CPU and memory are not comparable.")
    result["caution"].append("Two recordings are two samples of a variable game. A difference suggests an effect; it does not prove one.")
    return result


def format_comparison(c: dict) -> str:
    lines = ["EqDebug report comparison (A = baseline)", ""]
    for m in c["metrics"]:
        a = "n/a" if m["a"] is None else f"{m['a']:.2f}"
        b = "n/a" if m["b"] is None else f"{m['b']:.2f}"
        pct = "" if m["pct"] is None else f"  ({m['pct']:+.0f}%)"
        lines.append(f"  {m['label']:<28} {a:>10} -> {b:>10}{pct}")
    lines.append("")
    lines.extend(c["verdict"] or ["No difference worth reporting."])
    for key, title in (("resolved", "Resolved"), ("new", "New"), ("changed", "Severity changed")):
        items = c["rows"][key]
        if items:
            lines.append("")
            lines.append(title + ":")
            for r in items[:15]:
                lines.append(f"  - {r.get('source')}: {r.get('issue')}")
    lines.append("")
    lines.extend(c["caution"])
    return "\n".join(lines)
