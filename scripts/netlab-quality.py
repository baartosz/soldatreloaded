#!/usr/bin/env python3
"""What the netcode makes of a line for those who play on it: whether their hits count, whether
the others are where they are shown, how late it all is, how long it takes to mend. Three on
three in the netlab, played by bots, on five lines (tests/benchmark/quality_test.odin).

  scripts/netlab-quality.py --keep     before a change: play, and keep what came of it
  scripts/netlab-quality.py            after it: play, and say what changed since
  scripts/netlab-quality.py --seeds 48 more matches, for a smaller change or a rarer fault

A run of the same code is the same to the digit. But a change to the netcode changes what the
bots see, so what they do, and each match becomes another: single ones can't be held against
each other. So every line is played on many seeds, and a difference counts as a change only if
shuffling the matches between before and after next to never makes one as large.

build/netlab/quality/report.txt has what was said, results.json the numbers.
"""
import argparse
import concurrent.futures
import json
import os
import random
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RUN = ROOT / "build/netlab/quality"
KEPT = ROOT / "build/netlab/quality-before"
TICK_MS = 1000 / 60

LINES = {
    "clean": "a ping of 33 ms, nothing wrong with it",
    "far": "a ping of 150 ms",
    "jitter": "150 ms, and packets up to 50 ms later than that",
    "loss": "150 ms, one packet in twenty lost",
    "outage": "150 ms, and one player after another cut off for half a second",
}
# The test's name for it, what it is, its unit, what the test's number is times for that, digits.
MEASURES = [
    ("DO MY HITS COUNT?", [
        ("Uncounted", "hits on my screen that never counted", "%", 100, 2),
        ("Unseen", "my hits that counted, unseen on my screen", "%", 100, 2),
    ]),
    ("ARE THE OTHERS WHERE I SEE THEM?", [
        ("Place", "off from where the server had them that tick", "units", 1, 3),
        ("Far_Out", "time they are over 10 units off", "%", 100, 2),
        ("Apart", "off from where they have themselves right now", "units", 1, 1),
    ]),
    ("DOES IT MOVE SMOOTHLY?", [
        ("Moved", "the others put right, a second", "units", 60, 2),
        ("Thrown", "times I am thrown about myself, a minute", "", 3600, 2),
    ]),
    ("HOW LATE IS IT?", [
        ("View", "my screen behind the server", "ms", TICK_MS, 0),
        ("Told", "from the trigger till the target hears of it", "ms", TICK_MS, 0),
        ("Covered", "wounds I hear of once behind cover", "%", 100, 1),
    ]),
    ("HOW SOON IS IT RIGHT AGAIN?", [
        ("Mended", "after the line is back", "ms", TICK_MS, 0),
    ]),
]
CHANCE = 0.001  # a change is one that chance makes this seldom: some fifty numbers are looked at
SHUFFLES = 5000

said = []


def say(text=""):
    said.append(text)
    print(text, flush=True)


def build():
    RUN.mkdir(parents=True, exist_ok=True)
    defines = {
        "NETLAB_QUALITY": "true",
        "ODIN_TEST_NAMES": "benchmark_test.quality_ctf",
        "ODIN_TEST_THREADS": "1",
        "ODIN_TEST_TRACK_MEMORY": "false",
        "ODIN_TEST_FANCY": "false",
    }
    program = RUN / "quality-test"
    print("building...", flush=True)
    subprocess.run(
        ["odin", "build", "tests/benchmark", "-build-mode:test", "-o:speed", f"-out:{program}"]
        + [f"-define:{k}={v}" for k, v in defines.items()],
        cwd=ROOT, check=True)
    return program


def play(program, line, seed):
    """A match: each measure's sum and how often it was looked for."""
    done = subprocess.run([str(program)], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          errors="replace", env=os.environ | {"QUALITY_LINE": line, "QUALITY_SEED": str(seed)})
    numbers = re.search(r"^quality: line=\S+ seed=\d+ (.*)", done.stdout, re.M)
    if done.returncode or not numbers:
        raise RuntimeError(f"{done.stdout[-3000:]}\n{line}, seed {seed}: the run failed (exit {done.returncode})")
    return {name: [float(of), float(over)] for name, of, over in re.findall(r"(\w+)=([-\d.]+)/(\d+)", numbers[1])}


def ratio(matches):
    over = sum(m[1] for m in matches)
    return sum(m[0] for m in matches) / over if over else None


def give(matches):
    """How far the number may be off for the matches played being these: two standard errors,
    each match left out in turn."""
    n = len(matches)
    of, over = sum(m[0] for m in matches), sum(m[1] for m in matches)
    without = [(of - m[0]) / (over - m[1]) for m in matches if over - m[1]]
    if len(without) < 2:
        return 0
    mean = sum(without) / len(without)
    return 2 * ((n - 1) / n * sum((w - mean) ** 2 for w in without)) ** 0.5


def by_chance(a, b):
    """How often matches shuffled between the two sides come as far apart as these did."""
    real = abs(ratio(a) - ratio(b))
    everyone, rng, as_far = a + b, random.Random(1), 0
    of, over = sum(m[0] for m in everyone), sum(m[1] for m in everyone)
    for done in range(1, SHUFFLES + 1):
        some = rng.sample(everyone, len(a))
        x, n = sum(m[0] for m in some), sum(m[1] for m in some)
        if n and over - n and abs(x / n - (of - x) / (over - n)) >= real * (1 - 1e-9):
            as_far += 1
            if as_far >= 20 and done <= SHUFFLES // 2:  # chance enough already
                return as_far / done
    return as_far / SHUFFLES


def report(now, was):
    seeds = len(next(iter(now["lines"].values())))
    say("WHAT THE NETCODE MAKES OF A LINE, for those who play on it\n")
    say(f"Three on three on ctf_Ash, played by bots, all six on the same line: {seeds} matches of {now['seconds']:.0f} s on each.")
    say("Less is better in all of it. ± is how far the number may be off by the luck of the matches.")
    same = was and was["lines"] == now["lines"]
    if same:
        say("THE SAME AS BEFORE, to the digit: nothing that the players could see has changed.")
    elif was:
        say("The change is since the run kept before; a blank verdict: no more than luck would make of it.")
    better, worse = [], []
    for line, about in LINES.items():
        if line not in now["lines"]:
            continue
        say(f"\n{line.upper()}: {about}")
        for question, measures in MEASURES:
            rows = []
            for name, label, unit, times, digits in measures:
                matches = [m[name] for m in now["lines"][line]]
                value = ratio(matches)
                if value is None:
                    continue
                show = lambda x: f"{x * times:,.{digits}f}"
                text = f"    {label:<46}{show(value):>9} {unit:<6}±{show(give(matches)):<7}"
                if was and not same and line in was["lines"]:
                    before = [m[name] for m in was["lines"][line]]
                    old = ratio(before)
                    if old is not None:
                        text += f"  was {show(old):>8}"
                        if old != value and by_chance(matches, before) < CHANCE:
                            (worse if value > old else better).append(f"{line}: {label}, {show(old)} -> {show(value)} {unit}".rstrip())
                            text += "  WORSE" if value > old else "  BETTER"
                rows.append(text.rstrip())
            if rows:
                say(f"  {question}")
                for text in rows:
                    say(text)
    if was and not same:
        say("\nWHAT CHANGED")
        for title, changes in (("WORSE", worse), ("BETTER", better)):
            for change in changes:
                say(f"  {title:<7} {change}")
        if not better and not worse:
            say("  Nothing beyond what luck makes of it.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--keep", action="store_true", help='keep what comes of it as the "before" of the next')
    parser.add_argument("--seeds", type=int, default=24, help="matches on each line (24)")
    parser.add_argument("--first-seed", type=int, default=1, help="others than the usual ones, to see what luck does")
    parser.add_argument("--line", choices=LINES, action="append", help="only this one (may be given again)")
    args = parser.parse_args()
    if args.seeds < 8:
        parser.error("it takes 8 matches at least to tell a change from luck")
    kept = KEPT / "results.json"
    was = json.loads(kept.read_text()) if kept.exists() and not args.keep else None
    program = build()
    lines, seeds = args.line or list(LINES), range(args.first_seed, args.first_seed + args.seeds)
    print(f"playing {len(lines) * len(seeds)} matches...", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max(1, (os.cpu_count() or 2) // 2)) as pool:
        matches = {line: [pool.submit(play, program, line, seed) for seed in seeds] for line in lines}
        try:
            results = {line: [m.result() for m in of] for line, of in matches.items()}
        except RuntimeError as failed:
            pool.shutdown(cancel_futures=True)
            sys.exit(str(failed))
    now = {"seconds": results[lines[0]][0]["View"][1] / 6 / 60, "lines": results}
    if was and was["seconds"] != now["seconds"]:
        sys.exit("the run before was of matches of another length: not compared")
    print()
    report(now, was)
    (RUN / "results.json").write_text(json.dumps(now))
    (RUN / "report.txt").write_text("\n".join(said) + "\n")
    print(f"\nthis report: {(RUN / 'report.txt').relative_to(ROOT)}")
    if args.keep:
        KEPT.mkdir(parents=True, exist_ok=True)
        for name in ("results.json", "report.txt"):
            shutil.copy2(RUN / name, KEPT)
        print(f"kept in {KEPT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
