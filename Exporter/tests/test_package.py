import hashlib
import io
import subprocess
import sys
import zipfile

import pytest


@pytest.fixture(scope="module")
def built(tmp_path_factory, repo_root):
    sys.path.insert(0, str(repo_root / "Scripts"))
    import package
    out = tmp_path_factory.mktemp("dist")
    assert package.main(["--out", str(out), "--check"]) == 0
    return out, package


def test_addon_zip_extracts_into_interface_addons(built):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        names = z.namelist()
    assert {n.split("/")[0] for n in names} == {"EqDebug"}
    assert "EqDebug/EqDebug.toc" in names
    assert "EqDebug/Assets/Icons/record.tga" in names
    assert "EqDebug/LICENSE.pfDebug" in names and "EqDebug/THIRD_PARTY_NOTICES.md" in names


def test_toc_matches_the_archive(built, repo_root):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        names = set(z.namelist())
    toc = (repo_root / "EqDebug" / "EqDebug.toc").read_text()
    listed = [l.strip().replace("\\", "/") for l in toc.splitlines() if l.strip() and not l.startswith("#")]
    assert listed and all("EqDebug/" + f in names for f in listed)
    # and every Lua file on disk is loaded by the TOC (no orphan modules)
    on_disk = {p.relative_to(repo_root / "EqDebug").as_posix() for p in (repo_root / "EqDebug").rglob("*.lua")}
    assert on_disk == set(listed)


def test_no_development_files(built):
    out, package = built
    for zname in ("EqDebug.zip", "EqDebug-Exporter.zip"):
        with zipfile.ZipFile(out / zname) as z:
            for n in z.namelist():
                low = n.lower()
                assert "/tests/" not in low and "__pycache__" not in low and ".git" not in low and not low.endswith(".pyc"), n
                assert "fixture" not in low and "mock_wow" not in low, n


def test_reproducible_and_checksums(built):
    out, package = built
    again = package.build_addon()
    assert again == (out / "EqDebug.zip").read_bytes()
    sums = dict(reversed(l.split("  ", 1)) for l in (out / "SHA256SUMS.txt").read_text().splitlines())
    for name in ("EqDebug.zip", "EqDebug-Exporter.zip"):
        assert sums[name] == hashlib.sha256((out / name).read_bytes()).hexdigest()


def test_exporter_zip_runs(built, tmp_path):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug-Exporter.zip") as z:
        z.extractall(tmp_path)
    top = tmp_path / "EqDebug-Exporter"
    assert (top / "eqdebug-exporter.pyz").is_file() and (top / "README.txt").is_file() and (top / "LICENSE").is_file()
    r = subprocess.run([sys.executable, str(top / "eqdebug-exporter.pyz"), "--version"], capture_output=True, text=True, timeout=60)
    assert r.returncode == 0 and "EqDebug Exporter" in (r.stdout + r.stderr)
    r = subprocess.run([sys.executable, "-m", "eqdebug_exporter", "--version"], cwd=top, capture_output=True, text=True, timeout=60)
    assert r.returncode == 0


def test_lua_lint_in_ci_tooling(repo_root):
    r = subprocess.run([sys.executable, "Scripts/lint_lua50.py", "--self-test"], cwd=repo_root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout
    r = subprocess.run([sys.executable, "Scripts/lint_lua50.py"], cwd=repo_root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout
