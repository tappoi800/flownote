"""App Store Connect API helper for the TestFlight workflow.

Usage:
    python scripts/ci/testflight_api.py bundle  # register the bundle ID (App ID) if missing
    python scripts/ci/testflight_api.py check   # fail if the app record does not exist
    python scripts/ci/testflight_api.py group   # make sure an internal TestFlight group exists
                                                # and that the team's admin users are in it

Credentials are read from environment variables only (never from files in the repo):
    ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID, BUNDLE_ID

This script must never print secrets or e-mail addresses, because the Actions log of a
public repository is public. Error output is limited to HTTP status codes and Apple error codes.
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com"
GROUP_NAME = "Internal"
ADMIN_ROLES = {"ACCOUNT_HOLDER", "ADMIN"}


def _token() -> str:
    with open(os.environ["ASC_KEY_PATH"], "r", encoding="utf-8") as f:
        key = f.read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        key,
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


def call(method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        API + path,
        method=method,
        data=data,
        headers={"Authorization": "Bearer " + _token(), "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            raw, status = res.read(), res.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    return status, (json.loads(raw) if raw else {})


def fail(message: str, status: int, payload: dict) -> None:
    # Only status and Apple's generic error codes/titles. Never the "detail" field.
    errors = [f"{e.get('code')}: {e.get('title')}" for e in payload.get("errors", [])]
    print(f"::error::{message} (HTTP {status}) {errors}")
    sys.exit(1)


def find_app_id() -> str:
    bundle_id = os.environ["BUNDLE_ID"]
    status, payload = call("GET", "/v1/apps?filter[bundleId]=" + urllib.parse.quote(bundle_id) + "&limit=1")
    if status != 200:
        fail("Could not list apps. Check the API key role (needs Admin) and the Key/Issuer IDs", status, payload)
    apps = payload.get("data", [])
    if not apps:
        print(
            "::error::No app record found in App Store Connect for the bundle ID. "
            "Create it under Apps > + > New App first."
        )
        sys.exit(1)
    return apps[0]["id"]


def ensure_bundle_id() -> None:
    """Register the explicit App ID (bundle ID) in the developer account if it is missing."""
    bundle_id = os.environ["BUNDLE_ID"]
    status, payload = call("GET", "/v1/bundleIds?filter[identifier]=" + urllib.parse.quote(bundle_id) + "&limit=200")
    if status != 200:
        fail("Could not list bundle IDs", status, payload)
    if any(b.get("attributes", {}).get("identifier") == bundle_id for b in payload.get("data", [])):
        print("OK: bundle ID already registered")
        return
    status, payload = call(
        "POST",
        "/v1/bundleIds",
        {
            "data": {
                "type": "bundleIds",
                "attributes": {"identifier": bundle_id, "name": os.environ.get("APP_NAME", "App"), "platform": "IOS"},
            }
        },
    )
    if status not in (200, 201):
        fail("Could not register the bundle ID", status, payload)
    print("OK: bundle ID registered")


def ensure_group(app_id: str) -> str:
    status, payload = call("GET", f"/v1/apps/{app_id}/betaGroups?limit=200")
    if status != 200:
        fail("Could not list beta groups", status, payload)
    for g in payload.get("data", []):
        attrs = g.get("attributes", {})
        if attrs.get("name") == GROUP_NAME and attrs.get("isInternalGroup"):
            return g["id"]
    status, payload = call(
        "POST",
        "/v1/betaGroups",
        {
            "data": {
                "type": "betaGroups",
                "attributes": {"name": GROUP_NAME, "isInternalGroup": True, "hasAccessToAllBuilds": True},
                "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
            }
        },
    )
    if status not in (200, 201):
        fail("Could not create the internal beta group", status, payload)
    return payload["data"]["id"]


def admin_users() -> list[dict]:
    status, payload = call("GET", "/v1/users?limit=200")
    if status != 200:
        fail("Could not list users", status, payload)
    users = payload.get("data", [])
    admins = [u for u in users if ADMIN_ROLES & set(u.get("attributes", {}).get("roles", []))]
    return admins or users


def add_tester(group_id: str, user: dict) -> None:
    attrs = user["attributes"]
    email = attrs["username"]
    # Keep the address out of the public log even if something prints it by accident.
    print(f"::add-mask::{email}")
    status, payload = call(
        "POST",
        "/v1/betaTesters",
        {
            "data": {
                "type": "betaTesters",
                "attributes": {
                    "email": email,
                    "firstName": attrs.get("firstName") or "Owner",
                    "lastName": attrs.get("lastName") or "Owner",
                },
                "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group_id}]}},
            }
        },
    )
    if status in (200, 201):
        return
    if status != 409:
        fail("Could not add a beta tester", status, payload)
    # The tester already exists: look it up and attach it to the group.
    status, payload = call("GET", "/v1/betaTesters?filter[email]=" + urllib.parse.quote(email) + "&limit=1")
    if status != 200 or not payload.get("data"):
        fail("Could not look up the existing beta tester", status, payload)
    tester_id = payload["data"][0]["id"]
    status, payload = call(
        "POST",
        f"/v1/betaGroups/{group_id}/relationships/betaTesters",
        {"data": [{"type": "betaTesters", "id": tester_id}]},
    )
    if status not in (200, 201, 204, 409):
        fail("Could not attach the beta tester to the group", status, payload)


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("bundle", "check", "group"):
        print("usage: testflight_api.py bundle|check|group")
        sys.exit(2)
    if mode == "bundle":
        ensure_bundle_id()
        return
    app_id = find_app_id()
    if mode == "check":
        print("OK: app record found in App Store Connect")
        return
    group_id = ensure_group(app_id)
    users = admin_users()
    for user in users:
        add_tester(group_id, user)
    print(f"OK: internal group ready, {len(users)} tester(s) ensured")


if __name__ == "__main__":
    main()
