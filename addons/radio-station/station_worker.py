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
from editorial import Step
from inputs import Refusal, fields, text
from lineup import Lineup
from newsroom import Newsroom, connect
from protocol import INPUT_SCHEMA, OUTPUT_SCHEMA, InvalidInput, stable_id, validate_json
from radio_mcp import closed, requests, tool_description, tool_result
from studio import Studio

TEXT = {"type": "string", "minLength": 1}
NUMBER = {"type": "integer"}
OPAQUE = {"type": "object", "properties": {}, "additionalProperties": True}
CONTENT = closed({
    **{key: TEXT for key in ("commission", "dj", "reason", "absent_dj", "topic", "change_reason",
                            "agreement", "disagreement", "follow_up", "decision", "note")},
    **{key: {"type": "array", "items": TEXT} for key in
       ("sources", "guests", "questions", "openings", "tracks", "positions", "challenges", "replies", "recaps")},
})
TOOLS = {
    "station_status": ("Read the local station source, current cue and measured playout coverage.", closed({}), True),
    "station_grid": ("Read 12 two-hour shows beginning with the current slot or a supplied Unix second.",
                     closed({"at": NUMBER}), True),
    "station_desk": ("Read your own outstanding production assignments in air order. Use content_fields for submission.",
                     closed({}), True),
    "station_submit": ("Submit one assigned step. Copy start and ticket from station_desk. Use only the requested "
                       "content_fields. For speech, send four strings in round order. Reread station_desk after submitting.",
                       closed({"start": NUMBER, "ticket": TEXT, "content": CONTENT},
                              ("start", "ticket", "content")), False),
    "station_remind": ("Director or scheduler only. After repairing a missing Keeper or cable, notify the "
                       "current assignee again. Reuse request_id on retry. Never use to remind yourself.",
                       closed({"start": NUMBER, "revision": NUMBER, "request_id": TEXT, "reason": TEXT},
                              ("start", "revision", "request_id", "reason")), False),
    "station_return": ("Director only. Return a pre-air draft to a submitted step, invalidating later contributions "
                       "and approval. Use the current revision from station_grid and explain why.",
                       closed({"start": NUMBER, "revision": NUMBER, "step": {"type": "string", "enum": list(Step)},
                               "reason": TEXT}, ("start", "revision", "step", "reason")), False),
    "station_log": ("Read the edition's signed-in speakers, script, disputed points, follow-up, pages and actual "
                    "transmission coverage. Use the exact Unix start from station_grid.",
                    closed({"start": NUMBER}, ("start",)), True),
}
CONTROL = closed({"tool": TEXT, "arguments": OPAQUE, "caller": OPAQUE}, ("tool", "arguments", "caller"))
OPERATOR_TOOLS = ("station_status", "station_grid", "station_log", "station_listen")
OPERATOR = closed({"tool": {"type": "string", "enum": list(OPERATOR_TOOLS)}, "arguments": OPAQUE},
                  ("tool", "arguments"))


class Worker:
    tools = [
        tool_description("lane_observe", "Report source and measured station output without transcripts.",
                         INPUT_SCHEMA, True, outputSchema=OUTPUT_SCHEMA),
        tool_description("lane_call", "Route tools for the MASC-authenticated crew.", CONTROL),
        tool_description("lane_operator", "Inspect the station or request its private listening link.", OPERATOR),
        *(tool_description(name, *details) for name, details in TOOLS.items()),
    ]

    def __init__(self, station):
        self.station = station
        self.room = station.room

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
        match tool:
            case "station_status":
                fields(args, ())
                return self.station.status()
            case "station_grid":
                fields(args, (), ("at",))
                if "at" in args and type(args["at"]) is not int:
                    raise InvalidInput("Use integer Unix seconds")
                return {"editions": self.station.air.grid(args.get("at", now), now)}
            case "station_log":
                fields(args, ("start",))
                return self.station.log(args["start"])
            case "station_desk":
                fields(args, ())
                return self.room.desk(keeper, now)
            case "station_submit":
                result = self.room.submit(keeper, args, now)
            case "station_remind":
                result = self.room.remind(keeper, args, now)
            case "station_return":
                result = self.room.send_back(keeper, args, now)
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
                return tool_result({"status": "confirmed", "result": result,
                                    "io.github.jeong-sik/masc.observation-effect": "reads_only"})
            if name != "lane_call":
                raise Refusal("forbidden", "Use the MASC host connection")
            fields(args, ("tool", "arguments", "caller"))
            caller = args["caller"]
            if not isinstance(caller, dict) or caller.get("kind") != "keeper":
                raise Refusal("forbidden", "This port requires a Keeper identity")
            fields(caller, ("kind", "name"))
            keeper = text(caller["name"], "name")
            return tool_result(self.dispatch(keeper, args["tool"], args["arguments"]))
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
                asyncio.create_task(requests(Worker(station), limit, INSTALLATION, version))]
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
