"""Exercise the evidence a reviewer receives across discussion pages."""

import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("pr_bundle", Path(__file__).with_name("pr-bundle.py"))
assert spec is not None and spec.loader is not None
reader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reader)


def page(*rows, previous=None):
    return {"nodes": list(rows), "pageInfo": {"hasPreviousPage": previous is not None,
                                              "startCursor": previous}}


def read(pull, earlier, *, latest=None):
    initial = pull.copy()
    snapshots = iter((initial, latest if latest is not None else initial))

    def github(command, *args):
        if command == "api" and args[0].startswith("repos/"):
            base, head = initial["baseRefOid"], initial["headRefOid"]
            if args != (f"repos/example/project/compare/{base}...{head}",
                        "-H", "Accept: application/vnd.github.diff"):
                raise AssertionError(args)
            return "+ change"
        if command != "api" or args[0] != "graphql":
            raise AssertionError(command)
        cursor = next((a.removeprefix("before=") for a in args if a.startswith("before=")), None)
        result = earlier.pop(cursor) if cursor is not None else next(snapshots)
        return json.dumps({"data": {"repository": {"pullRequest": result}}})

    with patch.object(reader, "gh", github):
        return reader.bundle("example/project", "17")


class ReviewBundle(unittest.TestCase):
    def setUp(self):
        self.refs = {
            "headRefOid": "a" * 40, "baseRefOid": "b" * 40,
            "headRefName": "feature", "baseRefName": "main",
            "state": "OPEN", "isDraft": False, "lastEditedAt": None,
            "updatedAt": "2026-12-25T01:30:00Z",
        }
        self.pull = self.refs | {
            "comments": page({"id": "c2", "url": "issue/2", "body": "Please review the current change."},
                             previous="comment-page") | {"totalCount": 2},
            "reviews": page({"id": "r7", "databaseId": 7, "state": "COMMENTED"},
                            previous="review-page") | {"totalCount": 2},
            "reviewEvents": page({"id": "e3", "__typename": "ReadyForReviewEvent",
                                  "actor": {"login": "shared"}}, previous="event-page"),
        }
        self.earlier = {
            "comment-page": self.refs | {"comments": page({
                "id": "c1", "url": "issue/1", "author": {"login": "shared"}, "editor": {"login": "editor"},
                "lastEditedAt": "2026-12-25T01:00:00Z", "body": "My work ends at Draft.",
            }) | {"totalCount": 2}},
            "review-page": self.refs | {"reviews": page({
                "id": "r6", "databaseId": 6, "state": "APPROVED",
                "body": "Reviewed the previous commit", "commit": {"oid": "c" * 40},
            }) | {"totalCount": 2}},
            "event-page": self.refs | {"reviewEvents": page(
                {"id": "e2", "__typename": "ConvertToDraftEvent", "actor": None}, previous="first-event")},
            "first-event": self.refs | {"reviewEvents": page(
                {"id": "e1", "__typename": "ReviewRequestedEvent", "requestedReviewer": {"login": "peer"}})},
        }

    def test_preserves_each_source_and_later_correction(self):
        result = read(self.pull, self.earlier)
        first, latest = result["comments"]["nodes"]
        self.assertEqual(first["author"]["login"], "shared")
        self.assertEqual(first["editor"]["login"], "editor")
        self.assertEqual((first["url"], latest["url"]), ("issue/1", "issue/2"))
        self.assertEqual(result["comments"]["totalCount"], 2)
        request, draft, ready = result["reviewEvents"]["nodes"]
        self.assertEqual(request["requestedReviewer"]["login"], "peer")
        self.assertIsNone(draft["actor"])
        self.assertEqual(ready["actor"]["login"], "shared")
        self.assertEqual(result["diff"], "+ change")
        self.assertEqual(result["reviewEvents"]["observedCount"], 3)
        self.assertTrue(result["reviewEvents"]["paginationExhausted"])
        self.assertNotIn("totalCount", result["reviewEvents"])
        self.assertFalse(result["isDraft"])
        decision, comment = result["reviews"]["nodes"]
        self.assertEqual((decision["databaseId"], comment["databaseId"]), (6, 7))
        self.assertEqual(decision["state"], "APPROVED")
        self.assertNotEqual(decision["commit"]["oid"], result["headRefOid"])

    def test_refuses_mixed_revisions(self):
        for ref in ("headRefOid", "baseRefOid"):
            with self.subTest(ref=ref):
                earlier = self.earlier | {"comment-page": self.earlier["comment-page"] | {ref: "c" * 40}}
                with self.assertRaises(SystemExit):
                    read(self.pull.copy(), earlier)

    def test_separates_an_earlier_review_linked_to_the_new_head_across_pages(self):
        head = {"oid": self.refs["headRefOid"]}
        old = {"oid": "c" * 40}
        push = {"id": "push", "__typename": "HeadRefForcePushedEvent",
                "beforeCommit": old, "afterCommit": head, "createdAt": "2026-12-25T00:30:00Z"}
        self.earlier["first-event"]["reviewEvents"] = page(push)
        review = self.earlier["review-page"]["reviews"]["nodes"][0]
        review.update(commit=head, submittedAt="2026-12-25T00:00:00Z")
        current = self.pull["reviews"]["nodes"][0]
        current.update(commit=head, submittedAt="2026-12-25T00:31:00Z")

        result = read(self.pull, self.earlier)
        self.assertEqual(result["headForcePush"], {
            "eventId": "push", "earlierReviewIds": ["r6"], "sameTimeReviewIds": [],
        })
        self.assertEqual(result["reviewEvents"]["nodes"][0], push)
        self.assertEqual(result["reviews"]["nodes"][0], review)

    def test_does_not_infer_order_or_use_a_superseded_push(self):
        head = self.refs["headRefOid"]
        push = {"id": "p1", "__typename": "HeadRefForcePushedEvent", "beforeCommit": None,
                "afterCommit": {"oid": head}, "createdAt": "2026-12-25T00:30:00Z"}
        review = {"id": "r1", "commit": {"oid": head}, "submittedAt": "2026-12-25T01:30:00+01:00"}
        earlier = {"submittedAt": "2026-12-25T00:25:00Z"}
        reviews = [review, dict(review, id="r2", submittedAt=None),
                   dict(earlier, id="r3", commit=None), dict(earlier, id="r4", commit={"oid": "c" * 40})]
        self.assertEqual(reader.head_force_push(head, [push], reviews), {
            "eventId": "p1", "earlierReviewIds": [], "sameTimeReviewIds": ["r1"],
        })
        for after in (None, {"oid": "d" * 40}):
            later = dict(push, id="p2", afterCommit=after, createdAt="2026-12-25T01:15:00Z")
            self.assertIsNone(reader.head_force_push(head, [push, later], reviews))

    def test_cannot_return_partial_context_when_a_page_repeats(self):
        self.earlier["comment-page"]["comments"] = page(previous="comment-page") | {"totalCount": 2}
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)

    def test_cannot_present_a_missing_source_as_an_empty_conversation(self):
        self.earlier["comment-page"] = None
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)

    def test_rejects_push_or_retarget_during_single_page_collection(self):
        pull = self.refs | {
            "comments": page() | {"totalCount": 0},
            "reviews": page() | {"totalCount": 0},
            "reviewEvents": page(),
        }
        changes = {"headRefOid": "c" * 40, "baseRefOid": "d" * 40, "baseRefName": "release",
                   "isDraft": True, "state": "CLOSED", "updatedAt": "2026-12-25T02:30:00Z"}
        for field, value in changes.items():
            with self.subTest(field=field), self.assertRaises(SystemExit):
                read(pull.copy(), {}, latest=pull | {field: value})

    def test_rejects_overlap_even_when_the_count_matches(self):
        self.earlier["comment-page"]["comments"]["nodes"] = self.pull["comments"]["nodes"]
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)

    def test_rejects_a_missing_timeline_event(self):
        self.earlier["first-event"]["reviewEvents"] = page(None)
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)

    def test_rejects_changed_review_count_on_later_page(self):
        self.earlier["review-page"]["reviews"]["totalCount"] = 1
        with self.assertRaisesRegex(SystemExit, "reviews count changed"):
            read(self.pull, self.earlier)

    def test_rejects_missing_comment_even_when_page_counts_match(self):
        self.earlier["comment-page"]["comments"]["nodes"].clear()
        with self.assertRaisesRegex(SystemExit, "comments count does not match"):
            read(self.pull, self.earlier)

    def test_rejects_comment_added_before_final_read(self):
        latest = self.pull | {"comments": {"totalCount": 3}}
        with self.assertRaisesRegex(SystemExit, "comments count changed"):
            read(self.pull, self.earlier, latest=latest)
