import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from tools import publish_automated_release as release
from tools import publish_github_release as github


SOURCE = "1" * 40
OLDER = "2" * 40
PUBLIC = "93.184.216.34"


class Response(io.BytesIO):
    def __init__(self, status, content=b""):
        super().__init__(content)
        self.status = status


def dns_response(*addresses):
    return Response(200, json.dumps({
        "Status": 0,
        "Answer": [{"name": "oxwald.ru.", "type": 1, "data": address} for address in addresses],
    }).encode())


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
        posts = []
        pauses = []
        payload = {"sourceSha": SOURCE, "buildNumber": 5}
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL":
                "https://pipelines.actions.githubusercontent.com/idtoken?api-version=2",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }

        def fake_open(request, *, timeout):
            if request.full_url == release.PASS_PUBLIC_DNS:
                return dns_response(PUBLIC)
            requests.append(request)
            return Response(200, json.dumps({"value": f"header.payload.token{len(requests)}"}).encode())

        def fake_send(endpoint, body, token, address):
            posts.append((endpoint, json.loads(body), token, address))
            return 503 if len(posts) == 1 else 200

        release.register(payload, open_request=fake_open, send=fake_send, sleep=pauses.append, env=env)
        self.assertEqual(pauses, [2])
        self.assertEqual(len(requests), 2)
        for request in requests:
            self.assertEqual(parse_qs(urlsplit(request.full_url).query), {
                "api-version": ["2"], "audience": [release.ENDPOINT],
            })
            self.assertEqual(request.get_header("Authorization"), "Bearer request-token")
        self.assertEqual(posts, [
            (release.ENDPOINT, payload, "header.payload.token1", PUBLIC),
            (release.ENDPOINT, payload, "header.payload.token2", PUBLIC),
        ])

    def test_probe_uses_same_audience_and_no_release_metadata(self):
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://pipelines.actions.githubusercontent.com/idtoken",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }
        calls = []
        posts = []

        def fake_open(request, *, timeout):
            if request.full_url == release.PASS_PUBLIC_DNS:
                return dns_response(PUBLIC)
            calls.append(request)
            return Response(200, b'{"value":"head.payload.signature"}')

        def fake_send(endpoint, body, token, address):
            posts.append((endpoint, json.loads(body), token, address))
            return 204

        release.register({"sourceSha": SOURCE}, probe=True, open_request=fake_open, send=fake_send, env=env)
        self.assertEqual(parse_qs(urlsplit(calls[0].full_url).query)["audience"], [release.ENDPOINT])
        self.assertEqual(posts, [(release.ENDPOINT + "/verify", {"sourceSha": SOURCE},
                                  "head.payload.signature", PUBLIC)])

    def test_conflict_and_redirect_do_not_retry_or_disclose_the_response(self):
        env = {
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://pipelines.actions.githubusercontent.com/idtoken",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
        }

        def fake_open(request, *, timeout):
            if request.full_url == release.PASS_PUBLIC_DNS:
                return dns_response(PUBLIC)
            return Response(200, b'{"value":"head.payload.signature"}')

        for status in (302, 409):
            with self.subTest(status=status), self.assertRaisesRegex(
                ValueError, rf"^Release identity request failed with HTTP {status}[.]$",
            ):
                release.register({}, open_request=fake_open, send=lambda *_: status, sleep=self.fail, env=env)

    def test_dns_rejects_private_reserved_and_invalid_answers_before_token_request(self):
        for address, expected in (
            ("192.168.10.1", "public IPv4"),
            ("127.0.0.1", "public IPv4"),
            ("224.0.0.1", "public IPv4"),
            ("2001:4860:4860::8888", "Invalid public DNS"),
            ("wrong", "Invalid public DNS"),
        ):
            with self.subTest(address=address), self.assertRaisesRegex(ValueError, expected):
                def fake_open(request, *, timeout):
                    self.assertEqual(request.full_url, release.PASS_PUBLIC_DNS)
                    self.assertFalse(request.has_header("Authorization"))
                    return dns_response(PUBLIC, address)

                release.register({}, open_request=fake_open, send=self.fail, sleep=self.fail)
        with self.assertRaisesRegex(ValueError, "Invalid public DNS"):
            release.public_pass_ipv4(lambda *_args, **_kw: Response(200, b"wrong response"))

    def test_curl_preserves_tls_host_pins_address_and_keeps_token_only_in_stdin(self):
        token = "head.payload.signature"
        with patch("tools.publish_automated_release.subprocess.run") as run:
            run.return_value = subprocess.CompletedProcess([], 0, stdout="302", stderr="")
            self.assertEqual(release.pass_request(release.ENDPOINT, b"{}", token, PUBLIC), 302)
            args = run.call_args.args[0]
            self.assertEqual(args[-1], release.ENDPOINT)
            self.assertIn(f"oxwald.ru:443:{PUBLIC}", args)
            self.assertNotIn("--insecure", args)
            self.assertNotIn("--location", args)
            self.assertNotIn(token, " ".join(args))
            self.assertEqual(run.call_args.kwargs["input"], f"Authorization: Bearer {token}\n")
        with self.assertRaisesRegex(ValueError, "Unexpected OxwaldPass HTTPS"):
            release.pass_request("https://example.com/", b"{}", token, PUBLIC)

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
