#!/usr/bin/env python3
"""Reads the inference profile in a training export and says where Cotabby was slow, and why.

    python3 Tools/training/read_profile.py <export.jsonl> [--slow 100] [--moments 10]

Works on the export (Settings -> Writing -> Training Data -> Export) and on the profile's own file
(~/Library/Application Support/Cotabby/inference-profile.jsonl). It prints, in this order: the Macs and
models; each model's runs with where their time went; work nobody used; what slow runs have that quick
ones do not; the words the strip was slow for, with what was slowest; what went wrong; and the worst
moments one by one, each with the state of the Mac and the applications using it most.

What each field means is written where it is made: Cotabby/Models/Runtime/Metrics/InferenceProfile.swift.
Nothing leaves the Mac.
"""
import argparse
import bisect
import collections
import json


def at_share(values, share):
    ordered = sorted(values)
    return ordered[min(int(len(ordered) * share), len(ordered) - 1)] if ordered else 0


def median(values):
    return at_share(values, 0.5)


def percent(part, whole):
    return f"{100 * part / whole:.0f}%" if whole else "-"


def read(path):
    """The profile's lines by kind, and the examples of the training record by launch."""
    events, examples = collections.defaultdict(list), collections.defaultdict(list)
    with open(path, encoding="utf-8") as file:
        for line in file:
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get("scope") == "inference":
                events[row["event"]].append(row)
            elif row.get("run"):
                examples[row["run"]].append(row)
    return events, examples


def describe(state):
    """A reading of the Mac in a line."""
    if not state:
        return "no reading"
    parts = []
    if "cpu" in state:
        cores = f" (fast {state['fastCores']:.0%}, slow {state['slowCores']:.0%})" if "fastCores" in state and "slowCores" in state else ""
        parts.append(f"CPU {state['cpu']:.0%}{cores}")
    if "gpu" in state:
        parts.append(f"GPU {state['gpu']:.0%}")
    if "memoryFree" in state:
        parts.append(f"memory {state['memoryFree']:.0%} free, pressure {state.get('pressure')}")
    if state.get("swapInMB", 0) + state.get("swapOutMB", 0) > 0:
        parts.append(f"swapping {state.get('swapInMB', 0):.0f} MB in, {state.get('swapOutMB', 0):.0f} out")
    if state.get("thermal", "nominal") != "nominal":
        parts.append(f"heat {state['thermal']}")
    if state.get("lowPower"):
        parts.append("low power mode")
    if state.get("onBattery"):
        parts.append("on battery")
    return ", ".join(parts)


def describe_apps(reading):
    if not reading:
        return "no reading"
    def one(app):
        gpu = f", GPU {app['gpu']:.0%}" if app.get("gpu", 0) >= 0.01 else ""
        return f"{app['name']} {app['cores']:.1f} cores{gpu}, {app['megabytes'] / 1024:.1f} GB"
    text = "; ".join(one(app) for app in reading["apps"][:5])
    if reading.get("hiddenCores", 0) >= 0.5:
        named = ", ".join(f"{app['name']} {app['cores']:.1f}" for app in reading.get("hidden") or [])
        text += f"; system processes {reading['hiddenCores']:.1f} cores" + (f" ({named})" if named else "")
    return text


class Readings:
    """The readings of the Mac and of its applications, found by launch and number."""

    def __init__(self, events):
        self.machine = {(row["run"], row["number"]): row["state"] for row in events["machine"]}
        self.apps = {(row["run"], row["number"]): row["reading"] for row in events["apps"]}

    def state(self, row):
        # The reading taken as a slow run ended says more about it than the one from before it began.
        return self.machine.get((row["run"], row.get("machineAfter"))) or self.machine.get((row["run"], row.get("machine")))

    def usage(self, row):
        return self.apps.get((row["run"], row.get("apps")))


def print_setup(events):
    for row in events["launch"][-3:]:
        hardware = row["hardware"]
        print(f"{row['day']}  Cotabby {row['version']} on {hardware.get('chip')} ({hardware.get('fastCores')} fast + "
              f"{hardware.get('slowCores')} slow cores, {hardware.get('gpuCores')} GPU cores, {hardware.get('memoryGB')} GB), "
              f"macOS {hardware.get('system')}")
    seen = set()
    for row in events["model"]:
        if (row["feature"], row["model"]) not in seen:
            seen.add((row["feature"], row["model"]))
            print(f"  {row['feature']}: {row['model']} ({row.get('kind') or 'kind unknown'}, {row.get('megabytes', 0)} MB, "
                  f"{row.get('layers', '?')} layers)")


def print_runs(passes):
    print("\nEvery run of a model, by what it was for (ms)")
    print(f"  {'':34}{'runs':>7}{'median':>9}{'9 in 10':>9}{'slowest':>9}{'waited':>8}{'CPU':>8}{'GPU':>8}{'scores':>8}{'hand-over':>10}")
    groups = collections.defaultdict(list)
    for row in passes:
        groups[(row["feature"], row["kind"], row["model"])].append(row)
    for (feature, kind, model), rows in sorted(groups.items(), key=lambda item: -sum(row["total"] for row in item[1])):
        totals = [row["total"] for row in rows]
        def middle(key):
            values = [row[key] for row in rows if key in row]
            return f"{median(values):.1f}" if values else "-"
        print(f"  {feature + ' ' + kind:18}{model[:15]:16}{len(rows):7}{median(totals):9.1f}{at_share(totals, 0.9):9.1f}{max(totals):9.1f}"
              f"{middle('waited'):>8}{middle('submit'):>8}{middle('gpuWait'):>8}{middle('scoring'):>8}{middle('handOver'):>10}")
    for row in passes:
        if row["outcome"] == "failed":
            print(f"  FAILED: {row['feature']} {row['kind']} {row['model']} after {row['total']:.0f} ms")


def print_waste(passes):
    strip = [row for row in passes if row["feature"] == "strip" and row["kind"] in ("answer", "lookAhead", "refinement", "refineAndLookAhead")]
    if not strip:
        return
    spent = sum(row["total"] for row in strip)
    late = [row for row in strip if row.get("fate") == "late"]
    answers = [row for row in strip if row["kind"] == "answer" and row.get("fate") != "warmUp"]
    ahead = [row for row in strip if row["kind"].lower().endswith("lookahead") and row["outcome"] == "ok"]
    known = sum(row.get("fate") == "known" for row in answers)
    dropped = collections.Counter()
    for row in strip:
        dropped.update(row.get("dropped") or {})
    print("\nThe strip's model: how much of its work was of use")
    print(f"  answers that came after you had typed on: {len(late)} of {len(strip)} runs, "
          f"{percent(sum(row['total'] for row in late), spent)} of its time")
    print(f"  words whose answer was ready before you got there: {known} of {len(answers)} ({percent(known, len(answers))})")
    print(f"  looked ahead {len(ahead)} times for that ({len(ahead) / max(known, 1):.1f} per word it helped)")
    unread = sum(row["outcome"] == "known" for row in answers)
    if unread:
        print(f"  finished words that needed no run of the model at all: {unread}")
    print(f"  asked for and replaced before it ran: {dict(dropped) or 'none'}")


def print_causes(passes, readings, limit):
    """What slow runs have in common that quick ones of the same kind do not."""
    checks = [
        ("the model had rested 5 s or more", lambda row, state: row.get("idle", 0) >= 5_000),
        ("it queued behind another run (5 ms+)", lambda row, state: row["waited"] >= 5),
        ("another of Cotabby's models ran too", lambda row, state: bool(row.get("alongside"))),
        ("memory was read back from disk", lambda row, state: row.get("pageIns", 0) > 0),
        ("threads waited for a core (5 ms+)", lambda row, state: row.get("cpuWait", 0) >= 5),
        ("mostly on the slow cores", lambda row, state: row.get("fastCores", 1) < 0.5),
        ("it read 64 pieces or more afresh", lambda row, state: row.get("read", 0) >= 64),
        ("memory pressure", lambda row, state: state.get("pressure", "normal") != "normal"),
        ("the GPU was over half busy", lambda row, state: state.get("gpu", 0) > 0.5),
        ("the CPU was over half busy", lambda row, state: state.get("cpu", 0) > 0.5),
        ("the Mac was hot", lambda row, state: state.get("thermal", "nominal") not in ("nominal", "fair")),
        ("low power mode", lambda row, state: bool(state.get("lowPower"))),
        ("on battery", lambda row, state: bool(state.get("onBattery")))
    ]
    groups = collections.defaultdict(list)
    for row in passes:
        if row["kind"] not in ("load", "warmUp"):
            groups[(row["feature"], row["kind"])].append(row)
    print(f"\nWhat slow runs have that quick ones do not (slow: {limit} ms, or three times the usual for its kind)")
    for (feature, kind), rows in sorted(groups.items()):
        usual = median([row["total"] for row in rows])
        slow = [row for row in rows if row["total"] >= min(limit, max(3 * usual, 5))]
        quick = [row for row in rows if row["total"] < min(limit, max(3 * usual, 5))]
        if len(slow) < 3 or not quick:
            continue
        print(f"  {feature} {kind}: {len(slow)} slow of {len(rows)}, usually {usual:.1f} ms")
        lines = []
        for name, holds in checks:
            def share(of):
                return sum(bool(holds(row, readings.state(row) or {})) for row in of) / len(of)
            among_slow, among_quick = share(slow), share(quick)
            if among_slow >= 0.1 and among_slow >= among_quick + 0.1:
                lines.append((among_slow - among_quick, f"    {name:40}{among_slow:5.0%} of slow, {among_quick:4.0%} of quick"))
        print("\n".join(text for _, text in sorted(lines, reverse=True)) or "    nothing measured tells them apart")


def print_words(words):
    if not words:
        return
    print(f"\nWords finished with the strip on: {len(words)}")
    for key, name in (("strip", "strip appeared after its key"), ("key", "key waited to be heard"), ("read", "one read of the field"),
                      ("model", "one pass of the strip's model"), ("spelling", "one spelling decision"), ("spellingAhead", "a fix made ready in a pause"),
                      ("choosing", "choosing the words")):
        values = [row[key] for row in words if key in row]
        if values:
            print(f"  {name:32} median {median(values):6.1f}   9 in 10 {at_share(values, 0.9):6.1f}   slowest {max(values):7.1f} ms")
    slow = [row for row in words if row.get("slow")]
    print(f"  with something a tenth of a second or slower: {len(slow)} ({percent(len(slow), len(words))}), "
          f"by what: {dict(collections.Counter(stage for row in slow for stage in row['slow']))}")
    def helped(rows):
        return percent(sum("picked" in row for row in rows), len(rows))
    print(f"  picked from the strip: {helped(slow)} of the slow words, {helped([row for row in words if not row.get('slow')])} of the others")
    frozen = [row["frozen"] for row in words if "frozen" in row]
    if frozen:
        print(f"  typed while the app in front showed nothing new: {len(frozen)} ({percent(len(frozen), len(words))}), "
              f"longest {max(frozen) / 1000:.1f} s")
    never = [row for row in words if "listedAt" not in row and "picked" not in row and row["length"] >= 5]
    print(f"  words of five letters or more that never stood in the strip: {len(never)}")


def print_trouble(trouble):
    if not trouble:
        return
    print(f"\nWhat went wrong: {len(trouble)}")
    for (kind, how), count in collections.Counter((row["kind"], row["how"]) for row in trouble).most_common(15):
        print(f"  {count:5}  {kind}: {how}")


def print_moments(events, readings, examples, count):
    """The worst moments, slowest first, with everything known about each."""
    by_launch = collections.defaultdict(list)
    for row in events["pass"]:
        by_launch[row["run"]].append(row)
    ends = {run: [row["at"] for row in rows] for run, rows in by_launch.items()}
    def cost(row):
        return max(row.get(stage, 0) for stage in ("key", "strip", "read", "model", "spelling", "choosing"))
    worst = sorted((row for row in events["word"] if row.get("slow")), key=cost, reverse=True)[:count]
    marked = [row for row in events["trouble"] if row["kind"] == "feedback"]
    if worst or marked:
        print("\nThe moments to look into")
    for row in marked + worst:
        when = f"launch {row['run']}, {row['at'] / 1000:.1f} s in, {row['day']}"
        if row["event"] == "trouble":
            print(f"- you left a note ({row['how']}): {when}")
        else:
            stages = ", ".join(f"{stage} {row[stage]:.0f} ms" for stage in ("strip", "key", "read", "model", "spelling", "choosing") if stage in row)
            print(f"- {cost(row):.0f} ms, slow: {', '.join(row['slow'])}: {when}")
            print(f"    {stages}")
        text = word_at(row, examples)
        if text:
            print(f"    in the training record: {text!r}")
        rows, times = by_launch[row["run"]], ends.get(row["run"], [])
        near = rows[bisect.bisect_left(times, row["at"] - 3_000):bisect.bisect_right(times, row["at"] + 200)]
        for run in sorted(near, key=lambda run: -run["total"])[:3]:
            why = [f"waited {run['waited']:.0f}"] if run["waited"] >= 5 else []
            why += [f"{run['pageIns']} pages from disk"] if run.get("pageIns") else []
            why += [f"with {'+'.join(run['alongside'])}"] if run.get("alongside") else []
            print(f"    {run['feature']} {run['kind']} {run['total']:.0f} ms ({run.get('fate') or run['outcome']}"
                  + (", " + ", ".join(why) if why else "") + ")")
        print(f"    Mac:  {describe(readings.state(row))}")
        print(f"    apps: {describe_apps(readings.usage(row))}")


def word_at(row, examples):
    """The word the training record holds for this moment, when it was on."""
    best = None
    for example in examples.get(row["run"], []):
        started = (example.get("session") or {}).get("startedAt")
        if started is None or "at" not in example:
            continue
        for step in example.get("steps") or []:
            if step["kind"] == "strip" and "ms" in step:
                distance = abs(started + example["at"] + step["ms"] - row["at"])
                if distance <= 250 and (best is None or distance < best[0]):
                    best = (distance, step["word"])
    return best and best[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("export")
    parser.add_argument("--slow", type=float, default=100, help="milliseconds from which a run counts as slow")
    parser.add_argument("--moments", type=int, default=10, help="how many of the worst moments to print")
    arguments = parser.parse_args()
    events, examples = read(arguments.export)
    if not events["pass"]:
        print("No model runs in this file. They are recorded from 0.4.39.")
        return
    readings = Readings(events)
    print_setup(events)
    print_runs(events["pass"])
    print_waste(events["pass"])
    print_causes(events["pass"], readings, arguments.slow)
    print_words(events["word"])
    print_trouble(events["trouble"])
    print_moments(events, readings, examples, arguments.moments)


if __name__ == "__main__":
    main()
