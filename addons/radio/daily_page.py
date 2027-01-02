"""Offline daily radio book. All text, including Keeper output, is untrusted."""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from datetime import datetime
from functools import cache
from html import escape
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tomllib
from urllib.parse import urlsplit

from fed_program import run_fed
from models import APPLE_SONG_RE, normalize_isrc, soundcloud_track_url, spotify_track_uri, video_id


CATEGORIES = {"ad": "제품 광고", "campaign": "캠페인", "promo": "짧은 코너", "original": "테마곡",
              "bumper": "전환", "signal": "시그널", "handover": "교대", "weather": "날씨", "traffic": "교통",
              "reserve": "예비 선곡", "voice": "발언", "track": "곡", "spot": "안내"}


def song_link(row):
    """Build the provider link from the recording ID. Never include local paths or extra parameters."""
    platform, key = row["source"], row["track_id"] or ""
    if platform == "youtube" and video_id(key) == key:
        return "https://www.youtube.com/watch?v=" + key
    if platform == "spotify" and (uri := spotify_track_uri(key)):
        return "https://open.spotify.com/track/" + uri.split(":")[-1]
    if platform == "apple_music" and APPLE_SONG_RE.fullmatch(key.removeprefix("apple:")):
        return "https://music.apple.com/us/song/" + key.removeprefix("apple:")
    if platform == "soundcloud":
        return soundcloud_track_url(row["url"]) or ""
    return ""


def duration(seconds):
    minutes, part = divmod(int(seconds), 60)
    return f"{minutes}분 {part}초" if minutes else f"{part}초"


@dataclass(frozen=True)
class Publication:
    html: bytes
    archive: bytes


@dataclass(frozen=True)
class Timing:
    refresh_seconds: float
    render_timeout_seconds: float


@cache
def timing() -> Timing:
    with Path(__file__).with_name("daily-edition.toml").open("rb") as source:
        settings = tomllib.load(source)
    if settings.keys() != {"refresh_seconds", "render_timeout_seconds"} or not all(
        type(value) in (float, int) and math.isfinite(value) and value > 0 for value in settings.values()
    ):
        raise ValueError("Daily edition intervals must be positive seconds")
    return Timing(**settings)


def text(value):
    return escape(str(value if value is not None else ""), quote=True)


def source(url):
    if not isinstance(url, str):
        return ""
    try:
        parsed = urlsplit(url)
        if (parsed.scheme == "https" and parsed.hostname and parsed.username is None and parsed.password is None
                and not any(ord(c) < 33 or c == "\\" for c in url)):
            return url
    except ValueError:
        pass
    return ""


def link(url, name=None):
    if not source(url):
        return ""
    label = text(url) if name is None else text(name) + " ↗"
    return f'<a href="{text(url)}" rel="noreferrer noopener" target="_blank">{label}</a>'


def working_copy(label, body):
    """Render the writer's explicit 〔headings〕 and bare HTTPS references as text."""
    parts = []
    for part in re.split(r"(〔[^〔〕\n]+〕|\s+)", body):
        if part.startswith("〔") and part.endswith("〕"):
            parts.append(f'<strong>{text(part)}</strong>')
        else:
            parts.append((link(part) if part.startswith("https://") else "") or text(part))
    return f'<div class="label">{text(label)}</div><p class="brief">{"".join(parts)}</p>'


def paragraph(label, value):
    if value is None or value == "":
        return ""
    return f'<div class="label">{text(label)}</div><p>{text(value)}</p>'


def sheet(headers, rows):
    return headers, list(rows)


def card(*, channel, tag, heading, caption, content, opened=False, audio=None):
    return {"channel": channel, "tag": tag, "heading": heading, "caption": caption,
            "content": content, "opened": opened, "audio": audio}


def _gaps(timeline, channel, start, end):
    """Complement of the union of the channel's positive intervals, within one programme."""
    through, previous = start, "편성 시작"
    for item in timeline:
        begin, finish = item["started_at"], item["ends_at"]
        if begin >= end:
            break
        if item["channel"] != channel or finish <= through:
            continue
        kind = item["category"] or item["kind"]
        label = "패널 답변" if item.get("is_panel") else CATEGORIES.get(kind, kind)
        if begin > through:
            yield through, begin, previous, label
        through, previous = finish, label
        if through >= end:
            return
    if through < end:
        yield through, end, previous, None


def _wait_text(pending, first):
    detail = "확인 불가" if first is None else f"{first:.3f}초"
    return f" · 답변 준비와 겹침 {pending:.3f}초 · 그중 첫 원고 전 {detail}"


def _overlap(left, right, spans):
    """Seconds in the union of start-ordered intervals inside one log gap."""
    through, total = left, 0.
    for start, end in spans:
        if start >= right:
            break
        begin = max(through, start)
        if end > begin:
            total += min(right, end) - begin
            if end >= right:
                break
            through = end
    return total


def _presenter_timing(row):
    """Split time at invitation creation, confirmed delivery and queue entry."""
    revision = row["presenter_revision"]
    if revision is None or not row["presenter_clock_valid"]:
        return "", (None, None, None, None, None)
    notified = row["review_notified_at"]
    delivered = row["review_delivered_at"]
    queued = row["queued_at"]
    wait = round(row["started_at"] - queued, 3)
    if delivered is None:
        note = "검수 전달 시각 미확인"
        dispatch = delivery = recording = None
    else:
        dispatch = round(notified - row["submitted_at"], 3)
        delivery = round(delivered - notified, 3)
        recording = round(queued - delivered, 3)
        note = (f"제출 후 최종 검수 알림 생성까지 {dispatch}초 · 알림 전달 {delivery}초 · "
                f"전달 후 녹음 등록까지 {recording}초")
    return (paragraph(f"방송까지 · {revision}판", f"{note} · 등록 후 방송까지 {wait}초"),
            (revision, dispatch, delivery, recording, wait))


_SERVICES = {"apple_music": "Apple Music", "spotify": "Spotify", "youtube": "YouTube", "soundcloud": "SoundCloud"}


class SongStarts:
    """Keep starts of a particular ID separate from comparisons using mutable catalogue data."""

    def __init__(self, air):
        self.exact = {}
        self.by_isrc = {}
        for item in air:
            if (item["kind"] != "track" or not item["track_id"] or item["ends_at"] is None
                    or item["ends_at"] <= item["started_at"]):
                continue
            channel = item["channel"]
            self.exact.setdefault((channel, item["track_id"]), []).append(item)
            if item.get("source") in _SERVICES and (code := normalize_isrc(item.get("catalogue_isrc"))):
                self.by_isrc.setdefault((channel, code), []).append(item)

    def comparisons(self, row, at):
        codes = Counter(normalize_isrc(song.get("catalogue_isrc")) for song in row["choices"])
        for song in row["choices"]:
            code = normalize_isrc(song.get("catalogue_isrc"))
            direct, others = self._compare(row, song, at, code if codes[code] == 1 else None)
            yield song, code, direct, others

    def _compare(self, row, song, at, code):
        channel = row["channel"]
        begin = row.get("from", row["start"])

        def within(item):
            t = item["started_at"]
            return begin <= t < row["end"] and song["chosen_at"] < t <= at

        direct = [item["started_at"] for item in self.exact.get((channel, song["track_id"]), ()) if within(item)]
        # Do not attribute a single start to several suggestions for the same ISRC.
        if not code or song.get("source") not in _SERVICES:
            return direct, []
        others = [item for item in self.by_isrc.get((channel, code), ())
                  if item["source"] != song["source"] and item["track_id"] != song["track_id"] and within(item)]
        return direct, sorted(others, key=lambda item: item["started_at"])


def _standalone_lines(air):
    """Group completed, approved lines by the booking heard on air."""
    groups = {}
    for item in air:
        if item.get("solo_key") and item["words"] and item["presenter_revision"] is not None:
            key = item["channel"], item["solo_key"], item["script_author"]
            groups.setdefault(key, []).append(item)
    return groups


class Book:
    def __init__(self, edition):
        self.edition = edition
        self.station = edition.station
        self.tz = self.station.tz()
        self.tabs = {}
        self.sheets = {}

    def when(self, stamp, pattern="%H:%M:%S"):
        return datetime.fromtimestamp(stamp, self.tz).strftime(pattern) if stamp is not None else ""

    def credit(self, person):
        return self.station.credits.get(person, person) if person else ""

    def section(self, key, label, hint, cards, headers, rows):
        self.tabs[key] = {"title": label, "help": hint, "cards": cards}
        self.sheets[key + ".csv"] = sheet(headers, rows)

    def choices(self, row, starts, export, related):
        chosen = row.get("choices")
        if not chosen:
            return ""
        channel = row["channel"]
        begin = row.get("from", row["start"])
        detail, matches = [], 0
        dated = "%Y-%m-%d %H:%M:%S %z"
        for position, (song, code, times, others) in enumerate(starts.comparisons(row, self.edition.at), 1):
            by = self.credit(song["chosen_by"])
            saved = self.when(song["chosen_at"], "%m.%d %H:%M")
            label = f'{position}. {song["artist"]} · {song["title"]}'
            caption = f"{by} · {saved} 선곡"
            if times:
                matches += 1
                caption += f" · 송출 시작 {self.when(min(times))}"
                if len(times) > 1:
                    caption += f" 외 {len(times) - 1}회"
            elif begin <= self.edition.at:
                caption += " · 선택한 ID로 시작한 기록 없음"
            if others:
                source = _SERVICES[song["source"]]
                first = others[0]
                caption += (f" · 다른 서비스에서 같은 ISRC {code} · {source} → {_SERVICES[first['source']]} "
                            f"{self.when(first['started_at'])}")
                if len(others) > 1:
                    caption += f" 외 {len(others) - 1}회"
                for item in others:
                    related.append([channel, self.when(row["start"], dated), row["title"], position,
                                    source, song["track_id"], code, _SERVICES[item["source"]], item["track_id"],
                                    self.when(item["started_at"], dated)])
            detail.append('<article class="box">' + paragraph(label, song["reason"])
                          + f'<small>{text(caption)}</small></article>')
            export.append([channel, self.when(row["start"], dated), row["title"], position, song["track_id"],
                           song["artist"], song["title"], by, self.when(song["chosen_at"], dated), song["reason"],
                           len(times) if begin <= self.edition.at else "", self.when(min(times), dated) if times else ""])
        intro = f"선곡 후보 {len(chosen)}개"
        if begin <= self.edition.at:
            intro += f" · 마지막 목록 변경 이후 이 시간대에 시작한 녹음 {matches}개"
        return paragraph(intro, "선택한 ID로 시작한 횟수입니다. 다른 서비스의 ISRC 일치는 보고서 작성 시점의 "
                         "카탈로그를 대조한 참고 정보로만 표시합니다.") + "".join(detail)

    def solo(self, row, lines, export, preview):
        if row["panel"] or not row["key"] or row["format"] != "hosted":
            return ""
        count = row["note"].get("story_after_songs")
        body = ""
        if count:
            picks = f"연이어 소개한 {count}곡" if count > 1 else "소개한 1곡"
            body = paragraph("제작 메모 · 이야기 차례",
                             f"진행자가 {picks}이 실제로 시작하면 이야기를 청합니다. "
                             "신청곡과 교대가 우선입니다.")
        if preview:
            return body
        start = row.get("from", row["start"])
        total = seconds = first = None
        if start <= self.edition.at and row.get("air_key"):
            key = row["channel"], row["air_key"], row["host"]
            heard = [item for item in lines.get(key, ()) if start <= item["started_at"] < row["end"]]
            total = len(heard)
            seconds = round(sum(item["audio_seconds"] for item in heard), 3)
            if heard:
                first = self.when(min(heard, key=lambda item: item["start_seq"])["started_at"])
            body += paragraph("회차 전체 · 곡을 붙이지 않은 진행 원고",
                              f"검수를 거쳐 끝까지 방송한 원고 {total}편 · {seconds}초"
                              + (f" · 첫 방송 {first}" if first else "")
                              + ". 이야기 요청 여부와 관계없이 셉니다.")
        finish = "24:00:00" if row["end"] == self.edition.end else self.when(row["end"])
        export.append((row["channel"], self.when(start), finish, row["title"],
                       self.credit(row["host"]), count, total, seconds, first))
        return body

    def schedule(self, air=(), *, preview=False):
        current, upcoming, past, rows = [], [], [], []
        missing, withdrawn = [], []
        starts, selections, related = SongStarts(air), [], []
        lines, solo = _standalone_lines(air), []
        at = self.edition.at
        for row in sorted(self.edition.programmes, key=lambda r: (r.get("from", r["start"]), r["channel"])):
            note = row["note"]
            channel = row["channel"]
            panel = " · ".join(self.credit(p) for p in row["panel"])
            host = self.credit(row["host"]) or ("낭독" if row["format"] == "reading" else "진행 미정")
            begin = self.when(row.get("from", row["start"]), "%H:%M")
            planned = self.when(row["start"], "%H:%M")
            finish = "24:00" if row["end"] == self.edition.end else self.when(row["end"], "%H:%M")
            active = row["start"] <= at < row["end"]
            state = row.get("brief_state") if preview else None
            status = "준비 메모 있음" if note else "회차 메모 없음"
            if state == "withdrawn":
                status = "제작진이 메모 철회"
            elif state == "replaced":
                status = "편성 변경 · 새 메모 필요"
            if not row["key"]:
                status = "낭독 편성" if row["format"] == "reading" else "진행 미정"
            phase = "현재 시간대" if active else "예정" if row["start"] > at else "지난 시간대"
            cards = current if active else upcoming if row["start"] > at else past
            body = paragraph("주제", row["topic"]) + paragraph("패널 후보", panel)
            if planned != begin:
                body += paragraph("편성 시각 변경", f"시간표의 시작은 {planned}입니다. 앞 방송이 끝난 {begin}부터 집계합니다.")
            direction = ('<div class="grid"><article>' + paragraph("청취자", row["audience"])
                     + paragraph("목표", row["aim"]) + paragraph("콘셉트", row["concept"])
                     + '</article><article>' + paragraph("선곡", row["sound"])
                     + paragraph("관점", row["lens"]) + paragraph("진행 방향", row["direction"]) + '</article></div>')
            author = self.credit(note.get("author"))
            prepared = self.when(note.get("prepared_at"), "%m.%d %H:%M")
            if note:
                body += working_copy(f'제작 메모 {row["version"]}판 · {author} · {prepared}', note["body"])
            elif state == "withdrawn":
                body += paragraph("준비 현황", "이 회차의 메모를 철회했습니다. 새 원고 요청에서 제외합니다.")
            elif state == "replaced":
                body += paragraph("준비 현황", "이 시간의 편성이 바뀌었습니다. 현재 출연진과 선곡을 보고 새 메모를 준비하세요.")
            elif row["key"]:
                body += paragraph("준비 현황", "이 회차에 유효한 메모가 아직 없습니다.")
            body += self.solo(row, lines, solo, preview)
            body += self.choices(row, starts, selections, related)
            if row.get("choices"):
                status += f' · 선곡 후보 {len(row["choices"])}개'
            body += direction
            research = note.get("music_research", {}).get("sources", {})
            references = []
            for item in research.values():
                url = source(item.get("url"))
                if url:
                    references.append(url)
                body += (paragraph("선곡 취재", " · ".join(str(item[k]) for k in ("artist", "title", "date") if item.get(k)))
                         + paragraph("취재 메모", item.get("fact") or item.get("reason"))
                         + link(url, item.get("publisher") or "자료 보기"))
            if excerpt := note.get("excerpt"):
                for k, title in (("transcript_url", "취재 원문"), ("corroboration_url", "교차 확인")):
                    if url := source(excerpt.get(k)):
                        references.append(url)
                        body += link(url, title)
            entry = card(channel=channel, tag=begin, heading=row["title"],
                         caption=f'{finish}까지 · {host} · {phase} · {status}', content=body, opened=active)
            cards.append(entry)
            if preview:
                if state == "withdrawn":
                    withdrawn.append(entry)
                elif row["key"] and not note:
                    missing.append(entry)
                continue
            rows.append([channel, begin, finish, row["title"], host, panel, row["topic"], row["audience"], row["aim"],
                         row["concept"], row["sound"], row["lens"], row["direction"], row["version"], author,
                         prepared, note.get("body"), " ".join(references), planned])
        if preview:
            self.tabs["programmes"] = {"title": "전체 편성", "cards": upcoming,
                                       "help": "패널은 초대 후보입니다. 준비한 곡도 방송 중에 바뀔 수 있습니다."}
            self.tabs["missing"] = {"title": "메모 없는 회차", "cards": missing,
                                    "help": "새로 준비할 회차입니다. 철회한 메모는 따로 모았습니다."}
            if withdrawn:
                self.tabs["withdrawn"] = {"title": f"철회한 회차 {len(withdrawn)}개", "cards": withdrawn,
                                          "help": "제작진이 메모를 거둔 회차입니다."}
            return
        # Put today's active and upcoming shows first. The CSV stays in airtime order.
        self.sheets["solo.csv"] = sheet(
            ("채널", "집계 시작", "종료", "프로그램", "진행", "현재 메모 연속 소개 곡 수",
             "곡 없는 원고 완주 수", "완주 원고 초", "첫 완주 원고 시작"), solo)
        self.sheets["choices.csv"] = sheet(
            ("채널", "편성 시작", "프로그램", "후보 순서", "녹음 ID", "가수", "곡", "선곡자", "목록 변경", "선곡 이유",
             "변경 후 회차 내 시작 횟수", "첫 시작"), selections)
        self.sheets["choice-references.csv"] = sheet(
            ("채널", "편성 시작", "프로그램", "후보 순서", "선곡 서비스", "선곡 ID", "발행 시점 카탈로그 ISRC",
             "송출 서비스", "송출 ID", "시작"), related)
        self.section("programmes", "방송별 준비", "현재 시간대와 다음 순서부터 보입니다. 실제 출연은 대담과 송출 기록에서 확인하세요.",
                     current + upcoming + past, ("채널", "시작", "종료", "방송", "진행", "패널 후보", "주제", "청취자", "목표", "콘셉트",
                             "음악", "관점", "진행 방향", "판본", "작성", "작성 시각", "제작 메모", "취재 자료", "편성 시작"), rows)

    def news(self, air):
        sections = {"politics": "정치", "world": "국제", "society": "사회", "culture": "문화",
                    "entertainment": "연예", "local": "지역"}
        cards, rows = [], []
        for row in air:
            if not row["words"]:
                continue
            channel, at = row["channel"], self.when(row["started_at"])
            if wire := row.get("wire"):
                if not wire["matched"]:
                    cards.append(card(channel=channel, tag=at, heading="뉴스 출처 확인 필요", caption="원문 연결 미확인",
                                      content=paragraph("발언 확인", "같은 채널과 시각의 발언표를 확인하세요.")))
                    rows.append([channel, "뉴스 출처 확인 필요", at, "", "", "", ""])
                    continue
                date = self.when(wire["published_at"], "%Y-%m-%d %H:%M:%S")
                changed = self.when(wire["changed_at"], "%Y-%m-%d %H:%M:%S")
                state = "뉴스 송출 · 변경 감지" if changed else "뉴스 송출"
                url = source(wire["url"])
                body = paragraph("방송 당시 제목", wire["title"]) + paragraph("송출한 발언", row["words"])
                if changed:
                    body += paragraph("피드 변경 감지", changed + "에 제목이나 발행 시각의 차이를 확인했습니다. "
                                      "다시 인용하기 전에 원문을 확인하세요.")
                body += link(url, "발행처 기사")
                cards.append(card(channel=channel, tag=at, heading=wire["publisher"],
                                  caption=f"{state} · 피드 시각 {date}", content=body))
                rows.append([channel, state, at, wire["publisher"], date, wire["title"], url])
                continue
            if not row["report"]:
                continue
            report = json.loads(row["report"])
            url = source(report.get("url"))
            body = paragraph("송출한 발언", row["words"]) + paragraph("검수한 보도 요지", report.get("fact"))
            body += link(url, "근거 보기")
            cards.append(card(channel=channel, tag=at[:5], heading=report.get("publisher"),
                              caption="보도 관련 발언 송출 · " + report.get("published_on", ""), content=body))
            rows.append([channel, "발언 송출", at, report.get("publisher"), report.get("published_on"), report.get("fact"), url])
        for row in self.edition.headlines:
            channel = row["channel"]
            section = sections.get(row["section"], row["section"])
            date = self.when(row["published_at"], "%m.%d %H:%M")
            state = "추천" if row["status"] == "approved" else "취재 후보"
            url = source(row["url"])
            body = paragraph("자료 유효 시각", self.when(row["expires_at"], "%m.%d %H:%M")) + link(url, "발행처 기사")
            cards.append(card(channel=channel, tag=section, heading=row["title"],
                              caption=f'{row["publisher"]} · {date} · {state}', content=body))
            rows.append([channel, state, "", row["publisher"], date, row["title"], url])
        self.section("news", "오늘의 안건", "뉴스 송출은 끝까지 읽은 보도입니다. 보도일에는 피드에 기록된 시각을 적었습니다. "
                     "취재 후보와 추천 기사에는 아직 방송하지 않은 자료가 포함됩니다.",
                     cards, ("채널", "구분", "발언 시각", "매체", "보도일", "제목 또는 요지", "출처"), rows)

    def presenter_return(self, reply, line):
        """Only use completed presenter copy already in this edition's spoken log."""
        if not line or not line["words"] or line["presenter_revision"] is None:
            return "", ("", "", None, None)
        start = self.when(line["started_at"])
        elapsed = line["started_at"] - reply["ends_at"]
        gap = offset = None
        detail = "시계 보정으로 간격 미상"
        if elapsed >= 0:
            gap = round(elapsed, 3)
            detail = f"패널 발언 종료 후 {gap}초 만에 시작"
            if line["presenter_clock_valid"]:
                offset = round(line["queued_at"] - reply["ends_at"], 3) or 0.0
                if line["queued_at"] == line["started_at"]:
                    detail = f"패널 발언 종료 {gap}초 후 등록과 함께 시작"
                elif offset:
                    detail += f" · 녹음 등록은 종료 {abs(offset)}초 " + ("전" if offset < 0 else "후")
                else:
                    detail += " · 패널 발언 종료 시점에 녹음 등록"
            else:
                detail += " · 녹음 등록 시점 미확인"
        label = f'{line["speaker_name"] or self.station.name} · {start} · {detail}'
        return paragraph(label, line["words"]), (start, line["words"], gap, offset)

    def playback(self, air):
        songs, tracks, pairs, dialogue, voices, spoken = [], [], [], [], [], []
        by_start = {item["start_seq"]: item for item in air if item["start_seq"]}
        outcomes = {"playing": "진행 중", "finished": "종료", "skipped": "중간 종료"}
        providers = {"spotify": "Spotify", "apple_music": "Apple Music", "youtube": "YouTube", "soundcloud": "SoundCloud"}
        for row in air:
            channel, at, person = row["channel"], self.when(row["started_at"]), row["speaker_name"] or self.station.name
            until = self.when(row["ends_at"])
            if row["kind"] == "track":
                artist, song = row["artist"] or "", row["song"] or row["title"]
                service = providers.get(row["source"], "방송국")
                url = song_link(row)
                state = outcomes[row["status"]]
                intro = row["intro"]
                body = paragraph("곡 소개 · " + self.when(row["intro_at"]), intro or "완료된 소개 기록이 없습니다.")
                body += paragraph("편성 시각", f"{at} – {until} · {state}") + link(url, service)
                songs.append(card(channel=channel, tag=at[:5], heading=song,
                                  caption=f"{artist} · {person} · {service}", content=body))
                tracks.append([channel, at, until, state, person, artist, song, service, url, self.when(row["intro_at"]), intro])
            if not row["words"]:
                continue
            seconds = round(row["ends_at"] - row["started_at"], 2)
            body = (paragraph("방송한 말", row["words"]) + paragraph("앞선 발언에 대한 회고", row["observation"])
                    + paragraph("이번에 바꾼 점", row["adjustment"]))
            timing, stages = _presenter_timing(row)
            voices.append(card(channel=channel, tag=at[:5], heading=person, caption=f"{at} – {until} · {seconds:g}초",
                               content=body + timing))
            spoken.append([channel, at, until, seconds, person, row["words"], row["observation"], row["adjustment"],
                           *stages])
            if row["question"]:
                start = self.when(row["question_at"], "%m.%d %H:%M:%S")
                elapsed = row["started_at"] - row["question_end"]
                gap = round(elapsed, 3) if elapsed >= 0 else ""
                timing = f"패널 발언까지 {gap:g}초" if elapsed >= 0 else "시계 보정으로 간격 미상"
                body = (paragraph(f'{row["presenter"]} · {start}', row["question"])
                        + paragraph(f"{person} · {at}", row["words"]))
                continuation, columns = self.presenter_return(row, by_start.get(row["return_seq"]))
                pairs.append(card(channel=channel, tag=at[:5], heading=f'{row["presenter"]} × {person}',
                                  caption=f'{row["turn_index"]}번째 대화 · {timing}', content=body + continuation))
                dialogue.append([channel, row["turn_index"], start, row["presenter"], row["question"], at, person,
                                 row["words"], gap, *columns])
        self.section("dialogue", "실제 대담", "패널이 말한 날에 기록합니다. 같은 대화에서 진행자가 곧바로 이어받은 "
                     "검수 원고는 끝까지 송출한 뒤 함께 보입니다. 간격은 방송국에서 기록한 시각으로 계산합니다.",
                     pairs, ("채널", "순서", "질문 시작", "진행", "질문", "답변 시작", "패널", "답변", "간격(초)",
                             "진행 재개 시각", "이어받은 말", "패널 종료부터 진행 재개(초)",
                             "패널 종료 기준 녹음 등록(초, 음수는 종료 전)"), dialogue)
        self.section("playlist", "선곡표", "방송국에서 시작한 곡과 그 직전 소개입니다. 개인 기기의 재생 성공 여부는 별도로 확인합니다.",
                     songs, ("채널", "시작", "종료 또는 예정", "상태", "담당", "가수", "곡명", "서비스", "링크", "소개 시각", "소개"), tracks)
        self.section("spoken", "방송 원고", "끝까지 나간 멘트입니다. 진행 원고의 검수 전달은 알림 수신이 확인된 시각입니다. "
                     "녹음 등록까지 검수 대기와 음성 제작이 포함됩니다. 방송 시작은 방송국의 기록입니다.",
                     voices, ("채널", "시작", "종료", "길이(초)", "출연자", "송출한 말", "회고", "바꾼 점",
                              "판본", "제출부터 최종 검수 알림 생성(초)", "알림 전달(초)",
                              "검수 전달부터 녹음 등록(초)", "녹음 등록부터 방송(초)"), spoken)
        return len(pairs), len(tracks)

    def review(self, reviews):
        results = {"approve": "승인", "revise": "수정 요청", "reselect": "재선곡 요청"}
        cards, rows = [], []
        for row in reviews:
            submitted = self.when(row["submitted_at"], "%m.%d %H:%M:%S")
            # Cancellations have no timestamp. A closed day's only reliable
            # fact is whether a verdict had been recorded by midnight.
            pending = row["awaiting"] and self.edition.at < self.edition.end
            result = results.get(row["decision"], "검수 대기" if pending else "판정 없음")
            reviewed = self.when(row["reviewed_at"], "%m.%d %H:%M:%S")
            by = self.credit(row["author"])
            editor = self.credit(row["reviewer"])
            elapsed = ""
            if reviewed or pending:
                elapsed = max(0, round((row["reviewed_at"] or self.edition.at) - row["submitted_at"], 1))
            body = paragraph("제출", submitted) + paragraph("판정", reviewed) + paragraph("편집 의견", row["feedback"])
            timing = " · " + duration(elapsed) if elapsed != "" else ""
            cards.append(card(channel=row["channel"], tag=submitted[-8:-3], heading=f'{by} · {row["revision"]}판',
                              caption=f"{result}{timing}　{editor}", content=body))
            rows.append([row["channel"], submitted, by, row["revision"], result, reviewed, editor, row["feedback"], elapsed])
        self.section("reviews", "제작 검수", "진행 원고의 판정과 편집 의견입니다. 승인 기록까지 걸린 시간에는 음성 제작이 포함될 수 있습니다. "
                     "미방송 패널 답변과 신청 사연은 제외했습니다.",
                     cards, ("채널", "제출", "작성자", "판본", "판정", "판정 시각", "검수자", "의견", "경과(초)"), rows)

    def materials(self, air):
        cards, rows = [], []
        plays = Counter((s["category"], s["title"]) for s in air if s["kind"] == "spot")
        for item in self.edition.materials:
            name, kind = item["title"], item["kind"]
            category = CATEGORIES.get(kind, kind)
            count = plays[kind, name]
            minute = item["minute"]
            time = f"매시 {minute:02d}분" if minute is not None else "순환"
            end = self.when(item["until"], "%Y.%m.%d %H:%M")
            body = paragraph("소재", item["text"]) + paragraph("사용 종료", end)
            body += paragraph("전체 채널의 같은 제목 송출", f"{count}회")
            channels = " ".join(item["channels"])
            cards.append(card(channel=channels, tag=category, heading=name, caption=f'{time} · {item["seconds"]:.1f}초',
                              content=body, audio=item["file"]))
            rows.append([channels, category, name, item["seconds"], time, end, count, item["text"]])
        self.section("breaks", "광고와 코너", "오늘 사용 기간이 겹치는 소재입니다. 원본은 방송국 기기에서만 미리 들을 수 있습니다.",
                     cards, ("채널", "종류", "제목", "길이(초)", "시각", "사용 종료", "같은 제목 시작 횟수", "소재"), rows)

    def unlogged(self, timeline):
        cards, rows = [], []
        for slot in self.edition.programmes:
            channel = slot["channel"]
            start = slot.get("from", slot["start"])
            end = min(slot["end"], self.edition.at)
            if end <= start:
                continue
            gaps = sorted(_gaps(timeline, channel, start, end), key=lambda g: g[0] - g[1])
            total = sum(b - a for a, b, _, _ in gaps)
            longest = gaps[0][1] - gaps[0][0] if gaps else 0
            ongoing = end < slot["end"]
            # A local hour can occur twice in the same programme.
            offset = self.when(start, "%z") != self.when(end, "%z")
            pattern = "%H:%M:%S %z" if offset else "%H:%M:%S"
            finish = "24:00:00" if end == self.edition.end else self.when(end, pattern)
            summary = (f"{self.when(start, pattern)} – {finish}"
                       f" · 누적 {total:.3f}초 · 최장 {longest:.3f}초" + (" · 집계 중" if ongoing else ""))
            body = paragraph("집계 시간", f"{end - start:.3f}초 중 송출 기록 {end - start - total:.3f}초")
            waits = [(opened, first, finish) for ch, opened, first, finish in self.edition.reply_waits
                     if ch == channel and start <= opened < end]
            preparation = [(a, z) for a, _, z in waits]
            first_drafts = [(a, m) for a, m, _ in waits if m is not None]
            unknown = [(a, z) for a, m, z in waits if m is None]
            waiting = initial = 0.
            for a, b, before, after in gaps:
                pending = _overlap(a, b, preparation)
                first = None if _overlap(a, b, unknown) else _overlap(a, b, first_drafts)
                waiting += pending
                initial = initial + first if initial is not None and first is not None else None
                stop = after or ("집계 시각" if ongoing else "편성 끝")
                left, right = (datetime.fromtimestamp(t, self.tz) for t in (a, b))
                rows.append([channel, slot["title"], left.isoformat(), right.isoformat(),
                             round(b - a, 6), before, stop, round(pending, 6),
                             round(first, 6) if first is not None else ""])
                if b - a >= 1:
                    # Keep the date attached until ZoneInfo resolves the UTC offset.
                    clocks = " – ".join(
                        t.isoformat(timespec="milliseconds").split("T", 1)[1]
                        if offset else t.time().isoformat(timespec="milliseconds")
                        for t in (left, right)
                    )
                    context = f"{before} → {stop}"
                    if pending:
                        context += _wait_text(pending, first)
                    body += paragraph(f"{clocks} · {b - a:.3f}초", context)
            if waiting:
                summary += _wait_text(waiting, initial)
            cards.append((longest, card(channel=channel, tag=self.when(start, "%H:%M"), heading=slot["title"],
                                        caption=summary, content=body)))
        cards.sort(key=lambda pair: -pair[0])
        self.section("unlogged", "송출 기록 공백",
                     "편성별로 기록이 가장 오래 비었던 순서입니다. 중간에 안내 한 건이라도 나갔다면 구간을 나눕니다. "
                     "이 편성에서 사전 검수용 초대를 열고 답변을 준비한 시간과 겹친 부분을 따로 셉니다. "
                     "원고가 있었으나 첫 제출 시각을 확인할 수 없으면 CSV의 마지막 칸은 비워 둡니다. "
                     "겹친 시간만으로 공백 원인을 판단할 수 없습니다. "
                     "기록으로 청취 기기의 무음을 판단할 수 없습니다. 1초 미만도 누적하며 ZIP의 unlogged.csv에 남깁니다.",
                     [item for _, item in cards],
                     ("채널", "방송", "시작", "종료", "기록 없음(초)", "직전", "직후 또는 집계 경계",
                      "답변 준비와 겹침(초)", "그중 첫 원고 전(초)"), rows)

    def intervals(self, timeline):
        # The receiver has its own continuity audio. A hole in the station
        # ledger alone cannot tell us what the listener heard.
        periods = []
        for slot in self.edition.programmes:
            channel, left = slot["channel"], slot.get("from", slot["start"])
            right = min(slot["end"], self.edition.at)
            if left >= right or slot["format"] == "reading":
                continue
            interludes = []
            for item in timeline:
                if item["channel"] != channel or item["started_at"] >= right or item["ends_at"] <= left:
                    continue
                if item["kind"] == "spot" or item["station_fill"]:
                    interludes.append(item)
                    continue
                gap_end = max(left, item["started_at"])
                if gap_end > left:
                    periods.append((left, gap_end, slot, interludes))
                left = min(right, item["ends_at"])
                # A clock correction can place the voice inside a longer
                # station clip. Its remaining time covers the following gap.
                interludes = [spot for spot in interludes if spot["ends_at"] > left]
            if right > left:
                periods.append((left, right, slot, interludes))
        cards, rows = [], []
        for start, end, slot, spots in sorted(periods, key=lambda r: r[0] - r[1]):
            channel = slot["channel"]
            cursor = start
            counts = Counter()
            covered = 0
            for spot in spots:
                left, right = max(spot["started_at"], cursor), min(spot["ends_at"], end)
                if right > left:
                    covered += right - left
                    cursor = right
                    counts[spot["category"] or spot["kind"]] += 1
            elapsed = end - start
            missing = max(0, elapsed - covered)
            a, b = self.when(start), self.when(end)
            if end == self.edition.end:
                b = "24:00:00"
            labels = " · ".join(f"{CATEGORIES.get(k, k)} {n}회" for k, n in counts.most_common())
            rows.append([channel, slot["title"], a, b, round(elapsed, 3), round(covered, 3), round(missing, 3), labels])
            if elapsed < 1:
                continue  # Subsecond joins remain measurable in the CSV.
            body = (paragraph("사이에 나간 소재", labels or "기록 없음")
                    + paragraph("방송국 소재가 채운 시간", duration(covered))
                    + paragraph("송출 기록이 없는 시간", f"{missing:.1f}초"))
            stamp = " · 집계 중" if end == self.edition.at and end < slot["end"] else ""
            cards.append(card(channel=channel, tag=a[:5], heading=slot["title"],
                              caption=f"{a} – {b} · {duration(elapsed)}{stamp}", content=body))
        self.section("intervals", "진행 공백",
                     "멘트와 정규곡 사이를 긴 순서로 봅니다. 방송국 소재와 송출 기록이 없는 시간을 따로 집계합니다. "
                     "수신기의 예비 재생은 포함되지 않습니다. 1초 미만은 CSV에서 확인하세요.",
                     cards, ("채널", "방송", "시작", "종료", "경과(초)", "방송국 소재(초)", "기록 없음(초)", "소재"), rows)

    def log(self, air):
        rows, cards = [], []
        names = {s["channel"]: s["channel"] for s in air}
        for channel, name in (names | self.station.channels).items():
            entries = [s for s in air if s["channel"] == channel]
            counts = Counter(s["category"] or s["kind"] for s in entries)
            words = sum(1 for s in entries if s["words"])
            body = paragraph("종류별 시작 횟수", " · ".join(
                f"{CATEGORIES.get(key, key)} {count}회" for key, count in counts.items()) or "없음")
            cards.append(card(channel=channel, tag="기록", heading=name,
                              caption=f"전체 {len(entries)}건 · 완료한 발언 {words}건", content=body))
        for s in air:
            rows.append([s["channel"], self.when(s["started_at"]), self.when(s["ends_at"]), s["category"] or s["kind"],
                         s["speaker_name"], s["status"], s["title"]])
        self.section("air", "송출 기록", "실제 시작 순서에 따른 전체 기록은 날짜별 ZIP의 air.csv에 있습니다. 청취 승인이나 녹음은 포함하지 않습니다.",
                     cards, ("채널", "시작", "종료 또는 예정", "종류", "표시 이름", "송출 상태", "제목"), rows)


def _page(book, stats):
    edition = book.edition
    return {"day": edition.day, "station": book.station.name, "motto": book.station.motto,
            "timezone": book.station.timezone, "timestamp": book.when(edition.at, "%m.%d %H:%M:%S"),
            "tabs": book.tabs, "stats": stats}


class DailyRenderTimeout(ValueError):
    """The station logs only the exception type, never a private document."""


class DailyEditionRefused(ValueError):
    """The companion understood the command but rejected this edition."""


class DailyCommandFailed(ValueError):
    """The companion could not run the command."""


def _render(program: str, request: dict) -> Publication:
    """One private snapshot in, one complete response out. The renderer has no station directory to open."""
    data = json.dumps(request, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
    try:
        run = run_fed([program, "radio-daily"], data, timeout=timing().render_timeout_seconds)
    except subprocess.TimeoutExpired as exc:
        raise DailyRenderTimeout("Daily edition timed out") from exc
    if run.returncode == os.EX_DATAERR:
        raise DailyEditionRefused("The publisher refused the edition")
    if run.returncode:
        raise DailyCommandFailed("The publisher could not run radio-daily")
    header, newline, body = run.stdout.partition(b"\n")
    frame = json.loads(header)
    if (not newline or not isinstance(frame, list) or len(frame) != 3 or frame[0] != request["kind"]
            or type(frame[1]) is not int or type(frame[2]) is not int or frame[1] <= 0 or frame[2] < 0
            or (frame[2] == 0) != (request["kind"] == "preview") or frame[1] + frame[2] != len(body)):
        raise ValueError("Invalid daily edition response")
    return Publication(body[:frame[1]], body[frame[1]:])


def render_preview(edition, *, program: str) -> bytes:
    book = Book(edition)
    book.schedule(preview=True)
    hosted = [row for row in edition.programmes if row["key"]]
    prepared = sum(bool(row["note"]) for row in hosted)
    stats = (("채널", len(edition.station.channels)), ("편성", len(edition.programmes)),
             ("메모 있음", prepared), ("메모 필요", len(book.tabs["missing"]["cards"])))
    return _render(program, {"kind": "preview", "page": _page(book, stats)}).html


def render(edition, air, reviews, days, *, program: str) -> Publication:
    book = Book(edition)
    book.schedule(air)
    book.news(air)
    pairs, songs = book.playback(air)
    book.review(reviews)
    book.materials(air)
    timeline = sorted((row for row in (*edition.carry, *air)
                       if row["ends_at"] is not None and row["ends_at"] > row["started_at"]),
                      key=lambda row: row["started_at"])
    book.intervals(timeline)
    book.unlogged(timeline)
    book.log(air)
    stats = (("시간대", len(edition.programmes)), ("취재 후보·추천", len(edition.headlines)),
             ("완료한 대화", pairs), ("시작한 곡", songs))
    return _render(program, {"kind": "edition", "page": _page(book, stats), "edition_at": math.floor(edition.at),
                             "previous": days, "sheets": book.sheets})
