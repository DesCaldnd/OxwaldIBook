#!/usr/bin/env python3
"""Publish an approved IBook release with the owner's local GitHub CLI."""

import argparse
import base64
import binascii
import json
from pathlib import Path
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from tools import publish_github_release as github


ISSUER = "https://oxwald.ru/pass"
CLIENT_ID = "oxwald.ibook"
DEVICE_GRANT = "urn:ietf:params:oauth:grant-type:device_code"


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class DeviceAuthorization:
    def __init__(self):
        self.opener = build_opener(_NoRedirect)

    def post(self, endpoint, data):
        request = Request(
            ISSUER + endpoint,
            data=urlencode(data).encode("ascii"),
            headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
            method="POST",
        )
        try:
            try:
                response = self.opener.open(request, timeout=15)
            except HTTPError as error:
                if endpoint != "/token" or error.code != 400:
                    error.close()
                    raise ValueError(f"OxwaldPass device authorization returned HTTP {error.code}.") from None
                response = error
            with response:
                if endpoint == "/revoke":
                    return {}
                raw = response.read(64 * 1024 + 1)
        except (URLError, OSError):
            raise ValueError("Could not reach OxwaldPass device authorization.") from None
        if len(raw) > 64 * 1024:
            raise ValueError("Unexpected OxwaldPass device response size.")
        try:
            result = json.loads(raw)
            if isinstance(result, dict):
                return result
        except (ValueError, UnicodeError):
            pass
        raise ValueError("OxwaldPass returned unrecognized device data.")

    def acquire(self):
        grant = self.post("/device/authorize", {
            "client_id": CLIENT_ID, "scope": "openid profile email",
        })
        uri = verify_device_grant(grant)
        print(f"Approve the OxwaldIBook release under your owner account: {uri}", flush=True)
        interval = grant["interval"]
        deadline = time.monotonic() + grant["expires_in"]
        while time.monotonic() + interval < deadline:
            time.sleep(interval)
            tokens = self.post("/token", {
                "grant_type": DEVICE_GRANT, "client_id": CLIENT_ID,
                "device_code": grant["device_code"],
            })
            if "access_token" in tokens:
                return tokens
            error = tokens.get("error")
            if error == "slow_down":
                interval += 5
            elif error != "authorization_pending":
                break
        raise ValueError("The owner did not approve the OxwaldIBook release authorization.")

    def revoke(self, tokens):
        token = tokens.get("refresh_token")
        if isinstance(token, str) and token:
            self.post("/revoke", {"token": token, "token_type_hint": "refresh_token"})


def verify_device_grant(grant):
    uri = grant.get("verification_uri_complete")
    code = grant.get("user_code")
    interval = grant.get("interval")
    duration = grant.get("expires_in")
    if not isinstance(uri, str) or not isinstance(code, str):
        raise ValueError("OxwaldPass did not return valid owner approval details.")
    parsed = urlsplit(uri)
    if (
        parsed.scheme != "https" or parsed.netloc != "oxwald.ru"
        or parsed.path != "/pass/device" or parsed.fragment
        or parse_qs(parsed.query) != {"user_code": [code]}
        or not _valid_device_code(code)
        or not isinstance(grant.get("device_code"), str) or not grant["device_code"]
        or type(interval) is not int or not 1 <= interval <= 120
        or type(duration) is not int or not interval < duration <= 1800
    ):
        raise ValueError("OxwaldPass did not return valid owner approval details.")
    return uri


def _valid_device_code(code):
    return 4 <= len(code) <= 16 and code.isascii() and code.replace("-", "").isalnum()


def authorized_token(tokens):
    token = tokens.get("access_token")
    try:
        header, payload, signature = token.split(".")
        if header and signature:
            claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
            if (
                isinstance(claims, dict) and claims.get("iss") == ISSUER
                and claims.get("aud") == CLIENT_ID
                and type(claims.get("exp")) is int and claims["exp"] > time.time() + 60
            ):
                return token
    except (AttributeError, ValueError, UnicodeError, binascii.Error):
        pass
    raise ValueError("Expected a fresh access token for the OxwaldIBook owner device authorization.")


def run_registry(stage, dist, version, build, token):
    # The token is passed to the registry subprocess only. GitHub never receives it.
    subprocess.run([
        github.dart_executable(), "run", "tools/release.dart", stage,
        str(dist), version, build, github.release_url(version), "--token-stdin",
    ], check=True, input=token + "\n", text=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="verified private ARC artifact directory")
    args = parser.parse_args()
    try:
        dist = args.directory.resolve()
        version, build = github.configuration()
        github.verify_artifact(dist, version, build)
        if github.command("gh", "api", "user", "--jq", ".login") != "DesCaldnd":
            raise ValueError("Authenticate the local GitHub CLI as the repository owner.")
        authorization = DeviceAuthorization()
        tokens = authorization.acquire()
        try:
            token = authorized_token(tokens)
            run_registry("preflight", dist, version, build, token)
            github.publish(dist, version, build)
            run_registry("publish", dist, version, build, token)
        finally:
            try:
                authorization.revoke(tokens)
            except ValueError:
                print("Could not revoke the temporary OxwaldIBook publishing session.", file=sys.stderr)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
