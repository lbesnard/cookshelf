import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "bump_version", Path(__file__).parent.parent / "scripts" / "bump_version.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def test_bump():
    assert [module.bump("1.2.3", p) for p in ("patch", "minor", "major")] == ["1.2.4", "1.3.0", "2.0.0"]
