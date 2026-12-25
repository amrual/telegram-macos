import os, re, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WINDOWS = sys.platform == "win32"
FLAGS = ["-Xcxx", "-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH"] if WINDOWS else []
LOGS = ROOT / "logs"
CASE = re.compile(r"Test Case '([\w.]+)' (passed|failed|skipped)")
CHILD = "CrashSignalMarkerChild" + (".exe" if WINDOWS else "")
SUMMARY = []


def say(text=""):
    print(text, flush=True)


def swift(log, *arguments, limit, small):
    environment = dict(os.environ)
    if small:
        environment.pop("TELEGRAM_ENGINE", None)
    path = LOGS / f"control-{log}.log"
    started = time.time()
    with open(path, "wb") as output:
        process = subprocess.Popen(["swift", *arguments], cwd=ROOT, env=environment, stdout=output, stderr=subprocess.STDOUT)
        try:
            code = process.wait(limit)
        except subprocess.TimeoutExpired:
            if WINDOWS:
                subprocess.run(["taskkill", "/F", "/T", "/PID", str(process.pid)], stdout=subprocess.DEVNULL)
            else:
                process.kill()
            process.wait()
            code = "timeout"
    return code, path.read_text(encoding="utf-8", errors="replace"), round(time.time() - started)


def tests(label, options, filter, small):
    code, text, seconds = swift(label, "test", "--skip-build", *options, "--filter", filter, limit=900, small=small)
    results = dict(CASE.findall(text))
    failed = sorted(name for name, result in results.items() if result == "failed")
    line = f"CONTROL {label}: exit {code}, {seconds} s, {list(results.values()).count('passed')} passed, {len(failed)} failed, {text.count('Backtracing from')} backtraces by Swift"
    say(line)
    SUMMARY.append(line)
    for name in failed:
        say(f"  failed: {name}")
    seen = set()
    for found in re.findall(r"error: (.*)", text):
        short = re.sub(r"[\d.]+", "N", found)[:200]
        if short not in seen and len(seen) < 12:
            seen.add(short)
            say("  " + found[:240])


def probe(label, child, hidden=False):
    for name, change in (("variable absent", None), ("enable=no", "enable=no"), ("enable=yes", "enable=yes")):
        environment = {key: value for key, value in os.environ.items() if key.upper() != "SWIFT_BACKTRACE"}
        if change:
            environment["SWIFT_BACKTRACE"] = change
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
            report = Path(folder) / "report.ips"
            started = time.time()
            try:
                ended = subprocess.run([str(child), str(Path(folder) / "marker"), "null", "thread", "queue", "0", "arm", str(report), "{"], env=environment, capture_output=True, timeout=30)
                code, said = ended.returncode & 0xFFFFFFFF, ended.stderr + ended.stdout
            except subprocess.TimeoutExpired as error:
                code, said = "timeout", (error.stderr or b"") + (error.stdout or b"")
            say(f"  child{', swift-backtrace hidden' if hidden else ''}, {name}: exit {code if code == 'timeout' else hex(code)}, {time.time() - started:.1f} s, report {'written' if report.exists() else 'missing'}, Swift backtrace {'yes' if b'Backtracing from' in said else 'no'}")


def hide(hidden):
    if hidden:
        for path in hidden:
            path.with_name(path.name + ".hidden").rename(path)
        return []
    found = []
    for folder in {Path(os.environ["LOCALAPPDATA"]) / "Programs" / "Swift"} if WINDOWS else set():
        for path in folder.rglob("swift-backtrace*.exe"):
            path.rename(path.with_name(path.name + ".hidden"))
            found.append(path)
    say(f"  swift-backtrace hidden: {len(found)}")
    return found


def compare(label, options, scratch, filter, small):
    tests(label, options, filter, small)
    children = sorted(path for path in scratch.rglob(CHILD) if path.is_file())
    if children:
        probe(label, children[0])
    hidden = hide([])
    if hidden:
        try:
            tests(label + "-without-swift-backtrace", options, filter, small)
            if children:
                probe(label, children[0], True)
        finally:
            hide(hidden)


def main():
    LOGS.mkdir(exist_ok=True)
    say(f"SWIFT_BACKTRACE set for the job: {'yes' if any(key.upper() == 'SWIFT_BACKTRACE' for key in os.environ) else 'no'}")
    crash = r"^(CrashSignalMarkerTests|AppRecoveryTests)[.]"
    if sys.argv[1] == "whole":
        scratch = ROOT / ".build" / "p"
        compare("whole", ["--package-path", "packages/FeatureScreensUI", "--scratch-path", str(scratch), *FLAGS], scratch, crash, False)
    else:
        small = sys.argv[1] == "small"
        loom = ROOT.parent / "loom" / "packages" / "FeatureScreensUI"
        for label, package in [("small-loom", loom), ("small-ours", ROOT / "packages" / "FeatureScreensUI")] if small else [("engine-loom", loom)]:
            scratch = ROOT.parent / "b" / label
            options = ["--package-path", str(package), "--scratch-path", str(scratch), *FLAGS]
            for attempt in (1, 2):
                code, text, seconds = swift(f"{label}-build-{attempt}", "build", "--build-tests", *options, limit=1500, small=small)
                say(f"{label} build: exit {code}, {seconds} s")
                if code == 0 or code == "timeout":
                    break
            if code != 0:
                SUMMARY.append(f"CONTROL {label}: does not build")
                say(text[-3000:])
                continue
            compare(label, options, scratch, crash, small)
    say("\n".join(["", *SUMMARY]))


main()
