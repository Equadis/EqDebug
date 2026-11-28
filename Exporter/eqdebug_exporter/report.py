"""Report model: from SavedVariables to the files inside a diagnostic ZIP.

Two sources feed the same report dict (the shape EqDebug's Report.Build writes):
  * `EqDebugDB.report`, prepared in game by /eqd export, and
  * any saved session (`EqDebugDB.sessions[n]`), converted by `from_pack`.

`render_files` then turns a report into the 15 files of the ZIP. Everything read
from SavedVariables is untrusted: it is scrubbed (sensitive keys dropped, paths
and names redacted) before anything is written.
"""
from __future__ import annotations

import csv
import io
import json
import re
import statistics
from typing import Any

from . import REPORT_SCHEMA, __version__
from .luadata import as_dict, as_list

FILES = [
    "manifest.json", "summary.txt", "session.json", "addons.csv", "frames.csv", "events.csv",
    "functions.csv", "fps.csv", "latency.csv", "memory.csv", "garbage_collection.csv",
    "spikes.json", "errors.log", "diagnostics.json", "system.json",
]

SEVERITY_NAMES = ["moderate", "high", "severe", "freeze"]

# Keys that must never reach an export, wherever they appear.
SENSITIVE_KEY = re.compile(
    r"(pass(word|wd)?|token|secret|api_?key|auth|cookie|session_?id|credential|account|"
    r"whisper|chat_?log|message_?(text|content|body)|payload_?text|character|realm|guild|email)", re.I)

_HOME = re.compile(r"(?i)\b[a-z]:[\\/]+users[\\/]+[^\\/\s\"']+")
_HOME2 = re.compile(r"(?i)(?<![\w])users[\\/]+[^\\/\s\"']+")
_UNIX_HOME = re.compile(r"/home/[^/\s\"']+")
_PLAYER_LINK = re.compile(r"\|H[Pp]layer[^|]*\|h\[[^\]]*\]\|h")
_SECRET = re.compile(r"(?i)\b(pass(?:word|wd)?|token|secret|api_?key|auth\w*|cookie|session\w*|login)\s*[=:]\s*[^\s,;\"']+")
_DRIVE_PATH = re.compile(r"(?i)\b[a-z]:[\\/][^\s\"']*?[\\/](interface[\\/]addons[\\/])")


def sanitize_text(s: str, limit: int = 600) -> str:
    """Defence in depth: the addon already sanitised its text, a hand-edited or
    older SavedVariables file may not have been."""
    s = _DRIVE_PATH.sub(lambda m: "AddOns\\", s)
    s = _HOME.sub("<home>", s)
    s = _HOME2.sub("Users\\\\<user>", s)
    s = _UNIX_HOME.sub("/home/<user>", s)
    s = _PLAYER_LINK.sub("[player]", s)
    s = _SECRET.sub(lambda m: m.group(1) + "=<redacted>", s)
    # control characters would corrupt CSV and logs
    s = "".join(ch for ch in s if ch >= " " or ch in "\n\t")
    return s if len(s) <= limit else s[:limit] + "..."


def scrub(value: Any, depth: int = 0) -> Any:
    """Drop sensitive keys and sanitise every string."""
    if depth > 40:
        return None
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if isinstance(k, str) and SENSITIVE_KEY.search(k):
                continue
            out[k] = scrub(v, depth + 1)
        return out
    if isinstance(value, list):
        return [scrub(v, depth + 1) for v in value]
    if isinstance(value, str):
        return sanitize_text(value)
    return value


# [[ conversion from a saved session ]]

def _col(cols: dict, name: str, i: int):
    arr = cols.get(name)
    if isinstance(arr, list) and i < len(arr):
        return arr[i]
    return None


def _num(v, ndigits=None):
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    if v != v or v in (float("inf"), float("-inf")):
        return None
    return round(v, ndigits) if ndigits is not None else v


def _measured(v):
    """-1 in the addon's series means "not measured"."""
    n = _num(v)
    return None if n is None or n < 0 else n


def from_pack(pack: dict) -> dict:
    """Build a report from one saved session."""
    pack = as_dict(pack)
    diag = as_dict(pack.get("diag"))
    meta = as_dict(pack.get("meta"))
    series = as_dict(pack.get("series"))
    cols = as_dict(series.get("cols"))
    n = int(series.get("n") or 0)

    fps = []
    for i in range(n):
        fps.append({
            "t": _col(cols, "t", i), "w": _col(cols, "w", i), "fps": _col(cols, "fps", i), "fmin": _col(cols, "fmin", i),
            "ftmax": _col(cols, "ftmax", i), "lat": _measured(_col(cols, "lat", i)), "mem": _measured(_col(cols, "mem", i)),
            "memmax": _col(cols, "memmax", i), "cpu": _measured(_col(cols, "cpu", i)), "alloc": _measured(_col(cols, "alloc", i)),
            "gc": _col(cols, "gc", i), "err": _col(cols, "err", i), "combat": _col(cols, "cmb", i), "incidents": _col(cols, "inc", i),
        })

    addons = []
    for a in as_list(pack.get("addons")):
        a = as_dict(a)
        secs = [x for x in as_list(a.get("secs")) if isinstance(x, (int, float))]
        stats = {}
        if secs:
            ordered = sorted(secs)

            def pct(p):
                k = (len(ordered) - 1) * p
                lo = int(k)
                hi = min(lo + 1, len(ordered) - 1)
                return ordered[lo] + (ordered[hi] - ordered[lo]) * (k - lo)
            stats = {"cpuAvgMsPerSec": round(statistics.fmean(secs), 3), "cpuMedian": round(statistics.median(secs), 3),
                     "cpuP95": round(pct(0.95), 3), "cpuP99": round(pct(0.99), 3)}
        alloc_secs = a.get("allocSecs") or 0
        addons.append({
            "name": a.get("name"), "title": a.get("title"), "kind": a.get("kind"), "cpuSource": a.get("cpuSource"),
            **stats, "cpuPeak": a.get("cpuPeak"), "cpuTotalMs": a.get("cpuTotal"), "memKB": a.get("mem"),
            "memFirstKB": a.get("memFirst"), "memMaxKB": a.get("memMax"),
            "allocKBPerSec": round(a["allocKB"] / alloc_secs, 2) if alloc_secs and a.get("allocKB") is not None else None,
            "allocPeakKBPerSec": a.get("allocPeak"), "retainedReadings": a.get("retN"), "spikeInvolvement": a.get("spikes"),
            "messages": a.get("msgs"), "messageBytes": a.get("bytes"),
        })
    addons.sort(key=lambda r: -(r.get("cpuTotalMs") or 0))

    def rows(lst, mapping):
        out = []
        for item in as_list(lst):
            item = as_dict(item)
            out.append({dst: item.get(src) for dst, src in mapping.items()})
        return out

    frames = rows(pack.get("frames"), {"name": "name", "owner": "owner", "cpuMs": "cpu", "calls": "calls",
                                        "cpuMsPerSec": "cpuRate", "callsPerSec": "callRate", "allocKB": "alloc"})
    events = rows(pack.get("events"), {"name": "name", "fires": "fires", "dispatches": "dispatches", "cpuMs": "cpu",
                                        "cpuMsPerSec": "cpuRate", "firesPerSec": "fireRate", "listeners": "listeners"})
    functions = rows(pack.get("funcs"), {"name": "name", "owner": "owner", "cpuExclusiveMs": "cpu", "cpuInclusiveMs": "incl",
                                          "calls": "calls", "cpuMsPerSec": "cpuRate", "callsPerSec": "callRate"})

    net = as_dict(pack.get("net"))
    lat = [{"t": t, "latencyMs": v} for t, v in zip(as_list(net.get("t")), as_list(net.get("v")))]
    total = as_dict(pack.get("total"))
    retained = [{"t": t, "retainedKB": v} for t, v in zip(as_list(total.get("retX")), as_list(total.get("retY")))]

    gcs = []
    for g in as_list(pack.get("gcs")):
        g = as_dict(g)
        gcs.append({"t": g.get("t"), "freedKB": g.get("freed"), "preKB": g.get("preKB"), "postKB": g.get("postKB"),
                    "allocatedSinceLastKB": g.get("allocSince"), "intervalSeconds": g.get("interval"), "frameMs": g.get("ms"),
                    "manual": bool(g.get("manual")), "nearSpike": bool(g.get("spike"))})

    spikes = []
    for i, inc in enumerate(as_list(pack.get("incidents")), 1):
        inc = as_dict(inc)
        sev = inc.get("sev")
        spikes.append({
            "index": i, "t": inc.get("t"), "severity": SEVERITY_NAMES[sev - 1] if isinstance(sev, int) and 1 <= sev <= 4 else None,
            "peakFrameMs": inc.get("peak"), "durationMs": inc.get("ms"), "frames": inc.get("frames"), "baselineFps": inc.get("baseline"),
            "fpsBefore": inc.get("fpsBefore"), "fpsAfter": inc.get("fpsAfter"), "combat": bool(inc.get("combat")),
            "latencyMs": inc.get("lat"), "latencyAgeSeconds": inc.get("latAge"), "luaMemoryKB": inc.get("memKB"),
            "gcInsideFrame": bool(inc.get("gcContained")), "gcWithinOneSecond": bool(inc.get("gcNear")),
            "attribution": inc.get("attribution") or "none", "mode": inc.get("mode"), "contributors": inc.get("culprits"),
            "events": inc.get("events"), "framesBeforeMs": inc.get("preMs"),
        })

    errs = as_dict(pack.get("errors"))
    elog = []
    for e in as_list(errs.get("list")):
        e = as_dict(e)
        elog.append({"message": e.get("msg"), "count": e.get("count"), "firstSeconds": e.get("first"), "lastSeconds": e.get("last"),
                     "addon": e.get("addon"), "stack": e.get("stack"), "incidents": e.get("incidents")})

    session = as_dict(diag.get("session")) or {"id": meta.get("id"), "name": meta.get("name"), "mode": meta.get("mode"),
                                               "durationSeconds": meta.get("duration")}
    report = {
        "schema": REPORT_SCHEMA, "kind": "EqDebugReport",
        "source": "saved-session",
        "manifest": {"schema": REPORT_SCHEMA, "tool": "EqDebug", "toolVersion": meta.get("version") or pack.get("version"),
                     "session": {"id": meta.get("id"), "name": meta.get("name"), "mode": meta.get("mode"), "durationSeconds": meta.get("duration")}},
        "session": session, "addons": addons, "frames": frames, "events": events, "functions": functions, "fps": fps,
        "latency": {"samples": lat, "summary": diag.get("latencySummary"), "bandwidthInMax": net.get("bwInMax"),
                    "bandwidthOutMax": net.get("bwOutMax"), "addonMessages": net.get("commMsgs"), "addonMessageBytes": net.get("commBytes"),
                    "note": "Latency is stored only when the client's value changes. Message contents are never stored."},
        "memory": {"retainedAfterCollection": retained},
        "gc": {"total": pack.get("gcTotal"), "collections": gcs, "summary": diag.get("gcSummary")},
        "spikes": {"incidents": spikes, "dropped": pack.get("incidentsDropped")},
        "errors": {"list": elog, "total": errs.get("total"), "notStored": errs.get("overflow")},
        "diagnostics": diag.get("diagnostics") or {"schema": REPORT_SCHEMA, "rows": [], "limitations": ["This session was saved without analysis."]},
        "system": diag.get("system") or {"schema": REPORT_SCHEMA},
        "summary": diag.get("summary") or ["No summary was stored with this session."],
    }
    return report


# [[ choosing what to export ]]

def sessions_in(db: dict) -> list[dict]:
    """A list of exportable items: the prepared report first, then saved sessions."""
    db = as_dict(db)
    items = []
    rep = db.get("report")
    if isinstance(rep, dict) and rep:
        sess = as_dict(rep.get("session"))
        items.append({"key": "prepared", "kind": "prepared report", "name": sess.get("name") or "Prepared report",
                      "id": sess.get("id"), "duration": sess.get("durationSeconds"), "mode": sess.get("mode"),
                      "incidents": sess.get("incidents"), "generated": rep.get("generatedText")})
    for i, pack in enumerate(as_list(db.get("sessions"))):
        pack = as_dict(pack)
        meta = as_dict(pack.get("meta"))
        items.append({"key": f"session:{i}", "kind": "saved session", "name": meta.get("name") or f"Session {i + 1}",
                      "id": meta.get("id"), "duration": meta.get("duration"), "mode": meta.get("mode"),
                      "incidents": len(as_list(pack.get("incidents"))), "generated": None})
    return items


def pick(db: dict, key: str | None = None) -> dict:
    """Return the report for a `sessions_in` key (default: the prepared report,
    else the newest saved session)."""
    db = as_dict(db)
    items = sessions_in(db)
    if not items:
        raise KeyError("the SavedVariables file holds no report and no saved session")
    if key is None:
        key = items[0]["key"] if items[0]["key"] == "prepared" else items[-1]["key"]
    if key == "prepared":
        rep = db.get("report")
        if not isinstance(rep, dict):
            raise KeyError("no prepared report")
        return scrub(rep)
    if key.startswith("session:"):
        packs = as_list(db.get("sessions"))
        idx = int(key.split(":", 1)[1])
        if not 0 <= idx < len(packs):
            raise KeyError(f"no saved session {key}")
        return scrub(from_pack(packs[idx]))
    # allow a session id or name
    for it in items:
        if str(it.get("id")) == key or it.get("name") == key:
            return pick(db, it["key"])
    raise KeyError(f"nothing matches {key!r}")


# [[ rendering ]]

def _json(obj) -> bytes:
    return (json.dumps(obj, indent=2, ensure_ascii=False, sort_keys=False, default=str) + "\n").encode("utf-8")


def _cell(v):
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float):
        return repr(round(v, 4))
    if isinstance(v, (dict, list)):
        return json.dumps(v, ensure_ascii=False)
    s = str(v)
    # a cell that starts like a formula would run in a spreadsheet
    if s and s[0] in "=+-@\t\r":
        s = "'" + s
    return s


def _csv(columns: list[tuple[str, str]], rows: list[dict]) -> bytes:
    """columns: (key, header). Headers carry units."""
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator="\n")
    w.writerow([h for _, h in columns])
    for r in rows:
        w.writerow([_cell(r.get(k)) for k, _ in columns])
    return buf.getvalue().encode("utf-8")


def _errors_log(errors: dict) -> bytes:
    lines = [f"# EqDebug Lua errors  total occurrences: {errors.get('total')}  not stored (cap): {errors.get('notStored')}", ""]
    for i, e in enumerate(as_list(errors.get("list")), 1):
        e = as_dict(e)
        lines.append(f"[{i}] x{e.get('count')}  addon: {e.get('addon') or 'unknown'}  first {e.get('firstSeconds')}s  last {e.get('lastSeconds')}s")
        lines.append("    " + str(e.get("message")))
        if e.get("stack"):
            for ln in str(e["stack"]).splitlines():
                lines.append("      " + ln)
        if e.get("incidents"):
            lines.append("    incidents: " + ", ".join(str(x) for x in as_list(e["incidents"])))
        lines.append("")
    if len(lines) == 2:
        lines.append("No Lua errors were recorded.")
    return ("\n".join(lines) + "\n").encode("utf-8")


def render_files(report: dict) -> dict[str, bytes]:
    """The 15 files of a diagnostic ZIP, as name -> bytes."""
    r = scrub(report)
    sess = as_dict(r.get("session"))
    manifest = dict(as_dict(r.get("manifest")))
    manifest.update({
        "schema": REPORT_SCHEMA, "tool": "EqDebug", "exporter": "EqDebug Exporter " + __version__,
        "files": FILES, "source": r.get("source", "prepared-report"),
        "units": as_dict(as_dict(r.get("system")).get("units")),
        "recordingDurationSeconds": sess.get("durationSeconds"),
        "privacy": "No passwords, tokens, chat, addon message contents, account, realm or character names are included. "
                   "Paths and error text are sanitised.",
    })
    if r.get("generatedText"):
        manifest["generated"] = r["generatedText"]
    files: dict[str, bytes] = {}
    files["manifest.json"] = _json(manifest)
    files["summary.txt"] = ("\n".join(str(x) for x in as_list(r.get("summary"))) + "\n").encode("utf-8")
    files["session.json"] = _json(sess)
    files["addons.csv"] = _csv([
        ("name", "addon"), ("title", "title"), ("kind", "kind"), ("cpuSource", "cpu_source"),
        ("cpuAvgMsPerSec", "cpu_avg_ms_per_s"), ("cpuMedian", "cpu_median_ms_per_s"), ("cpuP95", "cpu_p95_ms_per_s"),
        ("cpuP99", "cpu_p99_ms_per_s"), ("cpuPeak", "cpu_peak_ms_per_s"), ("cpuTotalMs", "cpu_total_ms"),
        ("memKB", "memory_kb"), ("memFirstKB", "memory_first_kb"), ("memMaxKB", "memory_max_kb"),
        ("allocKBPerSec", "alloc_kb_per_s"), ("allocPeakKBPerSec", "alloc_peak_kb_per_s"),
        ("retainedReadings", "retained_readings"), ("spikeInvolvement", "spike_involvement"),
        ("messages", "addon_messages"), ("messageBytes", "addon_message_bytes"),
    ], as_list(r.get("addons")))
    files["frames.csv"] = _csv([
        ("name", "frame"), ("owner", "owner"), ("cpuMs", "cpu_total_ms"), ("calls", "calls"),
        ("cpuMsPerSec", "cpu_ms_per_s"), ("callsPerSec", "calls_per_s"), ("allocKB", "alloc_kb"),
    ], as_list(r.get("frames")))
    files["events.csv"] = _csv([
        ("name", "event"), ("fires", "fires"), ("dispatches", "handler_calls"), ("cpuMs", "cpu_total_ms"),
        ("cpuMsPerSec", "cpu_ms_per_s"), ("firesPerSec", "fires_per_s"), ("listeners", "listeners"), ("allocKB", "alloc_kb"),
    ], as_list(r.get("events")))
    files["functions.csv"] = _csv([
        ("name", "function"), ("owner", "owner"), ("cpuExclusiveMs", "cpu_exclusive_ms"), ("cpuInclusiveMs", "cpu_inclusive_ms"),
        ("calls", "calls"), ("cpuMsPerSec", "cpu_ms_per_s"), ("callsPerSec", "calls_per_s"),
    ], as_list(r.get("functions")))
    files["fps.csv"] = _csv([
        ("t", "t_s"), ("w", "width_s"), ("fps", "fps_avg"), ("fmin", "fps_min"), ("ftmax", "frame_ms_max"), ("lat", "latency_ms"),
        ("mem", "lua_kb"), ("memmax", "lua_kb_max"), ("cpu", "lua_cpu_ms_per_s"), ("alloc", "alloc_kb_per_s"), ("gc", "collections"),
        ("err", "errors"), ("combat", "combat"), ("incidents", "incidents"),
    ], as_list(r.get("fps")))
    lat = as_dict(r.get("latency"))
    files["latency.csv"] = _csv([("t", "t_s"), ("latencyMs", "latency_ms")], as_list(lat.get("samples")))
    mem = as_dict(r.get("memory"))
    files["memory.csv"] = _csv([("t", "t_s"), ("retainedKB", "lua_kb_after_collection")], as_list(mem.get("retainedAfterCollection")))
    gc = as_dict(r.get("gc"))
    files["garbage_collection.csv"] = _csv([
        ("t", "t_s"), ("freedKB", "freed_kb"), ("preKB", "before_kb"), ("postKB", "after_kb"),
        ("allocatedSinceLastKB", "allocated_since_last_kb"), ("intervalSeconds", "interval_s"), ("frameMs", "frame_ms"),
        ("manual", "manual"), ("nearSpike", "near_spike"),
    ], as_list(gc.get("collections")))
    files["spikes.json"] = _json(as_dict(r.get("spikes")))
    files["errors.log"] = _errors_log(as_dict(r.get("errors")))
    files["diagnostics.json"] = _json(as_dict(r.get("diagnostics")))
    files["system.json"] = _json(as_dict(r.get("system")))
    return files


def default_zip_name(report: dict) -> str:
    name = report.get("fileName")
    if isinstance(name, str) and re.fullmatch(r"EqDebug_Report_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.zip", name):
        return name
    import time
    return time.strftime("EqDebug_Report_%Y-%m-%d_%H-%M-%S.zip")


def summary_text(report: dict) -> str:
    return "\n".join(str(x) for x in as_list(scrub(report).get("summary")))
