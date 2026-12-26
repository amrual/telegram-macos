import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HOST = Path(__file__).resolve().parents[2] / "packages/TelegramHost"
sys.dont_write_bytecode = True
sys.path.insert(0, str(HOST))
import requirements

VERSIONS = {"swift": "Swift version 6.4.4 (swift-6.4.4-RELEASE)", "cargo": "cargo 1.96.1"}
CHECKOUT = ["packages/Loom/Devkit/gpui/Cargo.toml", "third-party/widget-sandbox/Package.swift", "submodules/tlottie/Cargo.toml", "submodules/tinyasr/Cargo.toml", "submodules/tg_owt/CMakeLists.txt", "submodules/tgcalls/tgcalls/Call.h",
            "submodules/telegram-ios/submodules/README.md", "submodules/telegram-ios/third-party/mtproto-engine/Cargo.toml", "submodules/telegram-ios/third-party/td/td/CMakeLists.txt",
            "engine/Package.swift", "engine/native/Cargo.toml",
            "submodules/libprisma/libprisma/grammars.dat"]


class Requirements(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for name in CHECKOUT:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).touch()

    def check(self, system="Linux", engine="engine", programs=lambda name: name, libraries=lambda name: True, release=None, unbuilt=("calls", "ffmpeg")):
        def answer(*command):
            if command[0] == "pkg-config":
                return "" if libraries(command[-1]) else None
            return VERSIONS.get(command[0])

        with mock.patch.object(requirements.shutil, "which", programs), mock.patch.object(requirements, "answer", answer), mock.patch.object(requirements, "distribution", lambda: release or {}):
            try:
                requirements.check(self.root, system, self.root / engine, *[[self.root / name] if name in unbuilt else [] for name in ("calls", "ffmpeg")], self.root / "submodules/libprisma/libprisma/grammars.dat")
            except SystemExit as stop:
                return str(stop)
        return ""

    def test_a_complete_machine_is_not_stopped(self):
        for system in ("Linux", "Windows", "Darwin"):
            self.assertEqual(self.check(system), "")

    def test_everything_that_is_missing_is_named_at_once(self):
        message = self.check(engine="nowhere", programs=lambda name: None, libraries=lambda name: False)
        for part in ("git is not on PATH", "swift is not on PATH", "cargo is not on PATH", "rustup is not on PATH", "cc, ", "clang-18", "gperf", "pkg-config", "libxkbcommon-x11-dev", "libxtst-dev", "the engine is not staged"):
            self.assertIn(part, message)

    def test_install_command_of_the_distribution(self):
        missing = lambda name: name != "alsa"
        self.assertIn("sudo apt-get install libasound2-dev", self.check(libraries=missing, release={"ID": "ubuntu", "ID_LIKE": "debian"}))
        self.assertIn("sudo dnf install alsa-lib-devel", self.check(libraries=missing, release={"ID": "fedora"}))
        old = self.check(programs=lambda name: None if name == "clang-18" else name, release={"ID": "debian", "VERSION_ID": "12"})
        self.assertIn("apt.llvm.org", old)

    def test_missing_submodules_are_named_with_the_command(self):
        (self.root / "submodules/tlottie/Cargo.toml").unlink()
        with mock.patch.dict(VERSIONS, {"swift": "Swift version 6.0.3"}):
            message = self.check()
        self.assertIn("url.https://github.com/.insteadOf=git@github.com: submodule update --init -- submodules/tlottie", message)

    def test_the_speech_libraries_need_their_sources_on_every_build(self):
        (self.root / "submodules/tinyasr/Cargo.toml").unlink()
        shutil.rmtree(self.root / "submodules/telegram-ios")
        for system in ("Linux", "Windows"):
            message = self.check(system, unbuilt=())
            for part in ("submodule update --init -- submodules/tinyasr", "branch loom-macos-pin", "third-party/mtproto-engine"):
                self.assertIn(part, message)
            self.assertNotIn("third-party/td/td", message)
        self.assertEqual(self.check("Darwin", unbuilt=()), "")

    def test_the_programs_of_the_speech_script_are_looked_for(self):
        missing = lambda name: None if name in ("diff", "patch") else name
        message = self.check(programs=missing, unbuilt=())
        self.assertIn("missing programs: diff, patch", message)
        self.assertIn("sudo apt-get install diffutils patch", message)
        self.assertEqual(self.check("Darwin", programs=missing, unbuilt=()), "")

    def test_the_grammars_of_the_code_helper_are_asked_for_off_the_mac(self):
        (self.root / "submodules/libprisma/libprisma/grammars.dat").unlink()
        for system in ("Linux", "Windows"):
            message = self.check(system, unbuilt=())
            self.assertIn("submodule update --init -- submodules/libprisma", message)
            self.assertIn("grammars.dat", message)
        self.assertEqual(self.check("Darwin", unbuilt=()), "")

    def test_the_tools_of_the_speech_library_are_looked_for(self):
        message = self.check(programs=lambda name: None if name in ("ld", "nm", "objcopy") else name, unbuilt=())
        self.assertIn("missing programs: ld, nm, objcopy", message)
        self.assertIn("sudo apt-get install binutils", message)

    def test_windows_needs_rustup_for_the_animation_library(self):
        message = self.check("Windows", programs=lambda name: None if name == "rustup" else name, unbuilt=())
        self.assertIn("rustup is not on PATH", message)

    def test_a_built_call_library_and_ffmpeg_ask_for_nothing_of_theirs(self):
        for name in ("submodules/tg_owt/CMakeLists.txt", "submodules/tgcalls/tgcalls/Call.h"):
            (self.root / name).unlink()
        self.assertEqual(self.check(programs=lambda name: None if name in ("cmake", "nasm", "clang-18") else name, libraries=lambda name: name != "libpulse", unbuilt=()), "")

    def test_windows_names_the_programs_of_ffmpeg_alone(self):
        with mock.patch.object(requirements.platform, "machine", lambda: "AMD64"):
            message = self.check("Windows", programs=lambda name: None if name in ("cmake", "meson", "nasm") else name, unbuilt=("ffmpeg",))
        self.assertIn("put meson, nasm on PATH", message)

    def test_an_older_version_is_a_note_and_not_a_stop(self):
        with mock.patch.dict(VERSIONS, {"swift": "Swift version 6.0.3", "cargo": "cargo 1.75.0"}), mock.patch.object(requirements.sys, "stderr", io.StringIO()) as notes:
            self.assertEqual(self.check(), "")
        self.assertIn("swift is 6.0", notes.getvalue())
        self.assertIn("cargo is 1.75", notes.getvalue())

    def test_a_path_with_a_space_stops_only_what_has_to_be_built(self):
        with tempfile.TemporaryDirectory(prefix="my code ") as folder:
            for name in CHECKOUT:
                (Path(folder) / name).parent.mkdir(parents=True, exist_ok=True)
                (Path(folder) / name).touch()
            self.root = Path(folder)
            for system in ("Linux", "Windows"):
                self.assertIn("has a space in it", self.check(system))
            self.assertEqual(self.check("Darwin"), "")

    def test_a_folder_that_the_build_would_stop_at_is_named(self):
        folders = [self.root / "ffmpeg" / arch for arch in ("x64", "arm64")]
        for folder in folders:
            (folder / "build").mkdir(parents=True)
        self.assertIn("nothing says what built it", self.check())
        for note in ("unfinished", "stamp"):
            for folder in folders:
                (folder / note).touch()
            self.assertEqual(self.check(), "")
            for folder in folders:
                (folder / note).unlink()


class Build(unittest.TestCase):
    def test_bare_machine_gets_a_list_and_no_traceback(self):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "Package.swift").touch()
            done = subprocess.run([sys.executable, "-B", str(HOST / "build.py"), "--engine", folder], capture_output=True, text=True, env=os.environ | {"PATH": folder})
        self.assertNotIn("Traceback", done.stderr)
        for part in ("git is not on PATH", "swift is not on PATH", "cargo is not on PATH", "the engine is not staged"):
            self.assertIn(part, done.stderr)


if __name__ == "__main__":
    unittest.main()
