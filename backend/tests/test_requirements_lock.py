"""The hash-locked file must cover every pin in requirements.txt at the same version, with hashes, so images are reproducible."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def _pins(path: Path) -> dict[str, str]:
    out = {}
    for line in path.read_text().splitlines():
        m = re.match(r"^([A-Za-z0-9_.\-]+)(?:\[[^\]]*\])?==([^\s\;]+)", line.strip())
        if m:
            out[m.group(1).lower().replace("_", "-")] = m.group(2)
    return out


def test_every_top_level_pin_is_in_the_lock_at_the_same_version():
    top, lock = _pins(ROOT / "requirements.txt"), _pins(ROOT / "requirements.lock")
    assert top, "requirements.txt has no pins?"
    for name, ver in top.items():
        assert lock.get(name) == ver, f"{name}: requirements.txt {ver} vs lock {lock.get(name)}"


def test_lock_has_hashes_for_every_package_and_no_floating_ranges():
    text = (ROOT / "requirements.lock").read_text()
    blocks = re.split(r"\n(?=[A-Za-z0-9_.\-]+(?:\[[^\]]*\])?==)", text)
    pkgs = [b for b in blocks if re.match(r"^[A-Za-z0-9_.\-]+(?:\[[^\]]*\])?==", b)]
    assert len(pkgs) >= 20
    for b in pkgs:
        assert "--hash=sha256:" in b, b.splitlines()[0]
    assert not re.search(r"^\s*[A-Za-z0-9_.\-]+\s*[<>]=", (ROOT / "requirements.txt").read_text(), re.M), "floating range in requirements.txt"


def test_dockerfile_installs_from_the_lock_with_hash_checking():
    d = (ROOT / "Dockerfile").read_text()
    assert "--require-hashes" in d and "requirements.lock" in d
