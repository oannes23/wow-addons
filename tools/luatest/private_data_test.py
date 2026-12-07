"""Guard: the Polestar/QuestieDB-derived Origin snapshot (Augur Data/Origin.lua, analysis D-026 amended, D-031) is
private, Mac-only and gitignored. Fails when any tracked file under addons/ is that file or carries its data marker,
when the path stops being ignored, or when a release zip of the addon (`git archive`, as scripts/release-addon.sh builds
it) would contain it.

  uv run --no-project python tools/luatest/private_data_test.py
"""
import re
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PATH_RE = re.compile(r"^addons/[^/]+/Data/Origin\.lua$")
# What the generated file declares; the adapter (Augur/Origin.lua) only reads `ns.ORIGIN`, it never assigns the table.
MARKERS = ("ns.ORIGIN = {", "ns.ORIGIN_PLACES = {", "ns.ORIGIN_META = {", "wowf-analysis export-codex: do not edit")


def git(*args):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, check=False)


def tracked():
    out = git("ls-files", "-z", "--", "addons").stdout
    return [p for p in out.split("\0") if p]


def test_no_tracked_origin_file_or_data():
    files = tracked()
    assert files, "git ls-files returned nothing: run from a checkout"
    bad_paths = [p for p in files if PATH_RE.match(p)]
    assert not bad_paths, f"private Origin snapshot is tracked: {bad_paths}"
    leaks = []
    for p in files:
        f = REPO / p
        if f.suffix != ".lua" or not f.is_file():
            continue
        text = f.read_text(encoding="utf-8", errors="replace")
        leaks += [f"{p}: {m!r}" for m in MARKERS if m in text]
    assert not leaks, f"Origin snapshot data in tracked files: {leaks}"


def test_origin_path_is_gitignored():
    r = git("check-ignore", "-q", "addons/Augur/Data/Origin.lua")
    assert r.returncode == 0, "addons/Augur/Data/Origin.lua must be in .gitignore"
    assert "D-026" in (REPO / ".gitignore").read_text(), ".gitignore must say why (analysis D-026 amended)"


def test_release_zip_would_not_contain_it():
    r = subprocess.run(f"git -C {REPO} archive --format=tar HEAD:addons/Augur | tar -t", shell=True,
                       capture_output=True, text=True, check=False)
    assert r.returncode == 0, r.stderr
    assert not [n for n in r.stdout.splitlines() if n.startswith("Data/Origin")], "release archive holds Origin.lua"


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print(f"private_data: {len(tests)} tests ok")
