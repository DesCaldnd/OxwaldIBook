import base64
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
import hashlib
import io
from pathlib import Path
import unittest

from tools import oxwaldpass_registration as registration


def shallow_registration():
    return {
        "app_id": "oxwald.ibook",
        "tier": "ECOSYSTEM",
        "name": "OxwaldIBook",
        "redirect_uris": ["oxwald-sso://android", "oxwald-sso://desktop"],
        "allowed_scopes": ["openid", "profile", "email", "pulse:write", "devices:read"],
        "manifest_json": {"app_id": "oxwald.ibook", "desktopEntryId": "owner-preserved", "updated_at": "old"},
    }


class CatalogFixture:
    def __init__(self, existing):
        self.record = existing
        self.writes = []

    def current(self, token):
        return self.record

    def request(self, method, path, *, token=None, body=None, status=200):
        self.writes.append((method, path, body, status))
        self.record = {**body, "manifest_json": {**body["manifest_json"], "updatedAt": "new"}}
        return self.record


class OwnerQrFixture:
    def __init__(self, *, with_access=True):
        self.calls = []
        self.challenge = None
        self.with_access = with_access

    def request(self, method, path, *, token=None, body=None, form=None, status=200):
        self.calls.append((method, path, token, body, form, status))
        if path.endswith("/qr/start"):
            self.challenge = body["challenge"]
            return {
                "id": "921352ff-b921-4d18-80c0-bfd1cc6ae659",
                "expected_number": 37,
                "expires_at": (datetime.now(timezone.utc) + timedelta(minutes=1))
                    .isoformat(timespec="microseconds").replace("+00:00", "123Z"),
                "image_png": base64.b64encode(b"\x89PNG\r\n\x1a\nfixture").decode("ascii"),
            }
        if path.endswith("/qr/poll"):
            verifier = body["verifier"].encode("ascii")
            assert base64.urlsafe_b64encode(hashlib.sha256(verifier).digest()).decode().rstrip("=") == self.challenge
            tokens = {"refresh_token": "fixture-refresh", "session_id": "d58dd388-6b13-43bd-90b2-a02ee2d98c2f"}
            if self.with_access:
                tokens["access_token"] = "fixture-access"
            return {"state": "approved", "tokens": tokens}
        return {"revoked": True}


class RegistrationTest(unittest.TestCase):
    def test_expiry_accepts_go_rfc3339nano_with_trailing_zeros_omitted(self):
        for value, expected in (
            ("2026-12-05T00:00:00Z", 0),
            ("2026-12-05T00:00:00.12Z", 120000),
            ("2026-12-05T00:00:00.12345+00:00", 123450),
            ("2026-12-05T00:00:00.123456789Z", 123456),
        ):
            self.assertEqual(registration._qr_expiry(value).microsecond, expected)

    def test_merge_keeps_existing_oauth_and_writes_only_missing_catalog_fields(self):
        existing = shallow_registration()
        payload = registration.registration_payload(existing)
        self.assertEqual(payload["allowed_scopes"], existing["allowed_scopes"])
        self.assertEqual(payload["redirect_uris"], existing["redirect_uris"])
        self.assertEqual(payload["manifest_json"]["desktopEntryId"], "owner-preserved")
        self.assertNotIn("app_id", payload["manifest_json"])
        self.assertIn("manifest_json.supportedActions", registration.changed_fields(existing, payload))

    def test_check_does_not_write_and_repeating_apply_is_a_no_op(self):
        client = CatalogFixture(shallow_registration())
        with redirect_stdout(io.StringIO()) as output:
            self.assertFalse(registration.synchronize(client, "fake-access", apply=False))
            self.assertEqual(client.writes, [])
            self.assertTrue(registration.synchronize(client, "fake-access", apply=True))
            self.assertTrue(registration.synchronize(client, "fake-access", apply=True))
        self.assertEqual(len(client.writes), 1)
        self.assertEqual(client.writes[0][:2], ("POST", "/api/v1/admin/apps"))
        self.assertNotIn("fake-access", output.getvalue())

    def test_existing_incompatible_tier_or_unknown_oauth_scopes_stops_before_writing(self):
        for field, value in (("tier", "EXTERNAL"), ("allowed_scopes", None)):
            existing = shallow_registration()
            existing[field] = value
            client = CatalogFixture(existing)
            with self.assertRaises(registration.RegistrationError):
                registration.synchronize(client, "fake-access", apply=True)
            self.assertEqual(client.writes, [])

    def test_new_owner_qr_session_is_always_revoked_and_no_secret_is_printed(self):
        client = OwnerQrFixture()
        with redirect_stdout(io.StringIO()) as output:
            with self.assertRaisesRegex(RuntimeError, "test failure"):
                with registration.owner_qr_session(client) as access:
                    self.assertEqual(access, "fixture-access")
                    raise RuntimeError("test failure")
        self.assertEqual(client.calls[-1][:3], (
            "DELETE", "/api/v1/sessions/d58dd388-6b13-43bd-90b2-a02ee2d98c2f", "fixture-access",
        ))
        links = [line.removeprefix("Pass QR: ") for line in output.getvalue().splitlines() if line.startswith("Pass QR: ")]
        self.assertEqual(len(links), 1)
        self.assertFalse(Path(links[0]).exists())
        self.assertIn("Matching number: 37", output.getvalue())
        self.assertNotIn("fixture-access", output.getvalue())
        self.assertNotIn("fixture-refresh", output.getvalue())

    def test_partial_qr_response_revokes_refresh_without_a_bearer(self):
        client = OwnerQrFixture(with_access=False)
        with redirect_stdout(io.StringIO()):
            with self.assertRaises(registration.RegistrationError):
                with registration.owner_qr_session(client):
                    self.fail("An incomplete session must not reach catalog operations")
        self.assertEqual(client.calls[-1][:3], ("POST", "/revoke", None))
        self.assertEqual(client.calls[-1][4]["token"], "fixture-refresh")
