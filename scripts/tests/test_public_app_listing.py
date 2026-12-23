"""scripts/public_app_listing.py against a stand-in for App Store Connect: what it would write, that
asking twice writes nothing more, what it never touches, and that nothing private is printed.

Nothing here reaches Apple. With Apple's specification at hand (test_app_store_listing.py says where
it comes from), every request is also checked against it: ASC_OPENAPI=/path/to/openapi.oas.json.
"""
import contextlib
import io
import os
import pathlib
import re
import sys
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))

import app_store_listing as asc  # noqa: E402
import openapi_check  # noqa: E402
import public_app_listing as public  # noqa: E402

SPEC = openapi_check.load(os.environ.get("ASC_OPENAPI"))
SECRETS = {"contactFirstName": "Reviewfirst", "contactLastName": "Reviewlast", "contactPhone": "+212 600-000000",
           "contactEmail": "review.contact@example.com", "demoAccountName": "DEMO7654321", "demoAccountPassword": "s3cret-Demo-pass"}


class Store:
    """The public app with one version being prepared, and Foorsa Student with one on sale."""

    def __init__(self, state="PREPARE_FOR_SUBMISSION", build=True):
        self.writes, self.asked, self.made = [], [], 0
        self.things = {
            ("apps", "new"): {"bundleId": public.BUNDLE_ID, "name": "Foorsa: Study in China", "primaryLocale": "en-US"},
            ("apps", "old"): {"bundleId": public.FOORSA_STUDENT, "name": "Foorsa Student", "primaryLocale": "en-US"},
            ("appStoreVersions", "v1"): {"versionString": "1.0", "appStoreState": state, "releaseType": "AFTER_APPROVAL", "createdDate": "2026-12-23T15:00:00Z"},
            ("appStoreVersions", "s1"): {"versionString": "1.2.45", "appStoreState": "READY_FOR_SALE", "copyright": "2026 Foorsa", "createdDate": "2026-12-20T15:00:00Z"},
            ("appInfos", "i1"): {"state": state},
            ("appInfoLocalizations", "il1"): {"locale": "en-US", "name": "Foorsa: Study in China"},
            ("appStoreVersionLocalizations", "vl1"): {"locale": "en-US"},
            ("appStoreReviewDetails", "r-old"): dict(SECRETS, notes="Foorsa Student"),
        }
        self.parents = {("appStoreVersions", "v1"): "new", ("appStoreVersions", "s1"): "old", ("appInfos", "i1"): "new",
                        ("appInfoLocalizations", "il1"): "i1", ("appStoreVersionLocalizations", "vl1"): "v1",
                        ("appStoreReviewDetails", "r-old"): "s1"}
        self.links = {}
        self.build = build
        self.uploaded = {}

    def one(self, kind, id_):
        return {"type": kind, "id": id_, "attributes": dict(self.things[(kind, id_)])}

    def under(self, kind, parent):
        return [self.one(k, i) for (k, i) in self.things if k == kind and self.parents.get((k, i)) == parent]

    def request(self, method, path, query=None, body=None):
        self.asked.append((method, path))
        if SPEC:
            wrong = openapi_check.problems(SPEC, method, path, query, body)
            if wrong:
                raise AssertionError(f"{method} {path}: {wrong}")
        if method != "GET":
            self.writes.append((method, path, body))
        parts = path.strip("/").split("/")[1:]
        if method == "GET":
            return self.read(parts, query or {})
        if method == "POST":
            self.made += 1
            kind, new = parts[0], f"{parts[0]}-{self.made}"
            data = body["data"]
            self.things[(kind, new)] = dict(data.get("attributes") or {})
            self.parents[(kind, new)] = next(iter(data["relationships"].values()))["data"]["id"]
            if kind == "reviewSubmissions":
                self.things[(kind, new)]["state"] = "READY_FOR_REVIEW"
            if kind == "reviewSubmissionItems":
                self.things[(kind, new)]["of"] = data["relationships"]["appStoreVersion"]["data"]["id"]
            answer = self.one(kind, new)
            if kind == "appScreenshots":
                size = data["attributes"]["fileSize"]
                half = size // 2
                answer["attributes"]["uploadOperations"] = [
                    {"method": "PUT", "url": f"https://upload.example/{new}/1", "offset": 0, "length": half, "requestHeaders": [{"name": "Content-Type", "value": "image/jpeg"}]},
                    {"method": "PUT", "url": f"https://upload.example/{new}/2", "offset": half, "length": size - half, "requestHeaders": []}]
            return {"data": answer}
        if method == "DELETE":
            del self.things[(parts[0], parts[1])]
            return None
        if parts[2:3] == ["relationships"]:
            self.links[(parts[1], parts[3])] = body["data"]
            return None
        data = body["data"]
        self.things[(parts[0], parts[1])].update(data.get("attributes") or {})
        if (data.get("attributes") or {}).get("submitted"):
            self.things[(parts[0], parts[1])]["state"] = "WAITING_FOR_REVIEW"
        for name, to in (data.get("relationships") or {}).items():
            self.links[(parts[1], name)] = to["data"]
        return {"data": self.one(parts[0], parts[1])}

    def read(self, parts, query):
        if parts == ["apps"]:
            return {"data": [a for a in (self.one("apps", "new"), self.one("apps", "old")) if a["attributes"]["bundleId"] == query["filter[bundleId]"]]}
        if parts == ["builds"]:
            return {"data": [{"type": "builds", "id": "b2", "attributes": {"version": "2"}}] if self.build and query["filter[app]"] == "new" else []}
        if parts == ["reviewSubmissions"]:
            return {"data": self.under("reviewSubmissions", query["filter[app]"])}
        if parts[0] == "builds":
            return {"data": {"type": "preReleaseVersions", "id": "p", "attributes": {"version": "1.0.0"}}}
        what = parts[2]
        if parts[0] == "reviewSubmissions" and what == "items":
            found = self.under("reviewSubmissionItems", parts[1])
            for item in found:
                item["relationships"] = {"appStoreVersion": {"data": {"id": item["attributes"]["of"]}}}
            return {"data": found}
        if what in ("primaryCategory", "secondaryCategory", "build"):
            return {"data": self.links.get((parts[1], what))}
        if what == "appStoreReviewDetail":
            found = self.under("appStoreReviewDetails", parts[1])
            if not found:
                raise asc.AscError(404, '{"errors": []}')
            return {"data": found[0]}
        return {"data": self.under(what, parts[1])}


@contextlib.contextmanager
def connected(store):
    def urlopen(request, timeout=None):
        if request.get_header("Authorization"):
            raise AssertionError("a token went to the upload address")
        _, _, _, picture, part = request.full_url.split("/")
        store.uploaded.setdefault(picture, {})[part] = request.data
        return contextlib.nullcontext()

    def refuse(*_):
        raise AssertionError("the key was asked for")

    with mock.patch.object(asc, "request", store.request), mock.patch.object(asc, "token", refuse), \
            mock.patch.object(public.urllib.request, "urlopen", urlopen), mock.patch.object(public.time, "sleep", lambda _: None):
        yield


def run(store, command):
    said = io.StringIO()
    with connected(store), contextlib.redirect_stdout(said):
        code = public.main(["", command])
    for secret in SECRETS.values():
        if secret in said.getvalue():
            raise AssertionError("something private was printed")
    return code, said.getvalue()


class Filling(unittest.TestCase):
    def test_every_language_is_written(self):
        store = Store()
        code, said = run(store, "fill")
        self.assertEqual(code, 0, said)
        infos = {t["attributes"]["locale"]: t["attributes"] for t in store.under("appInfoLocalizations", "i1")}
        texts = {t["attributes"]["locale"]: t for t in store.under("appStoreVersionLocalizations", "v1")}
        self.assertEqual(set(infos), set(public.LOCALES))
        self.assertEqual(set(texts), set(public.LOCALES))
        for locale in public.LOCALES:
            self.assertEqual(infos[locale]["name"], public.read(locale, "name.txt"))
            self.assertEqual(infos[locale]["privacyPolicyUrl"], public.PRIVACY)
            self.assertEqual(texts[locale]["attributes"]["description"], public.read(locale, "description.txt"))
            self.assertEqual(texts[locale]["attributes"]["supportUrl"], public.SUPPORT)
            sets = store.under("appScreenshotSets", texts[locale]["id"])
            self.assertEqual({s["attributes"]["screenshotDisplayType"] for s in sets}, set(public.DISPLAYS.values()))
            for one in sets:
                shots = store.under("appScreenshots", one["id"])
                self.assertEqual([s["attributes"]["fileName"][:2] for s in shots], [f"{n:02d}" for n in range(1, 9)])
                self.assertEqual([link["id"] for link in store.links[(one["id"], "appScreenshots")]], [s["id"] for s in shots])

    def test_the_pictures_arrive_whole(self):
        store = Store()
        run(store, "fill")
        import hashlib
        self.assertEqual(len(store.uploaded), 8 * 2 * 3)
        for picture, parts in store.uploaded.items():
            whole = parts["1"] + parts["2"]
            self.assertEqual(hashlib.md5(whole).hexdigest(), store.things[("appScreenshots", picture)]["sourceFileChecksum"])
            self.assertTrue(store.things[("appScreenshots", picture)]["uploaded"])

    def test_the_build_the_notes_and_the_contact(self):
        store = Store()
        code, said = run(store, "fill")
        self.assertEqual(store.links[("v1", "build")]["id"], "b2")
        self.assertEqual(store.things[("appStoreVersions", "v1")]["versionString"], "1.0.0")
        self.assertEqual(store.things[("appStoreVersions", "v1")]["copyright"], "2026 Foorsa")
        detail = store.under("appStoreReviewDetails", "v1")[0]["attributes"]
        self.assertIn("Version 1.0.0 (2) is iPhone-only", detail["notes"])
        self.assertLessEqual(len(detail["notes"]), 4000)
        self.assertEqual(detail["contactEmail"], SECRETS["contactEmail"])
        self.assertNotIn("demoAccountPassword", detail)
        self.assertIn("still to be typed", said)
        self.assertEqual([store.links[("i1", n)]["id"] for n, _ in public.CATEGORIES], ["EDUCATION", "TRAVEL"])

    def test_asked_twice_it_writes_nothing_more(self):
        store = Store()
        run(store, "fill")
        store.writes.clear()
        code, said = run(store, "fill")
        self.assertEqual(code, 0)
        self.assertEqual(store.writes, [])

    def test_a_demo_sign_in_typed_by_hand_stays(self):
        store = Store()
        run(store, "fill")
        detail = next(k for k in store.things if k[0] == "appStoreReviewDetails" and store.parents[k] == "v1")
        store.things[detail].update(demoAccountName="typed", demoAccountPassword="typed too")
        code, said = run(store, "fill")
        self.assertIn("sign-in is set", said)
        self.assertEqual(store.things[detail]["demoAccountName"], "typed")

    def test_before_the_first_build(self):
        store = Store(build=False)
        code, said = run(store, "fill")
        self.assertEqual(code, 0)
        self.assertIn("No build yet", said)
        self.assertEqual(store.under("appStoreReviewDetails", "v1"), [])

    def test_what_is_in_review_or_on_sale_is_never_touched(self):
        for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "READY_FOR_SALE"):
            store = Store(state=state)
            code, said = run(store, "fill")
            self.assertEqual((code, store.writes), (1, []), state)

    def test_foorsa_student_is_only_read_and_nothing_is_submitted(self):
        store = Store()
        run(store, "fill")
        for method, path, _ in store.writes:
            self.assertNotRegex(path, r"/(s1|r-old|old)(/|$)")
            self.assertNotIn("reviewSubmission", path)

    def test_state_only_reads(self):
        store = Store()
        run(store, "fill")
        store.writes.clear()
        code, said = run(store, "state")
        self.assertEqual((code, store.writes), (0, []))
        self.assertIn("Newest valid build: 1.0.0 (2)", said)
        self.assertTrue(re.search(r"ar-SA: name ", said))

    def test_the_repository_fits_app_store_connect(self):
        self.assertEqual(public.problems(), [])


class Submitting(unittest.TestCase):
    def ready(self, **detail):
        store = Store()
        run(store, "fill")
        mine = next(k for k in store.things if k[0] == "appStoreReviewDetails" and store.parents[k] == "v1")
        store.things[mine].update({"demoAccountName": SECRETS["demoAccountName"], **detail})
        store.writes.clear()
        return store, mine

    def test_the_version_goes_to_app_review_and_nothing_else_is_written(self):
        store, _ = self.ready()
        code, said = run(store, "submit")
        self.assertEqual(code, 0, said)
        self.assertIn("Submitted 1.0.0 (2) for review: WAITING_FOR_REVIEW", said)
        self.assertEqual([(m, p.split("/")[2]) for m, p, _ in store.writes],
                         [("POST", "reviewSubmissions"), ("POST", "reviewSubmissionItems"), ("PATCH", "reviewSubmissions")])

    def test_one_already_with_app_review_is_not_sent_again(self):
        store, _ = self.ready()
        run(store, "submit")
        store.writes.clear()
        code, said = run(store, "submit")
        self.assertEqual((code, store.writes), (1, []))
        self.assertIn("with App Review already", said)

    def test_a_submission_started_by_hand_is_taken_up(self):
        store, _ = self.ready()
        store.things[("reviewSubmissions", "hand")] = {"state": "READY_FOR_REVIEW"}
        store.parents[("reviewSubmissions", "hand")] = "new"
        store.things[("reviewSubmissionItems", "x")] = {"of": "v1"}
        store.parents[("reviewSubmissionItems", "x")] = "hand"
        code, said = run(store, "submit")
        self.assertEqual((code, len(store.writes)), (0, 1), said)

    def test_a_line_added_to_the_notes_by_hand_is_fine(self):
        store, mine = self.ready()
        store.things[mine]["notes"] += "\nAn iPhone recording is attached."
        self.assertEqual(run(store, "submit")[0], 0)

    def test_what_is_missing_is_said_and_nothing_is_sent(self):
        for change, words in (({"demoAccountName": None}, "user name is not typed"), ({"notes": "of another build"}, "not those of the newest build"),
                              ({"contactPhone": ""}, "contact for App Review")):
            store, _ = self.ready(**change)
            code, said = run(store, "submit")
            self.assertEqual((code, store.writes), (1, []))
            self.assertIn(words, said)

    def test_a_version_in_review_is_left_alone(self):
        store = Store(state="WAITING_FOR_REVIEW")
        self.assertEqual((run(store, "submit")[0], store.writes), (1, []))


if __name__ == "__main__":
    unittest.main()
