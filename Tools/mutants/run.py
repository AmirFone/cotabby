#!/usr/bin/env python3
"""Finds the breaks in the code that no test notices. See `mutate.py` for what a break is.

    python3 Tools/mutants/run.py Cotabby/Support/Prediction/TextFromKeys.swift ...
    JOBS=14 LINES=3000-3220 python3 Tools/mutants/run.py <one file>

Works in a copy of the repository outside it (`~/Library/Caches/cotabby-mutants`). Steps:

1. Build the copy with every break in it, leaving out the few the compiler refuses.
2. Run the unit tests once, noting which tests come past which break, and how long each takes.
3. Run each break against the tests that reach it, as many at once as `JOBS` says.

Prints the breaks nobody noticed and writes all results to `results.json` in the copy's folder.
`KEEP_BUILD=1` runs the last build again, and stops if the code or the tests have changed since.
Tests that fail or take more than `SLOWEST` seconds with nothing broken are left out.
"""
import collections
import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from mutate import mutate  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
HOME = pathlib.Path(os.environ.get("MUTANTS_HOME", "~/Library/Caches/cotabby-mutants")).expanduser()
COPY, DERIVED, OUT = HOME / "repo", HOME / "derived", HOME / "out"
JOBS = int(os.environ.get("JOBS", "12"))
SLOWEST = float(os.environ.get("SLOWEST", "12"))
# Whole documents and random sessions take minutes. What passes every other test is worth them.
SLOW_TESTS = [f"CotabbyTests/SuggestionCoordinatorSpellingModelTests/{name}" for name in (
    "test_documentsTypedFast_endAsMeant", "test_documentsTypedSteadily_endAsMeant", "test_documentsTypedIntoASlowApp_endAsMeant",
    "test_documentsTypedIntoAnUnevenApp_endAsMeant", "test_randomWriting_neverHarmsTheText_andAlwaysRecovers")]
XCODEBUILD = ["xcodebuild", "-project", "Cotabby.xcodeproj", "-scheme", "Cotabby", "-destination", "platform=macOS",
              "-derivedDataPath", str(DERIVED), "CODE_SIGNING_ALLOWED=NO"]


def fingerprint(files):
    """The files asked for, and every source and test as they are now."""
    digest = hashlib.sha256("\n".join(files).encode())
    for folder in ("Cotabby", "CotabbyTests", "Tools/mutants"):
        for path in sorted((ROOT / folder).rglob("*")):
            if path.suffix in (".swift", ".txt", ".md") or path.name == "mutate.py":
                digest.update(str(path.relative_to(ROOT)).encode() + path.read_bytes())
    return digest.hexdigest()


def make_copy():
    COPY.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["rsync", "-a", "--delete", "--exclude", ".git", "--exclude", "/build", f"{ROOT}/", f"{COPY}/"], check=True)
    tools = pathlib.Path(__file__).parent
    shutil.copy(tools / "Broken.swift", COPY / "Cotabby/Support/Broken.swift")
    shutil.copy(tools / "BrokenTests.swift", COPY / "CotabbyTests/BrokenTests.swift")
    subprocess.run(["xcodegen", "generate"], cwd=COPY, check=True, stdout=subprocess.DEVNULL)


def build(files):
    """Builds with every break in, dropping those on a line the compiler refuses until it builds."""
    dropped = set()
    for attempt in range(25):
        breaks, number = [], 1
        for name in files:
            text, found, number = mutate(name, (ROOT / name).read_text(encoding="utf-8"), number, dropped)
            (COPY / name).write_text(text, encoding="utf-8")
            breaks += found
        done = subprocess.run(XCODEBUILD + ["build-for-testing"], cwd=COPY, capture_output=True, text=True)
        (OUT / "build.log").write_text(done.stdout + done.stderr)
        if done.returncode == 0:
            print(f"built with {len(breaks)} breaks, {len(dropped)} left out", flush=True)
            return breaks
        refused = set()
        for path, line in re.findall(r"^(/\S.*?\.swift):(\d+):\d+: error:", done.stdout, re.M):
            here = [b for b in breaks if path.endswith(b["file"])]
            on_the_line = {b["id"] for b in here if b["lines"][0] <= int(line) <= b["lines"][1]}
            # `missing return` is reported at the closing brace: the value above it was left out.
            above = [b for b in here if b["line"] < int(line)]
            refused |= on_the_line or {max(above, key=lambda b: b["line"])["id"]} if above else on_the_line
        print(f"build {attempt + 1}: the compiler refuses {len(refused)} breaks", flush=True)
        if not refused:
            sys.exit("the copy does not build: see " + str(OUT / "build.log"))
        dropped |= refused
    sys.exit("gave up building")


def test_command(tests):
    only = [f"-only-testing:CotabbyTests/{t}" for t in ["BrokenTests", *tests]]
    return XCODEBUILD + ["test-without-building", *only]


def environment(**values):
    return {**os.environ, **{f"TEST_RUNNER_{key}": str(value) for key, value in values.items()}}


def reach():
    """Which tests come past which break, with the seconds each test takes."""
    noted = OUT / "reached.tsv"
    noted.unlink(missing_ok=True)
    log = open(OUT / "reach.log", "w")
    subprocess.run(XCODEBUILD + ["test-without-building", *(f"-skip-testing:{t}" for t in SLOW_TESTS)],
                   cwd=COPY, env=environment(COTABBY_REACHED=noted), stdout=log, stderr=log)
    failed = set(re.findall(r"error: -\[(\S+ \S+)\]", (OUT / "reach.log").read_text(errors="replace")))
    by_break, seconds = collections.defaultdict(set), {}
    for row in noted.read_text().splitlines():
        name, took, numbers = row.split("\t")
        name = name.strip("-[]")
        if name in failed or name.startswith("BrokenTests"):
            continue
        name = name.replace("CotabbyTests.", "").replace(" ", "/")
        seconds[name] = float(took)
        for number in filter(None, numbers.split(",")):
            by_break[int(number)].add(name)
    print(f"{len(seconds)} tests noted, {len(failed)} failed with nothing broken", flush=True)
    return by_break, seconds


def verdict(item, tests, seconds):
    """`noticed`, `missed`, `crashed` or `hung` for one break."""
    said, log = OUT / f"{item['id']}.verdict", OUT / f"{item['id']}.log"
    said.unlink(missing_ok=True)
    limit = 60 + 4 * sum(seconds[t] for t in tests)
    began = time.time()
    with open(log, "w") as out:
        process = subprocess.Popen(
            test_command(sorted(tests)) + ["-resultBundlePath", str(OUT / f"{item['id']}-{int(began)}.xcresult")],
            cwd=COPY, stdout=out, stderr=out, start_new_session=True,
            env=environment(COTABBY_BROKEN=item["id"], COTABBY_VERDICT=said))
        while process.poll() is None and not said.exists() and time.time() - began < limit:
            time.sleep(0.2)
        ended_by_itself = process.poll() is not None
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
    for bundle in OUT.glob(f"{item['id']}-*.xcresult"):
        shutil.rmtree(bundle, ignore_errors=True)
    if said.exists():
        line = said.read_text()
        return {**item, "result": line.split("\t")[0], "by": line, "tests": len(tests)}
    return {**item, "result": "crashed" if ended_by_itself else "hung", "tests": len(tests)}


def main():
    files = [str(pathlib.Path(f).resolve().relative_to(ROOT)) for f in sys.argv[1:]]
    if not files:
        sys.exit(__doc__)
    now, built_from = fingerprint(files), OUT / "built-from.txt"
    if os.environ.get("KEEP_BUILD"):
        # An old build gives a full and believable list of results, for code that is gone.
        if not built_from.exists() or built_from.read_text() != now:
            sys.exit("the last build is of other code, tests or files: run without KEEP_BUILD")
    else:
        make_copy()
        built_from.unlink(missing_ok=True)
        breaks = build(files)
        (OUT / "breaks.json").write_text(json.dumps(breaks))
        by_break, seconds = reach()
        (OUT / "reach.json").write_text(json.dumps([{str(k): sorted(v) for k, v in by_break.items()}, seconds]))
        built_from.write_text(now)
    breaks = json.loads((OUT / "breaks.json").read_text())
    by_break, seconds = json.loads((OUT / "reach.json").read_text())
    if os.environ.get("LINES"):
        low, high = map(int, os.environ["LINES"].split("-"))
        breaks = [b for b in breaks if low <= b["line"] <= high]
    results, work = [], []
    for item in breaks:
        tests = [t for t in by_break.get(str(item["id"]), []) if seconds[t] <= SLOWEST]
        if tests:
            work.append((item, tests))
        else:
            results.append({**item, "result": "never reached", "tests": 0})
    print(f"{len(work)} breaks to run, {len(results)} never reached by a test", flush=True)
    # Those with few tests first: most of the list is settled early.
    work.sort(key=lambda w: sum(seconds[t] for t in w[1]))
    with concurrent.futures.ThreadPoolExecutor(JOBS) as pool:
        jobs = [pool.submit(verdict, item, tests, seconds) for item, tests in work]
        for count, job in enumerate(concurrent.futures.as_completed(jobs), 1):
            results.append(job.result())
            if count % 50 == 0:
                print(count, "of", len(work), dict(collections.Counter(r["result"] for r in results)), flush=True)
                (OUT / "results.json").write_text(json.dumps(results, indent=1))
    results.sort(key=lambda r: (r["file"], r["line"]))
    (OUT / "results.json").write_text(json.dumps(results, indent=1))
    print(dict(collections.Counter(r["result"] for r in results)))
    for result in results:
        if result["result"] in ("missed", "never reached"):
            print(f"{result['result']}: {pathlib.Path(result['file']).name}:{result['line']} {result['what']}: {result['code'][:140]}")


if __name__ == "__main__":
    main()
