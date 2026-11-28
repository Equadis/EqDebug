import io
import stat
import zipfile

import pytest

from eqdebug_exporter import report, zipio
from eqdebug_exporter.zipio import UnsafeArchive, extract, read_report_files, validate_files, validate_zip, write_zip

MANIFEST = b'{"schema": 1, "tool": "EqDebug", "files": []}\n'


def good_files():
    files = {n: b"x\n" for n in report.FILES}
    files["manifest.json"] = MANIFEST
    for n in ("session.json", "spikes.json", "diagnostics.json", "system.json"):
        files[n] = b"{}\n"
    for n in report.FILES:
        if n.endswith(".csv"):
            files[n] = b"a,b\n1,2\n"
    return files


def craft(path, entries, **zinfo):
    """Write a ZIP with arbitrary entry names, the way an attacker would."""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in entries:
            info = zipfile.ZipInfo(name)
            info.compress_type = zipfile.ZIP_DEFLATED
            for k, v in zinfo.items():
                setattr(info, k, v)
            z.writestr(info, data)
    return path


def test_roundtrip_and_validation(tmp_path):
    p = write_zip(tmp_path / "EqDebug_Report_2026-01-01_00-00-00.zip", good_files())
    assert validate_zip(p) == []
    got = read_report_files(p)
    assert set(got) == set(report.FILES)
    written = extract(p, tmp_path / "out")
    assert len(written) == 15
    assert all(w.parent == (tmp_path / "out").resolve() for w in written)
    assert (tmp_path / "out" / "manifest.json").read_bytes() == MANIFEST


def test_zip_is_written_atomically_and_names_are_checked(tmp_path):
    with pytest.raises(ValueError):
        write_zip(tmp_path / "x.zip", {"../evil.txt": b"x"})
    assert not list(tmp_path.glob("*"))


@pytest.mark.parametrize("name", [
    "../evil.txt", "..\\evil.txt", "/etc/passwd", "C:\\Windows\\x.dll", "C:/x", "a/b.txt", "sub\\file.txt",
    "./manifest.json", "manifest.json/", "..", ".", "", " manifest.json", "man\x00ifest.json", "ma\nnifest.json",
])
def test_path_traversal_and_odd_names_are_rejected(tmp_path, name):
    p = craft(tmp_path / "bad.zip", [(name, b"x")])
    with pytest.raises(UnsafeArchive):
        read_report_files(p)
    with pytest.raises(UnsafeArchive):
        extract(p, tmp_path / "out")
    assert not (tmp_path / "evil.txt").exists()
    assert not (tmp_path.parent / "evil.txt").exists()
    assert validate_zip(p)


def test_unexpected_file_names_are_rejected(tmp_path):
    p = craft(tmp_path / "bad.zip", [("payload.exe", b"MZ")])
    with pytest.raises(UnsafeArchive, match="unexpected file"):
        read_report_files(p)


def test_duplicate_entries_are_rejected(tmp_path):
    p = tmp_path / "dup.zip"
    with zipfile.ZipFile(p, "w") as z:
        z.writestr("manifest.json", b"1")
        with pytest.warns(UserWarning):
            z.writestr("manifest.json", b"2")
    with pytest.raises(UnsafeArchive, match="duplicate"):
        read_report_files(p)


def test_links_are_rejected(tmp_path):
    p = craft(tmp_path / "link.zip", [("manifest.json", "/etc/passwd")], external_attr=(stat.S_IFLNK | 0o777) << 16)
    with pytest.raises(UnsafeArchive, match="symbolic link"):
        read_report_files(p)


def test_encrypted_entries_are_rejected(tmp_path):
    p = craft(tmp_path / "enc.zip", [("manifest.json", b"x")])
    raw = bytearray(p.read_bytes())
    raw[raw.find(b"PK") + 6] |= 1          # local header flag bits
    raw[raw.find(b"PK") + 8] |= 1          # central directory flag bits
    p.write_bytes(bytes(raw))
    with pytest.raises(UnsafeArchive, match="encrypted"):
        read_report_files(p)


def test_directory_entries_are_rejected(tmp_path):
    p = tmp_path / "dir.zip"
    with zipfile.ZipFile(p, "w") as z:
        z.writestr(zipfile.ZipInfo("sub/"), b"")
    with pytest.raises(UnsafeArchive):
        read_report_files(p)


def test_too_many_entries(tmp_path, monkeypatch):
    monkeypatch.setattr(zipio, "MAX_ENTRIES", 3)
    p = craft(tmp_path / "many.zip", [(n, b"x") for n in report.FILES[:5]])
    with pytest.raises(UnsafeArchive, match="too many"):
        read_report_files(p)


def test_decompression_bomb_by_size(tmp_path, monkeypatch):
    monkeypatch.setattr(zipio, "MAX_FILE_BYTES", 1024 * 1024)
    monkeypatch.setattr(zipio, "MAX_RATIO", 10 ** 9)          # isolate the size limit
    p = craft(tmp_path / "bomb.zip", [("fps.csv", b"0" * (5 * 1024 * 1024))])
    with pytest.raises(UnsafeArchive, match="expands past"):
        read_report_files(p)


def test_decompression_bomb_by_ratio(tmp_path):
    p = craft(tmp_path / "bomb.zip", [("fps.csv", b"\0" * (8 * 1024 * 1024))])
    assert p.stat().st_size < 20_000
    with pytest.raises(UnsafeArchive, match="bomb"):
        read_report_files(p)


def test_total_size_limit(tmp_path, monkeypatch):
    monkeypatch.setattr(zipio, "MAX_TOTAL_BYTES", 100)
    p = write_zip(tmp_path / "r.zip", {n: b"x" * 60 for n in ("manifest.json", "summary.txt", "session.json")})
    with pytest.raises(UnsafeArchive, match="total size"):
        read_report_files(p)


def test_a_lying_header_is_not_trusted(tmp_path, monkeypatch):
    """Sizes come from the bytes actually produced, not from the archive's claim."""
    monkeypatch.setattr(zipio, "MAX_FILE_BYTES", 100_000)
    monkeypatch.setattr(zipio, "MAX_RATIO", 10 ** 9)
    p = tmp_path / "lie.zip"
    craft(p, [("fps.csv", b"1" * 500_000)])
    raw = bytearray(p.read_bytes())
    # patch the local header and central directory to claim a tiny uncompressed size
    sig = b"PK\x03\x04"
    i = raw.find(sig)
    raw[i + 22:i + 26] = (10).to_bytes(4, "little")
    j = raw.find(b"PK\x01\x02")
    raw[j + 24:j + 28] = (10).to_bytes(4, "little")
    p.write_bytes(bytes(raw))
    with pytest.raises((UnsafeArchive,)):
        read_report_files(p)


def test_not_a_zip_and_truncated(tmp_path):
    p = tmp_path / "x.zip"
    p.write_bytes(b"this is not a zip file at all")
    with pytest.raises(UnsafeArchive, match="not a valid"):
        read_report_files(p)
    good = write_zip(tmp_path / "g.zip", good_files())
    data = good.read_bytes()
    (tmp_path / "t.zip").write_bytes(data[: len(data) // 2])
    assert validate_zip(tmp_path / "t.zip")


def test_huge_archive_is_refused_before_reading(tmp_path, monkeypatch):
    monkeypatch.setattr(zipio, "MAX_ZIP_BYTES", 10)
    p = write_zip(tmp_path / "g.zip", good_files())
    assert validate_zip(p) and "too large" in validate_zip(p)[0]


def test_extraction_never_follows_an_existing_link(tmp_path):
    out = tmp_path / "out"
    out.mkdir()
    target = tmp_path / "secret.txt"
    target.write_text("keep")
    link = out / "manifest.json"
    try:
        link.symlink_to(target)
    except (OSError, NotImplementedError):
        pytest.skip("symlinks unavailable")
    p = write_zip(tmp_path / "g.zip", good_files())
    with pytest.raises(UnsafeArchive):
        extract(p, out)
    assert target.read_text() == "keep"


def test_validate_reports_missing_and_malformed(tmp_path):
    files = good_files()
    del files["errors.log"]
    assert any("missing errors.log" in p for p in validate_files(files))
    files = good_files()
    files["manifest.json"] = b"{not json"
    assert any("not valid JSON" in p for p in validate_files(files))
    files = good_files()
    files["manifest.json"] = b'{"schema": 99, "tool": "EqDebug"}'
    assert any("unsupported schema" in p for p in validate_files(files))
    files = good_files()
    files["manifest.json"] = b'{"schema": 1, "tool": "Other"}'
    assert any("does not come from EqDebug" in p for p in validate_files(files))
    files = good_files()
    files["spikes.json"] = b"nope"
    assert any("spikes.json is not valid JSON" in p for p in validate_files(files))
    files = good_files()
    files["fps.csv"] = b""
    assert any("no header" in p for p in validate_files(files))
    files = good_files()
    files["extra.bin"] = b"x"
    assert any("unexpected" in p for p in validate_files(files))
