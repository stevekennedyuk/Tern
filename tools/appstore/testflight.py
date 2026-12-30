#!/usr/bin/env python3
"""Hands a just-uploaded build to TestFlight testers.

  testflight.py <build-number> <what-to-test.txt> [group name, default Ext]

Waits until App Store Connect has processed the build, answers the encryption question
(standard encryption only, as declared to ANSSI), sets What to Test (en-GB), adds the build
to the external group and submits it for beta review. Internal testers get it on processing.
Credentials come from the environment, as for asc.py. Never submits for App Store review.
"""
import sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from asc import call, app_id  # noqa: E402


def find_build(aid, number):
    for b in call("GET", f"/v1/builds?filter[app]={aid}&filter[version]={number}&limit=5")["data"]:
        return b
    return None


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    number, notes = sys.argv[1], Path(sys.argv[2]).read_text().strip()
    group_name = sys.argv[3] if len(sys.argv) > 3 else "Ext"
    aid, name = app_id()

    deadline = time.time() + 90 * 60
    while True:
        b = find_build(aid, number)
        state = b["attributes"]["processingState"] if b else "NOT YET LISTED"
        print(f"{time.strftime('%H:%M')} {name} build {number}: {state}", flush=True)
        if state == "VALID":
            break
        if state in ("FAILED", "INVALID"):
            sys.exit("Processing failed; see App Store Connect.")
        if time.time() > deadline:
            sys.exit("Still not processed after 90 minutes.")
        time.sleep(60)
    bid = b["id"]

    if b["attributes"].get("usesNonExemptEncryption") is None:
        call("PATCH", f"/v1/builds/{bid}", {"data": {"type": "builds", "id": bid,
                                                    "attributes": {"usesNonExemptEncryption": False}}})
        print("Encryption question answered (standard encryption only).")

    locs = call("GET", f"/v1/builds/{bid}/betaBuildLocalizations")["data"]
    gb = next((l for l in locs if l["attributes"]["locale"] == "en-GB"), None)
    if gb:
        call("PATCH", f"/v1/betaBuildLocalizations/{gb['id']}", {"data": {
            "type": "betaBuildLocalizations", "id": gb["id"], "attributes": {"whatsNew": notes}}})
    else:
        call("POST", "/v1/betaBuildLocalizations", {"data": {
            "type": "betaBuildLocalizations", "attributes": {"locale": "en-GB", "whatsNew": notes},
            "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
    print("What to Test set.")

    groups = call("GET", f"/v1/apps/{aid}/betaGroups")["data"]
    group = next((g for g in groups if g["attributes"]["name"] == group_name), None)
    if not group:
        sys.exit(f"No beta group called {group_name}: " + ", ".join(g["attributes"]["name"] for g in groups))
    call("POST", f"/v1/betaGroups/{group['id']}/relationships/builds",
         {"data": [{"type": "builds", "id": bid}]})
    print(f"Added to {group_name}.")

    subs = call("GET", f"/v1/betaAppReviewSubmissions?filter[build]={bid}")["data"]
    if not subs:
        call("POST", "/v1/betaAppReviewSubmissions", {"data": {
            "type": "betaAppReviewSubmissions",
            "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
        print("Submitted for beta review.")
    else:
        print(f"Beta review: {subs[0]['attributes'].get('betaReviewState')}")


if __name__ == "__main__":
    main()
