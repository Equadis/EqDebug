import shutil
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Exporter"))


@pytest.fixture(scope="session")
def repo_root() -> Path:
    return ROOT


@pytest.fixture(scope="session")
def sv_file(tmp_path_factory, repo_root) -> Path:
    """SavedVariables written by the real addon (running in the mocked client)
    through the Lua side's 1.12-format serializer."""
    import subprocess
    luajit = shutil.which("luajit")
    if not luajit:
        pytest.skip("luajit is not installed")
    out = tmp_path_factory.mktemp("sv") / "EqDebug.lua"
    r = subprocess.run([luajit, "Tests/dump_sv.lua", str(out), "full"], cwd=repo_root, capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr + r.stdout
    return out
