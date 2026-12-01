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


DEV_DIRS = {"Docs", "Tests", "Scripts", "Exporter", "dist", ".git", ".github", "__pycache__"}


def _listed(repo_root):
    toc = (repo_root / "EqDebug.toc").read_text(encoding="utf-8")
    return [l.strip().replace(chr(92), "/") for l in toc.splitlines() if l.strip() and not l.startswith("#")]


def test_toc_matches_the_archive(built, repo_root):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        names = set(z.namelist())
    listed = _listed(repo_root)
    assert listed and all("EqDebug/" + f in names for f in listed)
    # and every addon Lua file on disk is loaded by the TOC (no orphan modules)
    on_disk = {p.relative_to(repo_root).as_posix() for p in repo_root.rglob("*.lua")
               if not DEV_DIRS & set(p.relative_to(repo_root).parts)}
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


# --- install-structure regressions ---------------------------------------------------
# An installed EqDebug had no EqDebug.toc where the game looks and a second EqDebug/
# folder inside the first: the repository root (docs, tests, scripts and the addon
# folder) had been unpacked as the addon. These pin the shape of the release archive.

def _bs(text):
    """TOC paths use backslashes; the tests write them with slashes."""
    return text.replace("/", chr(92))


def _rewrite(zip_bytes, rename=None, drop=(), add=None, edit=None):
    """A copy of the addon archive with one thing wrong with it."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(zip_bytes)) as src, zipfile.ZipFile(out, "w") as dst:
        for n in src.namelist():
            if n in drop:
                continue
            data = src.read(n)
            if edit and n in edit:
                data = edit[n](data.decode("utf-8")).encode("utf-8")
            dst.writestr(rename(n) if rename else n, data)
        for n, data in (add or {}).items():
            dst.writestr(n, data)
    return out.getvalue()


@pytest.fixture(scope="module")
def good(built):
    out, package = built
    return package, (out / "EqDebug.zip").read_bytes()


def test_the_real_archive_has_no_problems(good):
    package, data = good
    assert package.verify_addon(data) == []


def test_exactly_one_top_level_folder_with_the_toc_directly_inside(good):
    package, data = good
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = z.namelist()
    assert {n.split("/")[0] for n in names} == {"EqDebug"}
    assert [n for n in names if n.endswith(".toc")] == ["EqDebug/EqDebug.toc"]
    assert not any(n.startswith("EqDebug/EqDebug/") for n in names)


def test_missing_toc_is_caught(good):
    package, data = good
    bad = _rewrite(data, drop={"EqDebug/EqDebug.toc"})
    problems = package.verify_addon(bad)
    assert any("only TOC" in p for p in problems)


def test_wrong_folder_name_is_caught(good):
    package, data = good
    for top in ("EqDebug-main", "eqdebug", "EqDebug-1.0.0"):
        bad = _rewrite(data, rename=lambda n, top=top: top + n[len("EqDebug"):])
        problems = package.verify_addon(bad)
        assert any("top level must be exactly EqDebug/" in p for p in problems), (top, problems)


def test_a_second_top_level_folder_is_caught(good):
    package, data = good
    bad = _rewrite(data, add={"Docs/README.md": b"x"})
    assert any("top level" in p for p in package.verify_addon(bad))


def test_duplicate_nesting_is_caught(good):
    package, data = good
    bad = _rewrite(data, rename=lambda n: "EqDebug/" + n)       # EqDebug/EqDebug/...
    problems = package.verify_addon(bad)
    assert any("nested" in p for p in problems)
    assert any("only TOC" in p for p in problems)


def test_the_repository_layout_is_not_a_package(good):
    """What a naive installer unpacks: repo root, the addon one level down."""
    package, data = good
    bad = _rewrite(data, rename=lambda n: "EqDebug/EqDebug/" + n[len("EqDebug/"):],
                   add={"EqDebug/README.md": b"x", "EqDebug/Tests/run.lua": b"x"})
    assert package.verify_addon(bad)


def test_toc_reference_to_a_missing_file_is_caught(good):
    package, data = good
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace(_bs("Core/Core.lua"), _bs("Core/Gone.lua\nCore/Core.lua"))})
    assert any("Gone.lua" in p for p in package.verify_addon(bad))


def test_toc_reference_with_the_wrong_case_is_caught(good):
    package, data = good
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace(_bs("Core/Util.lua"), _bs("core/util.lua"))})
    assert any("util.lua" in p for p in package.verify_addon(bad))


def test_toc_with_a_duplicate_entry_is_caught(good):
    package, data = good
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace(_bs("Core/Util.lua"), _bs("Core/Util.lua\nCore/Util.lua"))})
    assert any("more than once" in p for p in package.verify_addon(bad))


@pytest.mark.parametrize("line", ["## Interface: 11200", "## Interface: 20400", "## Interface: 30300", "## Interface: 11201"])
def test_interface_version_must_be_1_12(good, line):
    package, data = good
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace("## Interface: 11200", line)})
    problems = package.verify_addon(bad)
    assert (problems == []) == (line == "## Interface: 11200")


def test_missing_interface_line_is_caught(good):
    package, data = good
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace("## Interface: 11200\n", "")})
    assert any("Interface" in p for p in package.verify_addon(bad))


def test_load_order_is_enforced(good):
    package, data = good

    def swap(t):
        lines = t.splitlines()
        i, j = lines.index(_bs("Compatibility/Compat.lua")), lines.index(_bs("Core/Util.lua"))
        lines[i], lines[j] = lines[j], lines[i]
        return "\n".join(lines) + "\n"

    assert any("load first" in p for p in package.verify_addon(_rewrite(good[1], edit={"EqDebug/EqDebug.toc": swap})))
    bad = _rewrite(data, edit={"EqDebug/EqDebug.toc": lambda t: t.replace(_bs("Core/Core.lua\n"), "").rstrip("\n") + _bs("\nCore/Core.lua\nUI/Widget.lua\n")})
    assert any("load last" in p for p in package.verify_addon(bad))


def test_source_toc_is_1_12_and_loads_only_files_that_exist(repo_root):
    toc = (repo_root / "EqDebug.toc").read_text(encoding="utf-8")
    on_disk = {p.relative_to(repo_root).as_posix() for p in repo_root.rglob("*")
               if p.is_file() and not DEV_DIRS & set(p.relative_to(repo_root).parts)}
    sys.path.insert(0, str(repo_root / "Scripts"))
    import package
    assert package.check_toc(toc, on_disk) == []


def test_package_script_fails_on_a_bad_archive(good, tmp_path, monkeypatch):
    """The build itself refuses to ship a broken archive (non-zero exit)."""
    package, data = good
    broken = _rewrite(data, drop={"EqDebug/EqDebug.toc"})
    monkeypatch.setattr(package, "build_addon", lambda: broken)
    assert package.main(["--out", str(tmp_path)]) == 1


# --- flattened repository: the root is the addon -------------------------------------

def test_the_repository_root_is_the_addon(repo_root):
    """EqDebug.toc is at the root and there is no second EqDebug/ folder to nest into."""
    assert (repo_root / "EqDebug.toc").is_file()
    assert not (repo_root / "EqDebug").exists(), "a nested EqDebug/ folder is back"
    assert not list(repo_root.rglob("EqDebug/EqDebug.toc"))
    tocs = [p for p in repo_root.glob("*.toc")]
    assert [p.name for p in tocs] == ["EqDebug.toc"]
    assert (repo_root / "Assets" / "Icons").is_dir() and (repo_root / "LICENSE.pfDebug").is_file()
    for keep in ("Docs", "Tests", "Scripts", "Exporter"):
        assert (repo_root / keep).is_dir(), keep


def _copy_repo(repo_root, dest):
    """What a GitHub-based manager unpacks: the tracked files, as they are."""
    out = subprocess.run(["git", "ls-files", "-z"], cwd=repo_root, capture_output=True, check=True).stdout
    for rel in filter(None, out.decode("utf-8").split(chr(0))):
        if (repo_root / rel).is_file():
            target = dest / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((repo_root / rel).read_bytes())


def _assert_installed(folder, package):
    """What the game needs: the TOC directly in the folder, every reference present, nothing nested."""
    assert (folder / "EqDebug.toc").is_file()
    assert not (folder / "EqDebug").exists(), "duplicate EqDebug/EqDebug nesting"
    toc = (folder / "EqDebug.toc").read_text(encoding="utf-8")
    present = {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
    assert package.check_toc(toc, present) == []


def test_direct_repository_install(repo_root, built, tmp_path):
    """Repository contents unpacked into AddOns/EqDebug (EqUpdater, git clone, Download ZIP)."""
    out, package = built
    if not (repo_root / ".git").exists():
        pytest.skip("not a git checkout")
    addons = tmp_path / "Interface" / "AddOns"
    _copy_repo(repo_root, addons / "EqDebug")
    _assert_installed(addons / "EqDebug", package)


def test_release_zip_install(built, tmp_path):
    """The release archive extracted into AddOns."""
    out, package = built
    addons = tmp_path / "Interface" / "AddOns"
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        z.extractall(addons)
    assert [p.name for p in addons.iterdir()] == ["EqDebug"]
    _assert_installed(addons / "EqDebug", package)


def test_release_zip_holds_only_addon_files(built, repo_root):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        names = z.namelist()
    for n in names:
        parts = n.split("/")
        assert parts[0] == "EqDebug" and not DEV_DIRS & set(parts), n
        assert n not in ("EqDebug/README.md", "EqDebug/CHANGELOG.md"), n
    assert set(names) == {"EqDebug/" + r for r, _ in package.addon_files()}


def test_exporter_is_packaged_separately(built):
    out, package = built
    with zipfile.ZipFile(out / "EqDebug.zip") as z:
        assert not any("eqdebug_exporter" in n or n.endswith(".pyz") for n in z.namelist())
    with zipfile.ZipFile(out / "EqDebug-Exporter.zip") as z:
        assert {n.split("/")[0] for n in z.namelist()} == {"EqDebug-Exporter"}
        assert not any(n.endswith(".toc") or n.endswith(".lua") for n in z.namelist())
