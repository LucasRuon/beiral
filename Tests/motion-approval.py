#!/usr/bin/env python3
"""The site that C54 approved, and the check that what is about to be published is that one.

    python3 Tests/motion-approval.py    # exit 0 if it is, 1 with the reason if it is not

site-tests.py writes Tests/motion-approval.json, and only when C54 passes, on a Mac that has the recordings: the SHA-256
of every file of site/ as it was served to the proof, and of site-tests.py itself, so that a change to either one asks
for C54 again. The Pages workflow publishes nothing that differs. Standard library only: its gate installs nothing.
"""
import hashlib
import json
import sys
from pathlib import Path

APPROVAL = "Tests/motion-approval.json"
PROOF = "Tests/site-tests.py"


def hashes(root, site):
    """{path in the repository: SHA-256} of the files in `site`, the folder published as site/, and of the proof."""
    files = {f"site/{path.relative_to(site).as_posix()}": path
             for path in site.rglob("*") if path.is_file() and path.name != ".DS_Store"}
    files[PROOF] = root / PROOF
    return {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in sorted(files.items())}


def difference(root):
    """Why what is in `root` is not what C54 approved, or nothing."""
    approval = root / APPROVAL
    if not approval.is_file():
        return f"there is no {APPROVAL}"
    approved = json.loads(approval.read_text())
    current = hashes(root, root / "site")
    # Neither is in the hashes, and the upload would publish both: it follows links, and takes every file.
    unhashed = sorted(path.relative_to(root).as_posix() for path in (root / "site").rglob("*")
                      if path.is_symlink() or path.name == ".DS_Store")
    if unhashed:
        return f"not covered by the approval: {', '.join(unhashed)}"
    changed = sorted(name for name in approved.keys() | current.keys() if approved.get(name) != current.get(name))
    return f"changed since the approval: {', '.join(changed)}" if changed else ""


if __name__ == "__main__":
    reason = difference(Path(__file__).resolve().parent.parent)
    if reason:
        print(reason)
    sys.exit(1 if reason else 0)
