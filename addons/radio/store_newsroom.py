"""Newsroom editorial briefs, live spots, Patchbay signal outbox, and retention/expiry methods for RadioStore."""

from __future__ import annotations

import json
import logging
import os
import sqlite3
import stat
import time
from collections.abc import Callable
from dataclasses import replace
from itertools import islice

from models import (
    AskState,
    NewsroomKind,
    NewsroomStatus,
    PlaybackMode,
    SegmentStatus,
    SignalKind,
    binding_id,
    handle,
    identity,
    plain,
    slug,
)
from store_session import StoreSession

LOG = logging.getLogger("radio.store")
MAX_SIGNAL_ATTEMPTS = 20
LIVE_CALLS = (
    SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER,
    SignalKind.SHIFT_PREPARE, SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING,
    SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY,
)
LIVE_ONLY_SIGNALS = (
    *LIVE_CALLS, SignalKind.SCRIPT_REVIEW, SignalKind.LISTENER_REQUEST, SignalKind.NEWSROOM_BRIEF,
)


def _signal_priority(kind: SignalKind | str) -> int:
    k = str(kind)
    if k in (
        SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED,
        SignalKind.PANEL_ASK,
        SignalKind.PANEL_REPLY,
        SignalKind.STANDBY_OFFER,
    ):
        return 10
    if k in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.BREAK_REMINDER):
        return 9
    if k == SignalKind.SHIFT_PREPARE:
        return 8
    if k == SignalKind.NEWSROOM_BRIEF:
        return 7
    if k == SignalKind.SHIFT_INVITE:
        return 6
    if k == SignalKind.LISTENER_REQUEST:
        return 5
    return 1


class NewsroomSignalsStoreMixin(StoreSession):
    # ---- Newsroom Editorial Briefs & Live Spots ----

    def _archive_lead(self, old, now: float, withdraw) -> None:
        """Keep original copy and checks even when the URL gets another edition."""
        item_id = old["item_id"]
        item = self.get_newsroom_item(item_id)
        review = self.db.execute("SELECT * FROM news_editor_picks WHERE item_id=?", (item_id,)).fetchone()
        memberships = list(self.db.execute("SELECT * FROM news_feed_memberships WHERE item_id=?", (item_id,)))
        self.db.execute(
            """INSERT INTO news_corrections(item_id, superseded_at, source_json, review_json, memberships_json)
                   VALUES (?,?,?,?,?)""",
            (item_id, now, json.dumps(item["source"]), json.dumps(dict(review)) if review else None,
             json.dumps([dict(row) for row in memberships])),
        )
        self.db.execute("UPDATE newsroom_items SET status='dismissed', updated_at=? WHERE id=?", (now, item_id))
        if item["aired_segment_id"]:
            self.finish_segment(item["aired_segment_id"], SegmentStatus.CANCELLED, now)
        if withdraw:
            withdraw(item_id, now)

    def _replace_lead(self, old, copies: list[dict], now: float) -> str | None:
        """Only the feeds that actually reported this edition may credit it."""
        item_id = old["item_id"]
        bounds = dict(self.db.execute(
            "SELECT source_id, expires_at FROM news_feed_memberships WHERE item_id=?", (item_id,),
        ))
        bounds[old["source_id"]] = old["expires_at"]
        observed = [{**f, "expires_at": min(f["expires_at"], bounds.get(f["source_id"], f["expires_at"]))}
                    for f in copies]
        observed = [copy for copy in observed if copy["expires_at"] > now]
        if not observed:
            return None
        article = max(observed, key=lambda f: f["expires_at"])
        fresh = self._create_lead(old["channel"], article["title"], now)
        self.db.execute("UPDATE news_corrections SET superseded_by=? WHERE item_id=?", (fresh, item_id))
        self.db.execute("DELETE FROM news_editor_picks WHERE item_id=?", (item_id,))
        self.db.execute("DELETE FROM news_feed_memberships WHERE item_id=?", (item_id,))
        self.db.execute(
            """UPDATE news_sources SET item_id=?, source_id=?, publisher=?, expires_at=?, verified_at=NULL
               WHERE item_id=?""",
            (fresh, article["source_id"], article["publisher"], article["expires_at"], item_id),
        )
        self.db.executemany(
            """INSERT INTO news_feed_memberships(item_id, source_id, publisher, expires_at) VALUES (?,?,?,?)""",
            [(fresh, f["source_id"], f["publisher"], f["expires_at"]) for f in observed],
        )
        return fresh

    def _create_lead(self, channel, title, now):
        return self.create_newsroom_item(
            channel=channel, kind=NewsroomKind.BULLETIN, author="station-wire",
            title=title, body="Unverified headline. Read the source and write your own live update.", now=now,
        )["id"]

    def accept_lead(self, channel: str, article: dict, now: float) -> str | None:
        return self.accept_news_copies(channel, [article], now)[0]

    def accept_news_copies(self, channel: str, copies: list[dict], now: float, *,
                           withdraw=None, complete=True, on_air=True) -> tuple[str | None, bool]:
        """Reconcile one URL before waking anyone. Return new item ID and conflict flag."""
        url = copies[0]["url"]
        times = {copy["published_at"] for copy in copies}
        observed = copies
        copies = [c for c in copies if c["published_at"] <= now < c["expires_at"]]
        titles = {" ".join(copy["title"].split()) for copy in copies}
        with self.transaction():
            current = self.db.execute(
                """SELECT s.*, n.status, n.title, c.item_id IS NOT NULL AND c.withdrawn_at IS NULL AS held
                     FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                     LEFT JOIN news_corrections c ON c.item_id=s.item_id
                    WHERE s.channel=? AND s.url=?""", (channel, url),
            ).fetchone()
            if not current and (not on_air or not copies):
                return None, False
            if current:
                if not current["held"] and current["status"] not in ("pending", "approved", "queued", "aired"):
                    return None, False
                times.add(current["published_at"])
                if current["status"] == "aired":
                    # Compare every copy with the aired edition, even when an expired
                    # feed reverts to a headline the desk replaced before broadcast.
                    aired = " ".join(current["title"].split())
                    if len(times) != 1 or any(" ".join(c["title"].split()) != aired for c in observed):
                        self.db.execute(
                            "INSERT OR IGNORE INTO news_air_corrections(item_id, corrected_at) VALUES (?,?)",
                            (current["item_id"], now),
                        )
                    return None, False
                if current["expires_at"] <= now:
                    return None, False
                if len(times) == 1 and not titles:
                    return None, False
                if len(times) == len(titles) == 1 and " ".join(current["title"].split()) not in titles:
                    retired = self.db.execute(
                        """SELECT n.title FROM news_corrections c JOIN newsroom_items n ON c.item_id=n.id
                            WHERE n.channel=? AND json_extract(c.source_json, '$.url')=?
                              AND c.superseded_by IS NOT NULL""", (channel, url),
                    )
                    if titles.issubset({" ".join(r[0].split()) for r in retired}):
                        return None, True
            else:
                initial = self.db.execute(
                    "SELECT published_at,withdrawn_at,sources_json FROM news_initial_conflicts WHERE channel=? AND url=?",
                    (channel, url),
                ).fetchone()
                if initial:
                    if initial["withdrawn_at"] is not None:
                        return None, False
                    times.add(initial["published_at"])
                    if not complete or len(times) != 1 or len(titles) != 1:
                        known = set(json.loads(initial["sources_json"] or "[]"))
                        observed = {c["source_id"] for c in copies if c["published_at"] == initial["published_at"]}
                        if observed - known:
                            self.db.execute(
                                "UPDATE news_initial_conflicts SET sources_json=? WHERE channel=? AND url=?",
                                (json.dumps(sorted(known | observed)), channel, url),
                            )
                        return None, True
            if len(titles) != 1 or len(times) != 1:
                if not current:
                    self.db.execute(
                        """INSERT INTO news_initial_conflicts(channel,url,published_at,sources_json)
                           VALUES (?,?,?,?)""",
                        (channel, url, min(c["published_at"] for c in copies),
                         json.dumps(sorted({c["source_id"] for c in copies}))),
                    )
                else:
                    if not current["held"]:
                        self._archive_lead(current, now, withdraw)
                    self._remember_feeds(current, copies, now)
                return None, True
            article = copies[0]
            if current is None:
                if initial:
                    self.db.execute("DELETE FROM news_initial_conflicts WHERE channel=? AND url=?", (channel, url))
                fresh = self._create_lead(channel, article["title"], now)
                self.db.execute(
                    """INSERT INTO news_sources(item_id,channel,source_id,publisher,url,published_at,expires_at)
                       VALUES (?,?,?,?,?,?,?)""",
                    (fresh, channel, article["source_id"], article["publisher"], article["url"],
                     article["published_at"], article["expires_at"]),
                )
                current = {**article, "item_id": fresh}
            elif current["held"] or " ".join(current["title"].split()) not in titles:
                if not current["held"]:
                    self._archive_lead(current, now, withdraw)
                if not on_air or not complete:
                    self._remember_feeds(current, copies, now)
                    return None, True
                fresh = self._replace_lead(current, copies, now)
                return fresh, fresh is None
            elif not on_air:
                return None, False
            else:
                fresh = None
            self._remember_feeds(current, copies, now)
            return fresh, False

    def _remember_feeds(self, current, copies, now):
        """Keep the sources of a disputed URL without changing the archived credit.
        A replacement takes its own credit only from feeds carrying the new headline.
        """
        others = [copy for copy in copies if copy["source_id"] != current["source_id"]
                  and copy["published_at"] == current["published_at"]]
        if not others:
            return
        item_id = current["item_id"]
        feeds = [current, *others]
        self.db.executemany(
            """INSERT OR IGNORE INTO news_feed_memberships(item_id,source_id,publisher,expires_at)
                 VALUES (?,?,?,?)""",
            [(item_id, f["source_id"], f["publisher"], f["expires_at"]) for f in feeds],
        )
        self.selected_feed(item_id, current, [f["source_id"] for f in feeds], commit_at=now)

    @staticmethod
    def wire_edition(item: dict) -> str | None:
        wire = item.get("source")
        if not wire:
            return None
        return identity("reviewed-wire", item["channel"], item["title"], wire["url"], wire["published_at"])

    def _select_feed(self, item_id, feed):
        self.db.execute(
            "UPDATE news_sources SET source_id=?,publisher=?,expires_at=? WHERE item_id=?",
            (feed["source_id"], feed["publisher"], feed["expires_at"], item_id),
        )
        self.db.execute(
            """UPDATE segments SET title=? WHERE status='queued' AND id IN (
                 SELECT aired_segment_id FROM newsroom_items WHERE id=?
                 UNION ALL
                 SELECT r.voice_segment_id FROM radio_scripts r
                 JOIN radio_script_versions v USING(script_id,revision)
                 JOIN segments line ON line.id=r.voice_segment_id AND line.status='queued'
                 WHERE json_extract(v.copy_json,'$.newsroom.id')=?
               )""", (feed["publisher"], item_id, item_id),
        )

    def selected_feed(self, item_id, current, allowed, *, commit_at=None):
        source = _observed_feed(self.db, item_id, current, allowed)
        if (source is not None and source is not current
                and commit_at is not None and commit_at < source["expires_at"]):
            self._select_feed(item_id, source)
        return source

    def withdraw_feeds(self, sources: dict[str, tuple[str, ...]], now: float):
        """Retain evidence but withdraw pending or queued items from retired feeds."""
        rows = self.db.execute(
            """SELECT n.id,n.channel,n.aired_segment_id,s.source_id,s.expires_at,c.item_id AS held
                 FROM newsroom_items n JOIN news_sources s ON s.item_id=n.id
                 LEFT JOIN news_corrections c ON c.item_id=n.id AND c.withdrawn_at IS NULL
                WHERE n.status IN ('pending','approved','queued') OR c.item_id IS NOT NULL"""
        ).fetchall()
        with self.transaction():
            # A first disputed edition has no newsroom item to dismiss yet.
            for hold in self.db.execute(
                "SELECT channel,url,sources_json FROM news_initial_conflicts WHERE withdrawn_at IS NULL",
            ).fetchall():
                selected = sources.get(hold["channel"], ())
                # Early holds only recorded the URL and time. Keep those on hold
                # until a complete refresh or explicit removal of every feed.
                known = hold["sources_json"]
                if not selected or (known is not None and set(selected).isdisjoint(json.loads(known))):
                    self.db.execute(
                        "UPDATE news_initial_conflicts SET withdrawn_at=? WHERE channel=? AND url=?",
                        (now, hold["channel"], hold["url"]),
                    )
            for row in rows:
                allowed = sources.get(row["channel"], ())
                chosen = self.selected_feed(row["id"], row, allowed, commit_at=now)
                if chosen and (row["source_id"] in allowed or chosen["expires_at"] > now):
                    continue
                if row["held"]:
                    self.db.execute("UPDATE news_corrections SET withdrawn_at=? WHERE item_id=?", (now, row["id"]))
                    continue
                self.db.execute(
                    "UPDATE newsroom_items SET status='dismissed',updated_at=? WHERE id=?", (now, row["id"]),
                )
                if row["aired_segment_id"]:
                    self.finish_segment(row["aired_segment_id"], SegmentStatus.CANCELLED, now)

    def record_news_script(self, item_id: str, words: str, now: float):
        self.db.execute("UPDATE news_sources SET verified_at=? WHERE item_id=?", (now, item_id))
        self.db.execute("UPDATE newsroom_items SET spoken_text=? WHERE id=?", (words, item_id))

    def bulletin_source(self, seg_id: str) -> dict | None:
        row = self.db.execute(
            """SELECT s.publisher, s.url, s.published_at, s.expires_at, s.verified_at
                 FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                WHERE n.aired_segment_id=? AND n.status='aired' AND s.verified_at IS NOT NULL""", (seg_id,),
        ).fetchone()
        return dict(row) if row else None

    def unreported_leads(self, channel: str, now: float, limit: int = 3, *, selected=None) -> list[dict]:
        rows = _active_leads(self.db, channel, now, selected)
        return [dict(id=r["id"], title=r["title"], publisher=r["publisher"], url=r["url"],
                     published_at=r["published_at"], expires_at=r["expires_at"], untrusted_content=True)
                for r in islice(rows, max(limit, 0))]

    def lead_deadlines(self, channel: str, status: str, now: float, selected) -> list[dict]:
        """Keep scripts and unbounded publisher URLs out of the deadline pages."""
        leads = [
            {"id": r["id"], "title": r["title"], "untrusted_content": True,
             "source": {k: r[k] for k in ("publisher", "published_at", "expires_at", "verified_at")}}
            for r in _active_leads(self.db, channel, now, selected) if r["status"] == status
        ]
        return sorted(leads, key=lambda lead: (lead["source"]["expires_at"], lead["id"]))

    def latest_by_feed(self, channel: str, now: float, selected) -> list[dict]:
        return latest_by_feed(self.db, channel, now, selected)

    def pending_lead_ids(self, channel: str, now: float) -> list[str]:
        """Assignment handoff covers the entire queue, independent of the status page limit."""
        return [row[0] for row in self.db.execute(
            """SELECT n.id FROM newsroom_items n JOIN news_sources s ON n.id=s.item_id
                WHERE n.channel=? AND n.status IN ('pending','approved')
                  AND s.published_at<=? AND ?<s.expires_at ORDER BY n.id""", (channel, now, now),
        )]

    def record_editor_pick(self, item: dict, editor: str | None, now: float, start: float, end: float):
        # An internal source check must never set the presenter's verified_at.
        self.db.execute(
            """INSERT OR REPLACE INTO news_editor_picks(
                 item_id, edition, editor, checked_at, recommend_from, recommend_until
               ) VALUES (?,?,?,?,?,?)""", (item["id"], self.wire_edition(item), editor, now, start, end),
        )

    def editor_picks(self, channel: str, editor: str | None, now: float) -> sqlite3.Cursor:
        return self.db.execute(
            """SELECT e.* FROM newsroom_items n
                 JOIN news_editor_picks e ON e.item_id=n.id
                WHERE n.channel=:channel AND n.status='approved' AND (e.editor=:editor OR e.editor IS NULL)
                  AND e.checked_at<=:now AND e.recommend_from<=:now AND :now<e.recommend_until
                ORDER BY e.checked_at DESC, e.rowid DESC""", {"channel": channel, "editor": editor, "now": now},
        )

    def edition_pending(self, channel: str, items: list[str] | None, now: float) -> bool:
        if items is None:
            # Earlier alerts are channel-wide.
            return bool(self.unreported_leads(channel, now, 1))
        return self.db.execute(
            """SELECT 1 FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                WHERE s.channel=? AND s.published_at<=? AND ?<s.expires_at
                  AND n.status IN ('pending','approved') AND n.id IN (SELECT value FROM json_each(?))
                LIMIT 1""", (channel, now, now, json.dumps(items)),
        ).fetchone() is not None

    def retire_news(self, now: float, *, sources_for=None):
        # Keep expired leads and their provenance while closing the live queue.
        expired = self.db.execute(
            """SELECT n.id, n.channel, n.aired_segment_id, s.source_id, s.expires_at FROM newsroom_items n
                LEFT JOIN news_sources s ON n.id=s.item_id
                WHERE n.kind='bulletin' AND n.status IN ('pending','approved','queued')
                  AND coalesce(s.expires_at,n.created_at+7200)<=?""", (now,),
        ).fetchall()
        if not expired:
            return
        with self.transaction():
            for row in expired:
                if row["source_id"] and sources_for:
                    source = self.selected_feed(row["id"], row, sources_for(row["channel"]), commit_at=now)
                    if source and source["expires_at"] > now:
                        continue
                self.db.execute(
                    "UPDATE newsroom_items SET status='expired', updated_at=? WHERE id=?", (now, row["id"]),
                )
                if row["aired_segment_id"]:
                    self.db.execute(
                        """UPDATE segments SET status='cancelled' WHERE id=? AND status='queued'""",
                        (row["aired_segment_id"],),
                    )

    def expire_bulletin(self, segment_id: str, now: float):
        with self.transaction():
            self.db.execute(
                """UPDATE newsroom_items SET status='expired',updated_at=?
                   WHERE aired_segment_id=? AND status IN ('queued','aired')""", (now, segment_id),
            )
            self.finish_segment(segment_id, SegmentStatus.CANCELLED, now)

    def segment_news(self, seg_id: str) -> dict | None:
        row = self.db.execute(self._NEWS_QUERY + " WHERE n.aired_segment_id=?", (seg_id,)).fetchone()
        return self._news_detail(row) if row else None

    def only_queued_bulletins(self, channel: str, host: str | None = None) -> bool:
        """Exclude the named reader for delivery, allow any reader when recovering a clock."""
        return self.db.execute(
            """SELECT 1 FROM segments line WHERE line.channel=? AND line.status='queued'
               AND ((?2 IS NOT NULL AND line.speaker IS ?2) OR (
                   NOT EXISTS (SELECT 1 FROM newsroom_items n
                               WHERE n.aired_segment_id=line.id AND n.status='queued')
                   AND NOT EXISTS (SELECT 1 FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
                                   WHERE s.voice_segment_id=line.id AND s.state='queued'
                                     AND json_type(v.copy_json, '$.newsroom') IS NOT NULL)
               )) LIMIT 1""", (channel, host),
        ).fetchone() is None

    def has_queued_news(self, channel: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM newsroom_items WHERE channel=?1 AND status='queued'
               UNION ALL
               SELECT 1 FROM segments line
               JOIN radio_scripts s ON s.voice_segment_id=line.id
               JOIN radio_script_versions v USING(script_id,revision)
               WHERE line.channel=?1 AND line.status='queued' AND s.state='queued'
                 AND json_type(v.copy_json, '$.newsroom') IS NOT NULL LIMIT 1""", (channel,),
        ).fetchone() is not None

    @staticmethod
    def news_deadline(item: dict) -> float | None:
        if item["kind"] != NewsroomKind.BULLETIN:
            return None
        if source := item.get("source"):
            return source["expires_at"]
        return item["created_at"] + 7200

    def create_newsroom_item(
        self,
        *,
        channel: str = "main",
        kind: NewsroomKind,
        author: str,
        title: str,
        body: str,
        spoken_text: str | None = None,
        priority: int = 1,
        status: NewsroomStatus = NewsroomStatus.PENDING,
        handled_by: str | None = None,
        aired_segment_id: str | None = None,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        clean_author = handle(author)
        clean_title = plain(title, 140)
        clean_body = plain(body, 1200)
        clean_spoken = plain(spoken_text, 480) if spoken_text else None
        prio = max(1, min(int(priority), 5))
        ts = time.time() if now is None else now
        item_id = identity("radio-newsroom-v1", cid, kind.value, clean_author, clean_title, ts, os.urandom(8).hex())
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO newsroom_items(
                    id, channel, kind, author, title, body, spoken_text, priority,
                    status, handled_by, aired_segment_id, created_at, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    item_id, cid, kind.value, clean_author, clean_title, clean_body, clean_spoken, prio,
                    status.value, handled_by, aired_segment_id, ts, ts,
                ),
            )
        return self.get_newsroom_item(item_id)

    def get_newsroom_item(self, item_id: str) -> dict | None:
        if not isinstance(item_id, str):
            return None
        row = self.db.execute(self._NEWS_QUERY + " WHERE n.id = ?", (item_id,)).fetchone()
        return self._news_detail(row) if row else None

    def wire_item_id(self, channel: str, url: str) -> str | None:
        """Only news_sources owns the current (channel, URL) pair after a correction."""
        row = self.db.execute(
            "SELECT item_id FROM news_sources WHERE channel=? AND url=?", (channel, url),
        ).fetchone()
        return row[0] if row else None

    _NEWS_QUERY = """SELECT n.*, s.source_id, s.publisher, s.url, s.published_at, s.expires_at, s.verified_at,
                             c.source_json, c.superseded_by, prior.item_id AS replaces
                      FROM newsroom_items n LEFT JOIN news_sources s ON n.id=s.item_id
                      LEFT JOIN news_corrections c ON c.item_id=n.id
                      LEFT JOIN news_corrections prior ON prior.superseded_by=n.id"""

    @staticmethod
    def _news_detail(row) -> dict:
        item = dict(row)
        source = {k: item.pop(k) for k in ("source_id", "publisher", "url", "published_at", "expires_at", "verified_at")}
        archived = item.pop("source_json")
        if archived:
            source = json.loads(archived)
        else:
            del item["superseded_by"]
        if item["replaces"] is None:
            del item["replaces"]
        if source["source_id"] is not None:
            item["source"] = source
            item["untrusted_content"] = True
        return item

    def _visible_news(self, channel, status, kind, now, sources):
        """Project cross-post credit and expiry before filtering and pagination."""
        clauses, values = [], []
        if channel is not None:
            clauses.append("n.channel = ?")
            values.append(slug(channel, "channel"))
        if kind is not None:
            clauses.append("n.kind = ?")
            values.append(kind.value)
        if status is not None:
            # Only open rows can change state in the read view.
            if status in (NewsroomStatus.EXPIRED, NewsroomStatus.DISMISSED):
                clauses.append("n.status IN (?, 'pending', 'approved', 'queued')")
            else:
                clauses.append("n.status = ?")
            values.append(status.value)
        where = f" WHERE {' AND '.join(clauses)}" if clauses else ""
        sql = self._NEWS_QUERY + where + " ORDER BY n.priority DESC, n.created_at DESC"
        for row in self.db.execute(sql, values):
            item = self._news_detail(row)
            if item["status"] in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED, NewsroomStatus.QUEUED):
                if sources is not None and item.get("source"):
                    source = self.selected_feed(item["id"], item["source"], sources.get(item["channel"], ()))
                    if not source:
                        item["status"] = NewsroomStatus.DISMISSED.value
                    else:
                        item["source"] = source
                deadline = self.news_deadline(item)
                if (item["status"] != NewsroomStatus.DISMISSED and deadline is not None
                        and now is not None and now >= deadline):
                    item["status"] = NewsroomStatus.EXPIRED.value
            if status is None or item["status"] == status:
                yield item

    def list_newsroom_items(
        self,
        *,
        channel: str | None = None,
        status: NewsroomStatus | None = None,
        kind: NewsroomKind | None = None,
        limit: int = 30,
        now: float | None = None,
        sources: dict[str, tuple[str, ...]] | None = None,
    ) -> list[dict]:
        rows = self._visible_news(channel, status, kind, now, sources)
        return list(islice(rows, max(1, min(int(limit), 100))))

    def update_newsroom_item(
        self,
        item_id: str,
        *,
        status: NewsroomStatus,
        handled_by: str,
        aired_segment_id: str | None = None,
        spoken_text: str | None = None,
        now: float | None = None,
    ) -> dict | None:
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE newsroom_items
                SET status = ?, handled_by = ?, aired_segment_id = COALESCE(?, aired_segment_id),
                    spoken_text = COALESCE(?, spoken_text), updated_at = ?
                WHERE id = ? AND status IN (?, ?)
                """,
                (
                    status.value,
                    handled_by,
                    aired_segment_id,
                    spoken_text,
                    ts,
                    item_id,
                    NewsroomStatus.PENDING.value,
                    NewsroomStatus.APPROVED.value,
                ),
            )
            if cur.rowcount != 1:
                return None
        return self.get_newsroom_item(item_id)

    def pending_newsroom_count(self, channel: str | None = None, *, now: float | None = None, sources=None) -> int:
        return sum(1 for _ in self._visible_news(channel, NewsroomStatus.PENDING, None, now, sources))

    def segment_roles(self, ids: list[str]) -> dict[str, str]:
        """Look up actual roles for a live segment or a whole page of aired scripts."""
        if not ids:
            return {}
        placeholders = ",".join("?" for _ in ids)
        rows = self.db.execute(
            f"""SELECT aired_segment_id, 'newsroom' FROM newsroom_items
                WHERE aired_segment_id IN ({placeholders})
                UNION ALL
                SELECT accepted_segment_id, 'standby' FROM standby_offers
                WHERE accepted_segment_id IN ({placeholders})
                UNION ALL
                SELECT t.track_segment_id, 'standby' FROM track_intros t
                JOIN standby_offers o ON o.accepted_segment_id=t.intro_segment_id
                WHERE t.track_segment_id IN ({placeholders})""",
            [*ids, *ids, *ids],
        )
        return dict(rows)


    def queued_song_after(self, channel: str, intro_id: str) -> str | None:
        row = self.db.execute(
            """SELECT s.id FROM segments s JOIN track_intros t ON t.track_segment_id=s.id
               WHERE s.channel=? AND s.status=? AND t.intro_segment_id=? LIMIT 1""",
            (channel, SegmentStatus.QUEUED.value, intro_id),
        ).fetchone()
        return row["id"] if row else None

    def is_relief_segment(self, segment_id: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM standby_offers WHERE accepted_segment_id IN
               (?1, (SELECT intro_segment_id FROM track_intros WHERE track_segment_id=?1))
               LIMIT 1""", (segment_id,),
        ).fetchone() is not None

    def standalone_voice(self, segment_id: str) -> bool:
        """Exclude paired introductions and replies even after their original duty ends."""
        return self.segment_role(segment_id) is None and self.db.execute(
            """SELECT 1 WHERE NOT EXISTS (SELECT 1 FROM track_intros WHERE intro_segment_id=?1)
               AND NOT EXISTS (SELECT 1 FROM listener_requests WHERE reply_segment_id=?1)
               AND NOT EXISTS (SELECT 1 FROM panel_asks WHERE ask_segment_id=?1)""", (segment_id,),
        ).fetchone() is not None

    def segment_role(self, segment_id: str) -> str | None:
        if not isinstance(segment_id, str) or not segment_id:
            return None
        return self.segment_roles([segment_id]).get(segment_id)

    # ---- Patchbay Signal Outbox ----

    def last_calendar_delivery(self, binding: str, channel: str) -> tuple[str, str] | None:
        row = self.db.execute(
            """SELECT id, json_extract(payload_json, '$.edition') FROM signals
                WHERE coalesce_key=? AND binding=? AND delivered_at IS NOT NULL
                ORDER BY delivered_at DESC, rowid DESC LIMIT 1""",
            (f"calendar_review:{channel}", binding),
        ).fetchone()
        return (row[0], row[1]) if row else None

    @staticmethod
    def _signal_id(binding: str, kind: SignalKind, dedup_key: str) -> str:
        return identity("radio-sig-v2", binding, kind.value, dedup_key)

    def prepare_during_voice(self, binding: str, payload: dict, key: str, now: float):
        """A reinstall may swap the shared cue and a dedicated microphone mid-sentence."""
        kind = SignalKind.BREAK_DUE
        other = binding_id("mic", payload["host"]) if binding == "cue" else "cue"
        with self.transaction():
            if self.db.execute("SELECT 1 FROM signals WHERE id=?",
                               (self._signal_id(other, kind, key),)).fetchone():
                # A cancelled review may still need to restore that same delivery.
                binding = other
            self.enqueue_signal(
                binding=binding, kind=kind, payload=payload, dedup_key=key,
                coalesce_key=f"break:{payload['channel']}:{payload['host']}", now=now,
            )

    def needs_signal(self, binding: str, kind: SignalKind, key: str) -> bool:
        """Plan a new or superseded delivery without resetting a receipt or retry."""
        row = self.db.execute(
            "SELECT delivered_at, terminal_error FROM signals WHERE id=?",
            (self._signal_id(binding, kind, key),),
        ).fetchone()
        return row is None or (row["delivered_at"] is None and row["terminal_error"] == "superseded")

    def prepare_incoming_shift(self, payload: dict, now: float):
        # A cover can release the slot between ticks. Consult the actual
        # receipt, including a cancellation since the previous tick.
        binding = binding_id("mic", payload["host"])
        kind = SignalKind.SHIFT_PREPARE
        key = identity("shift-prepare", payload["channel"], payload["slot_start"], payload["slot_end"])
        if not self.needs_signal(binding, kind, key):
            return
        self.enqueue_signal(
            binding=binding, kind=kind, payload=payload, dedup_key=key, now=now,
            coalesce_key=f"shift-prepare:{payload['channel']}", restore_superseded=True,
        )

    def preparation_cued(self, ask: dict, outputs: set[str], until: float, *, delivered_only: bool = False) -> bool:
        """A panel wait may count a pending send. A second cue requires an earlier receipt."""
        if ask["state"] == AskState.OPEN:
            route = binding_id("panel", ask["guest"])
            signal = self._signal_id(route, SignalKind.PANEL_ASK, f"ask:{ask['id']}")
            flag = "$.prepare"
        else:
            route = binding_id("mic", ask["host"])
            signal = self._signal_id(route, SignalKind.PANEL_REPLY, f"reply:{ask['id']}:accept")
            flag = "$.prepared"
        row = self.db.execute(
            """SELECT delivered_at, next_attempt_at, return_binding FROM signals
               WHERE id=? AND terminal_error IS NULL AND json_type(payload_json, ?)='true'""",
            (signal, flag),
        ).fetchone()
        if delivered_only:
            return bool(row and row["delivered_at"] is not None and row["delivered_at"] < until)
        return bool(row and (row["delivered_at"] is not None or
                             (row["next_attempt_at"] < until and (row["return_binding"] or route) in outputs)))

    def activate_prepared_invitation(self, guest: str, dedup_key: str, now: float, *, outputs: set[str]) -> bool:
        """At playout, keep any delivery that could already have reached Patchbay."""
        panel = binding_id("panel", guest)
        sig_id = self._signal_id(panel, SignalKind.PANEL_ASK, dedup_key)
        with self.transaction():
            if not self.db.execute(
                "SELECT 1 FROM signals WHERE id=? AND json_type(payload_json,'$.prepare')='true'",
                (sig_id,),
            ).fetchone():
                return False
            # A long song may use up the entire preparation retry budget.
            # Start one live budget without replacing the wire, event or
            # cumulative attempt count, even for a send already in flight.
            cur = self.db.execute(
                """UPDATE signals SET next_attempt_at=?, terminal_error=NULL, live_retry_base=attempts
                   WHERE id=? AND delivered_at IS NULL AND live_retry_base IS NULL
                     AND (terminal_error IS NULL OR terminal_error IN ('superseded', 'max_attempts'))""",
                (now, sig_id),
            )
            if cur.rowcount and panel not in outputs and self._share_unsent_invitation(sig_id, now, outputs):
                return True
        if cur.rowcount:
            self.notify_signal_listeners()
        # A delivered or permanently rejected cue also owns the invitation.
        # Do not issue a second event through the shared channel.
        return True

    def recheck_unwired_invitations(self, now: float, outputs: set[str]):
        """Wake a newly connected output without shortening transport backoff."""
        if not outputs:
            return
        # A first send may be waiting on the one-second missing-output poll.
        # Retry a failed send early only when moving to the shared cue.
        self.db.execute(
            """WITH installed AS (SELECT value FROM json_each(?))
               UPDATE signals SET next_attempt_at=?
               WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at>?
                 AND kind=? AND reserved=1 AND live_retry_base IS NOT NULL
                 AND ((attempts=0 AND COALESCE(return_binding, binding) IN installed)
                      OR ('cue' IN installed AND NOT EXISTS (
                          SELECT 1 FROM installed WHERE value IN (signals.binding, signals.return_binding))))""",
            (json.dumps(sorted(outputs)), now, now, SignalKind.PANEL_ASK),
        )

    def _share_unsent_invitation(self, signal_id: str, now: float, outputs: set[str]) -> bool:
        """Replace a never-dispatched private wake after its question went live."""
        if "cue" not in outputs:
            return False
        with self.transaction():
            row = self.db.execute(
                """SELECT binding, return_binding, payload_json FROM signals
                   WHERE id=? AND kind=? AND reserved=1 AND terminal_error IS NULL
                     AND live_retry_base IS NOT NULL AND delivered_at IS NULL""",
                (signal_id, SignalKind.PANEL_ASK),
            ).fetchone()
            # If only the return cable disappeared, wait for it. If only
            # the panel output disappeared, the assigned return still works.
            if not row or row["binding"] in outputs or row["return_binding"] in outputs:
                return False
            self.db.execute(
                "UPDATE signals SET terminal_error='rerouted' WHERE id=?",
                (signal_id,),
            )
            payload = json.loads(row["payload_json"])
            payload.pop("prepare", None)
            self.enqueue_signal(binding="cue", kind=SignalKind.PANEL_ASK, payload=payload,
                                dedup_key=f"ask:{payload['ask_id']}", now=now)
        return True

    # These calls can resume after a script review. Match the original
    # payload both when accepting late results and when restoring a retry.
    _RESUMABLE_BREAK_SQL = f"""(
        json_extract(signals.payload_json,'$.reason')='station_fill'
        OR (signals.kind='{SignalKind.BREAK_DUE.value}'
            AND json_extract(signals.payload_json,'$.reason')='prepare_script'
            AND json_type(signals.payload_json,'$.voice_segment_id')='text')
    )"""

    def enqueue_signal(
        self,
        *,
        binding: str,
        kind: SignalKind,
        payload: dict,
        dedup_key: str,
        coalesce_key: str | None = None,
        restore_superseded: bool = False,
        now: float | None = None,
    ) -> str:
        ts = time.time() if now is None else now
        sig_id = self._signal_id(binding, kind, dedup_key)
        prio = _signal_priority(kind)
        # The same host call may become due again after review dispatch
        # fails. Preserve its wire and payload, including on a late receipt.
        restore_reason = "superseded" if restore_superseded else None
        if kind in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER):
            restore_reason = "primary_returned"
        inserted = False
        with self.transaction():
            existing = self.db.execute(
                "SELECT delivered_at, terminal_error FROM signals WHERE id = ?", (sig_id,)
            ).fetchone()
            if existing and (restore_reason is None or existing["delivered_at"] is not None
                             or existing["terminal_error"] != restore_reason):
                return sig_id
            if coalesce_key:
                self.db.execute(
                    """
                    UPDATE signals SET terminal_error = 'superseded'
                    WHERE coalesce_key = ? AND delivered_at IS NULL AND terminal_error IS NULL AND id != ?
                    """,
                    (coalesce_key, sig_id),
                )
            # A live private invitation can also lose its output before its
            # first send. Its live retry window has already started.
            private_ask = kind == SignalKind.PANEL_ASK and binding != "cue"
            story_cue = kind == SignalKind.BREAK_DUE and payload.get("prepare_story") is True
            live_base = 0 if private_ask and not payload.get("prepare") else None
            cur = self.db.execute(
                f"""
                INSERT INTO signals(
                    id, binding, kind, priority, coalesce_key, payload_json,
                    created_at, attempts, next_attempt_at, reserved, live_retry_base
                ) VALUES(?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET terminal_error=NULL,
                    next_attempt_at=CASE WHEN {self._RESUMABLE_BREAK_SQL}
                        THEN max(signals.next_attempt_at,excluded.next_attempt_at)
                        ELSE excluded.next_attempt_at END
                WHERE delivered_at IS NULL AND terminal_error=?
                """,
                (sig_id, binding, kind.value, prio, coalesce_key, json.dumps(payload, ensure_ascii=False),
                 ts, ts, int(private_ask or story_cue), live_base, restore_reason),
            )
            inserted = cur.rowcount == 1
            # Signal identity always includes the original role. Save the wire
            # in this transaction once, even if a future installer toggles steer.
            target = self._return_outputs.get(binding)
            if inserted and not existing and kind == SignalKind.BREAK_REMINDER and payload.get("standby_unfilled"):
                # NULL means that the presenter received the reminder on the regular mic.
                prior = self.db.execute(
                    "SELECT return_binding FROM signals WHERE id=? AND binding=? AND kind=? AND delivered_at IS NOT NULL",
                    (payload["reminder_id"], binding, kind),
                ).fetchone()
                if prior is None:
                    raise ValueError("Standby outcome needs the delivered presenter reminder")
                target = prior["return_binding"]
            if inserted and not existing and target and (
                kind in (SignalKind.SHIFT_PREPARE, SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.PANEL_ASK,
                         SignalKind.PANEL_REPLY, SignalKind.BREAK_REMINDER)
                or (kind == SignalKind.BREAK_DUE and payload.get("reason") in
                    ("prepare_script", "pre_break", "panel_timeout", "panel_unavailable"))
            ):
                self.db.execute("UPDATE signals SET return_binding=? WHERE id=?", (target, sig_id))
        if inserted:
            self.notify_signal_listeners()
        return sig_id

    def urgent_return_calls(self, destination: str, now: float) -> list[dict]:
        rows = self.db.execute(
            """SELECT * FROM signals WHERE return_binding=? AND priority>?
               AND delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at<=?""",
            (destination, _signal_priority(SignalKind.SHIFT_PREPARE), now),
        )
        return [dict(row) for row in rows]

    def pending_signals_count(self) -> int:
        row = self.db.execute(
            "SELECT COUNT(*) AS c FROM signals WHERE delivered_at IS NULL AND terminal_error IS NULL"
        ).fetchone()
        return int(row["c"]) if row else 0

    def _receipt_watch(self, ids: set[str], current: Callable[[dict], bool] | None = None) -> dict[str, bool]:
        """Map unconfirmed calls to pending (True) or resumable (False)."""
        if not ids:
            return {}
        # A prepared invitation can exhaust its first budget before going
        # live. Review, editorial or presenter changes can also pause a call.
        # A panel withdrawal takes effect even while the HTTP reply is in flight.
        rows = self.db.execute(
            """SELECT * FROM signals
               WHERE id IN (SELECT value FROM json_each(:ids)) AND delivered_at IS NULL
                 AND (kind NOT IN (:ask,:reply) OR EXISTS (
                     SELECT 1 FROM panel_asks a
                     WHERE a.id=json_extract(signals.payload_json,'$.ask_id')
                       AND ((signals.kind=:ask AND a.state='open')
                         OR (signals.kind=:reply AND a.state IN ('answered','declined')))))
                 AND (terminal_error IS NULL OR (kind IN (:due,:reminder) AND terminal_error='primary_returned')
                      OR (kind IN (:news,:incoming) AND terminal_error='superseded')
                      OR (kind=:ask AND live_retry_base IS NULL
                          AND terminal_error IN ('superseded','max_attempts')
                          AND json_type(payload_json,'$.prepare')='true'))""",
            {"ids": json.dumps(list(ids)), "ask": SignalKind.PANEL_ASK, "reply": SignalKind.PANEL_REPLY,
             "due": SignalKind.BREAK_DUE, "reminder": SignalKind.BREAK_REMINDER,
             "news": SignalKind.NEWSROOM_BRIEF, "incoming": SignalKind.SHIFT_PREPARE},
        )
        return {row["id"]: row["terminal_error"] is None and (current is None or current(dict(row)))
                for row in rows}

    def _report_mismatches(self, ids: set[str], current) -> int:
        watch = self._receipt_watch(ids, current)
        for signal_id, pending in watch.items():
            # A cover can be released before the handover. A conflicting
            # receipt received during the cover still belongs to this ID.
            if not self._receipt_mismatches.get(signal_id):
                self._receipt_mismatches[signal_id] = pending
                if pending:
                    LOG.warning("Patchbay retained a different event ID. Check the MASC and Radio "
                                "webhook versions before resending. The original delivery remains unconfirmed.")
        return sum(watch.values())

    def receipt_mismatches_pending(self, current=None) -> int:
        return self._report_mismatches(set(self._receipt_mismatches), current)

    def note_receipt_mismatch(self, signal_id: str, *, current=None) -> None:
        if self._receipt_mismatches.get(signal_id):
            return
        retained = self._receipt_watch(set(self._receipt_mismatches))
        self._receipt_mismatches = {sid: self._receipt_mismatches[sid] for sid in retained}
        self._report_mismatches({signal_id}, current)

    def controller_attached(self) -> None:
        # Let the normal outbox run the query off the handshake path.
        self.controller_generation += 1
        self.notify_signal_listeners()

    def recheck_live_calls(self, now: float) -> None:
        """After reconnect, re-evaluate failed time-sensitive calls on their original wire."""
        if self._checked_controller == self.controller_generation or self.mode() != PlaybackMode.LIVE:
            return
        self.db.execute(
            """UPDATE signals SET next_attempt_at=?
               WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at>?
                 AND attempts>0 AND created_at<=? AND kind IN (SELECT value FROM json_each(?))""",
            (now, now, now, json.dumps(LIVE_CALLS)),
        )
        self._checked_controller = self.controller_generation

    def due_signals(self, now: float, limit: int = 20, *, exclude: frozenset[SignalKind] = frozenset(),
                    busy: frozenset[str] = frozenset(), prepare_panel: bool = False) -> list[dict]:
        # Filter before LIMIT so paused cues cannot hide human requests.
        # Turning off preparation leaves queued invitations pending until playout.
        if self.mode() != PlaybackMode.LIVE:
            exclude = exclude.union(LIVE_ONLY_SIGNALS)
        rows = self.db.execute(
            """
            SELECT * FROM signals
            WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at <= ?
              AND kind NOT IN (SELECT value FROM json_each(?))
              AND COALESCE(NULLIF(return_binding, ''), binding) NOT IN (SELECT value FROM json_each(?))
              AND (kind != ? OR (? AND json_type(payload_json, '$.prepare')='true') OR NOT EXISTS (
                  SELECT 1 FROM panel_asks a JOIN segments s ON s.id=a.ask_segment_id
                  WHERE a.id=json_extract(signals.payload_json, '$.ask_id')
                    AND a.state='open' AND s.status='queued' AND s.started_at IS NULL
              ))
            ORDER BY priority DESC, created_at ASC LIMIT ?
            """,
            (now, json.dumps(sorted(exclude)), json.dumps(sorted(busy)), SignalKind.PANEL_ASK,
             prepare_panel, max(1, min(int(limit), 50))),
        ).fetchall()
        return [dict(r) for r in rows]

    def hold_signal(self, signal: dict, now: float, *, expired: bool, outputs: set[str]):
        """Waiting on playout or a missing output does not consume an attempt."""
        # Reinstallation can also occur after the question starts but before
        # the first send. Let the pump reserve the new destination separately.
        if (not expired and signal["reserved"] and self.mode() == PlaybackMode.LIVE
                and self._share_unsent_invitation(signal["id"], now, outputs)):
            return
        self.db.execute(
            """UPDATE signals SET terminal_error=?, next_attempt_at=?
               WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL""",
            ("superseded" if expired else None, now + 1.0, signal["id"]),
        )

    def begin_signal_delivery(self, signal: dict) -> bool:
        """Record that this row may reach the transport before the send starts."""
        if not signal["reserved"]:
            return self.db.execute(
                """UPDATE signals SET reserved=0
                   WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL""",
                (signal["id"],),
            ).rowcount == 1
        # Commit the first payload and claim together. A crash after the
        # claim can leave attempts at zero even if the receiver got the cue.
        return self.db.execute(
            """UPDATE signals SET reserved=0, payload_json=?
               WHERE id=? AND reserved=1 AND attempts=? AND delivered_at IS NULL AND terminal_error IS NULL""",
            (signal["payload_json"], signal["id"], signal["attempts"]),
        ).rowcount == 1

    def signal_pending(self, signal_id: str) -> bool:
        return self.db.execute(
            "SELECT 1 FROM signals WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL",
            (signal_id,),
        ).fetchone() is not None

    def current_fill_call(self, channel: str, programme: str, host: str,
                          call_key: Callable[[str], str]) -> tuple[str, str, float] | None:
        """Recover the original call even when several clips passed before a restart."""
        # Walk actual starts backwards only through this break. Scheduled
        # notices and standby music can intervene without a presenter return.
        rows = self.db.execute(
            """SELECT s.id, s.programme_key, s.status, s.station_fill, s.standby_fill, p.category, s.speaker,
                      s.started_at, s.ends_at
               FROM segments s LEFT JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at IS NOT NULL ORDER BY s.started_at DESC, s.rowid DESC""",
            (channel,),
        )
        mic = binding_id("mic", host)
        current = None
        bulletin_start = None
        for row in rows:
            if row["programme_key"] != programme:
                break
            # A reviewed bulletin may reclaim an automatic fill during synthesis.
            # Other skips and operator stops must still end the break.
            reclaimed = (row["standby_fill"] and row["status"] == SegmentStatus.SKIPPED
                         and bulletin_start is not None and row["ends_at"] == bulletin_start)
            if not reclaimed and row["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED):
                break
            bulletin_start = None
            if not (row["station_fill"] or row["standby_fill"]):
                if row["category"] is not None:
                    continue
                # A bulletin from the newsroom can cover a gap. Only the
                # presenter's own reading returns their microphone.
                if row["speaker"] != host and self.segment_role(row["id"]) == "newsroom":
                    bulletin_start = row["started_at"]
                    continue
                break
            # A reinstall can remove the dedicated mic or add it in place
            # of the shared cue. The original wire still owns its receipts.
            key = call_key(row["id"])
            call = self.db.execute(
                """SELECT id, terminal_error, CASE WHEN json_extract(payload_json, '$.waiting_since')
                       BETWEEN COALESCE(json_extract(payload_json, '$.slot_start'), 0) AND created_at
                       THEN json_extract(payload_json, '$.waiting_since') ELSE created_at END AS waiting_since
                   FROM signals WHERE id IN (?, ?) ORDER BY rowid DESC LIMIT 1""",
                (self._signal_id(mic, SignalKind.BREAK_DUE, key),
                 self._signal_id("cue", SignalKind.BREAK_DUE, key)),
            ).fetchone()
            if not call:
                # The clock can run through a clip before the outbox catches up.
                continue
            if current is None:
                current = row["id"], call["id"], call["waiting_since"]
            elif call["terminal_error"] == "superseded":
                # A clip ended before dispatch. Keep the replacement's
                # delivery ID but count silence from the first unanswered call.
                current = current[0], current[1], min(current[2], call["waiting_since"])
            else:
                break
        return current

    def uncovered_fill_call(self, signal_id: str, channel: str, host: str, programme: str) -> sqlite3.Row | None:
        """A later song cue that reached this presenter covers the break."""
        return self.db.execute(
            """SELECT notice.binding, notice.delivered_at, notice.terminal_error,
                      json_extract(notice.payload_json,'$.segment_id') AS segment_id FROM signals AS notice
               WHERE notice.id=? AND notice.kind=?
                 AND json_extract(notice.payload_json, '$.reason')='station_fill'
                 AND NOT EXISTS (
                     SELECT 1 FROM signals AS cue
                     WHERE cue.coalesce_key=? AND cue.rowid > notice.rowid
                       AND cue.delivered_at IS NOT NULL AND cue.terminal_error IS NULL
                       AND json_extract(cue.payload_json, '$.programme_key')=?
                       AND json_extract(cue.payload_json, '$.track_segment_id') IS NOT NULL
                 )""",
            (signal_id, SignalKind.BREAK_DUE.value, f"break:{channel}:{host}", programme),
        ).fetchone()

    def reconcile_fill_call(self, signal_id: str, channel: str, host: str, programme: str,
                            *, now: float, reminder_seconds: int) -> tuple[SignalKind, str] | None:
        """Resume a suspended call, replace a missed cue or remind the presenter after delivery."""
        notice = self.uncovered_fill_call(signal_id, channel, host, programme)
        if notice is None:
            return None
        received = notice["delivered_at"]
        if received is None:
            if notice["terminal_error"] == "primary_returned":
                # A review redispatch suspended this revision. A pending
                # receipt still belongs to the old clip's ID and retry time.
                self.db.execute(
                    """UPDATE signals SET terminal_error=NULL
                       WHERE id=? AND delivered_at IS NULL AND terminal_error='primary_returned'""",
                    (signal_id,),
                )
                self.notify_signal_listeners()
            elif notice["terminal_error"] == "superseded":
                return SignalKind.BREAK_DUE, notice["binding"]
            return None
        if reminder_seconds > 0 and now >= received + reminder_seconds:
            return SignalKind.BREAK_REMINDER, notice["binding"]
        return None

    # Suspending a fill or solo cue during review does not recall a request
    # already on the wire. Only that delivery can settle its own ID. A
    # withdrawn review invitation or guest request remains closed. Settle
    # a superseded preparation or editorial request only on a definitive
    # outcome. The next calendar edition uses the last delivery on its line.
    _SETTLE_SIGNAL = f"""
        WHERE id=? AND delivered_at IS NULL AND (terminal_error IS NULL OR (
            terminal_error='primary_returned' AND kind IN (?, ?)
            AND {_RESUMABLE_BREAK_SQL})
            OR (terminal_error='superseded' AND (
                kind=? OR (kind=? AND json_extract(payload_json,'$.reason') IN
                    ('music_research','day_plan','reserve_needed','calendar_review')))))
    """

    def mark_signal_delivered(self, signal_id: str, receipt_id: str, now: float, *, current=None):
        recovering = (self._receipt_mismatches.get(signal_id)
                      and self._receipt_watch({signal_id}, current).get(signal_id))
        with self.transaction():
            settled = self.db.execute(
                "UPDATE signals SET delivered_at=?, receipt_id=?, terminal_error=NULL " + self._SETTLE_SIGNAL,
                (now, receipt_id, signal_id, SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER,
                 SignalKind.SHIFT_PREPARE, SignalKind.NEWSROOM_BRIEF),
            ).rowcount
        if settled:
            for script_id, entry in self.unread_reviews.items():
                if entry.delivery == signal_id:
                    self.unread_reviews[script_id] = replace(entry, retained_by=self.controller_generation)
                    break
            self._receipt_mismatches.pop(signal_id, None)
            if recovering:
                LOG.info("Patchbay confirmed a previously mismatched delivery on the original route.")

    def defer_signal(self, signal_id: str, until: float):
        """Waiting for a receiver is not a failed delivery attempt."""
        self.db.execute(
            "UPDATE signals SET next_attempt_at=? WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL",
            (until, signal_id),
        )

    def fail_signal(self, signal_id: str, now: float, *, terminal: str | None = None,
                    reserved_attempt: int | None = None, controller: int | None = None):
        """reserved_attempt names a claimed attempt that failed before sending."""
        with self.transaction():
            row = self.db.execute(
                "SELECT kind, attempts, live_retry_base FROM signals " + self._SETTLE_SIGNAL,
                (signal_id, SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER,
                 SignalKind.SHIFT_PREPARE if terminal else None,
                 SignalKind.NEWSROOM_BRIEF if terminal else None),
            ).fetchone()
            if row is None:
                return
            if reserved_attempt == row["attempts"]:
                # Nothing reached the transport. The next attempt can still
                # recheck a story cue or move an invitation to the shared cue.
                self.db.execute("UPDATE signals SET reserved=1 WHERE id=?", (signal_id,))
            attempts = row["attempts"] + 1
            failures = attempts - (row["live_retry_base"] or 0)
            if terminal is not None:
                self.db.execute(
                    "UPDATE signals SET attempts = ?, terminal_error = ? WHERE id = ?",
                    (attempts, terminal[:120], signal_id),
                )
            elif failures >= MAX_SIGNAL_ATTEMPTS:
                self.db.execute(
                    "UPDATE signals SET attempts = ?, terminal_error = 'max_attempts' WHERE id = ?",
                    (attempts, signal_id),
                )
            else:
                # A send can still be waiting for its receipt when the
                # replacement controller attaches. Only retry after failure.
                crossed_reconnect = (controller is not None and controller != self.controller_generation
                                     and row["kind"] in LIVE_CALLS)
                backoff = 0.0 if crossed_reconnect else min(300.0, float(2 ** min(failures, 8)))
                self.db.execute(
                    "UPDATE signals SET attempts = ?, next_attempt_at = ? WHERE id = ?",
                    (attempts, now + backoff, signal_id),
                )

    AUDIO_RETENTION_SECONDS = 7 * 24 * 3600

    @classmethod
    def queue_cutoff(cls, now: float) -> float:
        return now - cls.AUDIO_RETENTION_SECONDS

    def has_expired_queue(self, now: float) -> bool:
        # The partial index on active segments keeps this read off the archive.
        return self.db.execute(
            "SELECT 1 FROM segments WHERE status='queued' AND created_at < ? LIMIT 1",
            (self.queue_cutoff(now),),
        ).fetchone() is not None

    def expire_old_queue(self, now: float) -> list[str]:
        # Called inside the same transaction as cancellation of script receipts.
        # Include a song attached to an expired introduction from an older booth.
        expired = self.db.execute(
            """SELECT s.id FROM segments s
               LEFT JOIN track_intros t ON t.track_segment_id=s.id
               LEFT JOIN segments i ON i.id=t.intro_segment_id AND i.status='queued'
               WHERE s.status='queued' AND (s.created_at < ?1 OR i.created_at < ?1)""",
            (self.queue_cutoff(now),),
        ).fetchall()
        ids = [row["id"] for row in expired]
        # No ends_at for unplayed audio. Cancelling it must not restart retention.
        self.db.executemany(
            "UPDATE segments SET status='cancelled' WHERE id=? AND status='queued'",
            ((sid,) for sid in ids),
        )
        for sid in ids:
            ask = self.question_for_segment(sid)
            if ask:
                self._withdraw_question(ask["id"], "queue_expired", now)
            # A guest did accept this turn. Keep their decision and only
            # retire the pending host notice for the unplayed recording.
            reply = self.db.execute(
                "SELECT id FROM panel_asks WHERE reply_segment_id=? AND state=?",
                (sid, AskState.ANSWERED.value),
            ).fetchone()
            if reply:
                self._withdraw_panel_notice(SignalKind.PANEL_REPLY, reply["id"])
        return ids

    def _withdraw_question(self, ask_id: str, reason: str, now: float):
        if self.resolve_panel_ask(ask_id, AskState.WITHDRAWN, decline_reason=reason, now=now):
            self._withdraw_panel_notice(SignalKind.PANEL_ASK, ask_id)

    def recover_expired_panel_asks(self, now: float):
        # Older workers retired the audio alone. Never charge a guest with
        # missing a question the station did not play.
        with self.transaction():
            rows = self.db.execute(
                """SELECT a.id FROM panel_asks a JOIN segments q ON q.id=a.ask_segment_id
                   WHERE a.state='open' AND q.status='cancelled'
                     AND q.started_at IS NULL AND q.created_at < ?""",
                (self.queue_cutoff(now),),
            ).fetchall()
            for row in rows:
                self._withdraw_question(row["id"], "queue_expired", now)

    def _withdraw_panel_notice(self, kind: SignalKind, ask_id: str):
        self.db.execute(
            """UPDATE signals SET terminal_error='panel_withdrawn'
               WHERE kind=? AND delivered_at IS NULL AND terminal_error IS NULL
                 AND json_extract(payload_json, '$.ask_id')=?""",
            (kind.value, ask_id),
        )

    def retire_expired_audio(self, max_age_seconds: int = AUDIO_RETENTION_SECONDS, now: float | None = None,
                             *, protected: set[str] | None = None, library: set[str] | None = None) -> int:
        ts = time.time() if now is None else now
        active_rows = self.db.execute(
            """SELECT DISTINCT audio_file FROM segments WHERE audio_file IS NOT NULL
                 AND (status IN (?, ?) OR COALESCE(ends_at, started_at, created_at) >= ?)""",
            (SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value, ts - max_age_seconds),
        ).fetchall()
        active_names = {r["audio_file"] for r in active_rows if r["audio_file"]} | (library or set()) | (protected or set())
        removed = 0
        dir_fd = os.open(self.audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for entry in os.scandir(dir_fd):
                name = entry.name
                if not name.endswith(".mp3") or name in active_names:
                    continue
                try:
                    info = os.lstat(name, dir_fd=dir_fd)
                    if stat.S_ISREG(info.st_mode) and ts - info.st_mtime > max_age_seconds:
                        os.unlink(name, dir_fd=dir_fd)
                        removed += 1
                except OSError:
                    pass
        finally:
            os.close(dir_fd)
        return removed


# The live desk and the read-only daily edition must use the same feed and expiry rules.
def _observed_feed(db, item_id, current, allowed):
    """Use the longest original deadline among the configured, observed feeds."""
    if allowed is None:
        return current
    if not allowed:
        return None
    keep = current["source_id"] in allowed
    if keep and len(allowed) == 1:
        return current
    alternative = db.execute(
        """SELECT source_id, publisher, expires_at FROM news_feed_memberships
             WHERE item_id=? AND source_id IN (SELECT value FROM json_each(?))
             ORDER BY expires_at DESC, source_id LIMIT 1""", (item_id, json.dumps(allowed)),
    ).fetchone()
    if keep and (not alternative or current["expires_at"] >= alternative["expires_at"]):
        return current
    if not alternative:
        return None
    return {**current, **alternative}


def latest_by_feed(db, channel: str, now: float, selected) -> list[dict]:
    """One current lead per selected feed, newest first. A cross-post has one credit."""
    # Resolve each older cross-post against feeds that still need a
    # headline. Its usual feed may already have a newer story.
    remaining = list(selected)
    leads = []
    for row in _active_leads(db, channel, now, remaining):
        if len(row["url"]) > 240:
            continue
        remaining.remove(row["source_id"])
        leads.append({
            "id": row["id"], "title": row["title"], "status": row["status"], "untrusted_content": True,
            "source": {k: row[k] for k in ("source_id", "publisher", "url", "published_at", "expires_at")},
        })
        if not remaining:
            break
    return leads


def _active_leads(db, channel, now, selected):
    if selected is not None and not selected:
        return
    rows = db.execute(
        """SELECT n.id, n.title, n.status, s.publisher, s.url, s.published_at,
                  s.expires_at, s.source_id, s.verified_at
             FROM newsroom_items n JOIN news_sources s ON n.id=s.item_id
            WHERE n.channel=? AND n.status IN ('pending','approved')
              AND s.published_at<=?
            ORDER BY s.published_at DESC, n.id DESC""", (channel, now),
    )
    for row in rows:
        source = _observed_feed(db, row["id"], row, selected)
        if source and now < source["expires_at"]:
            yield source
