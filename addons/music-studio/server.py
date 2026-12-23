"""Operator-installed MCP worker for one existing Music Studio library."""
import argparse
from contextlib import closing
import hashlib
import math
from pathlib import Path
import sqlite3
import subprocess
import sys
import time
import tomllib

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
if not (HERE / "protocol.py").exists():
    sys.path.insert(0, str(HERE.parent))
    sys.path.append(str(HERE.parents[1] / "tools" / "alphatex"))
from keeper_access import KeeperAccess
from studio_pages import PROJECTION, page_window, project_pages
from arrangement_requests import ArrangementRequests, READ_ONLY as ARRANGEMENT_READS
from studio_reply import StudioReply, confirmed, refused, widest_keeper_window
from studio_diagnostics import ARRANGEMENTS, StudioDiagnostics
from protocol import InvalidInput, OUTPUT_SCHEMA, decode_json, encode_output, list_item_bytes, object_value, serve_tools, validate_json

TEXT = {"type": "string", "minLength": 1}
OFFSET = {"type": "integer", "minimum": 0, "maximum": 9007199254740991}


def closed(fields, required=None):
    return {"type": "object", "properties": fields, "required": list(fields) if required is None else required,
            "additionalProperties": False}


def action(kind, fields, *, optional=()):
    values = {"kind": {"type": "string", "const": kind}, **fields}
    return closed(values, [key for key in values if key not in optional])


MIDI_BYTE = {"type": "integer", "minimum": 0, "maximum": 127}
NAME = {**TEXT, "maxLength": PROJECTION["name_characters"]}
NOTE = closed({"tick": OFFSET, "duration": {**OFFSET, "minimum": 1}, "pitch": MIDI_BYTE,
               "velocity": {**MIDI_BYTE, "minimum": 1}})
ARRANGEMENT_ID = {"project_id": TEXT, "request_id": NAME}
ARRANGEMENT_PART = closed({"name": NAME, "program": MIDI_BYTE, "percussion": {"type": "boolean"}}, ["name"])
ARRANGEMENT_NOTES = {"type": "array", "items": NOTE, "minItems": 1}
ACTIONS = {
    # The source is a MIDI part, or an audio track of a Cubase project.
    "request_arrangement": action("request_arrangement", {**ARRANGEMENT_ID, "expected_revision": TEXT, "part_id": TEXT,
                                  "track_index": OFFSET, "start_tick": OFFSET, "end_tick": OFFSET, "keeper": NAME,
                                  "instruction": TEXT}, optional=("part_id", "track_index")),
    **{kind: action(kind, ARRANGEMENT_ID) for kind in ("get_arrangement", "apply_arrangement", "discard_arrangement")},
    "list_arrangements": action("list_arrangements", {"project_id": TEXT, "offset": OFFSET}, optional=("offset",)),
    "list": action("list", {"offset": OFFSET}, optional=("offset",)),
    "inspect": action("inspect", {"project_id": TEXT, "offset": OFFSET, "track_offset": OFFSET}, optional=("offset", "track_offset")),
    "create": action("create", {"title": NAME}),
    "edit_audio": action("edit_audio", {"project_id": TEXT, "revision": TEXT,
                                      "start_frame": OFFSET, "end_frame": OFFSET,
                                      "gain_db": {"type": "number"},
                                      "fade_in_frames": OFFSET, "fade_out_frames": OFFSET}),
    "add_note": action("add_note", {"project_id": TEXT, "part_id": TEXT, "revision": TEXT, **NOTE["properties"]}),
    "record_diagnostic": action("record_diagnostic", {"event": TEXT, "outcome": TEXT, "reason": TEXT}),
    "list_diagnostics": action("list_diagnostics", {}),
    "project_keepers": action("project_keepers", {"project_id": TEXT, "offset": OFFSET}, optional=("offset",)),
    "set_keeper_access": action("set_keeper_access", {"project_id": TEXT, "keeper": NAME, "enabled": {"type": "boolean"}}),
}
TRACK = {"project_id": TEXT, "revision": TEXT, "part_id": TEXT}
READ_NOTES = closed({**TRACK, "start_tick": OFFSET, "end_tick": OFFSET, "offset": OFFSET, "timing_offset": OFFSET}, list(TRACK))
EDIT_NOTES = closed({**TRACK, "start_tick": OFFSET, "end_tick": OFFSET, "notes": {"type": "array", "items": NOTE}, "remove_count": OFFSET})
EDIT_TRACK = closed({**TRACK, "name": NAME, "program": MIDI_BYTE, "level": MIDI_BYTE, "pan": MIDI_BYTE}, list(TRACK))
READ_EVENTS = closed({"project_id": TEXT, "revision": TEXT, "track_index": OFFSET, "start_tick": OFFSET,
                      "end_tick": OFFSET, "offset": OFFSET}, ["project_id", "revision", "track_index"])
READ_WAVEFORM = closed({"project_id": TEXT, "revision": TEXT, "track_index": OFFSET, "start_tick": OFFSET,
                        "end_tick": OFFSET, "columns": {"type": "integer", "minimum": 1, "maximum": 256}, "unread_offset": OFFSET},
                       ["project_id", "revision", "track_index", "start_tick", "end_tick", "columns"])
PHRASE = closed({"project_id": TEXT, "revision": TEXT, "part_id": TEXT,
                 "new_part": closed({"name": NAME, "program": MIDI_BYTE, "percussion": {"type": "boolean"}}, ["name"]),
                 "notes": {"type": "array", "items": NOTE, "minItems": 1}}, ["project_id", "revision", "notes"])


def arguments_of(kind):
    schema = ACTIONS[kind]
    return closed({k: v for k, v in schema["properties"].items() if k != "kind"},
                  [k for k in schema["required"] if k != "kind"])


# Names on the public catalog describe music operations. The private port supplies identity.
EXPORTS = {
    "music_get_arrangement": ("arrangement_source", closed({**ARRANGEMENT_ID, "offset": OFFSET, "timing_offset": OFFSET, "bars_offset": OFFSET}, list(ARRANGEMENT_ID)),
                              "Read the assigned range and instructions. source.notes are overlapping notes in project ticks; source.timing gives active tempo/meter and changes; source.bars gives Guitar Pro score bars in playback order. Page each via its next_offset using offset, timing_offset, or bars_offset respectively. "
                              "When the source is a Cubase audio track, source.events lists its events overlapping the range instead of notes; read its sound over the range with music_read_waveform and source.track.index."),
    "music_propose_arrangement": ("propose_arrangement", closed({**ARRANGEMENT_ID, "new_part": ARRANGEMENT_PART, "notes": ARRANGEMENT_NOTES}),
                                  "Submit a new MIDI part for audition. Supply absolute ticks wholly inside the assigned half-open range, and either a GM program or percussion:true for drums. This does not save the song."),
    "music_projects": ("shared_projects", closed({"offset": OFFSET}, []),
                       "List Studio project IDs shared with you. Use music_inspect for titles, tracks and revisions."),
    "music_inspect": ("inspect", arguments_of("inspect"),
                      "Open a shared Studio project to read its title, save revision, tracks with their IDs, instrument, level and pan, PPQ and "
                      "initial meter/tempo or WAV frame settings. An added drum part that names no instrument plays the file's kit. "
                      "file_program is there where a track of the file has been given another instrument than its own. "
                      "A Cubase project also lists its arrangement tracks under cubase.tracks, paged by track_offset."),
    "music_read_events": ("read_events", READ_EVENTS,
                          "Read one Cubase track's events in project ticks at the inspected revision: audio events with clip, mute, "
                          "volume_db and fades in seconds, crossfade_from (the index in the same list of the earlier event it crossfades from), MIDI and audio parts, "
                          "and the events inside an audio part. Each has its layer: "
                          "of overlapping audio, the one on the highest layer sounds; a muted part counts as absent (null: unreadable). Take track_index "
                          "from inspect's cubase.tracks. Give start_tick and end_tick to read a range. Follow next_offset for more."),
    "music_read_waveform": ("read_waveform", READ_WAVEFORM,
                            "Read what one Cubase audio track plays over [start_tick,end_tick) at the inspected revision, as columns "
                            "evenly across the range, each with its tick and peak_db and rms_db (null where nothing sounds). Only the "
                            "top of overlapping events sounds, at its volume and fades, in Cubase's stacking order; a muted event on top "
                            "silences what lies under it, an audio part on top covers its whole window, and a muted part covers "
                            "nothing. Two crossfaded events both sound where they overlap: such a column adds their levels as if in "
                            "phase, an upper bound, and has crossfade true; a crossfade with a muted event, a third crossfaded event or an event "
                            "between the two is unread with status crossfade. A column that plays a file the host cannot read, or where an event's or part's layer could not "
                            "be read, is marked unread, and unread lists those files or parts and why, paged by "
                            "unread_offset. Status pending means the host is summarizing that file, one per read: read again. "
                            "An audio track the reader could not read in full, such as one holding an event it does not know, gives no levels: the read is refused. "
                            "Levels come from blocks of 1024 frames, about 21 ms at 48 kHz: a peak is placed at its frame, and the "
                            "RMS spreads a block evenly, so a column beside a loud block may show a little."),
    "music_read_notes": ("read_notes", READ_NOTES,
                         "Read one track's notes in tick order at the inspected revision, each with its bar and beat, counted from 1. "
                         "Give start_tick and end_tick for the notes sounding in [start_tick,end_tick). timing gives the tempo and meter there "
                         "and each change, paged by timing_offset. Follow next_offset for more notes."),
    "music_add_phrase": ("add_phrase", PHRASE,
                         "Add MIDI notes in project ticks at the inspected revision. Supply exactly one of part_id or new_part (name plus either General MIDI program 0–127 or percussion:true for drums). For a Guitar Pro score use a new part. On conflict inspect again."),
    "music_edit_notes": ("edit_notes", EDIT_NOTES,
                         "Change, add or remove notes of an editable track: the notes that start in [start_tick,end_tick) become exactly the ones you "
                         "give. Read that range with music_read_notes first, every page of it, and give back every note that should stay. One given back "
                         "at its tick and pitch stays the same note, also with another duration or velocity; one that you move or put on another pitch is "
                         "one taken away and one added. remove_count is how many notes this takes away: with any other number nothing is saved, and the "
                         "refusal says how many it would be. Notes outside the range stay. On conflict inspect and read again."),
    "music_edit_track": ("edit_track", EDIT_TRACK,
                         "Set how a track sounds at the inspected revision: its General MIDI program 0–127 (a kit number for percussion), "
                         "level 0–127 (100 is as loud as the file says) and pan 0–127 (0 left, 64 where the file says, 127 right). "
                         "A track of the file given its file_program plays as the file has it again. "
                         "name renames an added part. Give only what should change; music_inspect shows the present settings."),
    "music_remove_part": ("remove_part", closed(TRACK),
                          "Remove an added part with its notes at the inspected revision. A track of the imported file cannot be removed; music_edit_notes can empty it."),
    "music_edit_audio": ("edit_audio", arguments_of("edit_audio"),
                         "Set the edit of a shared WAV at its inspected revision. Frame range is [start_frame,end_frame); fades are in frames and gain in dB."),
}
# Only explicitly read-only operations can report that losing a reply
# proved no project change. New actions default to reserving a write receipt.
READ_ONLY = ARRANGEMENT_READS | {
    "count", "list", "inspect", "read_events", "read_waveform", "read_notes", "validate_phrase",
    "shared_projects", "list_diagnostics", "project_keepers",
}
SOURCES = {"type": "array", "items": closed({}), "maxItems": 0}
OBSERVE = closed({"binding": closed({"sources": SOURCES}), "sources": SOURCES})
OPERATOR = closed({"action": {"type": "object", "oneOf": list(ACTIONS.values())}})
OBJECT = {"type": "object", "properties": {}, "additionalProperties": True}
CONTROL = closed({"tool": TEXT, "arguments": OBJECT, "caller": OBJECT})
TOOLS = [{"name": "lane_observe", "description": "Read the project count and recent Music Studio interaction diagnostics.",
          "inputSchema": OBSERVE, "outputSchema": OUTPUT_SCHEMA, "annotations": {"readOnlyHint": True}},
         {"name": "lane_operator", "description": "Manage Music Studio projects, note and WAV edits, and per-project Keeper access.",
          "inputSchema": OPERATOR},
         {"name": "lane_call", "description": "Invoke a Music Studio tool with the principal admitted by the host.",
          "inputSchema": CONTROL},
         *[{"name": name, "description": description, "inputSchema": schema,
            "annotations": {"readOnlyHint": kind in READ_ONLY}}
           for name, (kind, schema, description) in EXPORTS.items()]]


def checked(value, schema, key="arguments"):
    kind = schema["type"]
    if kind == "object":
        obj = object_value(value, key)
        fields = schema["properties"]
        if (not schema["additionalProperties"] and set(obj) - fields.keys()
                or not set(schema.get("required", [])) <= obj.keys()):
            raise InvalidInput(f"Unexpected or missing Music Studio fields in {key}")
        for field, child in obj.items():
            if field in fields:
                checked(child, fields[field], field)
    elif kind == "array":
        if not isinstance(value, list) or not schema.get("minItems", 0) <= len(value) <= schema.get("maxItems", len(value)):
            raise InvalidInput(f"Invalid {key}")
        for child in value:
            checked(child, schema["items"], key)
    elif kind == "string":
        if (not isinstance(value, str) or not value.strip() or len(value) > schema.get("maxLength", len(value))
                or value != schema.get("const", value)):
            raise InvalidInput(f"Invalid {key}")
    elif kind == "boolean" and type(value) is not bool:
        raise InvalidInput(f"Invalid {key}")
    elif kind == "number":
        if type(value) not in (int, float):
            raise InvalidInput(f"Invalid {key}")
        try:
            finite = math.isfinite(value)
        except OverflowError:
            finite = False
        if not finite:
            raise InvalidInput(f"Invalid {key}")
    elif kind == "integer" and (type(value) is not int or not schema["minimum"] <= value <= schema["maximum"]):
        raise InvalidInput(f"Invalid {key}")
    return value


def output_row(lane, subject, title, fields):
    digest = hashlib.sha256(encode_output(fields).encode()).hexdigest()
    return {"rows": [{"id": digest, "kind": "value", "lane_id": lane, "title": title, "subject_id": subject,
                      "observed_at": time.time(), "clock": None, "actor": None,
                      "fields": fields, "evidence": [], "related_ids": []}], "coverage": []}


class Worker:
    def __init__(self, options, limit):
        policy = {**PROJECTION, "max_reply_bytes": limit}
        self.command = [str(options.node), str(HERE / "studio-action.mjs"), str(options.companion),
                        str(options.project_root), encode_output(policy)]
        self.process = None
        self.library = None
        self.access = KeeperAccess(options.project_root)
        self.arrangements = ArrangementRequests(options.project_root, limit, self.run_action)
        self.diagnostics = StudioDiagnostics(options.project_root)
        self.diagnostic_error = None
        self.limit = limit

    def close(self):
        process, self.process = self.process, None
        if process is not None:
            for stream in (process.stdin, process.stdout):
                if stream is not None:
                    try:
                        stream.close()
                    except OSError:
                        pass
            try:
                process.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()

    def query(self, request):
        if self.process is None:
            self.process = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.process.stdin.write((encode_output(request) + "\n").encode())
        self.process.stdin.flush()
        response = object_value(self.read_line(), "Studio reply")
        if response.get("status") == "confirmed":
            scan = request.get("check_windows", False)
            response["result"] = project_pages(response.get("result"), lambda window: self.read_window(window, scan))
        return response

    def read_line(self):
        data = self.process.stdout.readline(self.limit + 1)
        if len(data) > self.limit or not data.endswith(b"\n"):
            raise OSError("Studio companion did not return a complete bounded reply")
        return decode_json(data.decode())

    def read_window(self, window, scan):
        count, offset, total = window["items"], window["offset"], window["total"]
        if isinstance(count, list):
            return window
        if (not all(type(n) is int and n >= 0 for n in (count, offset, total))
                or count > max(0, total - offset) or scan and (offset != 0 or count != total)):
            raise InvalidInput("Invalid Studio window length")
        items = (self.read_line() for _ in range(count))
        if scan:
            return widest_keeper_window(items, offset, total)
        # Drain every item. Retain only the prefix whose array contents
        # could fit on their own, then fit all cursors to the actual port.
        rows, size = [], 0
        for item in items:
            size += list_item_bytes(item, first=not rows)
            if size <= self.limit:
                rows.append(item)
        if count and not rows:
            raise InvalidInput("The first Studio item cannot fit this response")
        return page_window(rows, offset, total)

    def keeper_call(self, args, reply):
        checked(args, CONTROL)
        tool = args["tool"]
        if tool not in EXPORTS:
            raise InvalidInput("Unknown Music Studio export")
        caller = args["caller"]
        if set(caller) != {"kind", "name"} or caller["kind"] != "keeper" or not isinstance(caller["name"], str) or not caller["name"]:
            return refused("forbidden", "This tool requires a Keeper admitted by the host")
        kind, schema, _ = EXPORTS[tool]
        fields = checked(args["arguments"], schema)
        if kind == "shared_projects":
            return reply.page(self.access.projects(caller["name"], fields.get("offset", 0)))
        if not self.access.allows(fields["project_id"], caller["name"]):
            return refused("forbidden", "This project is not shared with this Keeper")
        if kind not in READ_ONLY:
            reply.reserve()
        if kind in ("arrangement_source", "propose_arrangement"):
            return self.record_arrangement(kind, self.arrangements.call(kind, fields, caller["name"], reply=reply))
        if kind == "add_phrase" and ("part_id" in fields) == ("new_part" in fields):
            raise InvalidInput("Choose either an existing part_id or a new_part")
        return self.run_action({"kind": kind, **fields})

    def record_arrangement(self, kind, reply):
        if kind in ARRANGEMENTS:
            status = reply["status"]
            if status == "confirmed":
                outcome, reason = "ok", "confirmed"
            elif status == "outcome_unknown":
                outcome, reason = "outcome_unknown", "receipt_unconfirmed"
            else:
                outcome = "error"
                reason = "conflict" if reply["result"].get("code") == "conflict" else "rejected"
            try:
                self.diagnostics.record({"surface": ARRANGEMENTS[kind][0], "event": kind, "outcome": outcome, "reason": reason})
            except (OSError, sqlite3.Error, ValueError):
                print("Music Lane could not record arrangement diagnostics", file=sys.stderr)
        return reply

    def run_action(self, request):
        try:
            response = self.query(request)
            validate_json(response)
            status = response.get("status")
            if status not in ("confirmed", "failed_before_effect", "outcome_unknown"):
                raise InvalidInput("Unknown companion result")
            result = object_value(response.get("result"), "Studio result")
            if status != "confirmed" and not isinstance(result.get("code"), str):
                raise InvalidInput("Missing companion failure code")
            return response
        except (OSError, ValueError, UnicodeError):
            self.close()
            status = "failed_before_effect" if request["kind"] in READ_ONLY else "outcome_unknown"
            return refused("unavailable", "Music Studio companion unavailable", status)

    def diagnostic_rows(self):
        try:
            return self.diagnostics.rows()
        except (ValueError, sqlite3.Error, OSError) as error:
            raise InvalidInput("Music Studio diagnostic history is unavailable") from error

    def operator_call(self, args, reply):
        request = object_value(args.get("action"), "action")
        kind = request.get("kind")
        if not isinstance(kind, str) or kind not in ACTIONS:
            raise InvalidInput("Unknown Music Studio action")
        checked(args, closed({"action": ACTIONS[kind]}))
        if kind == "record_diagnostic":
            confirmation = confirmed({"recorded": True})
            reply.reserve(confirmation)
        elif kind == "set_keeper_access":
            confirmation = confirmed({k: v for k, v in request.items() if k != "kind"})
            reply.reserve(confirmation)
        elif kind not in READ_ONLY:
            reply.reserve()
        if kind == "request_arrangement" and not self.access.allows(request["project_id"], request["keeper"]):
            return self.record_arrangement(kind, refused("forbidden", "Share this saved project with the selected Keeper first"))
        if kind in ("request_arrangement", "get_arrangement", "list_arrangements", "apply_arrangement", "discard_arrangement"):
            fields = {k: v for k, v in request.items() if k != "kind"}
            return self.record_arrangement(kind, self.arrangements.call(kind, fields, reply=reply))
        if kind == "record_diagnostic":
            try:
                self.diagnostics.record({"surface": "dashboard", "event": request["event"],
                                         "outcome": request["outcome"], "reason": request["reason"]})
            except ValueError:
                raise InvalidInput("Unsupported Music Studio diagnostic") from None
            except (OSError, sqlite3.Error):
                return refused("unavailable", "Could not confirm Music Studio diagnostic", "outcome_unknown")
            return confirmation
        if kind == "list_diagnostics":
            try:
                return {"status": "confirmed", "result": {"rows": self.diagnostic_rows()}}
            except InvalidInput:
                return refused("unavailable", "Music Studio diagnostic history is unavailable")
        if kind == "project_keepers":
            return reply.page(self.access.keepers(request["project_id"], request.get("offset", 0)))
        if kind == "set_keeper_access":
            project, keeper, enabled = request["project_id"], request["keeper"], request["enabled"]
            if keeper != keeper.strip():
                raise InvalidInput("Use the exact Keeper name without surrounding whitespace")
            if enabled:
                view = self.run_action({"kind": "inspect", "project_id": project})
                if view["status"] != "confirmed":
                    return view
            try:
                self.access.set_access(project, keeper, enabled)
            except (OSError, sqlite3.Error):
                return refused("unavailable", "Could not confirm the change. Read project_keepers before retrying.", "outcome_unknown")
            return confirmation
        return self.run_action(request)

    def call(self, name, args, reply):
        if name in ("lane_call", "lane_operator"):
            try:
                return self.keeper_call(args, reply) if name == "lane_call" else self.operator_call(args, reply)
            except InvalidInput as error:
                return refused("invalid", str(error))
            except (OSError, sqlite3.Error):
                return refused("unavailable", "Music Studio sharing information is unavailable")
        if name != "lane_observe":
            raise InvalidInput("Use the host-admitted port for exported Music Studio tools")
        checked(args, OBSERVE)
        try:
            events = self.diagnostic_rows()
            self.diagnostic_error = None
        except InvalidInput:
            events = None
            if self.diagnostic_error is None:
                self.diagnostic_error = output_row("music/diagnostics", "diagnostic_store",
                                                   "Studio diagnostic history unavailable", {"status": "unavailable"})
        answer = self.run_action({"kind": "count"})
        if answer["status"] == "confirmed":
            fields = answer["result"]
        elif events:
            fields = {"status": "unavailable"}
        else:
            raise InvalidInput("Music Studio library count is unavailable")
        if self.library is None or self.library["rows"][0]["fields"] != fields:
            self.library = output_row("music/library", "library", "Studio projects", fields)
        diagnostic_rows = self.diagnostic_error["rows"] if events is None else events
        return {"rows": self.library["rows"] + diagnostic_rows, "coverage": []}


def main():
    parser = argparse.ArgumentParser(description="Install Music Studio through the host installer to configure trusted paths.")
    for flag in ("node", "companion", "project-root"):
        parser.add_argument("--" + flag, type=Path, required=True)
    options = parser.parse_args()
    if not all(path.is_absolute() for path in vars(options).values()):
        parser.error("Music Studio requires absolute installation paths")
    manifest = tomllib.loads((HERE / "lane.toml").read_text())
    limit = manifest["resources"]["max_reply_bytes"]
    with closing(Worker(options, limit)) as worker:
        def dispatch(params, frame):
            try:
                args = object_value(params.get("arguments"), "arguments")
                validate_json(args)
                name = params.get("name")
                reply = StudioReply(name, frame)
                return reply.finish(worker.call(name, args, reply))
            except InvalidInput as error:
                return {"isError": True, "content": [{"type": "text", "text": str(error)}]}

        serve_tools("music-studio", manifest["revision"], TOOLS, dispatch, max_reply_bytes=limit)


if __name__ == "__main__":
    main()
