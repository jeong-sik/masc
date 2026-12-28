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
    final = latest if latest is not None else initial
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
        if cursor is not None:
            result = earlier.pop(cursor)
        elif any("comments(last:1){totalCount} reviews(last:1){totalCount}" in arg
                 for arg in args if arg.startswith("query=")):
            result = final
        else:
            result = initial
        return json.dumps({"data": {"repository": {"pullRequest": result}}})

    with patch.object(reader, "gh", github):
        return reader.bundle("example/project", "17")


class ReviewBundle(unittest.TestCase):
    def setUp(self):
        self.refs = {"headRefOid": "a" * 40, "baseRefOid": "b" * 40}
        self.pull = self.refs | {
            "isDraft": False,
            "comments": page({"url": "issue/2", "body": "Please review the current change."},
                             previous="comment-page") | {"totalCount": 2},
            "reviews": page({"databaseId": 7, "state": "COMMENTED"}, previous="review-page") | {"totalCount": 2},
            "reviewEvents": page({"__typename": "ReadyForReviewEvent", "actor": {"login": "shared"}},
                                 previous="event-page"),
        }
        self.earlier = {
            "comment-page": self.refs | {"comments": page({
                "url": "issue/1", "author": {"login": "shared"}, "editor": {"login": "editor"},
                "lastEditedAt": "2026-12-25T01:00:00Z", "body": "My work ends at Draft.",
            }) | {"totalCount": 2}},
            "review-page": self.refs | {"reviews": page({"databaseId": 6, "state": "APPROVED"}) | {"totalCount": 2}},
            "event-page": self.refs | {"reviewEvents": page(
                {"__typename": "ConvertToDraftEvent", "actor": None}, previous="first-event")},
            "first-event": self.refs | {"reviewEvents": page(
                {"__typename": "ReviewRequestedEvent", "requestedReviewer": {"login": "peer"}})},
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

    def test_refuses_mixed_revisions(self):
        for ref in self.refs:
            with self.subTest(ref=ref):
                earlier = self.earlier | {"comment-page": self.earlier["comment-page"] | {ref: "c" * 40}}
                with self.assertRaises(SystemExit):
                    read(self.pull.copy(), earlier)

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
        for ref in self.refs:
            with self.subTest(ref=ref):
                with self.assertRaisesRegex(SystemExit, "head or base changed"):
                    read(pull.copy(), {}, latest=pull | {ref: "c" * 40})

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
