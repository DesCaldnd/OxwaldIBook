import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


REPO = Path(__file__).resolve().parents[1]
ASSETS = ["OxwaldIBook-android.apk", "SHA256SUMS", "OxwaldIBook-android.apk.sig"]
CERT = "99167af34c5994925f657e7578d4be859fd19d31c14defcb516e99bc3b002f30"
COMMIT = "a" * 40

MOCK_PROGRAM = r'''#!/usr/bin/env python3
import base64
import json
import os
from pathlib import Path
from sys import argv

command = Path(argv[0]).name
args = argv[1:]
state_file = Path(os.environ["TEST_RELEASE_STATE"])
state = json.loads(state_file.read_text())
if command == "git":
    print(state["commit"])
elif command == "apksigner":
    print("Signer #1 certificate SHA-256 digest:", state["certificate"])
elif command == "aapt2":
    print("package: name='ru.oxwald.oxwaldibook' versionCode='4' versionName='1.2.1'")
    print("native-code: 'armeabi-v7a' 'arm64-v8a' 'x86_64'")
elif command in ("dart", "sleep"):
    pass
elif command == "curl":
    target = Path(args[args.index("--output") + 1])
    name = args[-1].rsplit("/", 1)[-1]
    target.write_bytes(base64.b64decode(state["assets"][name]))
elif args[0] == "api":
    path = args[2] if args[1] == "--paginate" else args[1]
    if path == "repos/DesCaldnd/OxwaldIBook":
        print("true")
    elif path.endswith("/releases?per_page=100"):
        print(state["release"])
    elif path.endswith("/git/matching-refs/tags/v1.2.1"):
        print(state["tag"])
    elif path.endswith("/commits/main"):
        print(state["commit"])
    elif path.endswith("/commits/v1.2.1"):
        print(state["tag"])
    elif path.endswith("/git/refs"):
        state["tag"] = state["commit"]
        state["writes"].append("create tag")
    else:
        raise ValueError(args)
elif args[:2] == ["release", "create"]:
    assert "--draft" in args
    state["release"] = "draft"
    state["writes"].append("create draft")
elif args[:2] == ["release", "view"]:
    print("\n".join(state["assets"]))
elif args[:2] == ["release", "download"]:
    name = args[args.index("--pattern") + 1]
    directory = Path(args[args.index("--dir") + 1])
    (directory / name).write_bytes(base64.b64decode(state["assets"][name]))
elif args[:2] == ["release", "upload"]:
    assert "--clobber" not in args and state["release"] == "draft"
    for location in args[5:]:
        asset = Path(location)
        assert asset.name not in state["assets"]
        state["assets"][asset.name] = base64.b64encode(asset.read_bytes()).decode()
    state["writes"].append("upload")
elif args[:2] == ["release", "edit"]:
    assert "--draft=false" in args and state["release"] == "draft"
    state["release"] = "public"
    state["writes"].append("publish")
else:
    raise ValueError(args)
state_file.write_text(json.dumps(state))
'''


@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "requires POSIX Bash")
class AndroidReleasePublicationTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory()
        self.addCleanup(fixture.cleanup)
        self.root = Path(fixture.name)
        self.state_file = self.root / "state.json"
        self.state = {
            "assets": {},
            "certificate": CERT,
            "commit": COMMIT,
            "release": "",
            "tag": "",
            "writes": [],
        }
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.dist = self.root / "dist"
        self.dist.mkdir()
        sdk = self.root / "sdk"
        tools = sdk / "build-tools" / "36.0.0"
        tools.mkdir(parents=True)
        self.env = dict(
            os.environ,
            ANDROID_HOME=str(sdk),
            PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
            TEST_RELEASE_STATE=str(self.state_file),
            RUNNER_TEMP=str(self.root),
        )
        (self.root / "pubspec.yaml").write_text("version: 1.2.1+4\n")
        (self.root / "tools").symlink_to(REPO / "tools", target_is_directory=True)
        (self.dist / "SOURCE_COMMIT").write_text(COMMIT + "\n")
        for asset in ASSETS:
            (self.dist / asset).write_text(asset + " fixture\n")
        self.write_apk()
        for directory, commands in (
            (self.bin, ("gh", "dart", "git", "curl", "sleep")),
            (tools, ("apksigner", "aapt2")),
        ):
            for name in commands:
                prog = directory / name
                prog.write_text(MOCK_PROGRAM)
                prog.chmod(0o700)

    def write_apk(self, missing_library=None):
        with zipfile.ZipFile(self.dist / ASSETS[0], "w") as archive:
            for abi in ("armeabi-v7a", "arm64-v8a", "x86_64"):
                for library in ("libflutter.so", "libapp.so"):
                    path = f"lib/{abi}/{library}"
                    if path != missing_library:
                        archive.writestr(path, "fixture")

    def publish(self):
        self.state_file.write_text(json.dumps(self.state))
        result = subprocess.run(
            [sys.executable, "-B", "tools/publish_github_release.py", "publish", str(self.dist)],
            check=False,
            capture_output=True,
            text=True,
            env=self.env,
            cwd=self.root,
        )
        self.state = json.loads(self.state_file.read_text())
        return result

    def test_creates_draft_then_publishes_and_retry_is_read_only(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(set(self.state["assets"]), set(ASSETS))
        self.assertEqual(
            self.state["writes"], ["create tag", "create draft", "upload", "publish"]
        )
        self.state["writes"] = []
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.state["writes"], [])

    def test_does_not_replace_an_existing_draft_or_public_asset(self):
        for release in ("draft", "public"):
            with self.subTest(release=release):
                self.state.update(
                    release=release,
                    tag=COMMIT,
                    assets={ASSETS[0]: base64.b64encode(b"different").decode()},
                )
                result = self.publish()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("asset OxwaldIBook-android.apk differs", result.stderr)
                self.assertEqual(self.state["writes"], [])

    def test_rejects_a_foreign_signer_before_remote_changes(self):
        self.state["certificate"] = "b" * 64
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("original OxwaldIBook Android signer", result.stderr)
        self.assertEqual(self.state["writes"], [])

    def test_refuses_to_promote_a_draft_with_an_unexpected_asset(self):
        self.state.update(
            release="draft",
            tag=COMMIT,
            assets={"alternate.apk": "unknown APK"},
        )
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unexpected release asset", result.stderr)
        self.assertEqual(self.state["writes"], [])

    def test_refuses_to_publish_version_already_installed_for_qa(self):
        (self.root / "pubspec.yaml").write_text("version: 1.2.0+3\n")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must exceed the existing build 3", result.stderr)
        self.assertEqual(self.state["writes"], [])

    def test_requires_the_flutter_engine_even_when_aapt_reports_the_abi(self):
        self.write_apk(missing_library="lib/x86_64/libflutter.so")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing Flutter runtime x86_64/libflutter.so", result.stderr)
        self.assertEqual(self.state["writes"], [])

    def test_gradle_retry_removes_only_corrupt_wrapper_entries(self):
        android = self.root / "android"
        wrapper = android / "gradle" / "wrapper"
        wrapper.mkdir(parents=True)
        shutil.copyfile(REPO / "android/gradle/wrapper/gradle-wrapper.properties",
                        wrapper / "gradle-wrapper.properties")
        distribution = "gradle-8.14.3-bin"
        gradle_home = self.root / "ibook-gradle"
        wrapper_cache = gradle_home / "wrapper" / "dists"
        corrupt = wrapper_cache / distribution / "key" / (distribution + ".zip")
        unrelated = wrapper_cache / "other-dist" / "key" / (distribution + ".zip")
        for path in (corrupt, unrelated):
            path.parent.mkdir(parents=True)
            path.write_text("interrupted")
        (android / "gradlew").write_text(
            'if [[ -f "$CORRUPT_GRADLE_DOWNLOAD" ]]; then\n'
            '  echo "ZipException: zip END header not found"; exit 1\nfi\n'
            'echo "Gradle 8.14.3"\n'
        )
        self.state_file.write_text(json.dumps(self.state))
        result = subprocess.run(
            ["bash", "tools/prepare_android_gradle.sh"],
            check=False,
            capture_output=True,
            text=True,
            env=dict(self.env, GRADLE_USER_HOME=str(gradle_home),
                     CORRUPT_GRADLE_DOWNLOAD=str(corrupt)),
            cwd=self.root,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Gradle 8.14.3", result.stdout)
        self.assertFalse(corrupt.exists())
        self.assertTrue(unrelated.exists())
