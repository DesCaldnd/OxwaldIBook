import base64
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from tools import owner_publish


class OwnerReleaseAuthorizationTests(unittest.TestCase):
    def test_only_the_expected_issuer_device_approval_is_disclosed(self):
        grant = {
            "verification_uri_complete": "https://oxwald.ru/pass/device?user_code=ABCD-EFGH",
            "user_code": "ABCD-EFGH",
            "device_code": "fixture-device-secret",
            "interval": 5,
            "expires_in": 600,
        }
        self.assertEqual(owner_publish.verify_device_grant(grant), grant["verification_uri_complete"])
        grant["verification_uri_complete"] = grant["verification_uri_complete"].replace(
            "oxwald.ru", "oxwald.ru.example.test",
        )
        with self.assertRaises(ValueError):
            owner_publish.verify_device_grant(grant)

    @patch("tools.owner_publish.time.time", return_value=100)
    def test_requires_fresh_oxwaldibook_audience(self, _clock):
        def encoded_token(audience, expiry):
            payload = json.dumps({"iss": owner_publish.ISSUER, "aud": audience, "exp": expiry})
            encoded = base64.urlsafe_b64encode(payload.encode()).decode().rstrip("=")
            return {"access_token": "fixture." + encoded + ".signature"}

        valid = encoded_token("oxwald.ibook", 500)
        self.assertEqual(owner_publish.authorized_token(valid), valid["access_token"])
        for invalid in (encoded_token("oxwald-pass", 500), encoded_token("oxwald.ibook", 120)):
            with self.assertRaises(ValueError):
                owner_publish.authorized_token(invalid)

    @patch("tools.owner_publish.subprocess.run")
    @patch("tools.owner_publish.github.dart_executable", return_value="dart")
    def test_passes_the_bearer_only_to_the_registry_stdin(self, _dart, runner):
        owner_publish.run_registry("publish", Path("dist"), "1.2.1", "4", "fixture-bearer")
        options = runner.call_args.kwargs
        self.assertEqual(options["input"], "fixture-bearer\n")
        self.assertNotIn("fixture-bearer", runner.call_args.args[0])
        self.assertNotIn("env", options)
