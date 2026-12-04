#!/usr/bin/env python3
"""Prepare or apply registration of OxwaldIBook in the OxwaldPass catalog."""

import argparse
import json
import os
from pathlib import Path
import urllib.error
import urllib.request


_ENDPOINT = "https://oxwald.ru/pass/api/v1/admin/apps"
_MANIFEST = Path(__file__).resolve().parents[1] / "ecosystem" / "app-manifest.json"


def registration_payload():
    manifest = json.loads(_MANIFEST.read_text(encoding="utf-8"))
    return {
        "app_id": manifest["appId"],
        "name": manifest["name"],
        "tier": "ECOSYSTEM",
        "accent_hex": manifest["accentHex"],
        "redirect_uris": ["oxwald-sso://android"],
        "allowed_scopes": ["openid", "profile", "email"],
        "manifest_json": manifest,
    }


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, file, status, message, headers, new_url):
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Update the live Pass catalog.")
    args = parser.parse_args()
    payload = registration_payload()
    if not args.apply:
        print(json.dumps(payload, indent=2, ensure_ascii=True))
        return
    token = os.environ.get("OXWALD_PASS_OWNER_TOKEN")
    if not token:
        parser.exit(2, "OXWALD_PASS_OWNER_TOKEN is required for --apply.\n")
    request = urllib.request.Request(
        _ENDPOINT,
        method="POST",
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.build_opener(_NoRedirect).open(request, timeout=15) as response:
            if response.status != 201:
                parser.exit(1, f"Unexpected response status {response.status}.\n")
            saved = json.load(response)
            if saved.get("app_id") != payload["app_id"]:
                parser.exit(1, "The catalog returned an unexpected app ID.\n")
    except urllib.error.HTTPError as error:
        parser.exit(1, f"OxwaldPass rejected the registration (HTTP {error.code}).\n")
    except urllib.error.URLError:
        parser.exit(1, "OxwaldPass is unreachable.\n")
    print(f"Registered {payload['app_id']}.")


if __name__ == "__main__":
    main()
