"""ADR 0005: every chat line our addons print starts with the local time `[HH:MM] `, or with nothing when `date` is
missing or errors. Three checks:
  1. the Stamp helper of every addon (text extracted from the real source) under a fixed `date`, no `date`, a throwing
     `date` and a non-string `date`;
  2. no addon source calls print( / AddMessage( without a Stamp (static scan, Data/ excluded);
  3. a real Wuwei boot (all TOC files) prints a stamped Say, and an unstamped one without `date`.

  uv run --no-project --with lupa python tools/luatest/chat_timestamp_test.py
"""
import re
import sys
from pathlib import Path

from lupa import lua51

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as wt  # noqa: E402

ADDONS = Path(__file__).resolve().parents[2] / "addons"
STAMP_RE = re.compile(r"local function Stamp\(\)\n.*?\nend\n", re.S)
WUWEI_STAMP_RE = re.compile(r"function ns\.Stamp\(\)\n.*?\nend\n", re.S)


def stamp_sources():
    for f in sorted(ADDONS.glob("*/*.lua")):
        if "Data" in f.parts:
            continue
        s = f.read_text()
        m = STAMP_RE.search(s) or WUWEI_STAMP_RE.search(s)
        if m:
            yield f, m.group(0).replace("function ns.Stamp()", "local function Stamp()")


def run_stamp(src, setup):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(setup)
    # same upvalues the files declare at the top
    return rt.execute("local date, pcall, type = date, pcall, type\n" + src + "\nreturn Stamp()")


def test_stamp_helpers():
    seen = set()
    for f, src in stamp_sources():
        seen.add(f.parent.name)
        assert run_stamp(src, 'function date(fmt) assert(fmt == "%H:%M") return "09:41" end') == "[09:41] ", f
        assert run_stamp(src, "date = nil") == "", f
        assert run_stamp(src, 'function date() error("boom") end') == "", f
        assert run_stamp(src, "function date() return 5 end") == "", f
    want = {p.name for p in ADDONS.iterdir() if p.is_dir()}
    assert seen == want, want - seen


def test_no_bare_prints():
    bad = []
    for f in sorted(ADDONS.glob("*/*.lua")):
        if "Data" in f.parts:
            continue
        for i, line in enumerate(f.read_text().splitlines(), 1):
            if re.search(r"\bprint\(|AddMessage\(", line) and "Stamp(" not in line and "ns.Chat(...)" not in line:
                bad.append(f"{f.name}:{i}: {line.strip()}")
    assert not bad, bad


def first_line(rt):
    g = rt.globals()
    g.SlashCmdList["WUWEI"]("status")
    return g.printed[1]


def test_wuwei_say_stamped_and_fallback():
    rt, ns = wt.boot(extra='function date(fmt) return "07:05" end')
    line = first_line(rt)
    assert line.startswith("[07:05] |cff00ccffWuwei|r "), line
    rt2, ns2 = wt.boot()  # the mock has no `date`
    line = first_line(rt2)
    assert line.startswith("|cff00ccffWuwei|r "), line


def main():
    for t in (test_stamp_helpers, test_no_bare_prints, test_wuwei_say_stamped_and_fallback):
        t()
        print("ok", t.__name__)


if __name__ == "__main__":
    main()
