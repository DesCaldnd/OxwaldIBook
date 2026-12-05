#!/usr/bin/env python3
"""Check or register only OxwaldIBook in the OxwaldPass owner catalog."""

import argparse
import base64
from contextlib import contextmanager
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


_ISSUER = "https://oxwald.ru/pass"
_CATALOG = "/api/v1/admin/apps"
_APP_ID = "oxwald.ibook"
_TIER = "ECOSYSTEM"
_MANIFEST = Path(__file__).resolve().parents[1] / "ecosystem" / "app-manifest.json"
_DEFAULT_REDIRECTS = ["oxwald-sso://android"]
_DEFAULT_SCOPES = ["openid", "profile", "email"]
_READ_LIMIT = 4 * 1024 * 1024
_COMPARISON_FIELDS = ("app_id", "name", "tier", "accent_hex", "redirect_uris", "allowed_scopes")


class RegistrationError(Exception):
    pass


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, file, status, message, headers, new_url):
        return None


def _object(value):
    if not isinstance(value, dict):
        raise RegistrationError("OxwaldPass returned unexpected JSON.")
    return value


class PassAdmin:
    def __init__(self):
        self._opener = urllib.request.build_opener(_NoRedirect)

    def request(self, method, path, *, token=None, body=None, form=None, status=200):
        headers = {"Accept": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        if form is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            data = urllib.parse.urlencode(form).encode("ascii")
        request = urllib.request.Request(_ISSUER + path, method=method, data=data, headers=headers)
        try:
            with self._opener.open(request, timeout=15) as response:
                if response.status != status:
                    raise RegistrationError(f"Unexpected OxwaldPass status HTTP {response.status}.")
                if path == "/revoke":
                    return {}
                raw = response.read(_READ_LIMIT + 1)
        except urllib.error.HTTPError as error:
            if error.code == 401:
                raise RegistrationError("OxwaldPass requires an active first-party owner session (HTTP 401).") from None
            if error.code == 403:
                raise RegistrationError("OxwaldPass restricted this operation to the owner (HTTP 403).") from None
            raise RegistrationError(f"OxwaldPass returned HTTP {error.code}.") from None
        except (urllib.error.URLError, OSError):
            raise RegistrationError("OxwaldPass is unavailable.") from None
        if len(raw) > _READ_LIMIT:
            raise RegistrationError("OxwaldPass response exceeds the expected size.")
        try:
            return _object(json.loads(raw))
        except (UnicodeError, ValueError):
            raise RegistrationError("OxwaldPass returned invalid JSON.") from None

    def current(self, token):
        rows = self.request("GET", _CATALOG, token=token).get("apps")
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            raise RegistrationError("OxwaldPass returned an invalid application list.")
        matches = [row for row in rows if row.get("app_id") == _APP_ID]
        if len(matches) > 1:
            raise RegistrationError("OxwaldPass returned duplicate OxwaldIBook entries.")
        return matches[0] if matches else None


def _oauth_field(existing, name):
    values = existing.get(name)
    if not isinstance(values, list) or not all(isinstance(value, str) for value in values):
        raise RegistrationError(f"Cannot preserve the live OxwaldIBook {name} field.")
    return values.copy()


def _catalog_manifest(existing):
    value = existing.get("manifest_json") if existing is not None else None
    result = {} if value is None else _object(value).copy()
    # The catalog assigns this value on every server upsert.
    result.pop("updatedAt", None)
    result.pop("updated_at", None)
    return result


def registration_payload(existing=None):
    manifest = _object(json.loads(_MANIFEST.read_text(encoding="utf-8")))
    if manifest.get("appId") != _APP_ID or manifest.get("tier") != "APP_TIER_ECOSYSTEM":
        raise RegistrationError("The source manifest must describe the ecosystem app oxwald.ibook.")
    if existing is not None and (existing.get("app_id") != _APP_ID or existing.get("tier") != _TIER):
        raise RegistrationError("The existing registry entry is not the expected ecosystem app.")

    merged = _catalog_manifest(existing)
    for field in manifest:
        alias = re.sub(r"[A-Z]", lambda match: "_" + match[0].lower(), field)
        if alias != field:
            merged.pop(alias, None)
    merged.update(manifest)
    return {
        "app_id": _APP_ID,
        "name": manifest["name"],
        "tier": _TIER,
        "accent_hex": manifest["accentHex"],
        "redirect_uris": _DEFAULT_REDIRECTS.copy() if existing is None else _oauth_field(existing, "redirect_uris"),
        "allowed_scopes": _DEFAULT_SCOPES.copy() if existing is None else _oauth_field(existing, "allowed_scopes"),
        "manifest_json": merged,
    }


def changed_fields(existing, desired):
    if existing is None:
        return ["registration"]
    changes = [field for field in _COMPARISON_FIELDS if existing.get(field) != desired[field]]
    current_manifest = _catalog_manifest(existing)
    changes.extend(
        f"manifest_json.{field}" for field, value in desired["manifest_json"].items()
        if current_manifest.get(field) != value
    )
    return changes


def synchronize(client, token, *, apply):
    existing = client.current(token)
    desired = registration_payload(existing)
    changes = changed_fields(existing, desired)
    if not changes:
        print(f"{_APP_ID}: catalog already matches; no write performed.")
        return True
    print(f"{_APP_ID}: catalog changes: {', '.join(changes)}.", flush=True)
    if existing is not None:
        print(f"Existing OAuth settings preserved: {len(desired['allowed_scopes'])} scopes, "
              f"{len(desired['redirect_uris'])} redirect URIs.", flush=True)
    if not apply:
        return False
    saved = client.request("POST", _CATALOG, token=token, body=desired, status=201)
    if saved.get("app_id") != _APP_ID:
        raise RegistrationError("The catalog returned an unexpected app ID.")
    readback = client.current(token)
    remaining = changed_fields(readback, desired)
    if remaining:
        raise RegistrationError(f"Catalog readback differs: {', '.join(remaining)}.")
    print(f"{_APP_ID}: registered and verified by reading the live catalog.")
    return True


def _uuid(value):
    if not isinstance(value, str):
        raise RegistrationError("OxwaldPass returned an invalid authentication reference.")
    try:
        return str(uuid.UUID(value))
    except ValueError:
        raise RegistrationError("OxwaldPass returned an invalid authentication reference.") from None


def _close_qr_session(client, tokens):
    access = tokens.get("access_token")
    session_id = tokens.get("session_id")
    refresh = tokens.get("refresh_token")
    if isinstance(access, str) and access and session_id is not None:
        try:
            response = client.request("DELETE", f"/api/v1/sessions/{_uuid(session_id)}", token=access)
            if response.get("revoked") is True:
                return
        except RegistrationError:
            pass
    if isinstance(refresh, str) and refresh:
        client.request("POST", "/revoke", form={"token": refresh, "token_type_hint": "refresh_token"})
        return
    raise RegistrationError("The new OxwaldPass session could not be revoked normally.")


def _present_qr(session, folder):
    number = session.get("expected_number")
    if type(number) is not int or not 1 <= number <= 999:
        raise RegistrationError("OxwaldPass returned an invalid matching number.")
    try:
        image = base64.b64decode(session.get("image_png", ""), validate=True)
    except (ValueError, TypeError):
        raise RegistrationError("OxwaldPass returned an invalid QR image.") from None
    if len(image) > 512 * 1024 or not image.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RegistrationError("OxwaldPass returned an invalid QR image.")
    qr_image = Path(folder) / "oxwaldpass-owner-qr.png"
    qr_image.write_bytes(image)
    print(f"Pass QR: {qr_image}", flush=True)
    print(f"Matching number: {number}", flush=True)


def _qr_expiry(value):
    # Go uses RFC3339Nano with optional trailing zeros. Normalize to the
    # six-digit fractional precision understood by Python 3.10.
    try:
        timestamp = re.sub(
            r"\.(\d+)(?=[+-]|Z$)", lambda match: "." + match[1][:6].ljust(6, "0"), value,
        )
        expiry = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
        if expiry.tzinfo is None:
            raise ValueError
    except (TypeError, ValueError):
        raise RegistrationError("OxwaldPass returned an invalid QR expiry.") from None
    return expiry


@contextmanager
def owner_qr_session(client):
    verifier = secrets.token_urlsafe(32)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest()).decode("ascii").rstrip("=")
    session = client.request("POST", "/api/v1/auth/qr/start", body={
        "device_name": "OxwaldIBook catalog registration",
        "challenge": challenge,
        "render_qr": True,
    }, status=201)
    qr_id = _uuid(session.get("id"))
    expiry = _qr_expiry(session.get("expires_at"))
    tokens = None
    try:
        with tempfile.TemporaryDirectory(prefix="oxwaldpass-owner-qr-") as temporary:
            _present_qr(session, temporary)
            del session
            while datetime.now(timezone.utc) < expiry:
                response = client.request("POST", "/api/v1/auth/qr/poll", body={"id": qr_id, "verifier": verifier})
                state = response.get("state")
                if state == "approved":
                    tokens = _object(response.get("tokens"))
                    break
                if state != "pending":
                    raise RegistrationError("The OxwaldPass QR sign-in was not approved.")
                time.sleep(2)
        if tokens is None:
            raise RegistrationError("The OxwaldPass QR sign-in expired.")
        access = tokens.get("access_token")
        if not isinstance(access, str) or not access:
            raise RegistrationError("OxwaldPass did not return an owner access session.")
        yield access
    finally:
        if tokens is not None:
            _close_qr_session(client, tokens)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--apply", action="store_true", help="Apply and verify catalog changes.")
    modes.add_argument("--check", action="store_true", help="Read and compare the live catalog without writing it.")
    parser.add_argument("--qr", action="store_true", help="Use a one-time Pass owner QR sign-in instead of an existing token.")
    args = parser.parse_args()
    if args.qr and not (args.apply or args.check):
        parser.error("--qr requires --check or --apply")
    try:
        if not (args.apply or args.check):
            print(json.dumps(registration_payload(), indent=2, ensure_ascii=True))
            return
        client = PassAdmin()
        if args.qr:
            with owner_qr_session(client) as token:
                matching = synchronize(client, token, apply=args.apply)
        else:
            token = os.environ.get("OXWALD_PASS_OWNER_TOKEN")
            if not token:
                raise RegistrationError("Provide a trusted owner session via OXWALD_PASS_OWNER_TOKEN or --qr.")
            matching = synchronize(client, token, apply=args.apply)
        if not matching:
            parser.exit(1)
    except RegistrationError as error:
        parser.exit(2, f"{error}\n")


if __name__ == "__main__":
    main()
