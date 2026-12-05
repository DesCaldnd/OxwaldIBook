#!/usr/bin/env python3
"""Verify and publish the exact reviewed Android release to GitHub."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile


REPO = "DesCaldnd/OxwaldIBook"
APK = "OxwaldIBook-android.apk"
SIGNATURE = APK + ".sig"
ASSETS = (APK, "SHA256SUMS", SIGNATURE)
PACKAGE = "ru.oxwald.oxwaldibook"
ANDROID_CERT = "99167af34c5994925f657e7578d4be859fd19d31c14defcb516e99bc3b002f30"
ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")


def command(*args):
    return subprocess.run(
        args, check=True, stdout=subprocess.PIPE, encoding="utf-8", errors="replace",
    ).stdout.strip()


def configuration(content=None, *, minimum_build=4):
    if content is None:
        content = Path("pubspec.yaml").read_text(encoding="utf-8")
    version = re.findall(
        r"^version: *(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+([1-9][0-9]{0,9}) *$",
        content, re.MULTILINE,
    )
    if len(version) != 1:
        raise ValueError("Set one stable version and explicit Android build number in pubspec.yaml.")
    *parts, build = version[0]
    if not minimum_build <= int(build) <= 2100000000:
        raise ValueError(
            f"Android build number must exceed the existing build {minimum_build - 1} "
            "and be at most 2100000000."
        )
    return ".".join(parts), build


def java_executable():
    executable = "java.exe" if os.name == "nt" else "java"
    home = os.environ.get("JAVA_HOME")
    return str(Path(home) / "bin" / executable) if home else executable


def dart_executable():
    dart = shutil.which("dart") or shutil.which("dart.bat")
    if dart is None:
        raise ValueError("Set up the Flutter SDK to run release verification.")
    if Path(dart).suffix.lower() == ".bat":
        return str(Path(dart).parent / "cache/dart-sdk/bin/dart.exe")
    return dart


def verify_apk(apk, version, build):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise ValueError("Set ANDROID_HOME to the Android SDK directory.")
    tools = Path(sdk) / "build-tools" / "36.0.0"
    aapt = tools / ("aapt2.exe" if os.name == "nt" else "aapt2")
    signer = (
        (java_executable(), "-jar", str(tools / "lib/apksigner.jar"))
        if os.name == "nt" else (str(tools / "apksigner"),)
    )
    certificates = command(*signer, "verify", "--print-certs", str(apk))
    fingerprints = re.findall(
        r"^Signer #[0-9]+ certificate SHA-256 digest: ([0-9a-fA-F]+)$",
        certificates, re.MULTILINE,
    )
    if fingerprints != [ANDROID_CERT]:
        raise ValueError("APK must have exactly the original OxwaldIBook Android signer.")
    badging = command(str(aapt), "dump", "badging", str(apk))
    package = f"package: name='{PACKAGE}' versionCode='{build}' versionName='{version}'"
    if not any(line == package or line.startswith(package + " ") for line in badging.splitlines()):
        raise ValueError("APK package and version must match the release source.")
    with zipfile.ZipFile(apk) as archive:
        entries = set(archive.namelist())
    for abi in ABIS:
        for library in ("libflutter.so", "libapp.so"):
            if f"lib/{abi}/{library}" not in entries:
                raise ValueError(f"Universal APK is missing Flutter runtime {abi}/{library}.")


def release_url(version, asset=APK):
    return f"https://github.com/{REPO}/releases/download/v{version}/{asset}"


def same_file(first, second):
    with first.open("rb") as source, second.open("rb") as candidate:
        while chunk := source.read(1024 * 1024):
            if candidate.read(1024 * 1024) != chunk:
                return False
        return not candidate.read(1)


def verify_artifact(dist, version, build):
    commit = command("git", "rev-parse", "--verify", "HEAD")
    if (dist / "SOURCE_COMMIT").read_text(encoding="ascii").strip() != commit:
        raise ValueError("Release artifact must have been built from the checked-out commit.")
    verify_apk(dist / APK, version, build)
    command(dart_executable(), "run", "tools/release.dart", "verify", str(dist))
    return commit


def publish(dist, version, build, *, require_public=False):
    commit = verify_artifact(dist, version, build)
    tag = "v" + version
    if command("gh", "api", "repos/" + REPO, "--jq", ".private == false") != "true":
        raise ValueError("The release requires the public OxwaldIBook repo.")
    tag_sha = command(
        "gh", "api", "--paginate", f"repos/{REPO}/git/matching-refs/tags/{tag}",
        "--jq", f'.[] | select(.ref == "refs/tags/{tag}") | .object.sha',
    )
    if not tag_sha:
        if require_public:
            raise ValueError(f"{tag} no longer points to the audited release.")
        if command("gh", "api", f"repos/{REPO}/commits/main", "--jq", ".sha") != commit:
            raise ValueError("Only the current reviewed main can start a release.")
        command("gh", "api", f"repos/{REPO}/git/refs", "-f", f"ref=refs/tags/{tag}", "-f", f"sha={commit}")
    if command("gh", "api", f"repos/{REPO}/commits/{tag}", "--jq", ".sha") != commit:
        raise ValueError(f"{tag} belongs to a different commit.")

    state = command(
        "gh", "api", "--paginate", f"repos/{REPO}/releases?per_page=100", "--jq",
        f'.[] | select(.tag_name == "{tag}") | if .prerelease then "prerelease" '
        'elif .draft then "draft" else "public" end',
    )
    if require_public and state != "public":
        raise ValueError(f"{tag} is no longer a public stable release.")
    release = (tag, "--repo", REPO)
    if not state:
        command("gh", "release", "create", *release, "--title", f"OxwaldIBook {tag}",
                "--draft", "--verify-tag", "--generate-notes")
        state = "draft"
    elif state not in ("draft", "public"):
        raise ValueError(f"{tag} already has a conflicting release.")

    existing = set(command("gh", "release", "view", *release,
                           "--json", "assets", "--jq", ".assets[].name").splitlines())
    if existing.difference(ASSETS):
        raise ValueError(f"Existing {tag} has an unexpected release asset.")
    with tempfile.TemporaryDirectory(prefix="oxwaldibook-release-") as temporary:
        checked = Path(temporary)
        for asset in ASSETS:
            if asset in existing:
                command("gh", "release", "download", *release,
                        "--pattern", asset, "--dir", temporary)
                if not same_file(dist / asset, checked / asset):
                    raise ValueError(f"Existing {tag} asset {asset} differs. Preserve the existing release.")
            elif state == "public":
                raise ValueError(f"Public {tag} is missing {asset}. Preserve the existing release.")

        if state == "draft":
            missing = [str(dist / asset) for asset in ASSETS if asset not in existing]
            if missing:
                command("gh", "release", "upload", *release, *missing)
            command("gh", "release", "edit", *release, "--draft=false", "--latest")

        for asset in (APK, SIGNATURE):
            public = checked / ("public-" + asset)
            command("curl", "--silent", "--show-error", "--fail", "--location",
                    "--proto", "=https", "--proto-redir", "=https", "--retry", "3",
                    "--max-time", "300", "--output", str(public), release_url(version, asset))
            if not same_file(dist / asset, public):
                raise ValueError(f"Public {tag} asset {asset} differs from the signed bundle.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    commands.add_parser("version")
    verify = commands.add_parser("verify-apk")
    verify.add_argument("apk", type=Path)
    verify.add_argument("version")
    verify.add_argument("build")
    upload = commands.add_parser("publish")
    upload.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        if args.operation == "verify-apk":
            verify_apk(args.apk, args.version, args.build)
        elif args.operation == "version":
            print(*configuration())
        else:
            publish(args.directory.resolve(), *configuration())
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
