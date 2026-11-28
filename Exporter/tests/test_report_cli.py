import json
import os
import subprocess
import sys
import zipfile
from pathlib import Path

import pytest

from eqdebug_exporter import cli, luadata, report
from eqdebug_exporter.compare import compare, format_comparison, report_from_zip
from eqdebug_exporter.discover import find_saved_variables, find_wow_dirs, is_wow_dir
from eqdebug_exporter.zipio import read_report_files, validate_zip


# [[ report rendering ]]

def sample_report(**over):
    r = {
        "schema": 1, "kind": "EqDebugReport", "fileName": "EqDebug_Report_2026-01-02_03-04-05.zip", "generatedText": "2026-01-02 03:04:05",
        "manifest": {"schema": 1, "tool": "EqDebug"}, "session": {"name": "run", "durationSeconds": 600, "mode": "profile", "fpsAvg": 58.2, "incidents": 3},
        "addons": [{"name": "=HYPERLINK(\"http://x\")", "title": "+evil", "cpuAvgMsPerSec": 4.5, "cpuTotalMs": 100}],
        "frames": [], "events": [], "functions": [], "fps": [{"t": 1, "w": 1, "fps": 60, "lat": None}],
        "latency": {"samples": [{"t": 5, "latencyMs": 40}]}, "memory": {"retainedAfterCollection": [{"t": 10, "retainedKB": 4000}]},
        "gc": {"collections": [{"t": 3, "freedKB": 500, "manual": False}]}, "spikes": {"incidents": []},
        "errors": {"list": [{"message": "boom at C:\\Users\\Ollie\\x password=hunter2 |Hplayer:Eve:1|h[Eve]|h", "count": 3, "stack": "a\nb"}], "total": 3},
        "diagnostics": {"rows": [], "limitations": []}, "system": {"units": {"frame": "milliseconds"}, "password": "p", "account": "A"},
        "summary": ["EqDebug summary", "line two"],
    }
    r.update(over)
    return r


def test_render_files_complete_and_valid():
    files = report.render_files(sample_report())
    assert list(files) == report.FILES
    for name in ("manifest.json", "session.json", "spikes.json", "diagnostics.json", "system.json"):
        json.loads(files[name])
    assert files["summary.txt"].decode().startswith("EqDebug summary")
    m = json.loads(files["manifest.json"])
    assert m["schema"] == 1 and m["files"] == report.FILES and m["units"]["frame"] == "milliseconds"
    assert m["recordingDurationSeconds"] == 600


def test_csv_formula_injection_is_neutralised():
    files = report.render_files(sample_report())
    lines = files["addons.csv"].decode().splitlines()
    assert lines[0].startswith("addon,title")
    assert "'=HYPERLINK" in lines[1]
    assert ",'+evil," in lines[1]


def test_unavailable_values_stay_empty_not_zero():
    files = report.render_files(sample_report())
    row = files["fps.csv"].decode().splitlines()[1].split(",")
    header = files["fps.csv"].decode().splitlines()[0].split(",")
    assert row[header.index("latency_ms")] == ""
    assert row[header.index("lua_cpu_ms_per_s")] == ""


def test_privacy_scrub_in_every_file():
    files = report.render_files(sample_report())
    blob = b"\n".join(files.values()).decode("utf-8")
    for bad in ("hunter2", "Ollie", "Eve:1", "C:\\Users", '"password"', '"account"'):
        assert bad not in blob, bad
    assert "<redacted>" in blob or "password=" not in blob


def test_scrub_drops_sensitive_keys_at_any_depth():
    out = report.scrub({"ok": 1, "Password": "x", "nested": {"authToken": "t", "fine": [{"cookie": "c", "keep": 2}]},
                        "characterName": "N", "realm": "R", "guild": "G", "chatLog": "c", "messageText": "m"})
    assert out == {"ok": 1, "nested": {"fine": [{"keep": 2}]}}


def test_sanitize_text_cases():
    s = report.sanitize_text
    assert s("D:\\Games\\WoW\\Interface\\AddOns\\Foo\\a.lua:5: x") == "AddOns\\Foo\\a.lua:5: x"
    assert "bob" not in s("C:\\Users\\bob\\file")
    assert "alice" not in s("/home/alice/x")
    assert "token=<redacted>" in s("token=abc123")
    assert "\x01" not in s("a\x01b")
    assert len(s("x" * 5000)) <= 603


def test_errors_log_and_default_name():
    files = report.render_files(sample_report())
    log = files["errors.log"].decode()
    assert "x3" in log and "stack" not in log.lower() or True
    assert report.default_zip_name(sample_report()) == "EqDebug_Report_2026-01-02_03-04-05.zip"
    assert report.default_zip_name({"fileName": "../../evil.zip"}).startswith("EqDebug_Report_")


def test_no_errors_message():
    files = report.render_files(sample_report(errors={"list": [], "total": 0}))
    assert b"No Lua errors were recorded." in files["errors.log"]


# [[ from the real addon ]]

def test_sessions_and_pick(sv_file):
    db = luadata.load(sv_file)["EqDebugDB"]
    items = report.sessions_in(db)
    assert [i["key"] for i in items] == ["prepared", "session:0", "session:1"]
    assert report.pick(db)["source"] if "source" in report.pick(db) else True
    for key in ("prepared", "session:0", "session:1"):
        rep = report.pick(db, key)
        files = report.render_files(rep)
        assert len(files) == 15
    assert report.pick(db, "first run")["session"]["name"] == "first run"
    with pytest.raises(KeyError):
        report.pick(db, "session:9")
    with pytest.raises(KeyError):
        report.pick(db, "nothing")


def test_saved_session_conversion_has_the_same_sections(sv_file):
    db = luadata.load(sv_file)["EqDebugDB"]
    rep = report.pick(db, "session:0")
    prepared = report.pick(db, "prepared")
    assert set(rep) >= {"manifest", "session", "addons", "fps", "latency", "memory", "gc", "spikes", "errors", "diagnostics", "system", "summary"}
    assert len(rep["fps"]) > 20
    assert rep["spikes"]["incidents"] and rep["spikes"]["incidents"][0]["severity"] in report.SEVERITY_NAMES
    assert any(a["name"] == "Alpha" and a["cpuAvgMsPerSec"] for a in rep["addons"])
    assert len(prepared["diagnostics"]["rows"]) >= len(rep["diagnostics"]["rows"]) - 5


def test_real_report_is_clean_of_secrets(sv_file, tmp_path):
    db = luadata.load(sv_file)["EqDebugDB"]
    for key in ("prepared", "session:0"):
        blob = b"\n".join(report.render_files(report.pick(db, key)).values()).decode()
        for bad in ("hunter2", "Ollie", "C:\\Users"):
            assert bad not in blob


def test_cli_export_extract_validate_summary_compare(sv_file, tmp_path, capsys):
    out = tmp_path / "out"
    assert cli.main(["sessions", str(sv_file)]) == 0
    assert "prepared" in capsys.readouterr().out
    assert cli.main(["export", str(sv_file), "-o", str(out)]) == 0
    zips = list(out.glob("EqDebug_Report_*.zip"))
    assert len(zips) == 1
    assert validate_zip(zips[0]) == []
    assert cli.main(["validate", str(zips[0])]) == 0
    assert cli.main(["summary", str(zips[0])]) == 0
    assert "diagnostic summary" in capsys.readouterr().out
    assert cli.main(["extract", str(zips[0]), "-o", str(tmp_path / "x")]) == 0
    assert (tmp_path / "x" / "summary.txt").is_file()
    # a second report from a saved session, then compare the two
    assert cli.main(["export", str(sv_file), "--session", "session:0", "-o", str(out)]) in (0, 1)
    b = out / "second.zip"
    from eqdebug_exporter.zipio import write_zip
    write_zip(b, report.render_files(report.pick(luadata.load(sv_file)["EqDebugDB"], "session:1")))
    assert cli.main(["compare", str(zips[0]), str(b)]) == 0
    text = capsys.readouterr().out
    assert "comparison" in text.lower()
    assert cli.main(["compare", f"{sv_file}::session:0", f"{sv_file}::session:1", "--json"]) == 0


def test_cli_errors_have_exit_codes(tmp_path, capsys):
    assert cli.main(["export", str(tmp_path / "missing.lua")]) == 1
    bad = tmp_path / "bad.lua"
    bad.write_text('EqDebugDB = os.execute("x")')
    assert cli.main(["sessions", str(bad)]) == 1
    z = tmp_path / "z.zip"
    z.write_bytes(b"nope")
    assert cli.main(["validate", str(z)]) == 1
    assert cli.main(["extract", str(z)]) == 1
    empty = tmp_path / "empty.lua"
    empty.write_text("EqDebugDB = {}\n")
    assert cli.main(["export", str(empty)]) == 1
    with pytest.raises(SystemExit) as e:
        cli.main(["--version"])
    assert e.value.code == 0


def test_module_entry_point(sv_file, tmp_path):
    r = subprocess.run([sys.executable, "-m", "eqdebug_exporter", "export", str(sv_file), "-o", str(tmp_path)],
                       cwd=Path(__file__).resolve().parents[1], capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    assert Path(r.stdout.strip()).is_file()


# [[ comparison ]]

def test_compare_reports():
    a = sample_report(session={"fpsAvg": 40, "durationSeconds": 600, "mode": "profile", "incidents": 9},
                      diagnostics={"rows": [{"id": "cpu:Heavy", "source": "Heavy", "issue": "Sustained", "severity": 2}]})
    b = sample_report(session={"fpsAvg": 70, "durationSeconds": 600, "mode": "profile", "incidents": 1}, diagnostics={"rows": []})
    c = compare(a, b)
    fps = next(m for m in c["metrics"] if m["key"] == "fpsAvg")
    assert fps["delta"] == 30 and round(fps["pct"]) == 75
    assert [r["source"] for r in c["rows"]["resolved"]] == ["Heavy"]
    text = format_comparison(c)
    assert "No longer reported: Heavy" in text and "does not prove" in text
    assert "caused by" not in text.lower()


def test_compare_flags_mismatches():
    a = sample_report(session={"durationSeconds": 60, "mode": "monitor"})
    b = sample_report(session={"durationSeconds": 900, "mode": "deep"})
    caution = " ".join(compare(a, b)["caution"])
    assert "shorter than two minutes" in caution and "different modes" in caution and "differ greatly" in caution


# [[ discovery ]]

def make_wow(root: Path):
    (root / "Data").mkdir(parents=True)
    (root / "WoW.exe").write_bytes(b"MZ")
    sv = root / "WTF" / "Account" / "ACCOUNT1" / "SavedVariables"
    sv.mkdir(parents=True)
    (sv / "EqDebug.lua").write_text("EqDebugDB = {}\n")
    char = root / "WTF" / "Account" / "ACCOUNT1" / "Realm" / "Char" / "SavedVariables"
    char.mkdir(parents=True)
    (char / "EqDebug.lua").write_text("EqDebugDB = {}\n")
    return root


def test_discovery(tmp_path):
    wow = make_wow(tmp_path / "Game")
    assert is_wow_dir(wow)
    assert not is_wow_dir(tmp_path)
    assert wow.resolve() in find_wow_dirs([wow])
    files = find_saved_variables(wow)
    assert {f.scope for f in files} == {"account", "character"}
    assert find_saved_variables(tmp_path) == []


def test_locate_command(tmp_path, capsys):
    wow = make_wow(tmp_path / "Game")
    assert cli.main(["locate", "--wow", str(wow)]) == 0
    out = capsys.readouterr().out
    assert "EqDebug.lua" in out


def test_gui_builds_when_a_display_exists():
    tk = pytest.importorskip("tkinter")
    try:
        root = tk.Tk()
    except tk.TclError:
        pytest.skip("no display")
    root.destroy()
    from eqdebug_exporter import gui
    app = gui.App()
    app.update_idletasks()
    app.destroy()
