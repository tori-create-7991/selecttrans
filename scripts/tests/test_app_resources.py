"""Integration test for a signed app that cannot use SwiftPM's build folder."""

from pathlib import Path
import json
import plistlib
from runpy import run_path
import shutil
import subprocess
import sys
import tempfile
import unittest


HELPER = Path(__file__).resolve().parents[1] / "prepare-app-resources.py"
prepare = run_path(str(HELPER))["prepare"]


@unittest.skipUnless(sys.platform == "darwin", "Requires the macOS Swift toolchain and codesign")
class AppResourceTests(unittest.TestCase):
    def run_command(self, *arguments, cwd):
        result = subprocess.run(arguments, cwd=cwd, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout.strip()

    def test_signed_app_loads_packaged_resources_without_build_directory(self):
        with tempfile.TemporaryDirectory(prefix="selecttrans resource test ") as directory:
            root = Path(directory)
            source = root / "Sources/Probe"
            source.mkdir(parents=True)
            (root / "Package.swift").write_text(
                '// swift-tools-version: 6.2\nimport PackageDescription\n'
                'let package = Package(name: "Probe", targets: ['
                '.executableTarget(name: "Probe", resources: [.copy("probe.txt")])])\n'
            )
            (source / "probe.txt").write_text("packaged resource")
            (source / "main.swift").write_text(
                'import Foundation\n'
                'let url = Bundle.module.url(forResource: "probe", withExtension: "txt")!\n'
                'print(try String(contentsOf: url, encoding: .utf8))\n'
                'print(url.path)\n'
            )
            self.run_command("swift", "build", "-c", "release", cwd=root)
            build = Path(self.run_command("swift", "build", "-c", "release", "--show-bin-path", cwd=root))
            accessor = build / "Probe.build/DerivedSources/resource_bundle_accessor.swift"
            original = accessor.read_text()
            self.run_command(sys.executable, str(HELPER), str(build), ".build/release.yaml", "Probe", cwd=root)
            self.assertEqual(accessor.read_text(), original)

            app = root / "Probe.app"
            binary = app / "Contents/MacOS/Probe"
            binary.parent.mkdir(parents=True)
            shutil.copyfile(build / "Probe", binary)
            binary.chmod(0o755)
            resources = app / "Contents/Resources"
            resources.mkdir()
            shutil.copytree(build / "Probe_Probe.bundle", resources / "Probe_Probe.bundle")
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "dev.selecttrans.resources-test",
                "CFBundleExecutable": "Probe",
                "CFBundlePackageType": "APPL",
            }))
            self.run_command("codesign", "--force", "--deep", "--sign", "-", str(app), cwd=root)
            self.run_command("codesign", "--verify", "--deep", "--strict", str(app), cwd=root)

            # Removing the entire build tree prevents an absolute-path fallback
            # from hiding a broken installation, as happened in the real app.
            (root / ".build").rename(root / "hidden-build")
            output = self.run_command(str(binary), cwd=root)
            self.assertIn("packaged resource", output)
            self.assertIn(str(resources / "Probe_Probe.bundle"), output)

    def test_missing_link_command_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "release.yaml"
            manifest.write_text('client:\n  name: basic\ncommands: {}\n')
            with self.assertRaisesRegex(RuntimeError, "link command"):
                prepare(root, manifest, "Probe")

    def test_compiler_failure_restores_generated_source(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            accessor = root / "Probe.build/DerivedSources/resource_bundle_accessor.swift"
            accessor.parent.mkdir(parents=True)
            original = 'let path = Bundle.main.bundleURL.appendingPathComponent("Probe_Probe.bundle")\n'
            accessor.write_text(original)
            object_path = str(root / "Probe.o")
            commands = {
                "compile": {"tool": "shell", "inputs": [str(accessor)], "outputs": [object_path],
                            "args": ["/usr/bin/false", "-module-name", "Probe"]},
                "link": {"tool": "shell", "inputs": [object_path], "outputs": [str(root / "Probe")],
                         "args": ["/usr/bin/false"]},
            }
            manifest = root / "release.yaml"
            lines = ["commands:"]
            for name, fields in commands.items():
                lines.append(f'  "{name}":')
                for key, value in fields.items():
                    lines.append(f"    {key}: " + (value if key == "tool" else json.dumps(value)))
            manifest.write_text("\n".join(lines) + "\n")
            with self.assertRaises(subprocess.CalledProcessError):
                prepare(root, manifest, "Probe")
            self.assertEqual(accessor.read_text(), original)


if __name__ == "__main__":
    unittest.main()
