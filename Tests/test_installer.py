"""Offline regression tests for the download installer. Run python3 Tests/test_installer.py."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import unittest

SOURCE = Path(__file__).resolve().parents[1] / "install.sh"
REPO = "timurabi3/prompt-optimizer-model-bar"
ASSET = "PromptOptimizerModelBar-macOS-universal.zip"
APP = "Codex Model Bar.app"
BUNDLE_ID = "com.ethansk.codex-model-bar"


class InstallerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.script = self.root / "install.sh"
        shutil.copyfile(SOURCE, self.script)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.apps = self.root / "test applications"
        self.apps.mkdir()
        self.dest = self.apps / APP
        self.fixture = self.root / "fixture" / APP
        self.env = {
            "PATH": f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(self.root),
            "TMPDIR": str(self.root),
            "INSTALL_DIR": str(self.apps),
            "NO_OPEN": "1",
            "APP": APP,
        }
        self.bundle(self.fixture)
        data = b"fixture data"
        (self.root / "asset").write_bytes(data)
        (self.root / "metadata").write_text(json.dumps({"assets": [{
            "name": ASSET,
            "browser_download_url": f"https://github.com/{REPO}/releases/download/v9/{ASSET}",
            "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
        }]}))
        self.stub("uname", "echo Darwin")
        self.stub("open", "exit 93")
        self.stub("xattr", "exit 93")
        self.stub("mount", "exit 1")
        self.stub("curl", r"""
url=""
output=""
while (( $# )); do
    case "$1" in
      -o) output="$2"; shift ;;
      https://*) url="$1" ;;
    esac
    shift
done
if [[ "$url" == https://api.github.com/* ]]; then
    [[ -z "${NO_METADATA:-}" ]] || exit 22
    cat "$HOME/metadata"
    exit
fi
echo "$url" >> "$HOME/urls"
if [[ -n "${PAUSE_DOWNLOAD:-}" ]]; then
    touch "$HOME/downloading"
    while [[ ! -e "$HOME/release" ]]; do sleep 0.05; done
fi
cp "$HOME/asset" "$output"
""")
        self.stub("codesign", '[[ -z "${BAD_SIGNATURE:-}" ]]')
        self.stub("plutil", r"""
python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[2],"rb"))[sys.argv[1]])' "$2" "${!#}"
""")
        self.stub("hdiutil", r"""
if [[ "$1" == "attach" ]]; then
    touch "$HOME/unpacked"
    while [[ "$1" != "-mountpoint" ]]; do shift; done
    mkdir -p "$2"
    cp -R "$HOME/fixture/$APP" "$2/"
else
    touch "$HOME/detached"
fi
""")
        self.stub("ditto", r"""
if [[ "$1" == "-x" ]]; then
    touch "$HOME/unpacked"
    mkdir -p "${!#}"
    cp -R "$HOME/fixture/$APP" "${!#}/"
else
    [[ -z "${FAIL_COPY:-}" ]] || exit 28
    cp -R "$1" "$2"
fi
""")
        self.stub("mv", r"""
/bin/mv "$@" || exit 1
if [[ "$2" == */previous ]]; then
    if [[ -n "${FAIL_AFTER_BACKUP:-}" ]]; then exit 13; fi
    if [[ -n "${DESTINATION_RACE:-}" ]]; then
        mkdir "$INSTALL_DIR/$APP"
        touch "$INSTALL_DIR/$APP/keep"
    fi
fi
""")

    def stub(self, name, script):
        p = self.bin / name
        p.write_text("#!/bin/bash\nset -eu\n" + script)
        p.chmod(0o755)

    def bundle(self, folder, identifier=BUNDLE_ID, build="70"):
        p = folder / "Contents"
        p.mkdir(exist_ok=True, parents=True)
        (p / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identifier,
            "CFBundleVersion": build,
            "CFBundleShortVersionString": "1.0",
        }))

    def install(self, **extra):
        return subprocess.run(
            ["/bin/bash", self.script], cwd=self.root, env={**self.env, **extra},
            text=True, capture_output=True, timeout=20,
        )

    def assert_installs(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.dest / "Contents/Info.plist").is_file())
        if ASSET.endswith(".dmg"):
            self.assertTrue((self.root / "detached").exists())

    def test_install_then_keep_previous_bundle(self):
        self.assert_installs()
        (self.dest / "previous version").touch()
        self.assert_installs()
        self.assertEqual(len(list(self.apps.glob("*/previous/previous version"))), 1)
        self.assertFalse((self.dest / "previous version").exists())

    def test_unrelated_folder_untouched(self):
        self.dest.mkdir()
        (self.dest / "keep").touch()
        self.assertNotEqual(self.install().returncode, 0)
        self.assertTrue((self.dest / "keep").is_file())

    def test_symlink_untouched(self):
        self.dest.symlink_to(self.fixture)
        self.assertNotEqual(self.install().returncode, 0)
        self.assertTrue(self.dest.is_symlink())

    def test_wrong_bundle_rejected(self):
        self.bundle(self.fixture, identifier="org.example.other")
        self.assertNotEqual(self.install().returncode, 0)
        self.assertFalse(self.dest.exists())

    def test_copy_failure_preserves_existing_app(self):
        self.bundle(self.dest)
        (self.dest / "keep").touch()
        self.assertNotEqual(self.install(FAIL_COPY="1").returncode, 0)
        self.assertTrue((self.dest / "keep").exists())

    def test_bad_signature_preserves_existing_app(self):
        self.bundle(self.dest)
        (self.dest / "keep").touch()
        self.assertNotEqual(self.install(BAD_SIGNATURE="1").returncode, 0)
        self.assertTrue((self.dest / "keep").exists())

    def test_newer_local_build_is_not_downgraded(self):
        self.bundle(self.dest, build="75")
        (self.dest / "keep").touch()
        self.assertNotEqual(self.install().returncode, 0)
        self.assertTrue((self.dest / "keep").exists())

    def test_checksum_is_checked_before_unpacking(self):
        (self.root / "asset").write_bytes(b"unexpected change")
        self.assertNotEqual(self.install().returncode, 0)
        self.assertFalse((self.root / "unpacked").exists())
        self.assertFalse(self.dest.exists())

    def test_unavailable_metadata_uses_pinned_digest(self):
        self.assertNotEqual(self.install(NO_METADATA="1").returncode, 0)
        self.assertIn("/releases/download/v", (self.root / "urls").read_text())
        self.assertFalse((self.root / "unpacked").exists())

    def test_promotion_failure_restores_previous_app(self):
        self.bundle(self.dest)
        (self.dest / "keep").touch()
        self.assertNotEqual(self.install(FAIL_AFTER_BACKUP="1").returncode, 0)
        self.assertTrue((self.dest / "keep").exists())
        self.assert_installs()

    def test_concurrent_installer_refused(self):
        first = subprocess.Popen(
            ["/bin/bash", self.script], cwd=self.root,
            env={**self.env, "PAUSE_DOWNLOAD": "1"}, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        try:
            deadline = time.monotonic() + 10
            while not (self.root / "downloading").exists():
                self.assertIsNone(first.poll())
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.02)
            self.assertNotEqual(self.install().returncode, 0)
            self.assertFalse(self.dest.exists())
        finally:
            (self.root / "release").touch()
            _, err = first.communicate(timeout=10)
        self.assertEqual(first.returncode, 0, err)

    def test_racing_destination_never_receives_nested_files(self):
        self.bundle(self.dest)
        self.assertNotEqual(self.install(DESTINATION_RACE="1").returncode, 0)
        self.assertEqual([p.name for p in self.dest.iterdir()], ["keep"])
        self.assertEqual(len(list(self.apps.glob("*/previous/Contents/Info.plist"))), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
