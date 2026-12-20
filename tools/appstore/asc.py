#!/usr/bin/env python3
"""Small App Store Connect API helper for Tern.

Credentials come from the environment, never from the repo:
  ASC_KEY_ID      e.g. 67HCV8T545
  ASC_ISSUER_ID   the Issuer ID from Users and Access > Integrations
  ASC_KEY_PATH    optional; defaults to ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8

Commands:
  asc.py status                       app, builds and versions
  asc.py screenshots <folder>         upload a screenshots folder (see the zip README)
      Sub-folders are matched to display types by their pixel size. A set that
      already has screenshots is left alone unless --replace is given.
"""
import hashlib, json, os, ssl, sys, time, urllib.error, urllib.request
from pathlib import Path

import jwt  # PyJWT

# python.org builds of Python ship without CA certificates; fall back to macOS's bundle
# (verification stays on).
if not os.environ.get("SSL_CERT_FILE") and not ssl.create_default_context().get_ca_certs() \
        and os.path.exists("/etc/ssl/cert.pem"):
    _ctx = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    urllib.request.install_opener(urllib.request.build_opener(urllib.request.HTTPSHandler(context=_ctx)))

BUNDLE_ID = "uk.nettek.Tern"
API = "https://api.appstoreconnect.apple.com"

# Pixel size -> App Store Connect screenshot display type
SIZE_TO_TYPE = {
    (1206, 2622): "APP_IPHONE_61", (1179, 2556): "APP_IPHONE_61",     # 6.3" / 6.1" Dynamic Island
    (1320, 2868): "APP_IPHONE_67", (1290, 2796): "APP_IPHONE_67",     # 6.9" / 6.7"
    (2064, 2752): "APP_IPAD_PRO_3GEN_129", (2048, 2732): "APP_IPAD_PRO_3GEN_129",  # 13"
}


def token():
    kid = os.environ["ASC_KEY_ID"]
    path = os.environ.get("ASC_KEY_PATH") or os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{kid}.p8")
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      Path(path).read_text(), algorithm="ES256", headers={"kid": kid, "typ": "JWT"})


def call(method, path, body=None):
    req = urllib.request.Request(path if path.startswith("http") else API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {path} -> HTTP {e.code}\n{e.read().decode()[:1500]}")


def app_id():
    apps = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")["data"]
    if not apps:
        sys.exit(f"No app record for {BUNDLE_ID}")
    return apps[0]["id"], apps[0]["attributes"]["name"]


def status():
    aid, name = app_id()
    print(f"App: {name} ({BUNDLE_ID}) id={aid}")
    for b in call("GET", f"/v1/builds?filter[app]={aid}&sort=-uploadedDate&limit=10")["data"]:
        a = b["attributes"]
        print(f"  build {a['version']}: {a['processingState']}, uploaded {a['uploadedDate']}, "
              f"encryption answered: {a.get('usesNonExemptEncryption') is not None}, expired: {a['expired']}")
    for v in call("GET", f"/v1/apps/{aid}/appStoreVersions?filter[platform]=IOS")["data"]:
        a = v["attributes"]
        print(f"  App Store version {a['versionString']}: {a['appStoreState']}")


def png_size(p):
    with open(p, "rb") as f:
        head = f.read(24)
    return int.from_bytes(head[16:20], "big"), int.from_bytes(head[20:24], "big")


def screenshots(folder, replace=False):
    aid, _ = app_id()
    versions = call("GET", f"/v1/apps/{aid}/appStoreVersions?filter[platform]=IOS")["data"]
    editable = [v for v in versions if v["attributes"]["appStoreState"] in
                ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED")]
    if not editable:
        sys.exit("No editable App Store version found")
    vid = editable[0]["id"]
    locs = call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]
    for loc in locs:
        lid, locale = loc["id"], loc["attributes"]["locale"]
        print(f"Localisation {locale}")
        sets = {s["attributes"]["screenshotDisplayType"]: s["id"]
                for s in call("GET", f"/v1/appStoreVersionLocalizations/{lid}/appScreenshotSets")["data"]}
        for sub in sorted(Path(folder).iterdir()):
            files = sorted(sub.glob("*.png")) if sub.is_dir() else []
            if not files:
                continue
            kinds = {SIZE_TO_TYPE.get(png_size(f)) for f in files}
            if len(kinds) != 1 or None in kinds:
                print(f"  skip {sub.name}: no API display type for these sizes (upload in App Store Connect)")
                continue
            kind = kinds.pop()
            sid = sets.get(kind)
            if sid is None:
                sid = call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": kind},
                    "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": lid}}}}})["data"]["id"]
            existing = call("GET", f"/v1/appScreenshotSets/{sid}/appScreenshots")["data"]
            if existing and not replace:
                print(f"  {kind}: already has {len(existing)} screenshot(s), left alone")
                continue
            for e in existing:
                call("DELETE", f"/v1/appScreenshots/{e['id']}")
            for f in files:
                data = f.read_bytes()
                shot = call("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots",
                    "attributes": {"fileName": f.name, "fileSize": len(data)},
                    "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": sid}}}}})["data"]
                for op in shot["attributes"]["uploadOperations"]:
                    part = data[op["offset"]:op["offset"] + op["length"]]
                    req = urllib.request.Request(op["url"], data=part, method=op["method"],
                                                 headers={h["name"]: h["value"] for h in op["requestHeaders"]})
                    urllib.request.urlopen(req).read()
                call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"],
                    "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
                print(f"  {kind}: uploaded {f.name}")
    # Wait for Apple to finish processing so problems show up here
    for _ in range(20):
        states = []
        for loc in locs:
            for s in call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]:
                for sh in call("GET", f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"]:
                    d = sh["attributes"].get("assetDeliveryState") or {}
                    states.append((sh["attributes"]["fileName"], d.get("state"), d.get("errors")))
        pending = [s for s in states if s[1] not in ("COMPLETE", "FAILED")]
        if not pending:
            break
        time.sleep(6)
    for name, state, errors in states:
        print(f"  {state:10} {name}" + (f"  {errors}" if errors else ""))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    if cmd == "status":
        status()
    elif cmd == "screenshots" and len(sys.argv) > 2:
        screenshots(sys.argv[2], replace="--replace" in sys.argv)
    else:
        print(__doc__)
