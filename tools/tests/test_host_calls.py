import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
PACKAGE = Path(__file__).resolve().parents[2] / "packages/TelegramHost"
SPEC = importlib.util.spec_from_file_location("host_build", PACKAGE / "build.py")
host = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(host)


class CallEngineTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)

    def left_by_a_build(self, system, arch, finished):
        lib = self.folder / arch / "lib"
        lib.mkdir(parents=True)
        (lib / ("call_engine.dll" if system == "Windows" else "libcall_engine.so")).touch()
        if finished:
            (lib.parent / "SHA256SUMS").touch()
        return lib

    def call_engine(self, system):
        with mock.patch.object(host, "CALL_ENGINE", self.folder), mock.patch.object(host, "run", side_effect=SystemExit("built again")):
            return host.call_engine(system, 1)

    def test_a_finished_build_is_used(self):
        for system in ("Linux", "Windows"):
            with self.subTest(system):
                lib = self.left_by_a_build(system, system, True)
                self.assertEqual(self.call_engine(system), lib)

    def test_a_library_that_failed_its_checks_is_not_used(self):
        for system in ("Linux", "Windows"):
            with self.subTest(system):
                self.left_by_a_build(system, system, False)
                with self.assertRaisesRegex(SystemExit, "built again"):
                    self.call_engine(system)

    def test_the_finished_architecture_is_taken(self):
        self.left_by_a_build("Linux", "arm64", False)
        lib = self.left_by_a_build("Linux", "x64", True)
        self.assertEqual(self.call_engine("Linux"), lib)


if __name__ == "__main__":
    unittest.main()
