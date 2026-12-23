#!/usr/bin/env python3
"""The App Store listing of the public app, Foorsa: Study in China, written from the repository
(public-app/store/app-store) through the App Store Connect API, with the team key the TestFlight
workflow uses. public-app-listing.yml runs it.

  state   what App Store Connect holds for the app: texts by language, pictures, categories, age
          rating, build. Reads only.
  fill    writes the name, subtitle, privacy policy, description, keywords, promotional text,
          support page and pictures in each language, the categories, the copyright, the notes and
          the contact for App Review, and puts the newest valid build on the version.
  submit  sends the version as it stands to App Review, once the newest build, the notes for it and
          the demo member's user name are on it. Writes nothing else.

fill never submits anything for review, never touches a version that is in review or on sale, and
changes only what differs, so it can be asked for again. It leaves to a person, in App Store Connect:
the demo member's sign-in, App Privacy, the age rating, price and countries.
It prints no key, no contact detail and no demo account.
"""
import hashlib
import os
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_store_listing as asc  # noqa: E402

BUNDLE_ID = "ma.foorsa.studyinchina"
FOORSA_STUDENT = "ma.foorsa.foorsaStudent"
STORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "public-app", "store", "app-store")
LOCALES = ("en-US", "fr-FR", "ar-SA")
PRIVACY = "https://student.foorsa.ma/privacy-policy.html"
SUPPORT = "https://student.foorsa.ma/support"
CATEGORIES = (("primaryCategory", "EDUCATION"), ("secondaryCategory", "TRAVEL"))
# Apple's names of the two iPhone displays the pictures are made for.
DISPLAYS = {"6.9": "APP_IPHONE_67", "6.3": "APP_IPHONE_61"}
CONTACT = ("contactFirstName", "contactLastName", "contactPhone", "contactEmail")
# What App Store Connect takes, in characters.
LIMITS = {"name": 30, "subtitle": 30, "keywords": 100, "promotional-text": 170, "description": 4000}


def read(*parts) -> str:
    with open(os.path.join(STORE, *parts), encoding="utf-8") as f:
        return f.read().strip()


def texts(locale: str) -> dict:
    return {name: read(locale, f"{name}.txt") for name in LIMITS}


def pictures(locale: str, display: str) -> list:
    folder = os.path.join(STORE, "screenshots", locale, display)
    return [os.path.join(folder, name) for name in sorted(os.listdir(folder)) if name.endswith((".jpg", ".png"))]


def problems() -> list:
    """What in the repository App Store Connect would refuse."""
    found = []
    for locale in LOCALES:
        for name, text in texts(locale).items():
            if not 1 <= len(text) <= LIMITS[name]:
                found.append(f"{locale}/{name}.txt is {len(text)} characters; App Store Connect takes 1 to {LIMITS[name]}")
        for display in DISPLAYS:
            count = len(pictures(locale, display))
            if not 1 <= count <= 10:
                found.append(f"screenshots/{locale}/{display} has {count} pictures; App Store Connect takes 1 to 10")
    return found


def app_for(bundle: str):
    found = (asc.get("/v1/apps", {"filter[bundleId]": bundle}) or {}).get("data") or []
    return next((app for app in found if app["attributes"].get("bundleId") == bundle), None)


def editable_info(app_id: str):
    """The app information being prepared (name, subtitle, categories), not the one on sale."""
    infos = asc.pages(f"/v1/apps/{app_id}/appInfos", {"limit": 50})
    return next((info for info in infos if (info["attributes"].get("state") or info["attributes"].get("appStoreState"))
                 in asc.EDITABLE), None)


def differing(have: dict, want: dict) -> dict:
    return {key: value for key, value in want.items() if (have.get(key) or "") != value}


def info_localizations(info_id: str) -> dict:
    found = asc.pages(f"/v1/appInfos/{info_id}/appInfoLocalizations", {"limit": 50})
    return {loc["attributes"]["locale"]: loc for loc in found}


def version_localizations(version_id: str) -> dict:
    return {loc["attributes"]["locale"]: loc for loc in asc.localizations(version_id)}


def put_localization(existing, type_: str, parent: tuple, locale: str, want: dict) -> str:
    """Makes a language's texts, or changes what differs in them. Answers what it did."""
    if existing is None:
        name, parent_type, parent_id = parent
        asc.request("POST", f"/v1/{type_}", body={"data": {
            "type": type_, "attributes": {"locale": locale, **want},
            "relationships": {name: {"data": {"type": parent_type, "id": parent_id}}}}})
        return "made"
    differs = differing(existing["attributes"], want)
    if differs:
        asc.patch(f"/v1/{type_}/{existing['id']}", type_, existing["id"], differs)
    return ", ".join(sorted(differs)) or "as it is"


def send(operation: dict, content: bytes):
    """One part of a picture, to the address Apple gave for it. No token goes with it."""
    part = content[operation["offset"]:operation["offset"] + operation["length"]]
    headers = {h["name"]: h["value"] for h in operation.get("requestHeaders") or []}
    request = urllib.request.Request(operation["url"], data=part, method=operation["method"], headers=headers)
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=120):
                return
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise
            time.sleep(3)


def upload(set_id: str, path: str) -> str:
    with open(path, "rb") as f:
        content = f.read()
    reserved = asc.request("POST", "/v1/appScreenshots", body={"data": {
        "type": "appScreenshots",
        "attributes": {"fileName": os.path.basename(path), "fileSize": len(content)},
        "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}}}})["data"]
    for operation in reserved["attributes"]["uploadOperations"]:
        send(operation, content)
    asc.patch(f"/v1/appScreenshots/{reserved['id']}", "appScreenshots", reserved["id"],
              {"uploaded": True, "sourceFileChecksum": hashlib.md5(content).hexdigest()})
    return reserved["id"]


def checksum(path: str) -> str:
    with open(path, "rb") as f:
        return hashlib.md5(f.read()).hexdigest()


def put_pictures(localization_id: str, locale: str) -> str:
    sets = {s["attributes"]["screenshotDisplayType"]: s for s in
            asc.pages(f"/v1/appStoreVersionLocalizations/{localization_id}/appScreenshotSets", {"limit": 50})}
    said = []
    for display, kind in DISPLAYS.items():
        wanted = pictures(locale, display)
        current = sets.get(kind)
        if current is None:
            current = asc.request("POST", "/v1/appScreenshotSets", body={"data": {
                "type": "appScreenshotSets", "attributes": {"screenshotDisplayType": kind},
                "relationships": {"appStoreVersionLocalization": {
                    "data": {"type": "appStoreVersionLocalizations", "id": localization_id}}}}})["data"]
            held = []
        else:
            held = asc.pages(f"/v1/appScreenshotSets/{current['id']}/appScreenshots", {"limit": 50})
        if [shot["attributes"].get("sourceFileChecksum") for shot in held] == [checksum(path) for path in wanted]:
            said.append(f"{display}: {len(held)} as they are")
            continue
        for shot in held:
            asc.request("DELETE", f"/v1/appScreenshots/{shot['id']}")
        ids = [upload(current["id"], path) for path in wanted]
        asc.request("PATCH", f"/v1/appScreenshotSets/{current['id']}/relationships/appScreenshots",
                    body={"data": [{"type": "appScreenshots", "id": one} for one in ids]})
        said.append(f"{display}: {len(ids)} sent")
    return "; ".join(said)


def categories(info_id: str) -> dict:
    return {name: ((asc.get(f"/v1/appInfos/{info_id}/{name}") or {}).get("data") or {}).get("id") for name, _ in CATEGORIES}


def newest_build(app_id: str):
    """The newest build Apple has finished with, as (id, version, number), or None."""
    builds = asc.get("/v1/builds", {"filter[app]": app_id, "filter[processingState]": "VALID", "filter[expired]": "false",
                                    "sort": "-uploadedDate", "limit": 1, "fields[builds]": "version,uploadedDate"})["data"]
    if not builds:
        return None
    marketing = asc.get(f"/v1/builds/{builds[0]['id']}/preReleaseVersion")["data"]["attributes"]["version"]
    return builds[0]["id"], marketing, builds[0]["attributes"]["version"]


def notes_for(marketing: str, number: str) -> str:
    return read("review-notes.txt").replace("{version}", marketing).replace("{build}", number)


def put_review(version_id: str, marketing: str, number: str, contact: dict):
    """The notes for App Review and who they call. The demo member's sign-in is left as it is."""
    want = {**contact, "notes": notes_for(marketing, number)}
    detail = asc.review_detail(version_id)
    if detail is None:
        asc.request("POST", "/v1/appStoreReviewDetails", body={"data": {
            "type": "appStoreReviewDetails", "attributes": want,
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}}}}})
    else:
        differs = differing(detail["attributes"], want)
        if differs:
            asc.patch(f"/v1/appStoreReviewDetails/{detail['id']}", "appStoreReviewDetails", detail["id"], differs)
    account = (detail or {}).get("attributes") or {}
    signs_in = account.get("demoAccountName") and account.get("demoAccountPassword")
    print(f"  notes for {marketing} ({number}); contact {'set' if all(want.get(c) for c in CONTACT) else 'not complete'}; "
          f"the demo member's sign-in {'is set' if signs_in else 'is still to be typed in App Store Connect'}")


def of_foorsa_student() -> tuple:
    """Who App Review calls, and the copyright line, as Foorsa Student's newest version has them."""
    app = app_for(FOORSA_STUDENT)
    for version in asc.app_versions(app["id"]) if app else []:
        detail = asc.review_detail(version["id"])
        if detail:
            contact = {name: detail["attributes"][name] for name in CONTACT if detail["attributes"].get(name)}
            return contact, version["attributes"].get("copyright")
    return {}, None


def fill() -> int:
    wrong = problems()
    for problem in wrong:
        print(f"::error::{problem}")
    if wrong:
        return 1
    app = app_for(BUNDLE_ID)
    if app is None:
        print(f"::error::App Store Connect has no app for {BUNDLE_ID}.")
        return 1
    versions = asc.app_versions(app["id"])
    version = versions[0] if versions else None
    info = editable_info(app["id"])
    if version is None or asc.state_of(version) not in asc.EDITABLE or info is None:
        print(f"::error::The newest version is {asc.state_of(version) if version else 'missing'}: only one being prepared, "
              "or sent back, is changed. Nothing was changed.")
        return 1
    vid = version["id"]
    contact, copyright_line = of_foorsa_student()

    print("App information")
    for locale in LOCALES:
        words = texts(locale)
        done = put_localization(info_localizations(info["id"]).get(locale), "appInfoLocalizations",
                                ("appInfo", "appInfos", info["id"]), locale,
                                {"name": words["name"], "subtitle": words["subtitle"], "privacyPolicyUrl": PRIVACY})
        print(f"  {locale}: {done}")
    have = categories(info["id"])
    for name, want in CATEGORIES:
        if have[name] != want:
            asc.patch(f"/v1/appInfos/{info['id']}", "appInfos", info["id"], relationships={
                name: {"data": {"type": "appCategories", "id": want}}})
        print(f"  {name}: {want}")

    print(f"Version {version['attributes'].get('versionString')}")
    if copyright_line and version["attributes"].get("copyright") != copyright_line:
        asc.patch(f"/v1/appStoreVersions/{vid}", "appStoreVersions", vid, {"copyright": copyright_line})
    for locale in LOCALES:
        words = texts(locale)
        done = put_localization(version_localizations(vid).get(locale), "appStoreVersionLocalizations",
                                ("appStoreVersion", "appStoreVersions", vid), locale,
                                {"description": words["description"], "keywords": words["keywords"],
                                 "promotionalText": words["promotional-text"], "supportUrl": SUPPORT})
        print(f"  {locale}: {done}")
        print(f"    pictures {put_pictures(version_localizations(vid)[locale]['id'], locale)}")

    print("App Review")
    build = newest_build(app["id"])
    if build is None:
        print("::warning::No build yet: ask for fill again once TestFlight has one, for the build and the notes.")
        return 0
    build_id, marketing, number = build
    if version["attributes"].get("versionString") != marketing:
        asc.patch(f"/v1/appStoreVersions/{vid}", "appStoreVersions", vid, {"versionString": marketing})
        print(f"  the version is called {marketing}, as its build")
    if asc.attached_build(vid) != build_id:
        asc.request("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build", body={"data": {"type": "builds", "id": build_id}})
    print(f"  build {marketing} ({number}) is on the version")
    put_review(vid, marketing, number, contact)
    return 0


def submit() -> int:
    app = app_for(BUNDLE_ID)
    versions = asc.app_versions(app["id"]) if app else []
    version = versions[0] if versions else None
    if version is None or asc.state_of(version) not in asc.EDITABLE:
        print(f"::error::The newest version is {asc.state_of(version) if version else 'missing'}: only one being prepared, "
              "or sent back, is submitted. Nothing was changed.")
        return 1
    vid = version["id"]
    build = newest_build(app["id"])
    detail = (asc.review_detail(vid) or {}).get("attributes") or {}
    lacks = []
    if build is None or asc.attached_build(vid) != build[0]:
        lacks.append("the newest build is not on the version")
    # A person may add a line at the end (that a recording is attached).
    elif not (detail.get("notes") or "").strip().startswith(notes_for(build[1], build[2])):
        lacks.append("the notes for App Review are not those of the newest build")
    if not detail.get("demoAccountName"):
        lacks.append("the demo member's user name is not typed")
    if not all(detail.get(c) for c in CONTACT):
        lacks.append("the contact for App Review is not complete")
    # Apple keeps one open submission: one that holds nothing, or only this version, is taken up.
    still_open = asc.open_submissions(app["id"])
    if any(sub["attributes"].get("state") != "READY_FOR_REVIEW" for sub in still_open):
        lacks.append("a submission is with App Review already")
    items = [item for sub in still_open for item in asc.submission_items(sub["id"])]
    if any(asc.item_version(item) != vid for item in items):
        lacks.append("a submission made in App Store Connect holds something else")
    if lacks:
        for one in lacks:
            print(f"::error::Not submitted: {one}.")
        return 1

    if still_open:
        sub = still_open[0]
    else:
        sub = asc.request("POST", "/v1/reviewSubmissions", body={"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": {"data": {"type": "apps", "id": app["id"]}}}}})["data"]
    if not items:
        asc.request("POST", "/v1/reviewSubmissionItems", body={"data": {
            "type": "reviewSubmissionItems",
            "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                              "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
        time.sleep(10)
    done = asc.patch(f"/v1/reviewSubmissions/{sub['id']}", "reviewSubmissions", sub["id"], {"submitted": True})["data"]
    print(f"Submitted {build[1]} ({build[2]}) for review: {done['attributes'].get('state')}. "
          f"Released {version['attributes'].get('releaseType')}.")
    return 0


def state() -> int:
    app = app_for(BUNDLE_ID)
    if app is None:
        print(f"::error::App Store Connect has no app for {BUNDLE_ID}.")
        return 1
    a = app["attributes"]
    print(f"{a.get('name')}, app {app['id']}, main language {a.get('primaryLocale')}, "
          f"content rights {a.get('contentRightsDeclaration') or 'not answered'}")
    for version in asc.app_versions(app["id"]):
        a = version["attributes"]
        print(f"Version {a.get('versionString')}: {asc.state_of(version)}, released {a.get('releaseType')}, "
              f"copyright {asc.filled(a.get('copyright'))}, build {'on it' if asc.attached_build(version['id']) else 'none'}")
        for locale, loc in sorted(version_localizations(version["id"]).items()):
            a = loc["attributes"]
            counts = []
            for one in asc.pages(f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets", {"limit": 50}):
                shots = asc.pages(f"/v1/appScreenshotSets/{one['id']}/appScreenshots", {"limit": 50})
                states = sorted({(s["attributes"].get("assetDeliveryState") or {}).get("state") or "?" for s in shots})
                counts.append(f"{one['attributes']['screenshotDisplayType']} {len(shots)} ({', '.join(states)})")
            print(f"  {locale}: description {asc.filled(a.get('description'))}, keywords {asc.filled(a.get('keywords'))}, "
                  f"promotional text {asc.filled(a.get('promotionalText'))}, support {a.get('supportUrl')}, pictures {'; '.join(counts) or 'none'}")
        a = (asc.review_detail(version["id"]) or {}).get("attributes") or {}
        print(f"  App Review: contact {'set' if all(a.get(c) for c in CONTACT) else 'not complete'}, notes {asc.filled(a.get('notes'))}, "
              f"demo sign-in {'set' if a.get('demoAccountName') and a.get('demoAccountPassword') else 'not set'}")
    info = editable_info(app["id"])
    if info:
        for locale, loc in sorted(info_localizations(info["id"]).items()):
            a = loc["attributes"]
            print(f"  {locale}: name {a.get('name')!r}, subtitle {a.get('subtitle')!r}, privacy policy {a.get('privacyPolicyUrl')}")
        print(f"  categories {list(categories(info['id']).values())}, age rating {info['attributes'].get('appStoreAgeRating') or 'not answered'}")
    build = newest_build(app["id"])
    print(f"Newest valid build: {f'{build[1]} ({build[2]})' if build else 'none'}")
    return 0


def main(argv) -> int:
    commands = {"state": state, "fill": fill, "submit": submit}
    if len(argv) != 2 or argv[1] not in commands:
        print(__doc__)
        return 2
    try:
        return commands[argv[1]]()
    except asc.AscError as err:
        print(f"::error::App Store Connect answered {asc.explain(err)}")
        print("What was written before that stays written; asking again goes on from there.")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
