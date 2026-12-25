import json, os, re, shutil, struct, subprocess, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WINDOWS = sys.platform == "win32"
FLAGS = ["-Xcxx", "-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH"] if WINDOWS else []
STACK = 8 << 20
LOGS = ROOT / "logs"
SWIFT = shutil.which("swift")
CASE = re.compile(r"Test Case '([\w.]+)' (started|passed|failed|skipped)")
TRANSIENT = re.compile(r"being used by another process|error: Touch |Access is denied")


def say(text=""):
    print(text, flush=True)


def run(name, log, *arguments, limit):
    started = time.time()
    path = LOGS / f"{name}-{log}.log"
    with open(path, "wb") as output:
        process = subprocess.Popen([SWIFT, *arguments], cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
        try:
            code = process.wait(limit)
        except subprocess.TimeoutExpired:
            if WINDOWS:
                subprocess.run(["taskkill", "/F", "/T", "/PID", str(process.pid)], stdout=subprocess.DEVNULL)
            else:
                process.kill()
            process.wait()
            code = "timeout"
    text = re.sub(r"\x1b\[[0-9;]*m", "", path.read_text(encoding="utf-8", errors="replace"))
    return code, text, round(time.time() - started)


def show(text, pattern, most):
    lines = []
    for line in text.splitlines():
        if re.search(pattern, line) and "warning:" not in line and line[:300] not in lines:
            lines.append(line[:300])
    for line in lines[:most]:
        say("  " + line)
    if len(lines) > most:
        say(f"  and {len(lines) - most} more, see the log")


def executables(scratch):
    for path in sorted(scratch.rglob("*")):
        if path.suffix.lower() not in (".exe", ".xctest") or not path.is_file() or "test" not in path.name.lower() or "checkouts" in path.parts:
            continue
        with open(path, "rb") as file:
            head = file.read(4096)
        if head[:2] != b"MZ":
            continue
        start = struct.unpack_from("<I", head, 60)[0]
        if head[start:start + 4] != b"PE\0\0" or struct.unpack_from("<H", head, start + 24)[0] != 0x20B:
            continue
        library = bool(struct.unpack_from("<H", head, start + 22)[0] & 0x2000)
        yield path, start + 24 + 72, struct.unpack_from("<Q", head, start + 24 + 72)[0], library


def stacks(scratch, enlarge):
    for path, offset, reserve, library in executables(scratch):
        if enlarge and not library and reserve < STACK:
            with open(path, "r+b") as file:
                file.seek(offset)
                file.write(struct.pack("<Q", STACK))
        say(f"  {path.relative_to(scratch)}: {'library' if library else 'program'}, stack {reserve}{f' -> {STACK}' if enlarge and not library and reserve < STACK else ''}")


def build(name, scratch, label):
    options = ["--package-path", f"packages/{name}", "--scratch-path", str(scratch), *FLAGS]
    for attempt in range(1, 7):
        code, text, seconds = run(name, f"build{label}-{attempt}", "build", "--build-tests", *options, limit=9000)
        say(f"build{label}, attempt {attempt}: exit {code}, {seconds} s, {shutil.disk_usage(ROOT).free >> 30} GB free")
        if code == 0:
            return True, text
        show(text, r"\.swift:\d+:\d+: error:|\.(c|cc|cpp|h):\d+:\d+: (fatal )?error:|undefined symbol|Assertion failed|LLVM ERROR|Stack dump|While |^\d+\.\s|error: (?!SwiftCompile)", 60)
        if code == "timeout" or not TRANSIENT.search(text):
            return False, text
    return False, text


def test(name, scratch):
    options = ["--skip-build", "--package-path", f"packages/{name}", "--scratch-path", str(scratch), *FLAGS]
    code, text, _ = run(name, "list", "test", "list", *options, limit=600)
    listed = {match[1] for match in re.finditer(r"^(\w+\.[\w.]+/\w+)\s*$", text, re.M)}
    other = len(re.findall(r"^\w+\.\S+\(.*\)\s*$", text, re.M))
    say(f"listed: exit {code}, {len(listed)} XCTest tests, {other} Swift Testing tests")
    if not listed and not other:
        say(text[-3000:])
        return False
    results, swift = {}, []

    def collect(label, *more):
        code, text, seconds = run(name, label, "test", *options, *more, limit=1200)
        last = None
        for match in CASE.finditer(text):
            if match[2] == "started":
                last = match[1]
            else:
                results[match[1]] = match[2]
        swift.extend(re.findall(r"Test run with .*", text))
        open_test = last if last and last not in results else None
        say(f"{label}: exit {code}, {seconds} s{f', stopped inside {open_test}' if open_test else ''}")
        if code != 0:
            show(text, r"error:|Fatal error|Program crashed|[Ee]xited with|unexpected signal|recorded an issue|0x[Cc]0000", 60)
            show(text, r"^\s*\d+ .* in .* at ", 12)
        return code

    def left():
        return sorted(test for test in listed if test.split(".", 1)[1].replace("/", ".") not in results)

    def classes():
        return sorted({test.split("/")[0] for test in left()})

    clean = collect("test") == 0
    for module in sorted({test.split(".")[0] for test in left()}):
        names = {test.split(".", 1)[1].replace("/", ".") for test in listed if test.startswith(module + ".")}
        first = sum(case in results for case in names)
        kept = {case: results.pop(case) for case in names if case in results}
        code = collect(f"again-{module}", "--filter", "^" + re.escape(module) + "[.]")
        second = sum(case in results for case in names)
        say(f"{module}: first run ended {first} of {len(names)} tests, second run {second} of {len(names)}, exit {code}")
        for case, result in kept.items():
            if result == "failed" or case not in results:
                results[case] = result
    say("test programs:")
    stacks(scratch, False)
    if left():
        say(f"{len(left())} tests did not finish; each class alone, stack as built")
        for group in classes():
            collect(f"alone-{group}", "--filter", f"^{re.escape(group)}/")
    if left():
        say(f"{len(left())} tests still did not finish; the same with a stack of {STACK} bytes")
        stacks(scratch, True)
        for group in classes():
            collect(f"stack-{group}", "--filter", f"^{re.escape(group)}/")
    if left():
        say(f"{len(left())} tests still did not finish; each alone, at most 40")
        for item in left()[:40]:
            collect("one-" + re.sub(r"\W", "-", item), "--filter", f"^{re.escape(item)}$")
    count = {kind: sorted(test for test, result in results.items() if result == kind) for kind in ("passed", "failed", "skipped")}
    say(f"RESULT {name}: {len(count['passed'])} passed, {len(count['failed'])} failed, {len(count['skipped'])} skipped, {len(left())} not finished, of {len(listed)}")
    for group in sorted({test.rpartition(".")[0] for test in results}):
        kinds = [result for test, result in results.items() if test.rpartition(".")[0] == group]
        say(f"  {group}: " + ", ".join(f"{kinds.count(kind)} {kind}" for kind in ("passed", "failed", "skipped") if kind in kinds))
    for kind in ("failed", "skipped"):
        for item in count[kind]:
            say(f"  {kind}: {item}")
    for item in left():
        say(f"  not finished: {item}")
    for line in swift:
        say(f"  Swift Testing: {line}")
    return clean and not left() and not count["failed"]


def main():
    name = sys.argv[1]
    LOGS.mkdir(exist_ok=True)
    say(f"## {name}")
    scratch = ROOT / ".build" / "p"
    before = len(sys.argv) > 2
    label = sys.argv[3] if len(sys.argv) > 3 else "before"
    built, text = build(name, scratch, "-" + label if before else "")
    if not built and (LOGS / "shared").exists() and not re.search(r"\.swift:\d+:\d+: error:", text) and shutil.disk_usage(ROOT).free > 20 << 30:
        say("no error in a source file; once more with build products of its own")
        scratch = ROOT / ".build" / name
        built, text = build(name, scratch, "-own")
    if not before:
        (LOGS / "shared").write_text("", encoding="utf-8")
    if not built:
        say(f"RESULT {name}: does not build")
        say(text[-6000:])
        return 1
    show(text, r"Build complete", 3)
    if before:
        options = ["--skip-build", "--package-path", f"packages/{name}", "--scratch-path", str(scratch), *FLAGS]
        stacks(scratch, label.startswith("clock"))
        code, text, seconds = run(name, label, "test", *options, "--filter", sys.argv[2], limit=600)
        say(f"{label.upper()}: exit {code}, {seconds} s")
        show(text, r"Test Case .*(passed|failed|skipped)|error:|Fatal error|Executed", 60)
        return 0
    return 0 if test(name, scratch) else 1


sys.exit(main())
