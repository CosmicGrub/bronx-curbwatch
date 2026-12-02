#!/usr/bin/env python3
"""CI check: every FROM in the Dockerfile must be pinned by sha256 digest (64 hex chars). A documented placeholder
(`@sha256:REPLACE_WITH_DIGEST`) is rejected too. Usage: python scripts/check_dockerfile_pin.py [Dockerfile]. Exit 0 ok, 1 not pinned."""
import re
import sys
from pathlib import Path

PINNED = re.compile(r"^FROM\s+(--\S+\s+)*\S+@sha256:[0-9a-f]{64}(\s+AS\s+\S+)?\s*$", re.I)


def unpinned(text: str) -> list[str]:
    stages = set()
    bad = []
    for line in text.splitlines():
        line = line.strip()
        if not line.upper().startswith("FROM "):
            continue
        m = re.search(r"\sAS\s+(\S+)\s*$", line, re.I)
        parts = [p for p in line.split()[1:] if not p.startswith("--")]
        if parts and parts[0] in stages:          # FROM <earlier build stage>
            pass
        elif not PINNED.match(line):
            bad.append(line)
        if m:
            stages.add(m.group(1))
    return bad


if __name__ == "__main__":
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent / "Dockerfile"
    bad = unpinned(path.read_text())
    for b in bad:
        print(f"NOT PINNED BY DIGEST: {b}", file=sys.stderr)
    print("ok" if not bad else "fail")
    sys.exit(1 if bad else 0)
