import io
import json
from pathlib import Path
import tempfile
import unittest
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit

from tools import publish_automated_release as release
from tools import publish_github_release as github


SOURCE = "1" * 40
OLDER = "2" * 40


class Response(io.BytesIO):
    def __init__(self, status, content=b""):
        super().__init__(content)
        self.status = status


class AutomatedReleaseTest(unittest.TestCase):
    def test_release_plan(self):
        baseline = ("1.2.1", "4")
        self.assertEqual(release.plan(SOURCE, "1.2.2", "5", baseline, "", SOURCE), "package")
        self.assertEqual(release.plan(SOURCE, "1.2.1", "4", baseline, "", SOURCE), "skip")
        self.assertEqual(release.plan(SOURCE, "1.2.1", "4", None, OLDER, SOURCE), "skip")
        self.assertEqual(release.plan(SOURCE, "1.2.2", "5", baseline, SOURCE, OLDER), "existing")
        with self.assertRaisesRegex(ValueError, "increase the Android"):
            release.plan(SOURCE, "1.2.2", "4", baseline, "", SOURCE)
        with self.assertRaisesRegex(ValueError, "increase the stable"):
            release.plan(SOURCE, "1.2.0", "5", baseline, "", SOURCE)
        with self.assertRaisesRegex(ValueError, "current reviewed main"):
            release.plan(SOURCE, "1.2.2", "5", baseline, "", OLDER)

    def test_retries_pass_with_fresh_token_and_identical_payload(self):
        requests = []
        pauses = []
        payload = {"sourceSha": SOURCE, "buildNumber": 5}
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL":
                "https://pipelines.actions.githubusercontent.com/idtoken?api-version=2",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }

        def fake_open(request, *, timeout):
            requests.append(request)
            if request.get_method() == "GET":
                current = (len(requests) + 1) // 2
                return Response(200, json.dumps({"value": f"header.payload.token{current}"}).encode())
            if len(requests) == 2:
                raise HTTPError(request.full_url, 503, "not visible", {}, None)
            return Response(200)

        release.register(payload, open_request=fake_open, sleep=pauses.append, env=env)
        self.assertEqual(pauses, [2])
        self.assertEqual(len(requests), 4)
        for index in (0, 2):
            self.assertEqual(parse_qs(urlsplit(requests[index].full_url).query), {
                "api-version": ["2"], "audience": [release.ENDPOINT],
            })
            self.assertEqual(requests[index].get_header("Authorization"), "Bearer request-token")
            self.assertEqual(requests[index + 1].full_url, release.ENDPOINT)
            self.assertEqual(json.loads(requests[index + 1].data), payload)
        self.assertEqual(requests[1].get_header("Authorization"), "Bearer header.payload.token1")
        self.assertEqual(requests[3].get_header("Authorization"), "Bearer header.payload.token2")

    def test_probe_uses_same_audience_and_no_release_metadata(self):
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://pipelines.actions.githubusercontent.com/idtoken",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }
        calls = []

        def fake_open(request, *, timeout):
            calls.append(request)
            if len(calls) == 1:
                return Response(200, b'{"value":"head.payload.signature"}')
            return Response(204)

        release.register({"sourceSha": SOURCE}, probe=True, open_request=fake_open, env=env)
        self.assertEqual(parse_qs(urlsplit(calls[0].full_url).query)["audience"], [release.ENDPOINT])
        self.assertEqual(calls[1].full_url, release.ENDPOINT + "/verify")
        self.assertEqual(json.loads(calls[1].data), {"sourceSha": SOURCE})

    def test_conflict_does_not_retry_or_print_remote_response(self):
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://pipelines.actions.githubusercontent.com/idtoken",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }

        def fake_open(request, *, timeout):
            if request.get_method() == "GET":
                return Response(200, b'{"value":"head.payload.signature"}')
            raise HTTPError(request.full_url, 409, "server details", {}, None)

        with self.assertRaisesRegex(ValueError, "^Release identity request failed with HTTP 409\\.$"):
            release.register({}, open_request=fake_open, sleep=self.fail, env=env)

    def test_github_token_request_is_kept_on_https_and_exact_domain(self):
        for endpoint in (
            "https://actions.githubusercontent.com.evil.example/token",
            "http://pipelines.actions.githubusercontent.com/token",
            "https://user@pipelines.actions.githubusercontent.com/token",
            "https://pipelines.actions.githubusercontent.com:443/token",
            "https://pipelines.actions.githubusercontent.com/token?audience=wrong",
        ):
            with self.subTest(endpoint=endpoint), self.assertRaises(ValueError):
                release.oidc_url(endpoint)
        self.assertIsNone(release.NoRedirect().redirect_request(None, None, 302, "", None, release.ENDPOINT))

    def test_metadata_binds_exact_public_apk_bytes(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary)
            (path / github.APK).write_bytes(b"abc")
            self.assertEqual(release.publication_payload(path, SOURCE, "1.2.2", "5"), {
                "sourceSha": SOURCE,
                "version": "1.2.2",
                "buildNumber": 5,
                "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                "downloadUrl": "https://github.com/DesCaldnd/OxwaldIBook/releases/download/v1.2.2/OxwaldIBook-android.apk",
                "changelog": "",
            })


if __name__ == "__main__":
    unittest.main()
