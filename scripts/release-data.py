#!/usr/bin/env python3
"""Release notes and website data for scripts/publish-release.sh.

  release-data.py notes   <version> <base-ref|-> <out.md>       Markdown notes from commit subjects
  release-data.py site    <version> <base-ref|-> <dmg> <sha256>  update site/src/data/{release,changelog}.json
  release-data.py bump    <version>                             set MARKETING_VERSION, raise the Mac build number

Commits come from `git log <base>..HEAD` (base "-" means: no tag yet, so start after the newest
pull request already in site/src/data/changelog.json), minus release
bookkeeping commits and any pull request already listed in site/src/data/changelog.json, so the first
tagged release doesn't repeat the changes seeded into 0.1.0. Subjects follow Conventional Commits:
feat goes to Features, fix to Fixes, everything else to Other.
"""
import datetime
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITE_DATA = os.path.join(ROOT, "site", "src", "data")
SUBJECT = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)]+)\))?(?P<bang>!)?: (?P<title>.+?)(?: \(#(?P<pr>\d+)\))?$")
SECTIONS = [("feat", "Features"), ("fix", "Fixes"), ("other", "Other")]
SITE = "https://crewbase.jbacule.com"


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def known_prs():
    try:
        with open(os.path.join(SITE_DATA, "changelog.json")) as f:
            return {c.get("pr") for r in json.load(f)["releases"] for c in r["changes"] if c.get("pr")}
    except FileNotFoundError:
        return set()


def default_base():
    """Without a tag: the commit of the newest pull request already in the changelog (0.1.0's seed)."""
    prs = known_prs()
    if not prs:
        return "-"
    out = git("log", "--format=%H%x1f%s", "HEAD")
    for line in out.splitlines():
        sha, subject = line.split("\x1f")
        m = SUBJECT.match(subject)
        if m and m.group("pr") and int(m.group("pr")) == max(prs):
            return sha
    return "-"


def commits(base):
    if base == "-":
        base = default_base()
    rng = "HEAD" if base == "-" else f"{base}..HEAD"
    out = git("log", "--no-merges", "--format=%H%x1f%s%x1f%cs", rng)
    seen = known_prs()
    result = []
    for line in out.splitlines():
        sha, subject, date = line.split("\x1f")
        m = SUBJECT.match(subject)
        if m:
            c = m.groupdict()
            pr = int(c["pr"]) if c["pr"] else None
        else:
            c = {"type": "other", "scope": None, "bang": None, "title": subject}
            pr = None
        if c["type"] == "chore" and c["scope"] == "release":
            continue  # the version bump itself
        if pr and pr in seen:
            continue
        result.append({"sha": sha[:7], "type": c["type"], "scope": c["scope"], "breaking": bool(c["bang"]),
                       "title": c["title"], "pr": pr, "date": date})
    return result


def section(c):
    return c["type"] if c["type"] in ("feat", "fix") else "other"


def notes(version, base, out):
    cs = commits(base)
    lines = []
    for key, label in SECTIONS:
        items = [c for c in cs if section(c) == key]
        if not items:
            continue
        lines.append(f"## {label}\n")
        for c in items:
            breaking = "**Breaking:** " if c["breaking"] else ""
            ref = f" (#{c['pr']})" if c["pr"] else f" ({c['sha']})"
            if key == "other" and c["type"] != "other":
                label = f"{c['type']}({c['scope']}): " if c["scope"] else f"{c['type']}: "
            else:
                label = f"**{c['scope']}:** " if c["scope"] else ""
            lines.append(f"- {breaking}{label}{c['title']}{ref}")
        lines.append("")
    if not lines:
        lines = ["Maintenance release.", ""]
    lines.append(f"Download: {SITE}/download/{version} · Requires macOS 14 Sonoma or later.")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"{len(cs)} commits in the notes")


def human_size(n):
    for unit in ("bytes", "KB", "MB", "GB"):
        if n < 1000 or unit == "GB":
            return f"{n:.0f} {unit}" if unit == "bytes" else f"{n:.1f} {unit}"
        n /= 1000


def summary(cs):
    feats = [c for c in cs if c["type"] == "feat"]
    fixes = [c for c in cs if c["type"] == "fix"]
    parts = []
    if feats:
        parts.append(f"{len(feats)} new feature{'s' if len(feats) != 1 else ''}")
    if fixes:
        parts.append(f"{len(fixes)} fix{'es' if len(fixes) != 1 else ''}")
    if not parts:
        return "Maintenance and small improvements."
    highlight = feats[0]["title"] if feats else fixes[0]["title"]
    text = f"{' and '.join(parts)}, including: {highlight}."
    return text[0].upper() + text[1:]


def site(version, base, dmg, sha256):
    cs = commits(base)
    today = datetime.date.today().isoformat()
    text = summary(cs)
    path = os.path.join(SITE_DATA, "release.json")
    with open(path) as f:
        release = json.load(f)
    release.update({
        "version": version,
        "date": today,
        "downloadUrl": f"{SITE}/download/{version}",
        "sha256": sha256,
        "size": human_size(os.path.getsize(dmg)),
        "notes": text,
    })
    with open(path, "w") as f:
        json.dump(release, f, indent=2, ensure_ascii=False)
        f.write("\n")

    path = os.path.join(SITE_DATA, "changelog.json")
    with open(path) as f:
        log = json.load(f)
    log["$comment"] = "Newest first. scripts/publish-release.sh adds each release from its Conventional Commit subjects."
    log["releases"] = [r for r in log["releases"] if r["version"] != version]
    log["releases"].insert(0, {
        "version": version,
        "date": today,
        "summary": text,
        "changes": [{"pr": c["pr"], "type": c["type"], "scope": c["scope"], "title": c["title"], "date": c["date"]}
                    for c in cs],
    })
    with open(path, "w") as f:
        json.dump(log, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"site data: {version}, {release['size']}, {len(cs)} changes")


def bump(version):
    path = os.path.join(ROOT, "project.yml")
    with open(path) as f:
        text = f.read()
    text, n = re.subn(r'(\n    MARKETING_VERSION: )"[^"]*"', rf'\1"{version}"', text, count=1)
    if n != 1:
        sys.exit("error: MARKETING_VERSION not found in project.yml")
    # The Mac build number sits right under its comment in the Crewbase target.
    pattern = re.compile(r'(# Mac build number[^\n]*\n\s+CURRENT_PROJECT_VERSION: )"(\d+)"')
    m = pattern.search(text)
    if not m:
        sys.exit("error: the Mac CURRENT_PROJECT_VERSION not found in project.yml")
    build = int(m.group(2)) + 1
    text = pattern.sub(rf'\g<1>"{build}"', text, count=1)
    with open(path, "w") as f:
        f.write(text)
    print(f"project.yml: {version} ({build})")


if __name__ == "__main__":
    cmd, *args = sys.argv[1:] or ["help"]
    if cmd == "notes" and len(args) == 3:
        notes(*args)
    elif cmd == "site" and len(args) == 4:
        site(*args)
    elif cmd == "bump" and len(args) == 1:
        bump(*args)
    else:
        sys.exit(__doc__)
