#!/usr/bin/env python3
"""Tells the testers in TestFlight what the app is and what to try in this build.

  testflight_notes.py BUNDLE_ID BUILD_NUMBER NOTES_FILE

Needs ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID, like scripts/app_store_connect.py, whose calls it uses.
"""
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts"))
from app_store_connect import app_for, call  # noqa: E402

LOCALE = "en-US"
ABOUT = {
    "locale": LOCALE,
    "description": "Practice for the Duolingo English Test: every task of the test with feedback, a mock test, and a likely score that is always unofficial. Interface in English, French and Arabic.",
    "feedbackEmail": "contact@foorsa.ma",
    "marketingUrl": "https://onesixty-prep.vercel.app",
    "privacyPolicyUrl": "https://onesixty-prep.vercel.app/privacy",
}


def written(records):
    return next((r for r in records if r["attributes"]["locale"] == LOCALE), None)


def main(bundle, number, notes_file):
    app = app_for(bundle)
    if app is None:
        print(f"::error::App Store Connect has no app for {bundle}.")
        return 1
    link = {"app": {"data": {"type": "apps", "id": app["id"]}}}
    if written(call("GET", f"/v1/apps/{app['id']}/betaAppLocalizations", {"limit": "50"})["data"]) is None:
        call("POST", "/v1/betaAppLocalizations", body={"data": {"type": "betaAppLocalizations", "attributes": ABOUT, "relationships": link}})
        print("Wrote what the app is.")

    # A new build shows up some minutes after its upload.
    for _ in range(20):
        found = call("GET", "/v1/builds", {"filter[app]": app["id"], "filter[version]": number, "limit": "1"})["data"]
        if found:
            break
        time.sleep(30)
    else:
        print(f"::warning::Build {number} is not visible yet, so it has no notes.")
        return 0
    build = found[0]
    text = pathlib.Path(notes_file).read_text(encoding="utf-8").strip()
    old = written(call("GET", f"/v1/builds/{build['id']}/betaBuildLocalizations", {"limit": "50"})["data"])
    if old:
        call("PATCH", f"/v1/betaBuildLocalizations/{old['id']}", body={"data": {"type": "betaBuildLocalizations", "id": old["id"], "attributes": {"whatsNew": text}}})
    else:
        call("POST", "/v1/betaBuildLocalizations", body={"data": {"type": "betaBuildLocalizations", "attributes": {"locale": LOCALE, "whatsNew": text},
             "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
    print(f"Wrote what to test in build {number}.")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(__doc__)
        sys.exit(2)
    sys.exit(main(*sys.argv[1:]))
