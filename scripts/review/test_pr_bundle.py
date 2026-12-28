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


def read(pull, earlier):
    def github(command, *args):
        if command == "pr" and args[0] == "diff":
            return "+ change"
        if command != "api" or args[0] != "graphql":
            raise AssertionError(command)
        cursor = next((a.removeprefix("before=") for a in args if a.startswith("before=")), None)
        result = pull if cursor is None else earlier.pop(cursor)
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
            "reviews": page({"databaseId": 7, "state": "COMMENTED"}, previous="review-page"),
            "reviewEvents": page({"__typename": "ReadyForReviewEvent", "actor": {"login": "shared"}},
                                 previous="event-page"),
        }
        self.earlier = {
            "comment-page": self.refs | {"comments": page({
                "url": "issue/1", "author": {"login": "shared"}, "editor": {"login": "editor"},
                "lastEditedAt": "2026-12-25T01:00:00Z", "body": "My work ends at Draft.",
            })},
            "review-page": self.refs | {"reviews": page({"databaseId": 6, "state": "APPROVED"})},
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
        self.earlier["comment-page"]["comments"] = page(previous="comment-page")
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)

    def test_cannot_present_a_missing_source_as_an_empty_conversation(self):
        self.earlier["comment-page"] = None
        with self.assertRaises(SystemExit):
            read(self.pull, self.earlier)
