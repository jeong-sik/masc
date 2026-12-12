"""Persistent native Lane Add-on for an editorial crew and one station clock."""

import argparse
import asyncio
import os
from pathlib import Path
import signal
import sqlite3
import sys
import tomllib

HERE = Path(__file__).resolve().parent
if not (HERE / "protocol.py").is_file():
    sys.path.extend((str(HERE.parent), str(HERE.parent / "radio-dj")))

from broadcast import INSTALLATION, Station
from dial import Dial
from editorial import FORM, OPTIONAL, REQUEST, SPOKEN, Step
from inputs import Refusal, fields, text
from lineup import ROUNDS, Lineup
from newsroom import Newsroom, connect
from protocol import INPUT_SCHEMA, OUTPUT_SCHEMA, InvalidInput, encode_output, stable_id, validate_json
from radio_mcp import closed, requests, tool_description, tool_result
from studio import Studio

TEXT = {"type": "string", "minLength": 1}
NUMBER = {"type": "integer"}
CURSOR = closed({"history": NUMBER, "pages": NUMBER, "draft": {"type": "boolean"}}, ("history", "pages"))
MAX_CURSOR = {"history": sys.maxsize, "pages": sys.maxsize}
OPAQUE = {"type": "object", "properties": {}, "additionalProperties": True}
ARRAY = {"type": "array", "items": TEXT}
FIELD_TYPES = {
    **{key: {**ARRAY, "minItems": ROUNDS, "maxItems": ROUNDS} for key in SPOKEN.values()},
    "sources": ARRAY, "guests": {**ARRAY, "minItems": 2, "maxItems": 2},
    "tracks": {**ARRAY, "minItems": 1}, "decision": {**TEXT, "enum": ["approve"]},
}


def submission_tool(step):
    requested = REQUEST[step]
    properties = {"start": NUMBER, "ticket": TEXT, **{k: FIELD_TYPES.get(k, TEXT) for k in requested},
                  **{k: TEXT for k in OPTIONAL.get(step, ())}}
    instructions = " ".join(f"{k} — {value}." for k, value in requested.items())
    if step in (Step.POSITION_A, Step.POSITION_B, Step.REPLY_A, Step.REPLY_B):
        instructions = f"{SPOKEN[step]} — 배정된 패널의 네 코너 발언. content_fields에 지정된 순서대로 제출."
    return (f"Copy start and ticket from your station_desk assignment. {instructions}",
            closed(properties, ("start", "ticket", *requested)), False)


FORMS = {name: submission_tool(step) for step, name in FORM.items()}
TOOLS = {
    "station_status": ("Read the local station source, current cue and measured playout coverage.", closed({}), True),
    "station_grid": ("Read 12 two-hour shows beginning with the current slot or a supplied Unix second.",
                     closed({"at": NUMBER}), True),
    "station_desk": ("Read your earliest pending assignment. Call its tool with start, ticket and each "
                     "requested field. Read again if additional_assignments is positive.", closed({}), True),
    "station_assignment": ("Read a specific assignment using the exact Unix start from station_grid.",
                           closed({"start": NUMBER}, ("start",)), True),
    **FORMS,
    "station_remind": ("Director or scheduler only. After repairing a missing Keeper or cable, notify the "
                       "current assignee again. Reuse request_id on retry. Never use to remind yourself.",
                       closed({"start": NUMBER, "revision": NUMBER, "request_id": TEXT, "reason": TEXT},
                              ("start", "revision", "request_id", "reason")), False),
    "station_return": ("Director only. Return a pre-air draft to a submitted step, invalidating later contributions "
                       "and approval. Use the current revision from station_grid and explain why.",
                       closed({"start": NUMBER, "revision": NUMBER, "step": {"type": "string", "enum": list(Step)},
                               "reason": TEXT}, ("start", "revision", "step", "reason")), False),
    "station_log": ("Read the edition's signed-in speakers, script, disputed points, follow-up, pages and actual "
                    "transmission coverage. Use the exact Unix start from station_grid. While next_cursor is "
                    "present, pass it as cursor with start to read the remaining draft, history and pages.",
                    closed({"start": NUMBER, "cursor": CURSOR}, ("start",)), True),
}
CONTROL = closed({"tool": TEXT, "arguments": OPAQUE, "caller": OPAQUE}, ("tool", "arguments", "caller"))
OPERATOR_TOOLS = ("station_status", "station_grid", "station_log", "station_listen")
OPERATOR = closed({"tool": {"type": "string", "enum": list(OPERATOR_TOOLS)}, "arguments": OPAQUE},
                  ("tool", "arguments"))


class StructuredPage(dict):
    """A single archive entry carried in structuredContent without its text duplicate."""


def success(value, operator):
    single_copy = isinstance(value, StructuredPage)
    if operator:
        value = {"status": "confirmed", "result": value,
                 "io.github.jeong-sik/masc.observation-effect": "reads_only"}
    if single_copy:
        return {"structuredContent": value, "content": [], "isError": False}
    return tool_result(value)


def frame_size(value, *, operator):
    # Agent_core.Mcp's stdio Generic_client assigns native integer IDs. Reserve
    # their full width, the text copy, escaped JSON, and the framing newline.
    reply = {"jsonrpc": "2.0", "id": -sys.maxsize - 1, "result": success(value, operator)}
    return len(encode_output(reply).encode("utf-8")) + 1


class Worker:
    tools = [
        tool_description("lane_observe", "Report source and measured station output without transcripts.",
                         INPUT_SCHEMA, True, outputSchema=OUTPUT_SCHEMA),
        tool_description("lane_call", "Route tools for the MASC-authenticated crew.", CONTROL),
        tool_description("lane_operator", "Inspect the station or request its private listening link.", OPERATOR),
        *(tool_description(name, *details) for name, details in TOOLS.items()),
    ]

    def __init__(self, station, limit):
        self.station = station
        self.room = station.room
        self.limit = limit

    def require_fit(self, value, *, operator=False):
        size = frame_size(value, operator=operator)
        if size > self.limit:
            raise Refusal("reply_too_large", "Shorten the contribution or return an earlier draft for revision")
        return size

    def summaries(self, result, editions, *, operator):
        if frame_size(result, operator=operator) > self.limit:
            # Two individually valid topics can overflow the combined view.
            # Keep the schedule, with each full topic still in its own log.
            for edition in editions:
                if edition.pop("topic", None) is not None:
                    edition["topic_in_log"] = True
            self.require_fit(result, operator=operator)
        return result

    def desk(self, keeper, now, start=None):
        result = self.room.desk(keeper, now)
        tasks = result["assignments"]
        if start is not None:
            result["assignments"] = [task for task in tasks if task["start"] == start]
        elif len(tasks) > 1:
            result.update(assignments=tasks[:1], additional_assignments=len(tasks) - 1)
        if "control_room" in result and frame_size(result, operator=False) > self.limit:
            del result["control_room"]
            result["control_room_omitted"] = True
        self.require_fit(result)
        return result

    def log(self, start, now, cursor, *, operator):
        result = {"history": [], "pages": [], "next_cursor": MAX_CURSOR}
        if cursor is None:
            result.update(self.room.log_header(start, now=now), coverage=self.station.air.coverage(start, now))
            cursor = {"history": 0, "pages": 0}
            # Coverage grows after the take. Send a large script on its own
            # next page if it no longer fits alongside the measured spans.
            if frame_size(result, operator=operator) > self.limit:
                del result["draft"]
                result["next_cursor"] = {**cursor, "draft": True}
                self.require_fit(result, operator=operator)
                return result
        else:
            self.room.get(start)
            cursor = dict(fields(cursor, ("history", "pages"), ("draft",)))
            draft = cursor.pop("draft", False)
            if type(draft) is not bool or any(type(k) is not int or not 0 <= k <= sys.maxsize
                                               for k in cursor.values()):
                raise InvalidInput("Use the next_cursor returned by station_log")
            if draft:
                result["draft"] = self.room.log_header(start)["draft"]
        # Reserve space for a continuation even on the first entry. Each row
        # occurs once in structuredContent and once in the escaped text copy.
        position = dict(cursor)
        used = self.require_fit(result, operator=operator)
        for section, key, row in self.room.log_entries(start, **cursor):
            item = encode_output(row)
            if result[section]:
                item = ", " + item
            used += len(item.encode()) + len(encode_output(item).encode()) - len('""')
            if used > self.limit:
                if position == cursor and "draft" not in result:
                    # A replan wraps an already accepted draft in more metadata.
                    # Keep the complete row and cursor on both host ports even
                    # when duplicating it as escaped MCP text would not fit.
                    position[section] = key
                    result[section].append(row)
                    page = StructuredPage(result, next_cursor=position)
                    self.require_fit(page, operator=operator)
                    return page
                result["next_cursor"] = position
                return result
            position[section] = key
            result[section].append(row)
        del result["next_cursor"]
        return result

    def preflight(self, start, now, receipt):
        # Called inside the newsroom transaction. A refusal rolls back the
        # contribution, its ticket, and every notification before dispatch.
        self.require_fit(receipt)
        header = self.room.log_header(start)
        page = {"history": [], "pages": [], "next_cursor": MAX_CURSOR}
        self.require_fit({**header, "coverage": self.station.air.coverage(start, now), **page}, operator=True)
        self.require_fit({**page, "history": [self.room.last_contribution(start)]}, operator=True)
        assigned = header["edition"]["waiting_for"]
        if assigned is not None:
            task = self.desk(assigned, now, start)["assignments"]
            # The control room and other assignments may grow independently.
            self.require_fit({"assignments": task, "additional_assignments": sys.maxsize,
                              "control_room_omitted": True})

    def observe(self, args):
        fields(args, INPUT_SCHEMA["required"])
        status = self.station.status()
        reading = {"source": status["on_air"].get("source", "starting"),
                   "emitted_seconds": status["coverage"]["emitted_seconds"],
                   "unobserved_seconds": status["coverage"]["unobserved_seconds"],
                   "outstanding_signals": status["outstanding_signals"]}
        now = self.station.clock()
        return {"rows": [{"id": stable_id("air", int(now), reading), "lane_id": "station/air",
                          "kind": "value", "title": "Station output", "observed_at": now,
                          "subject_id": INSTALLATION, "actor": None, "clock": None, "fields": reading,
                          "evidence": [], "related_ids": []}], "coverage": []}

    def dispatch(self, keeper, tool, args):
        now = self.station.clock()
        if keeper is None:
            if tool not in OPERATOR_TOOLS:
                raise Refusal("forbidden", "The operator cannot write on behalf of a Keeper")
            if tool == "station_listen":
                fields(args, ())
                return {"listener_url": self.station.dial.url}
        elif keeper not in self.room.lineup.crew:
            raise Refusal("forbidden", "This Keeper is outside the station roster")

        def check(receipt):
            self.preflight(args["start"], now, receipt)

        match tool:
            case "station_status":
                fields(args, ())
                result = self.station.status()
                # The dial shares this snapshot with the private listener.
                air = result["on_air"] = dict(result["on_air"])
                editions = []
                for key in ("edition", "next"):
                    if air.get(key) is not None:
                        air[key] = dict(air[key])
                        editions.append(air[key])
                return self.summaries(result, editions, operator=keeper is None)
            case "station_grid":
                fields(args, (), ("at",))
                if "at" in args and type(args["at"]) is not int:
                    raise InvalidInput("Use integer Unix seconds")
                grid = {"editions": self.station.air.grid(args.get("at", now), now)}
                return self.summaries(grid, grid["editions"], operator=keeper is None)
            case "station_log":
                fields(args, ("start",), ("cursor",))
                if "cursor" in args and args["cursor"] is None:
                    raise InvalidInput("Use the next_cursor returned by station_log")
                return self.log(args["start"], now, args.get("cursor"), operator=keeper is None)
            case "station_desk":
                fields(args, ())
                return self.desk(keeper, now)
            case "station_assignment":
                fields(args, ("start",))
                self.room.get(args["start"])
                return self.desk(keeper, now, args["start"])
            case str() if tool in FORMS:
                schema = FORMS[tool][1]
                fields(args, schema["required"], schema["properties"])
                request = dict(args)
                payload = {"start": request.pop("start"), "ticket": request.pop("ticket"), "content": request}
                result = self.room.submit(keeper, payload, now, form=tool, preflight=check)
            case "station_remind":
                result = self.room.remind(keeper, args, now, preflight=check)
            case "station_return":
                result = self.room.send_back(keeper, args, now, preflight=check)
            case _:
                raise InvalidInput("Unknown station tool")
        self.station.changed.set()
        return result

    def call(self, name, args):
        operator = name == "lane_operator"

        def reject(code, message, *, unknown=False):
            result = {"code": code, "message": message}
            if operator:
                return tool_result({"status": "outcome_unknown" if unknown else "failed_before_effect",
                                    "result": result})
            return tool_result(result, error=True,
                               effect="effect_outcome_unknown" if unknown else "proven_pre_effect",
                               error_class="runtime_failure" if unknown else "workflow_rejection")

        try:
            validate_json(args)
            if name == "lane_observe":
                return tool_result(self.observe(args), summary="Station output")
            if operator:
                fields(args, ("tool", "arguments"))
                result = self.dispatch(None, args["tool"], args["arguments"])
                return success(result, True)
            if name != "lane_call":
                raise Refusal("forbidden", "Use the MASC host connection")
            fields(args, ("tool", "arguments", "caller"))
            caller = args["caller"]
            if not isinstance(caller, dict) or caller.get("kind") != "keeper":
                raise Refusal("forbidden", "This port requires a Keeper identity")
            fields(caller, ("kind", "name"))
            keeper = text(caller["name"], "name")
            return success(self.dispatch(keeper, args["tool"], args["arguments"]), False)
        except Refusal as error:
            return reject(error.code, str(error))
        except InvalidInput as error:
            return reject("invalid_request", str(error))
        except sqlite3.Error:
            return reject("journal_unavailable", "Could not confirm the station record", unknown=True)


async def serve(station, limit, version):
    loop = asyncio.get_running_loop()
    loop.add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    jobs = []
    try:
        await station.start()
        jobs = [asyncio.create_task(station.operate()),
                asyncio.create_task(requests(Worker(station, limit), limit, INSTALLATION, version))]
        done, _ = await asyncio.wait(jobs, return_when=asyncio.FIRST_COMPLETED)
        for job in done:
            await job
    except asyncio.CancelledError:
        pass
    finally:
        for job in jobs:
            job.cancel()
        await asyncio.gather(*jobs, return_exceptions=True)
        await asyncio.to_thread(station.dial.close)
        station.room.db.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--max-reply-bytes", required=True, type=int)
    parser.add_argument("--base-path", required=True, type=Path)
    parser.add_argument("--masc-port", required=True, type=int)
    parser.add_argument("--listen-port", type=int, default=0)
    parser.add_argument("--ffmpeg", required=True, type=Path)
    parser.add_argument("--runtime-tts", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    lineup = Lineup.load(HERE / "station.toml")
    runtime = (args.runtime_tts, args.base_path) if args.runtime_tts else None
    studio = Studio(lineup, HERE / "music", args.state_dir, args.ffmpeg, runtime=runtime)
    room = Newsroom(connect(args.state_dir / "station.db"), lineup, studio.library)
    station = Station(room, studio, Dial(args.listen_port), args.base_path / ".masc", args.masc_port)
    version = tomllib.loads((HERE / "lane.toml").read_text())["revision"]
    asyncio.run(serve(station, args.max_reply_bytes, version))


if __name__ == "__main__":
    main()
