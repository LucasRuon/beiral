#!/usr/bin/env python3
"""Collect release notes from pull requests merged since the previous tag.

Usage: python3 scripts/release-notes.py --tag v1.3.0 --sha256 <hash> [--repo owner/name] [--head REF]

List user-facing changes from each PR's "## Release notes" section (also
accepting the Portuguese heading), with a "### Portuguese" subsection.
Only list items are published. Any other text, such as "No change for people
who use the app.", is left out and reported on standard error.
Uses the GitHub CLI with GH_TOKEN in CI.
"""
from pathlib import Path
import argparse
import json
import re
import subprocess
import sys

PR_SUBJECT = re.compile(r"^Merge pull request #(\d+)|\(#(\d+)\)$")
ITEM = re.compile(r" ?(?:[-*+]|\d{1,9}[.)])\s+")
SECTION = re.compile(r"^##\s+(Notas da release|Release notes)\s*$", re.IGNORECASE)


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def previous_tag(head):
    try:
        return run("git", "describe", "--tags", "--abbrev=0", "--match", "v[0-9]*", f"{head}^")
    except subprocess.CalledProcessError:
        return None


def pull_numbers(previous, head):
    span = f"{previous}..{head}" if previous else head
    numbers = []
    for subject in run("git", "log", "--first-parent", "--format=%s", span).splitlines():
        match = PR_SUBJECT.search(subject)
        if match:
            numbers.append(int(match.group(1) or match.group(2)))
    return sorted(set(numbers))


def release_section(body):
    lines, inside = [], False
    for line in (body or "").replace("\r\n", "\n").splitlines():
        if SECTION.match(line):
            inside = True
        elif inside and re.match(r"^##\s", line):
            break
        elif inside:
            lines.append(line)
    while lines and not lines[0].strip():
        lines.pop(0)
    while lines and not lines[-1].strip():
        lines.pop()
    return lines


def items(lines):
    """Split the lines into list items, with their indented details, and the other text."""
    kept, other, inside = [], [], False
    for line in lines:
        if not line.strip():
            continue
        item = ITEM.match(line)
        inside = bool(item) or (inside and line.startswith(("  ", "\t")))
        (kept if inside else other).append("- " + line[item.end():] if item else line)
    return kept, other


def cite(lines, number):
    """Append (#N) to top-level items that do not already cite the PR."""
    return [f"{line} (#{number})" if line.startswith("- ") and not re.search(rf"#{number}(?!\d)", line) else line
            for line in lines]


def compose(repo, tag, sha256, previous, pulls):
    version = tag.lstrip("v")
    english, portuguese = [], []
    for pull in pulls:
        section = release_section(pull["body"])
        if not section:
            continue
        split = next((i for i, line in enumerate(section)
                      if line.strip() in ("### Portuguese", "### PT")), None)
        # Another heading ends the Portuguese subsection.
        end = next((i for i in range((split or 0) + 1, len(section)) if re.match(r" {0,3}#{1,3}\s", section[i])), len(section))
        if split is None or not any(line.strip() for line in section[:split]) or not any(line.strip() for line in section[split + 1:end]):
            raise ValueError(f"PR #{pull['number']} needs English release notes and a ### Portuguese subsection")
        (en, other_en), (pt, other_pt) = items(section[:split]), items(section[split + 1:end])
        for line in other_en + other_pt:
            print(f"PR #{pull['number']}: not a list item, left out of the notes: {line}", file=sys.stderr)
        if bool(en) != bool(pt):
            raise ValueError(f"PR #{pull['number']} lists changes in only one language")
        english += cite(en, pull["number"])
        portuguese += cite(pt, pull["number"])
    body = "\n".join(english).strip() or "- Maintenance and distribution improvements."
    changes_pt = "\n".join(portuguese).strip()
    parts = [
        f"# Beiral {version}",
        body,
        "## Install or update",
        f"```bash\ncurl -fsSL --retry 3 https://raw.githubusercontent.com/{repo}/main/scripts/install.sh | bash\n```",
        "The installer closes and replaces the existing copy. When updating from a differently signed version, macOS may ask for "
        "Screen Recording permission again. Updates signed with the same certificate preserve permissions. Requires macOS 26 or later and Apple Silicon.",
        f"SHA-256 of `Beiral-{version}.dmg`: `{sha256}`",
    ]
    template = Path(__file__).with_name("release").joinpath("pt.md").read_text()
    parts.append(template.format(version=version, repo=repo, tag=tag, sha256=sha256, changes=changes_pt or Path(__file__).with_name("release").joinpath("pt-default.txt").read_text().strip()))
    if previous:
        parts.append(f"**Full changelog** https://github.com/{repo}/compare/{previous}...{tag}")
    return "\n\n".join(parts) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tag", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--repo", default="LucasRuon/beiral")
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()

    previous = previous_tag(args.head)
    pulls = [json.loads(run("gh", "pr", "view", str(number), "--repo", args.repo,
                            "--json", "number,title,body"))
             for number in pull_numbers(previous, args.head)]
    sys.stdout.write(compose(args.repo, args.tag, args.sha256, previous, pulls))


if __name__ == "__main__":
    main()
