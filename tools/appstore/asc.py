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
  asc.py metadata <file.json>         store text, URLs, categories and copyright (docs/appstore-metadata.json)
  asc.py place <type> <group> <files...> [--replace]
      Uploads to the Asset Library and places the files, in order, on the editable version.
      type:  APP_SCREENSHOT, APP_PREVIEW, PRODUCT_PAGE_HEADER_ASSET, APP_STORE_SEARCH_RESULTS_ASSET
      group: IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE (6.9"), IPAD_13_PROFILE, IPHONE_DUO_PROFILE,
             DEFAULT_PROFILE (header and search results)
  asc.py placements                   lists what is placed on the editable version
  asc.py listing <file.json>          App Review details, age rating, content rights, free price, availability

Set ASC_BUNDLE_ID to work on another app (default uk.nettek.Tern).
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

BUNDLE_ID = os.environ.get("ASC_BUNDLE_ID", "uk.nettek.Tern")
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


# ---------------------------------------------------------------- metadata
def editable_version(aid):
    versions = call("GET", f"/v1/apps/{aid}/appStoreVersions?filter[platform]=IOS")["data"]
    for v in versions:
        if v["attributes"]["appStoreState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
                                                "METADATA_REJECTED"):
            return v
    sys.exit("No editable App Store version found")


def metadata(path):
    """Applies a JSON file of store text, URLs, categories and copyright to the editable version."""
    m = json.loads(Path(path).read_text())
    aid, name = app_id()
    v = editable_version(aid)
    vid = v["id"]
    print(f"{name} {v['attributes']['versionString']}")
    if "copyright" in m:
        call("PATCH", f"/v1/appStoreVersions/{vid}", {"data": {"type": "appStoreVersions", "id": vid,
             "attributes": {"copyright": m["copyright"]}}})
        print("  copyright")
    if not call("GET", f"/v1/appStoreVersions/{vid}/build").get("data"):
        builds = call("GET", f"/v1/builds?filter[app]={aid}&filter[preReleaseVersion.version]="
                             f"{v['attributes']['versionString']}&filter[processingState]=VALID&sort=-uploadedDate&limit=1")["data"]
        if builds:
            call("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build",
                 {"data": {"type": "builds", "id": builds[0]["id"]}})
            print(f"  build {builds[0]['attributes']['version']} attached")
    keys = ("description", "keywords", "promotionalText", "supportUrl", "marketingUrl", "whatsNew")
    for loc in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
        attrs = {k: m[k] for k in keys if k in m}
        call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}",
             {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": attrs}})
        print(f"  {loc['attributes']['locale']}: {', '.join(attrs)}")
    infos = call("GET", f"/v1/apps/{aid}/appInfos")["data"]
    info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), infos[0])
    rel = {}
    for k in ("primaryCategory", "secondaryCategory"):
        if k in m:
            rel[k] = {"data": {"type": "appCategories", "id": m[k]}}
    if rel:
        call("PATCH", f"/v1/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": rel}})
        print(f"  categories: {', '.join(m[k] for k in rel)}")
    for loc in call("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations")["data"]:
        attrs = {k: m[k] for k in ("name", "subtitle", "privacyPolicyUrl") if k in m}
        call("PATCH", f"/v1/appInfoLocalizations/{loc['id']}",
             {"data": {"type": "appInfoLocalizations", "id": loc["id"], "attributes": attrs}})
        print(f"  {loc['attributes']['locale']}: {', '.join(attrs)}")


# ---------------------------------------------------------------- Asset Library placements
def upload_library_asset(lib_id, f, category):
    """Uploads an image or video to the app's Asset Library; returns (kind, id)."""
    f = Path(f)
    data = f.read_bytes()
    kind = "appAssetLibraryVideos" if f.suffix.lower() in (".mp4", ".mov", ".m4v") else "appAssetLibraryImages"
    res = call("POST", f"/v1/{kind}", {"data": {"type": kind,
        "attributes": {"category": category, "fileName": f.name, "fileSize": len(data), "referenceName": f.stem},
        "relationships": {"assetLibrary": {"data": {"type": "appAssetLibraries", "id": lib_id}}}}})["data"]
    for op in res["attributes"].get("uploadOperations") or []:
        part = data[op["offset"]:op["offset"] + op["length"]]
        req = urllib.request.Request(op["url"], data=part, method=op["method"],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req).read()
    call("PATCH", f"/v1/{kind}/{res['id']}", {"data": {"type": kind, "id": res["id"], "attributes": {"uploaded": True}}})
    return kind, res["id"]


def place(placement_type, group, files, replace=False):
    """Uploads files to the Asset Library and places them, in order, on every localization of the
    editable version. placement_type: APP_SCREENSHOT, APP_PREVIEW, PRODUCT_PAGE_HEADER_ASSET,
    APP_STORE_SEARCH_RESULTS_ASSET. group: e.g. IPHONE_DUO_PROFILE, IPAD_13_PROFILE, DEFAULT_PROFILE."""
    aid, name = app_id()
    vid = editable_version(aid)["id"]
    lib = call("GET", f"/v1/apps/{aid}/assetLibrary")["data"]["id"]
    category = "CREATIVE_ASSETS" if placement_type in ("PRODUCT_PAGE_HEADER_ASSET", "APP_STORE_SEARCH_RESULTS_ASSET") \
        else "APP_SCREENSHOTS_AND_PREVIEWS"
    assets = [upload_library_asset(lib, f, category) for f in files]
    print(f"{name}: uploaded {len(assets)} file(s) to the Asset Library")
    for loc in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
        lid = loc["id"]
        existing = [p for p in call("GET", f"/v1/appStoreVersionLocalizations/{lid}/placements?limit=200")["data"]
                    if p["attributes"].get("placementType") == placement_type
                    and p["attributes"].get("placementGroup") == group]
        if existing and not replace:
            print(f"  {loc['attributes']['locale']} {placement_type}/{group}: already has {len(existing)}, left alone")
            continue
        for p in existing:
            call("DELETE", f"/v1/appAssetLibraryPlacements/{p['id']}")
        for kind, asset_id in assets:
            rel_key = "video" if kind == "appAssetLibraryVideos" else "image"
            call("POST", "/v1/appAssetLibraryPlacements", {"data": {"type": "appAssetLibraryPlacements",
                "attributes": {"placementType": placement_type, "placementGroup": group},
                "relationships": {rel_key: {"data": {"type": kind, "id": asset_id}},
                                  "appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": lid}}}}})
        print(f"  {loc['attributes']['locale']} {placement_type}/{group}: placed {len(assets)}")


def placements():
    """Lists what is placed on the editable version, with each placement's state."""
    aid, name = app_id()
    vid = editable_version(aid)["id"]
    for loc in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
        print(f"{name} {loc['attributes']['locale']}")
        for p in call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/placements?limit=200")["data"]:
            a = p["attributes"]
            print(f"  {a.get('placementType'):32} {a.get('placementGroup'):38} {a.get('state')}"
                  + (f"  {a.get('stateDetails')}" if a.get("stateDetails") else ""))


# ---------------------------------------------------------------- listing: review, age rating, price, availability
AGE_NONE = {k: "NONE" for k in (
    "alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
    "medicalOrTreatmentInformation", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity",
    "sexualContentOrNudity", "horrorOrFearThemes", "matureOrSuggestiveThemes", "violenceCartoonOrFantasy",
    "violenceRealisticProlongedGraphicOrSadistic", "violenceRealistic")}
AGE_NONE.update({k: False for k in (
    "advertising", "datingAndRelationships", "gambling", "healthOrWellnessTopics", "lootBox", "messagingAndChat",
    "parentalControls", "ageAssurance", "sharedLocation", "socialMedia", "socialMediaAgeRestricted",
    "unrestrictedWebAccess", "userGeneratedContent")})


def all_pages(path):
    out = []
    while path:
        r = call("GET", path)
        out += r["data"]
        path = r.get("links", {}).get("next")
    return out


def listing(path):
    """Applies docs/appstore-listing.json: App Review details, age rating ("none" = no to everything),
    content rights, a free price, and availability (all territories except excludeTerritories)."""
    m = json.loads(Path(path).read_text())
    aid, name = app_id()
    v = editable_version(aid)
    print(f"{name} {v['attributes']['versionString']}")
    if "review" in m:
        attrs = m["review"]
        cur = call("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail").get("data")
        if cur:
            call("PATCH", f"/v1/appStoreReviewDetails/{cur['id']}", {"data": {"type": "appStoreReviewDetails",
                 "id": cur["id"], "attributes": attrs}})
        else:
            call("POST", "/v1/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": attrs,
                 "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
        print("  App Review details")
    if m.get("ageRating"):
        attrs = dict(AGE_NONE) if m["ageRating"] == "none" else m["ageRating"]
        infos = call("GET", f"/v1/apps/{aid}/appInfos")["data"]
        info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), infos[0])
        decl = call("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration")["data"]
        call("PATCH", f"/v1/ageRatingDeclarations/{decl['id']}", {"data": {"type": "ageRatingDeclarations",
             "id": decl["id"], "attributes": attrs}})
        print("  age rating")
    if "contentRights" in m:
        call("PATCH", f"/v1/apps/{aid}", {"data": {"type": "apps", "id": aid,
             "attributes": {"contentRightsDeclaration": m["contentRights"]}}})
        print(f"  content rights: {m['contentRights']}")
    if m.get("free"):
        has = None
        try:
            has = call("GET", f"/v1/apps/{aid}/appPriceSchedule?include=manualPrices").get("included")
        except SystemExit:
            pass
        if not has:
            free = next(p for p in all_pages(f"/v1/apps/{aid}/appPricePoints?filter[territory]=USA&limit=200")
                        if float(p["attributes"]["customerPrice"]) == 0)
            call("POST", "/v1/appPriceSchedules", {"data": {"type": "appPriceSchedules", "relationships": {
                "app": {"data": {"type": "apps", "id": aid}},
                "baseTerritory": {"data": {"type": "territories", "id": "USA"}},
                "manualPrices": {"data": [{"type": "appPrices", "id": "${free}"}]}}},
                "included": [{"type": "appPrices", "id": "${free}", "attributes": {"startDate": None},
                              "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}]})
            print("  price: free")
        else:
            print("  price: already set, left alone")
    if "excludeTerritories" in m:
        excl = set(m["excludeTerritories"])
        terrs = [t["id"] for t in all_pages("/v1/territories?limit=200")]
        try:
            call("GET", f"/v1/apps/{aid}/appAvailabilityV2")
            print("  availability: already set, change it in App Store Connect")
        except SystemExit:
            inc = [{"type": "territoryAvailabilities", "id": f"${{{t}}}", "attributes": {"available": t not in excl},
                    "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for t in terrs]
            call("POST", "/v2/appAvailabilities", {"data": {"type": "appAvailabilities",
                "attributes": {"availableInNewTerritories": m.get("availableInNewTerritories", True)},
                "relationships": {"app": {"data": {"type": "apps", "id": aid}},
                                  "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": i["id"]} for i in inc]}}},
                "included": inc})
            print(f"  availability: {len(terrs) - len(excl & set(terrs))} of {len(terrs)} territories"
                  + (f" (not {', '.join(sorted(excl))})" if excl else ""))


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    replace = "--replace" in sys.argv
    cmd = args[0] if args else "status"
    if cmd == "status":
        status()
    elif cmd == "screenshots" and len(args) > 1:
        screenshots(args[1], replace=replace)
    elif cmd == "metadata" and len(args) > 1:
        metadata(args[1])
    elif cmd == "place" and len(args) > 3:
        place(args[1], args[2], args[3:], replace=replace)
    elif cmd == "listing" and len(args) > 1:
        listing(args[1])
    elif cmd == "placements":
        placements()
    else:
        print(__doc__)
