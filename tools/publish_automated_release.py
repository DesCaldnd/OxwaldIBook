#!/usr/bin/env python3
"""Publish the reviewed workflow revision and register it using GitHub Actions OIDC."""

import argparse
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

from tools import publish_github_release as github


PASS_HOST = "oxwald.ru"
ENDPOINT = f"https://{PASS_HOST}/pass/releases/oxwald.ibook"
PASS_PUBLIC_DNS = f"https://dns.google/resolve?name={PASS_HOST}&type=A"
REVISION = re.compile(r"[0-9a-f]{40}")
RETRY_DELAYS = (0, 2, 5, 10)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def version_at(ref):
    return github.configuration(github.command("git", "show", f"{ref}:pubspec.yaml"), minimum_build=1)


def checkout_revision():
    revision = os.environ.get("GITHUB_SHA", "")
    if not REVISION.fullmatch(revision) or github.command("git", "rev-parse", "HEAD") != revision:
        raise ValueError("The checked-out release source must match this GitHub Actions run.")
    return revision


def public_tag_revision(version):
    endpoint = f"repos/{github.REPO}/releases"
    published_tag = github.command(
        "gh", "api", "--paginate", endpoint + "?per_page=100", "--jq",
        f'.[] | select(.tag_name == "v{version}" and (.draft or .prerelease | not)) | .tag_name',
    )
    if not published_tag:
        return ""
    return github.command("gh", "api", f"repos/{github.REPO}/commits/tags/v{version}", "--jq", ".sha")


def latest_published_version():
    tags = github.command(
        "gh", "api", "--paginate", f"repos/{github.REPO}/releases?per_page=100", "--jq",
        ".[] | select((.draft or .prerelease) | not) | .tag_name",
    )
    versions = [
        tuple(map(int, tag[1:].split(".")))
        for tag in tags.splitlines() if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag)
    ]
    if not versions:
        return None
    tag = "v" + ".".join(map(str, max(versions)))
    return version_at(tag)


def plan(revision, version, build, previous, published, remote_main):
    if published:
        return "existing" if published == revision else "skip"
    if previous:
        previous_version, previous_build = previous
        if (version, build) == previous:
            return "skip"
        if tuple(map(int, version.split("."))) <= tuple(map(int, previous_version.split("."))):
            raise ValueError("A new release must increase the stable version.")
        if int(build) <= int(previous_build):
            raise ValueError("A new release must increase the Android build number.")
    if remote_main != revision:
        raise ValueError("Only current reviewed main can start a new release.")
    return "package"


def previous_for_push(event_path):
    event = json.loads(Path(event_path).read_text(encoding="utf-8"))
    before = event.get("before", "")
    if not REVISION.fullmatch(before) or before == "0" * 40:
        raise ValueError("The previous reviewed main revision is missing.")
    return version_at(before)


def oidc_url(raw):
    parsed = urllib.parse.urlsplit(raw)
    if (
        parsed.scheme != "https"
        or not parsed.hostname
        or not parsed.hostname.endswith(".actions.githubusercontent.com")
        or parsed.netloc != parsed.hostname
        or parsed.fragment
    ):
        raise ValueError("GitHub Actions supplied an invalid OIDC endpoint.")
    fields = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
    if any(key == "audience" for key, _ in fields):
        raise ValueError("The OIDC endpoint already specifies an audience.")
    fields.append(("audience", ENDPOINT))
    return urllib.parse.urlunsplit(parsed._replace(query=urllib.parse.urlencode(fields)))


def get_token(open_request, env):
    token_endpoint = oidc_url(env.get("ACTIONS_ID_TOKEN_REQUEST_URL", ""))
    request_token = env.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN", "")
    if not request_token:
        raise ValueError("GitHub Actions OIDC is unavailable for this job.")
    request = urllib.request.Request(token_endpoint, headers={"Authorization": "Bearer " + request_token})
    with open_request(request, timeout=30) as response:
        data = response.read(32_769)
    if len(data) > 32_768:
        raise ValueError("GitHub Actions returned an oversized OIDC response.")
    try:
        token = json.loads(data)["value"]
    except (ValueError, KeyError, TypeError):
        raise ValueError("GitHub Actions returned an invalid OIDC response.") from None
    if not isinstance(token, str) or not re.fullmatch(r"[\w-]+\.[\w-]+\.[\w-]+", token, re.ASCII):
        raise ValueError("GitHub Actions returned an invalid OIDC token.")
    return token


def public_pass_ipv4(open_request):
    with open_request(urllib.request.Request(PASS_PUBLIC_DNS), timeout=12) as response:
        body = response.read(32_769)
    if len(body) > 32_768:
        raise ValueError("The public DNS response is too large.")
    try:
        result = json.loads(body)
        if result["Status"] != 0:
            raise urllib.error.URLError("Public DNS temporarily unavailable.")
        values = [
            ipaddress.IPv4Address(record["data"]) for record in result["Answer"]
            if record["type"] == 1 and record["name"].lower() == PASS_HOST + "."
            and isinstance(record["data"], str)
        ]
    except (AttributeError, KeyError, TypeError, ValueError):
        raise ValueError("Invalid public DNS response for OxwaldPass.") from None
    if not values or any(not ip.is_global or ip.is_multicast or ip.is_reserved for ip in values):
        raise ValueError("OxwaldPass public DNS did not yield a public IPv4 route.")
    return str(values[0])


def pass_request(endpoint, body, token, address):
    if endpoint not in (ENDPOINT, ENDPOINT + "/verify"):
        raise ValueError("Unexpected OxwaldPass HTTPS endpoint.")
    # ARC's local DNS can select a LAN address. Pin only this connection to
    # the public address while curl still verifies TLS for oxwald.ru.
    result = subprocess.run(
        [
            "curl", "--disable", "--silent", "--show-error", "--noproxy", "*",
            "--proto", "=https", "--connect-timeout", "8", "--max-time", "35",
            "--resolve", f"{PASS_HOST}:443:{address}",
            "--header", "@-", "--header", "Content-Type: application/json",
            "--data-raw", body.decode("ascii"), "--output", os.devnull,
            "--write-out", "%{http_code}", endpoint,
        ],
        input="Authorization: Bearer " + token + "\n",
        capture_output=True, encoding="utf-8", timeout=40, check=False,
    )
    if result.returncode in (5, 6, 7, 28, 52, 55, 56):
        raise urllib.error.URLError("OxwaldPass public HTTPS temporarily unavailable.")
    if result.returncode or not re.fullmatch(r"[1-5][0-9]{2}", result.stdout):
        raise ValueError("OxwaldPass public HTTPS verification failed.")
    return int(result.stdout)


def register(payload, *, probe=False, open_request=None, send=pass_request, sleep=time.sleep, env=os.environ):
    if open_request is None:
        open_request = urllib.request.build_opener(NoRedirect()).open
    endpoint = ENDPOINT + "/verify" if probe else ENDPOINT
    expected_status = 204 if probe else 200
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    for delay in RETRY_DELAYS:
        if delay:
            sleep(delay)
        try:
            address = public_pass_ipv4(open_request)
            token = get_token(open_request, env)
            status = send(endpoint, body, token, address)
            if status == expected_status:
                return
            if status not in (429, 503):
                raise ValueError(f"Release identity request failed with HTTP {status}.")
        except urllib.error.HTTPError as error:
            status = error.code
            error.close()
            if status not in (429, 503):
                raise ValueError(f"Release identity request failed with HTTP {status}.") from None
        except (urllib.error.URLError, TimeoutError, subprocess.TimeoutExpired):
            pass
    raise ValueError("Release identity request temporarily unavailable after multiple attempts.")


def existing_artifact(dist, revision, version):
    if public_tag_revision(version) != revision:
        raise ValueError("Only a published release from this exact revision can be recovered.")
    dist.mkdir(parents=True, exist_ok=False)
    for asset in github.ASSETS:
        github.command("gh", "release", "download", "v" + version, "--repo", github.REPO,
                       "--dir", str(dist), "--pattern", asset)
    (dist / "SOURCE_COMMIT").write_text(revision + "\n", encoding="ascii")


def publication_payload(dist, revision, version, build):
    checksum = hashlib.sha256()
    with (dist / github.APK).open("rb") as apk:
        while chunk := apk.read(1024 * 1024):
            checksum.update(chunk)
    return {
        "sourceSha": revision,
        "version": version,
        "buildNumber": int(build),
        "sha256": checksum.hexdigest(),
        "downloadUrl": github.release_url(version),
        "changelog": "",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("plan", "probe", "publish", "existing"))
    parser.add_argument("--dist", type=Path)
    parser.add_argument("--expected-revision")
    args = parser.parse_args()
    try:
        revision = checkout_revision()
        if args.expected_revision and args.expected_revision != revision:
            raise ValueError("Manual release revision must be the current workflow run revision.")
        if args.operation == "probe":
            register({"sourceSha": revision}, probe=True)
            print("OxwaldPass accepted the protected workflow identity.")
            return 0
        version, build = github.configuration()
        if args.operation == "plan":
            previous = previous_for_push(os.environ["GITHUB_EVENT_PATH"]) if os.environ.get(
                "GITHUB_EVENT_NAME"
            ) == "push" else None
            published = public_tag_revision(version)
            remote_main = github.command("gh", "api", f"repos/{github.REPO}/commits/main", "--jq", ".sha")
            mode = plan(revision, version, build, previous, published, remote_main)
            if mode == "package":
                mode = plan(revision, version, build, latest_published_version(), published, remote_main)
            print(mode)
        else:
            if args.dist is None:
                raise ValueError("A release bundle destination is required.")
            if args.operation == "existing":
                existing_artifact(args.dist, revision, version)
            github.publish(args.dist, version, build, require_public=args.operation == "existing")
            register(publication_payload(args.dist, revision, version, build))
            print(f"GitHub and OxwaldPass verified release {version}+{build}.")
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
