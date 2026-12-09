import base64
import json
import os
import sys
import time
import urllib.error
import urllib.request

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = "com.bl4ko.pocketshell"
EXTERNAL_GROUP = "friends"
WHATS_NEW = "Latest changes from main."
SUBMITTED = {"WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}
build_version = sys.argv[1]


def token():
    key_id = os.environ["ASC_KEY_ID"]
    issuer = os.environ["ASC_ISSUER_ID"]
    path = os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{key_id}.p8")
    with open(path, "rb") as fh:
        key = serialization.load_pem_private_key(fh.read(), password=None)

    def b64(raw):
        return base64.urlsafe_b64encode(raw).rstrip(b"=")

    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signing_input = b64(json.dumps(header).encode()) + b"." + b64(json.dumps(payload).encode())
    der = key.sign(signing_input, ec.ECDSA(hashes.SHA256()))
    r, s = utils.decode_dss_signature(der)
    raw_sig = r.to_bytes(32, "big") + s.to_bytes(32, "big")
    return (signing_input + b"." + b64(raw_sig)).decode()


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method)
    req.add_header("Authorization", f"Bearer {token()}")
    if body is not None:
        req.add_header("Content-Type", "application/json")
        req.data = json.dumps(body).encode()
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as err:
        print(f"{method} {path}: HTTP {err.code}: {err.read().decode(errors='replace')}", file=sys.stderr)
        raise
    return json.loads(raw) if raw else None


def external_state(build_id):
    return call("GET", f"/builds/{build_id}/buildBetaDetail")["data"]["attributes"]["externalBuildState"]


apps = call("GET", f"/apps?filter[bundleId]={BUNDLE_ID}")["data"]
app_id = apps[0]["id"]

cleared = set()
for attempt in range(60):
    builds = call(
        "GET",
        f"/builds?filter[app]={app_id}&filter[version]={build_version}"
        "&fields[builds]=version,processingState,usesNonExemptEncryption",
    )["data"]
    for b in builds:
        if b["id"] in cleared or b["attributes"]["usesNonExemptEncryption"] is not None:
            cleared.add(b["id"])
            continue
        call(
            "PATCH",
            f"/builds/{b['id']}",
            {
                "data": {
                    "type": "builds",
                    "id": b["id"],
                    "attributes": {"usesNonExemptEncryption": False},
                }
            },
        )
        cleared.add(b["id"])
        print(f"export compliance cleared: build {build_version} ({b['id']})")
    if len(cleared) >= 2:
        break
    time.sleep(20)
else:
    sys.exit(f"gave up waiting: {len(cleared)}/2 builds of {build_version} visible")

for attempt in range(90):
    states = {i: call("GET", f"/builds/{i}?fields[builds]=processingState")["data"]["attributes"]["processingState"] for i in cleared}
    if set(states.values()) == {"VALID"}:
        break
    if {"FAILED", "INVALID"} & set(states.values()):
        sys.exit(f"build {build_version} processing failed: {states}")
    time.sleep(20)
else:
    sys.exit(f"gave up waiting for build {build_version} processing: {states}")

group = call("GET", f"/betaGroups?filter[app]={app_id}&filter[name]={EXTERNAL_GROUP}")["data"][0]["id"]
call("POST", f"/betaGroups/{group}/relationships/builds", {"data": [{"type": "builds", "id": i} for i in cleared]})
for i in cleared:
    if external_state(i) != "READY_FOR_BETA_SUBMISSION":
        continue
    locs = call("GET", f"/builds/{i}/betaBuildLocalizations")["data"]
    if locs:
        call("PATCH", f"/betaBuildLocalizations/{locs[0]['id']}", {"data": {"type": "betaBuildLocalizations", "id": locs[0]["id"], "attributes": {"whatsNew": WHATS_NEW}}})
    else:
        call("POST", "/betaBuildLocalizations", {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": WHATS_NEW}, "relationships": {"build": {"data": {"type": "builds", "id": i}}}}})
    try:
        call("POST", "/betaAppReviewSubmissions", {"data": {"type": "betaAppReviewSubmissions", "relationships": {"build": {"data": {"type": "builds", "id": i}}}}})
    except urllib.error.HTTPError as err:
        state = external_state(i) if err.code == 422 else None
        if state not in SUBMITTED:
            sys.exit(f"beta review submission of build {build_version} ({i}) failed: HTTP {err.code}, state {state}")
        print(f"build {build_version} ({i}) already submitted to beta review: {state}")
        continue
    print(f"submitted build {build_version} ({i}) to {EXTERNAL_GROUP} beta review")
