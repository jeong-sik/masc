"""Own one show's audio and retain the outcome of each start request."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, replace
from enum import StrEnum
import json
import os
from pathlib import Path
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import tomllib

from protocol import InvalidInput, object_value, stable_id
from audience import Mailbox
from dialogue import Dialogues, Place
from inputs import Refusal, fields, text
from elevenlabs_player import ElevenLabsVoice, SpeechProcess, SynthesisError
from listener import Listener, Result
from playbar import Playbar
from media import Provider, ProviderTrack
from runtime_voice_player import RuntimeVoice, RuntimeVoiceProcess
from speech_queue import SpeechQueue
from radio_catalog import Catalog, Track, playable_url


class Phase(StrEnum):
    PREPARING_PANEL = "preparing_panel"
    PREPARED = "prepared"
    ACCEPTED = "accepted"
    AWAITING_LISTENER = "awaiting_listener"
    PLAYING = "playing"
    COMPLETED = "completed"
    STOPPED = "stopped"
    FAILED = "failed"
    INTERRUPTED = "interrupted"


class Control(StrEnum):
    STOP = "stop"
    SKIP = "skip"
    INTERRUPT = "interrupt"


def track_selection(entry):
    if ("track_id" in entry) == ("url" in entry):
        raise InvalidInput("Each segment needs exactly one of track_id or url")
    return text(entry["track_id"], "track_id", 128) if "track_id" in entry else playable_url(entry["url"])


# Two identical lines at different points in a show are distinct cues.
@dataclass(frozen=True, eq=False)
class Speech:
    text: str
    speaker: str | None = None
    mail_seq: int | None = None
    finishes_mail: bool = False

    def cue(self):
        if self.speaker is not None:
            return {"kind": "panel", "title": self.speaker}
        return {"kind": "answer" if self.mail_seq is not None else "speech", "title": "DJ"}


Segment = Speech | Track


def speech_voice(mac_voice: str | None, key_file: Path | None, voice_id: str | None, runtime_voice=None):
    if runtime_voice is not None:
        if any(setting is not None for setting in (mac_voice, key_file, voice_id)):
            raise InvalidInput("Choose one speech configuration for the broadcast")
        return runtime_voice
    if key_file is None and voice_id is None:
        return mac_voice
    if mac_voice is not None or key_file is None or voice_id is None:
        raise InvalidInput("Use --elevenlabs-key-file and --elevenlabs-voice-id together in place of --voice")
    return ElevenLabsVoice(key_file, voice_id)


def panel_voices(config: bytes | None, voice: str | ElevenLabsVoice | RuntimeVoice | None):
    if config is None:
        return {}
    data = tomllib.loads(config.decode("utf-8"))
    if isinstance(voice, RuntimeVoice):
        keepers = fields(data, ("keepers",))["keepers"]
        if not isinstance(keepers, list):
            raise InvalidInput("Runtime panels need a list of Keeper names")
        return {keeper: replace(voice, agent=keeper) for keeper in (text(name, "panel Keeper") for name in keepers)}
    if not isinstance(voice, ElevenLabsVoice):
        raise InvalidInput("Panel voices require runtime TTS or ElevenLabs")
    panel = fields(data, ("voices",))["voices"]
    return {text(name, "panel Keeper"): ElevenLabsVoice(voice.key_file, text(voice_id, "panel voice ID"))
            for name, voice_id in object_value(panel, "voices").items()}


def guest_announcements(value):
    if not isinstance(value, list) or not value:
        raise InvalidInput("A panel must contain an ordered list of guest announcements")
    speeches = []
    for entry in value:
        fields(entry, ("text", "speaker", "operation_id", "message_id"))
        text(entry["operation_id"], "operation_id", 128)
        text(entry["message_id"], "message_id", 128)
        speeches.append(Speech(text(entry["text"], "text"), text(entry["speaker"], "speaker")))
    return speeches


class MacPlayer:
    def __init__(self, voice: str | ElevenLabsVoice | RuntimeVoice | None, panel=None):
        afplay = shutil.which("afplay", path=os.defpath)
        if afplay is None:
            raise InvalidInput("Radio DJ requires the macOS afplay player")
        self.afplay = afplay
        self.elevenlabs = isinstance(voice, ElevenLabsVoice)
        self.runtime_voice = isinstance(voice, RuntimeVoice)
        guests = panel or {}
        if not (self.elevenlabs or self.runtime_voice) and any(
                isinstance(guest, (ElevenLabsVoice, RuntimeVoice)) for guest in guests.values()):
            raise InvalidInput("Panel voices that require synthesis cannot run with local macOS say")
        if self.runtime_voice and any(not isinstance(guest, RuntimeVoice) for guest in guests.values()):
            raise InvalidInput("Panel voices must match the host runtime TTS player")
        if self.elevenlabs and any(not isinstance(guest, ElevenLabsVoice) for guest in guests.values()):
            raise InvalidInput("Panel voices must match the host ElevenLabs player")
        self.guests = {name: guest.command(afplay) for name, guest in guests.items()}
        if self.elevenlabs or self.runtime_voice:
            self.speech = voice.command(afplay)
            return
        say = shutil.which("say", path=os.defpath)
        if say is None:
            raise InvalidInput("Radio DJ requires macOS say for local speech")
        if voice is not None:
            try:
                listing = subprocess.check_output([say, "-v", "?"], text=True)
            except subprocess.CalledProcessError as error:
                raise InvalidInput("The Mac could not list its installed voices") from error
            names = [parts[0].casefold() for line in listing.splitlines()
                     if len(parts := line.split("#", 1)[0].rsplit(maxsplit=1)) == 2]
            if voice.casefold() not in names:
                raise InvalidInput("Choose an installed voice from say -v '?'")
        self.speech = [say, "-f", "-"] if voice is None else [say, "-v", voice, "-f", "-"]

    def speech_command(self, segment: Speech):
        if segment.speaker is None:
            return self.speech
        command = self.guests.get(segment.speaker)
        if command is None:
            raise InvalidInput(f"Unknown panel speaker: {segment.speaker}")
        return command

    def render(self, segment: Speech, log, *, output=None):
        if not (self.runtime_voice or self.elevenlabs):
            raise InvalidInput("Prefetch rendering requires runtime TTS or ElevenLabs")
        command = self.speech_command(segment)
        process = RuntimeVoiceProcess if self.runtime_voice else SpeechProcess
        with tempfile.TemporaryFile() as speech:
            speech.write(segment.text.encode("utf-8"))
            speech.seek(0)
            return process(command, speech, log, output=output)

    def start(self, segment: Segment, catalog: Catalog, *, speech_log: Path):
        stdio = {"stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL}
        match segment:
            case Speech() if self.runtime_voice or self.elevenlabs:
                self.speech_command(segment)
                with speech_log.open("wb") as log:
                    return self.render(segment, log)
            case Speech(value):
                command = self.speech_command(segment)
                with tempfile.TemporaryFile() as speech:
                    speech.write(value.encode("utf-8"))
                    speech.seek(0)
                    return subprocess.Popen(command, stdin=speech, **stdio)
            case Track():
                return subprocess.Popen([self.afplay, str(catalog.audio_path(segment))],
                                        stdin=subprocess.DEVNULL, **stdio)


class Soloist:
    def __init__(self, directory: Path):
        binary = directory / "soloist"
        data = directory / "data"
        if not binary.is_file() or not os.access(binary, os.X_OK) or not data.is_dir():
            raise InvalidInput("Use a Soloist directory with an executable and paired data")
        self.command = (str(binary), "--device-name", "Keeper Radio DJ", "--data-dir", str(data),
                        "--cache-dir", str(directory / "cache"))

    def start(self, track_uri: str, log_path: Path):
        with log_path.open("wb") as log:
            return subprocess.Popen((*self.command, "--single-track", track_uri), stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=subprocess.STDOUT)


class Receipts:
    def __init__(self, directory):
        self.directory = directory
        self.db = sqlite3.connect(directory / "radio.sqlite3", isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA synchronous = FULL")
        self.db.execute("""
            CREATE TABLE IF NOT EXISTS shows (
                request_id TEXT PRIMARY KEY, plan_digest TEXT NOT NULL, title TEXT NOT NULL,
                segments_total INTEGER NOT NULL, played INTEGER NOT NULL DEFAULT 0,
                skipped INTEGER NOT NULL DEFAULT 0, phase TEXT NOT NULL, updated_at REAL NOT NULL,
                segment_index INTEGER, segment_kind TEXT, track_id TEXT, error TEXT
            )
        """)
        self.db.execute("""
            CREATE TABLE IF NOT EXISTS panel_drafts (
                request_id TEXT PRIMARY KEY, plan TEXT NOT NULL, cancelled INTEGER NOT NULL DEFAULT 0
            )
        """)
        self.db.execute("""
            CREATE TABLE IF NOT EXISTS panel_invites (
                operation_id TEXT PRIMARY KEY, request_id TEXT NOT NULL, speaker TEXT NOT NULL,
                UNIQUE(request_id, speaker)
            )
        """)
        self.db.execute("""
            CREATE TABLE IF NOT EXISTS programs (
                request_id TEXT PRIMARY KEY, program_id TEXT NOT NULL UNIQUE, plan_digest TEXT NOT NULL,
                arguments TEXT NOT NULL, title TEXT NOT NULL, segments_total INTEGER NOT NULL,
                updated_at REAL NOT NULL, cancelled INTEGER NOT NULL DEFAULT 0
            )
        """)
        self.db.execute("UPDATE shows SET phase = ?, error = ?, updated_at = ? WHERE phase IN (?, ?, ?)",
                        (Phase.INTERRUPTED, "worker_restarted", time.time(),
                         Phase.ACCEPTED, Phase.PLAYING, Phase.AWAITING_LISTENER))

    def get(self, request_id=None):
        if request_id is None:
            return self.db.execute("SELECT * FROM shows ORDER BY rowid DESC LIMIT 1").fetchone()
        return self.db.execute("SELECT * FROM shows WHERE request_id = ?", (request_id,)).fetchone()

    def program(self, request_id=None, *, program_id=None):
        if program_id is not None:
            return self.db.execute("SELECT * FROM programs WHERE program_id = ?", (program_id,)).fetchone()
        if request_id is not None:
            return self.db.execute("SELECT * FROM programs WHERE request_id = ?", (request_id,)).fetchone()
        return self.db.execute("""
            SELECT * FROM programs p WHERE NOT EXISTS (SELECT 1 FROM shows s WHERE s.request_id = p.request_id)
            ORDER BY p.updated_at DESC LIMIT 1
        """).fetchone()

    def prepare(self, request_id, program_id, digest, args, title, count):
        self.db.execute("""
            INSERT INTO programs (request_id, program_id, plan_digest, arguments, title, segments_total, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
        """, (request_id, program_id, digest, json.dumps(args), title, count, time.time()))

    def cancel_program(self, request_id):
        self.db.execute("UPDATE programs SET cancelled = 1, updated_at = ? WHERE request_id = ?",
                        (time.time(), request_id))

    def panel_draft(self, request_id=None, *, operation_id=None):
        if operation_id is not None:
            row = self.db.execute("""SELECT d.* FROM panel_invites i JOIN panel_drafts d USING (request_id)
                                     WHERE i.operation_id = ?""", (operation_id,)).fetchone()
        elif request_id is not None:
            row = self.db.execute("SELECT * FROM panel_drafts WHERE request_id = ?", (request_id,)).fetchone()
        else:
            row = self.db.execute("""SELECT * FROM panel_drafts d WHERE d.cancelled = 0
                                     AND NOT EXISTS (SELECT 1 FROM shows s WHERE s.request_id = d.request_id)
                                     AND NOT EXISTS (SELECT 1 FROM programs p WHERE p.request_id = d.request_id)
                                     ORDER BY d.rowid DESC LIMIT 1""").fetchone()
        if row is None:
            return None
        request_id = row["request_id"]
        invites = self.db.execute("SELECT speaker, operation_id FROM panel_invites WHERE request_id = ? ORDER BY rowid",
                                  (request_id,))
        return {"request_id": request_id, "plan": json.loads(row["plan"]),
                "phase": Phase.STOPPED if row["cancelled"] else Phase.PREPARING_PANEL,
                "invites": [dict(invite) for invite in invites]}

    def prepare_panel(self, request_id, plan):
        previous = self.panel_draft(request_id)
        if previous is None:
            # A saved Patchbay program owns its request before playback starts.
            # Adding guests now would make its already frozen arguments invalid.
            if self.program(request_id) is not None:
                raise Refusal("request_conflict", "This request already has a prepared program")
            self.db.execute("INSERT INTO panel_drafts (request_id, plan) VALUES (?, ?)", (request_id, json.dumps(plan)))
        elif previous["plan"] != plan:
            raise Refusal("request_conflict", "This request ID already names another panel plan")

    def bind_panel_invite(self, request_id, speaker, operation_id):
        if self.db.execute("SELECT 1 FROM radio_turns WHERE operation_id = ?", (operation_id,)).fetchone():
            raise Refusal("panel_invite_conflict", "This operation already belongs to a dialogue")
        self.db.execute("INSERT OR IGNORE INTO panel_invites VALUES (?, ?, ?)", (operation_id, request_id, speaker))
        bound = self.db.execute("SELECT request_id, speaker FROM panel_invites WHERE operation_id = ?",
                               (operation_id,)).fetchone()
        if bound is None or tuple(bound) != (request_id, speaker):
            raise Refusal("panel_invite_conflict", "The guest or operation is already assigned to a panel invite")

    def cancel_panel(self, request_id):
        self.db.execute("UPDATE panel_drafts SET cancelled = 1 WHERE request_id = ?", (request_id,))

    def accept(self, request_id, digest, title, count):
        self.db.execute("""INSERT INTO shows (request_id, plan_digest, title, segments_total, phase, updated_at)
                           VALUES (?, ?, ?, ?, ?, ?)""",
                        (request_id, digest, title, count, Phase.ACCEPTED, time.time()))

    def begin(self, request_id, index, segment, phase=Phase.PLAYING):
        kind, track_id = ("speech", None) if isinstance(segment, Speech) else ("music", segment.id)
        self.db.execute("""UPDATE shows SET phase = ?, segment_index = ?, segment_kind = ?,
                           track_id = ?, updated_at = ? WHERE request_id = ?""",
                        (phase, index, kind, track_id, time.time(), request_id))

    def advance(self, request_id, *, skipped, mail_seq=None):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.db.execute("""UPDATE shows SET played = played + ?, skipped = skipped + ?, updated_at = ?
                               WHERE request_id = ?""", (int(not skipped), int(skipped), time.time(), request_id))
            if mail_seq is not None:
                self.db.execute("UPDATE listener_mail SET spoken = 1 WHERE seq = ? AND request_id = ?",
                                (mail_seq, request_id))

    def finish(self, request_id, phase, error=None):
        self.db.execute("UPDATE shows SET phase = ?, error = ?, updated_at = ? WHERE request_id = ?",
                        (phase, error, time.time(), request_id))


@dataclass
class Playback:
    request_id: str
    segments: list[Segment]
    panel_messages: frozenset[tuple[str, str]]
    task: asyncio.Task | None = None
    child: subprocess.Popen | None = None
    control: Control | None = None
    listener_url: str | None = None
    speech: SpeechQueue | None = None
    closing: bool = False

    def prepare_next(self, index):
        if self.speech is not None and index + 1 < len(self.segments):
            cue = self.segments[index + 1]
            if isinstance(cue, Speech):
                self.speech.prepare(cue)

    def apply(self, control):
        if self.closing or self.control in (Control.STOP, Control.INTERRUPT) or (
                self.speech is not None and self.speech.failed):
            return
        self.control = control
        if control is not Control.SKIP and self.speech is not None:
            self.speech.stop()
        if self.child is not None:
            self.child.kill()


class Radio:
    def __init__(self, catalog, player, receipts, listener: Listener, soloist: Soloist | None = None, panel=(),
                 *, keeper, mail_signal=None, prefetch_speech=False):
        self.catalog = catalog
        self.player = player
        self.prefetch_speech = prefetch_speech
        self.receipts = receipts
        self.mail = Mailbox(receipts.db, keeper, mail_signal)
        self.dialogues = Dialogues(receipts.db, keeper)
        self.listener = listener
        self.soloist = soloist
        self.panel = frozenset(panel)
        self.active: Playback | None = None
        self.receipts_unavailable = False

    @property
    def pending_control(self):
        active = self.active
        if active is None:
            return None
        if active.control in (Control.STOP, Control.INTERRUPT):
            return active.control
        # The host still owns the show until cleanup finishes. Keep the
        # PlayBar polling but close airtime and disable new controls.
        if active.closing or self.listener.failed or (active.speech is not None and active.speech.failed):
            return Control.INTERRUPT
        # A worker thread can observe the player's failure before play_segments
        # resumes. A requested skip still has a song break to deliver.
        if active.child is not None and active.child.returncode not in (None, 0):
            if active.control is not Control.SKIP or active.child.returncode != -signal.SIGKILL:
                return Control.INTERRUPT
        return active.control

    def live(self, request):
        return self.active is not None and self.active.request_id == request and self.pending_control not in (
            Control.STOP, Control.INTERRUPT)

    def listen(self, args):
        fields(args, ("request_id",))
        request = text(args["request_id"], "request_id", 128)
        if not self.live(request):
            raise Refusal("show_not_live", "Open the player for the current live episode")
        if self.active.listener_url is None:
            self.active.listener_url = self.open_listener(request, self.status(request)["title"])
        return {"request_id": request, "listener_url": self.active.listener_url}

    def open_listener(self, request, title):
        try:
            return self.listener.open(title, Playbar(self, request))
        except OSError as error:
            raise Refusal("listener_unavailable", "The Mac could not open the radio player") from error

    def message(self, row):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "Recover the playback receipt first")
        return None if row is None else self.mail.describe(row, live=self.live(row["request_id"]))

    def submit(self, request, message):
        self.status(request)
        return self.message(self.mail.submit(request, message, live=self.live(request)))

    def reply(self, args):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "Recover the playback receipt first")
        return self.message(self.mail.answer(args, schedule=self.schedule_answer))

    def dialogue(self, args, ensure_readable):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "Recover the playback receipt first")
        return self.dialogues.handle(args, self.check_dialogue, ensure_readable)

    def check_dialogue(self, place, speaker, *, inviting, reply_id=None):
        if inviting and (speaker not in self.panel or speaker == self.mail.keeper):
            raise Refusal("panel_voice_missing", "Choose another Keeper from radio_panel")
        if place.message_id is not None:
            entry = self.mail.find(place.request_id, place.message_id)
            if entry is None or entry["answer"] is not None:
                raise Refusal("message_not_pending", "Choose an unanswered question in this episode")
            self.after_song(place.request_id)
            if reply_id is not None and (speaker, reply_id) in self.active.panel_messages:
                raise Refusal("answer_conflict", "This guest message already belongs to the show's panel")
            return
        draft = self.receipts.panel_draft(place.request_id)
        if draft is None or speaker not in draft["plan"]["guests"]:
            raise Refusal("panel_guest_missing", "Save the episode and its speakers with radio_panel_plan first")
        if self.status(place.request_id)["phase"] != Phase.PREPARING_PANEL:
            raise Refusal("panel_not_preparing", "This conversation is already closed")
        if inviting:
            self.dialogues.require_track_host(place.request_id)
        if place.track_index >= len(draft["plan"]["tracks"]):
            raise InvalidInput("Choose a track_index in the saved plan")

    def exchange(self, place, last_operation_id):
        rows = self.dialogues.resolve(place, last_operation_id)
        if not rows:
            raise Refusal("no_guest_reply", "No guest answered. Use a solo introduction or reply")
        lines = []
        for row in rows:
            lines.extend((Speech(row["question"]), Speech(row["words"], row["speaker"])))
        return rows, lines

    def schedule_answer(self, request, message_id, last_operation_id):
        insert = self.after_song(request)
        lines = []
        if last_operation_id is not None:
            rows, lines = self.exchange(Place(request, message_id=message_id), last_operation_id)
            if any(row["speaker"] not in self.panel for row in rows):
                raise Refusal("panel_voice_missing", "Restore the saved guest voice")
        return len(lines) + 1, lambda answer, seq: insert(lines, answer, seq)

    def after_song(self, request):
        if self.live(request):
            playback = self.active
            segments = playback.segments
            current = self.status(request)
            index = current["segment_index"]
            # Only move future segments. The browser lease and skip commands
            # keep addressing the segment already offered to the listener.
            for song in range(0 if index is None else index, len(segments)):
                if isinstance(segments[song], Track):
                    slot = song + 1
                    while (slot < len(segments) and isinstance(segments[slot], Speech)
                           and segments[slot].mail_seq is not None):
                        slot += 1

                    def insert(lines, answer, seq):
                        group = [replace(line, mail_seq=seq) for line in lines]
                        group.append(Speech(answer, mail_seq=seq, finishes_mail=True))
                        segments[slot:slot] = group
                        if index == song and current["phase"] == Phase.PLAYING:
                            playback.prepare_next(index)

                    return insert
        raise Refusal("no_song_remaining", "There is no song break left. Send a screen answer instead")

    def status(self, request_id=None):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "The playback receipt must be recovered before starting again")
        row = self.receipts.get(request_id)
        if row is None or (request_id is None and self.active is None):
            prepared = self.receipts.program(request_id)
            if prepared is not None and (row is None or prepared["updated_at"] > row["updated_at"]):
                return {"phase": Phase.STOPPED if prepared["cancelled"] else Phase.PREPARED,
                        "request_id": prepared["request_id"], "program_id": prepared["program_id"],
                        "updated_at": prepared["updated_at"], "title": prepared["title"],
                        "played": 0, "skipped": 0, "segments_total": prepared["segments_total"]}
        if row is None:
            if request_id is not None:
                draft = self.receipts.panel_draft(request_id)
                if draft is not None:
                    return {"phase": draft["phase"], "request_id": request_id}
                return {"phase": "not_found", "request_id": request_id}
            return {"phase": "idle"}
        result = dict(row)
        del result["plan_digest"]
        active = self.active
        result["pending_control"] = (self.pending_control
                                     if active is not None and active.request_id == row["request_id"] else None)
        if active is not None and active.request_id == row["request_id"] and active.listener_url is not None:
            result["listener_url"] = active.listener_url
        return result

    def panel_plan(self, args):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "Recover the playback receipt before preparing a panel")
        fields(args, (), ("request_id", "operation_id", "plan", "invite"))
        if "operation_id" in args:
            fields(args, ("operation_id",))
            draft = self.receipts.panel_draft(operation_id=text(args["operation_id"], "operation_id", 128))
        elif "request_id" in args:
            request_id = text(args["request_id"], "request_id", 128)
            if "plan" in args:
                fields(args, ("request_id", "plan"))
                plan = fields(args["plan"], ("title", "tracks", "guests"), ("closing",))
                text(plan["title"], "title", 180)
                if "closing" in plan:
                    text(plan["closing"], "closing")
                if not isinstance(plan["tracks"], list) or not plan["tracks"]:
                    raise InvalidInput("Choose at least one track for the panel plan")
                for entry in plan["tracks"]:
                    fields(entry, ("intro",), ("track_id", "url"))
                    text(entry["intro"], "intro")
                    track_selection(entry)
                if not isinstance(plan["guests"], list) or not plan["guests"]:
                    raise InvalidInput("Choose at least one guest from radio_panel")
                guests = [text(guest, "guest") for guest in plan["guests"]]
                if len(guests) != len(set(guests)) or not self.panel.issuperset(guests):
                    raise InvalidInput("Choose distinct guests from radio_panel")
                if self.receipts.get(request_id) is not None:
                    raise Refusal("request_conflict", "This request already has a playback receipt")
                self.receipts.prepare_panel(request_id, plan)
            if "invite" in args:
                fields(args, ("request_id", "invite"))
                invite = fields(args["invite"], ("speaker", "operation_id"))
                speaker = text(invite["speaker"], "speaker")
                operation = text(invite["operation_id"], "operation_id", 128)
                draft = self.receipts.panel_draft(request_id)
                if draft is None or speaker not in draft["plan"]["guests"]:
                    raise Refusal("panel_guest_missing", "Prepare this guest in the panel plan first")
                if self.status(request_id)["phase"] != Phase.PREPARING_PANEL:
                    raise Refusal("panel_not_preparing", "The panel plan has already settled")
                self.dialogues.require_track_host(request_id)
                self.receipts.bind_panel_invite(request_id, speaker, operation)
            draft = self.receipts.panel_draft(request_id)
        else:
            fields(args, ())
            draft = self.receipts.panel_draft()
        if draft is None:
            return {"phase": "not_found"}
        return {**draft, "phase": self.status(draft["request_id"])["phase"]}

    def play_program(self, program_id):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "The playback receipt must be recovered before starting again")
        program = self.receipts.program(program_id=program_id)
        if program is None:
            raise Refusal("program_not_found", "The Patchbay signal must name an exact prepared program")
        if program["cancelled"]:
            raise Refusal("program_cancelled", "The prepared program was stopped")
        # A duplicate delivery only needs the receipt. Rebuilding the dialogue
        # would require the original DJ even when the program has already run.
        previous = self.receipts.get(program["request_id"])
        if previous is not None:
            if previous["plan_digest"] != program["plan_digest"]:
                raise Refusal("request_conflict", "The saved show differs from the prepared program")
            return self.status(program["request_id"])
        return self.start(json.loads(program["arguments"]), program_id=program_id)

    def start(self, args, *, prepare=False, program_id=None):
        if self.receipts_unavailable:
            raise Refusal("receipt_unavailable", "The playback receipt must be recovered before starting again")
        if prepare and args.keys() == {"request_id"}:
            status = self.status(text(args["request_id"], "request_id", 128))
            if status["phase"] == Phase.PREPARED:
                return {**status, "patchbay_subject": status["program_id"], "patchbay_retry": True}
            return status
        fields(args, ("request_id", "title", "tracks"), ("closing", "closing_panel", "unavailable_guests"))
        request = text(args["request_id"], "request_id", 128)
        title = text(args["title"], "title", 180)
        entries = args["tracks"]
        if not isinstance(entries, list) or not entries:
            raise InvalidInput("tracks must have at least one introduction and track ID")
        plan = []
        track_keys = []
        guests = []
        conversations = set()
        turns = []
        for index, entry in enumerate(entries):
            fields(entry, ("intro",), ("track_id", "url", "panel", "dialogue"))
            source = track_selection(entry)
            intro = text(entry["intro"], "intro")
            panels = guest_announcements(entry["panel"]) if "panel" in entry else []
            lines = [Speech(intro), *panels]
            track_key = [intro, source if isinstance(source, str) else {"url": source.url}]
            if panels:
                track_key.append(entry["panel"])
                guests.extend(entry["panel"])
            if "dialogue" in entry:
                conversation = fields(entry["dialogue"], ("last_operation_id", "host_reply"))
                response = text(conversation["host_reply"], "host_reply")
                rows, exchange = self.exchange(Place(request, track_index=index), conversation["last_operation_id"])
                lines.extend(exchange)
                lines.append(Speech(response))
                conversations.add(index)
                turns.extend(rows)
                track_key.append({"dialogue": conversation, "turns": rows})
            plan.append((lines, source))
            track_keys.append(track_key)
        closing = text(args["closing"], "closing") if "closing" in args else None
        closing_panel = guest_announcements(args["closing_panel"]) if "closing_panel" in args else []
        if closing_panel:
            guests.extend(args["closing_panel"])
        closing_key = [closing, args["closing_panel"]] if closing_panel else closing
        unavailable = args.get("unavailable_guests", [])
        if not isinstance(unavailable, list):
            raise InvalidInput("unavailable_guests must be a list of Keeper names")
        unavailable = {text(name, "unavailable guest") for name in unavailable}
        digest = (stable_id(title, track_keys, closing_key, sorted(unavailable)) if unavailable
                  else stable_id(title, track_keys, closing_key))
        previous = self.receipts.get(request)
        if previous is not None:
            if previous["plan_digest"] != digest:
                raise Refusal("request_conflict", "This request ID already names a different show")
            return self.status(request)
        prepared = self.receipts.program(request)
        if prepared is not None:
            if prepared["plan_digest"] != digest:
                raise Refusal("request_conflict", "This request ID already names a different prepared program")
            if program_id is None:
                status = self.status(request)
                if prepare and status["phase"] == Phase.PREPARED:
                    return {**status, "patchbay_subject": prepared["program_id"]}
                return status
        # Prepared panels already account for every guest as present or unavailable.
        # A late draft from an older worker cannot add guests to a sealed solo show.
        saved_solo = prepared is not None and not guests and not turns and not unavailable
        draft = None if saved_solo else self.receipts.panel_draft(request)
        if draft is not None and draft["phase"] == Phase.STOPPED:
            return self.status(request)
        included = {guest["speaker"] for guest in guests} | {turn["speaker"] for turn in turns}
        if not self.panel.issuperset(included):
            raise Refusal("panel_voice_missing", "Read radio_panel before selecting a guest speaker")
        panel_messages = frozenset((guest["speaker"], guest["message_id"]) for guest in guests)
        if guests:
            invites = {(invite["speaker"], invite["operation_id"]) for invite in draft["invites"]} if draft else set()
            if any((guest["speaker"], guest["operation_id"]) not in invites for guest in guests):
                raise Refusal("panel_invite_missing", "Use a recorded panel invite for each guest reply")
            if len(panel_messages) != len(guests) or any(
                    (turn["speaker"], turn["reply_id"]) in panel_messages for turn in turns):
                raise Refusal("answer_conflict", "Use each guest message only once in the show")
        if draft is not None:
            saved = {key: value for key, value in draft["plan"].items() if key != "guests"}
            show = {"title": title, "tracks": [{key: value for key, value in entry.items()
                                                if key not in ("panel", "dialogue")}
                                              for entry in entries]}
            if closing is not None:
                show["closing"] = closing
            if show != saved:
                raise Refusal("request_conflict", "Use the saved title, tracks, and closing for this panel")
            if prepared is None:
                self.dialogues.require_track_host(request)
            if self.dialogues.planned_tracks(request) != conversations:
                raise Refusal("panel_replies_pending", "Include each conversation at its planned track")
        expected = set(draft["plan"]["guests"]) if draft else set()
        if included & unavailable or included | unavailable != expected:
            raise Refusal("panel_replies_pending", "Include a recorded reply or explicitly mark each unavailable guest")
        if self.active is not None:
            raise Refusal("player_busy", "A show is already using this player. Read radio_status")
        available = self.catalog.read()
        segments: list[Segment] = []
        sources = []
        browser_at = spotify_at = None
        for position, (speeches, source) in enumerate(plan, start=1):
            if isinstance(source, ProviderTrack):
                name = {Provider.APPLE_MUSIC: "Apple Music", Provider.YOUTUBE: "YouTube",
                        Provider.SPOTIFY: "Spotify"}[source.provider]
                track = Track(f"{source.provider}:{source.id}", name, "", "", None, source)
            else:
                if source not in available:
                    raise Refusal("track_not_found", f"Read radio_catalog for track {source!r}")
                track = available[source]
            if isinstance(track.source, ProviderTrack):
                resolved = track.source.url
                if track.source.provider is Provider.SPOTIFY:
                    if self.soloist is None:
                        raise Refusal("spotify_open_in_app", "Pair Spotify Soloist or use radio_link")
                    spotify_at = spotify_at or position
                else:
                    browser_at = browser_at or position
                if spotify_at is not None and browser_at is not None:
                    raise Refusal("mixed_streaming_providers",
                                  f"Put Spotify track {spotify_at} and browser track {browser_at} in separate shows")
                if track.source.provider is Provider.APPLE_MUSIC and self.listener.token_file is None:
                    raise Refusal("apple_music_not_configured", "Configure a MusicKit developer token or use radio_link")
            else:
                resolved = str(self.catalog.audio_path(track))
            sources.append([track.id, track.title, track.artist, resolved])
            segments.extend(speeches)
            segments.append(track)
        segments.extend(closing_panel)
        if closing is not None:
            segments.append(Speech(closing))
        if prepare or program_id is not None:
            selected = stable_id(request, digest, sources)
            if prepare:
                self.receipts.prepare(request, selected, digest, args, title, len(segments))
                return {**self.status(request), "patchbay_subject": selected}
            if program_id != selected:
                raise Refusal("program_changed",
                              "The catalog changed. Check the new sources and prepare the show with a new request_id")
        playback = Playback(request, segments, panel_messages)
        if browser_at is not None:
            playback.listener_url = self.open_listener(request, title)
        else:
            self.listener.retire()
        self.receipts.accept(request, digest, title, len(segments))
        if self.prefetch_speech:
            playback.speech = SpeechQueue(self.player, self.receipts.directory / "speech.log")
        self.active = playback
        playback.task = asyncio.create_task(self.play(playback))
        return self.status(request)

    def control(self, args):
        fields(args, ("request_id", "command"), ("segment_index",))
        request = text(args["request_id"], "request_id", 128)
        match args["command"]:
            case "stop":
                fields(args, ("request_id", "command"))
                control = Control.STOP
            case "skip":
                fields(args, ("request_id", "command", "segment_index"))
                if type(args["segment_index"]) is not int or args["segment_index"] < 0:
                    raise InvalidInput("segment_index must be a nonnegative integer")
                control = Control.SKIP
            case _:
                raise InvalidInput("command must be stop or skip")
        active = self.active
        if active is not None and active.request_id == request and control is Control.STOP:
            # The live process belongs to this request even if its ledger is
            # unreadable. A stop request does not prove that the player exited.
            active.apply(Control.STOP)
            self.listener.request_stop()
            try:
                return self.status(request)
            except (Refusal, sqlite3.Error):
                self.receipts_unavailable = True
                return {"request_id": request, "phase": "stop_requested", "pending_control": Control.STOP,
                        "error": "receipt_unavailable"}
        status = self.status(request)
        if active is None or active.request_id != request:
            if control is Control.STOP and status["phase"] == Phase.PREPARING_PANEL:
                self.receipts.cancel_panel(request)
                return self.status(request)
            if control is Control.STOP and status["phase"] == Phase.PREPARED:
                self.receipts.cancel_program(request)
                return self.status(request)
            return status
        if control is Control.SKIP:
            if (not self.live(request) or status["segment_kind"] != "music"
                    or status["segment_index"] != args["segment_index"]):
                raise Refusal("stale_segment", "Read radio_status for the current music segment")
        active.apply(control)
        self.listener.request_stop()
        return self.status(request)

    async def play_segments(self, playback):
        request = playback.request_id
        for index, segment in enumerate(playback.segments):
            if playback.control in (Control.STOP, Control.INTERRUPT):
                break
            source = segment.source if isinstance(segment, Track) else None
            spotify_uri = source.spotify_track_uri if isinstance(source, ProviderTrack) else None
            if isinstance(source, ProviderTrack) and spotify_uri is None:
                self.receipts.begin(request, index, segment, Phase.AWAITING_LISTENER)

                def progress(playing):
                    self.receipts.begin(request, index, segment,
                                        Phase.PLAYING if playing else Phase.AWAITING_LISTENER)
                    if playing:
                        playback.prepare_next(index)

                result = await self.listener.play(index, segment.title, source, progress)
                if result is Result.ENDED:
                    self.receipts.advance(request, skipped=False)
                elif result is Result.SKIPPED or (result is Result.STOPPED and playback.control is Control.SKIP):
                    self.receipts.advance(request, skipped=True)
                elif result is Result.STOPPED:
                    break
                else:
                    return Phase.FAILED, result
                if playback.control in (Control.STOP, Control.INTERRUPT):
                    break
                playback.control = None
                continue
            self.receipts.begin(request, index, segment)
            try:
                if spotify_uri is not None:
                    assert self.soloist is not None
                    playback.child = self.soloist.start(spotify_uri, self.receipts.directory / "soloist.log")
                elif isinstance(segment, Speech) and playback.speech is not None:
                    playback.child = await playback.speech.start(segment)
                    if playback.child is None:
                        break
                else:
                    playback.child = self.player.start(segment, self.catalog,
                                                       speech_log=self.receipts.directory / "speech.log")
            except SynthesisError as failure:
                return Phase.FAILED, failure.code
            except (OSError, InvalidInput):
                error = "spotify_start_failed" if spotify_uri is not None else "audio_start_failed"
                return Phase.FAILED, error
            child = playback.child
            playback.prepare_next(index)
            exit_code = await asyncio.to_thread(child.wait)
            playback.child = None
            control = playback.control
            stop_signal = child.stop_signal if isinstance(child, SpeechProcess) else signal.SIGKILL
            if exit_code == 0:
                mail_seq = segment.mail_seq if isinstance(segment, Speech) and segment.finishes_mail else None
                self.receipts.advance(request, skipped=False, mail_seq=mail_seq)
            elif exit_code == -stop_signal and control is not None:
                if control is Control.SKIP:
                    self.receipts.advance(request, skipped=True)
            else:
                player = "spotify" if spotify_uri is not None else "audio"
                error = child.synthesis_error if isinstance(child, SpeechProcess) else None
                return Phase.FAILED, error or f"{player}_exit_{exit_code}"
            if control in (Control.STOP, Control.INTERRUPT):
                break
            playback.control = None
        phase = {Control.STOP: Phase.STOPPED, Control.INTERRUPT: Phase.INTERRUPTED}.get(
            playback.control, Phase.COMPLETED)
        return phase, None

    async def play(self, playback):
        request = playback.request_id
        try:
            try:
                phase, error = await self.play_segments(playback)
            finally:
                # No new airtime while the renderer exits. Publish the terminal
                # receipt and release the host together, without yielding.
                playback.closing = True
                if playback.speech is not None:
                    await playback.speech.close()
            self.receipts.finish(request, phase, error)
        except sqlite3.Error:
            self.receipts_unavailable = True
            print("Radio DJ could not retain its playback receipt", file=sys.stderr, flush=True)
        finally:
            self.active = None
            if playback.listener_url is not None:
                self.listener.end("receipt_unavailable" if self.receipts_unavailable else self.receipts.get(request)["phase"])

    async def close(self):
        active = self.active
        if active is not None:
            if active.control is not Control.STOP:
                active.apply(Control.INTERRUPT)
            self.listener.request_stop()
        if self.mail.signal is not None:
            await self.mail.signal.close()
        if active is not None:
            await active.task
        await self.listener.close()
        self.receipts.db.close()
