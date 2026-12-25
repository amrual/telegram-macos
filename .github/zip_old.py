import re
import subprocess
import sys

ROOT = "packages/BoundedInflate"
TESTS = ROOT + "/Tests/ZipArchiveTests/ZipArchiveTests.swift"
NAMED = "testAFolderThatCannotBeListedFailsWhereverItIsAndLeavesNoArchive"

subprocess.run(["git", "checkout", sys.argv[1], "--", ROOT + "/Sources/ZipArchive/ZipArchive.swift"], check=True)
text = open(TESTS, encoding="utf-8").read()
for name in ["testClosedSystemFoldersAreLeftOutAtTheRootOfAVolumeOnly", "testTheRootOfAVolumeIsTold"]:
    text, count = re.subn(r"    func %s\(\).*?\n    }\n\n" % name, "", text, flags=re.S)
    assert count == 1, name
assert "ZipSource" not in text
open(TESTS, "w", encoding="utf-8", newline="\n").write(text)

run = subprocess.run(["swift", "test", "--package-path", ROOT, "--scratch-path", sys.argv[2], "--filter", "ZipArchiveTests." + NAMED], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
print(run.stdout[-6000:], flush=True)
failed = [closed for closed in ["album/closed", "album/deep/er/closed", "album"] if re.search(NAMED + r" : XCTAssertThrowsError failed: did not throw error - " + closed + r"\s*$", run.stdout, re.M)]
ran = re.search(r"Executed 1 test, with [1-9]\d* failures? \(0 unexpected\)", run.stdout)
print("exit", run.returncode, "ran", bool(ran), "not refused by the old code:", failed)
sys.exit(0 if run.returncode and ran and len(failed) == 3 else 1)
