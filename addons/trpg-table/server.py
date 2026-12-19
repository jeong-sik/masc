"""The TRPG table worker.

The host runs this as a host process over stdio: MCP tools in, structured
content out, and the state directory the host names for this installation.
Keepers play through the tools the table exports (`lane_call`); the operator
and the cables through `lane_act`. The worker asks the host for each
narration (`lane_host_requests`) and consumes each answer
(`lane_host_result`). Every decision is in flow, every row in projection, and
every fact in the log under the persistent state directory, so a restarted
worker on the same state directory carries on where the last stopped.

The worker also serves the table's screen on a loopback port (watch.py), and
refreshes its frames after it answers each request."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import secrets
import sys
import time
import tomllib
from typing import Callable, Mapping, TypeVar, assert_never, cast

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from action_input import party_of_json, sit_of_json  # noqa: E402
from campaign_folders import Campaigns  # noqa: E402
import draws  # noqa: E402
from designs import Design, DesignLogError, Designs, ProposalId, proposal_id_of, step as design_step  # noqa: E402
from endings import ESCAPES, Then, ending_to_json  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Prompts, Refused, Unfit, ending  # noqa: E402
from frames import Frames  # noqa: E402
from narrate import template_of  # noqa: E402
from pictures import schema_file_problem  # noqa: E402
from protocol import InvalidInput, decode_json, encode_output, reply_id  # noqa: E402
from projection import WIDEST_TIME, campaign_rows, design_rows, rows  # noqa: E402
from records import InvalidResult, LogError  # noqa: E402
from schemas import (ACTIONS, CABLED, CONTEXT, EMPTY_BINDING, INPUTS, TOOLS, Action, Tool,  # noqa: E402
                     problem_of)
from strict import integer, named  # noqa: E402
from table import Table  # noqa: E402
from tally import Tally  # noqa: E402
from rulesets import DEFAULT_NAME as DEFAULT_RULESET, Difficulty, difficulty_of  # noqa: E402
from themes import DEFAULT_THEME  # noqa: E402
import exports  # noqa: E402
from watch import WIDEST_ROW, Watch  # noqa: E402

# The largest JSON-RPC id the host can send, so a measured reply is an upper bound.
WIDEST_ID = 2 ** 53
# What came of an action, as its receipt says it.
CONFIRMED, FAILED_BEFORE_EFFECT = "confirmed", "failed_before_effect"
FAILURE = "io.github.jeong-sik/masc.lane.failure"
# The longest name a Keeper may have, and so a seat.
SEAT_MOST = 128
SEAT = re.compile(rf"[a-z0-9._-]{{1,{SEAT_MOST}}}")
# A Keeper not seated at the table with the longest name SEAT takes: trpg_table answers it widest.
WIDEST_UNSEATED = "-" * SEAT_MOST
# The longest text a time takes in a reply. A write is measured with the ends that may follow it,
# whose time is not known yet, so each time such an end writes is counted this long.
TIME_TEXT_MOST = len(json.dumps(WIDEST_TIME))
_T = TypeVar("_T")


class Refusal(ValueError):
    """Why what a Keeper asked is refused. Nothing is written."""


class Unkept(Exception):
    """A line could not be kept, and may or may not be on disk."""


def cabled(action: dict[str, object]) -> dict[str, object]:
    """The action a cable into `in.act:<action_id>` names by its id. It carries
    pointers, never words."""
    if problem_of(CABLED, action) is not None or action["action_id"] != Action.RESOLVE:
        raise InvalidInput(f"a cable into this table can only close the round: in.act:{Action.RESOLVE}")
    return {"kind": Action.RESOLVE.value}


def unwritten(unfit: Unfit) -> str:
    """Why lines were not written, as a refusal says it."""
    return f"{unfit}; nothing was written"


def said(message: str) -> str:
    """The message as it can be sent. One that holds text UTF-8 cannot carry
    names that and not the text."""
    try:
        encode_output(message)
    except InvalidInput:
        return "the refusal names text that cannot be sent"
    return message


def rejected(message: str) -> dict[str, object]:
    """A Keeper's call is refused. Nothing was written, and the same call is
    refused again."""
    return {"structuredContent": {"code": "refused", "message": message}, "isError": True,
            "content": [{"type": "text", "text": message}],
            "_meta": {FAILURE: {"class": "workflow_rejection", "effect": "proven_pre_effect"}}}


def failed(message: str, written: bool) -> dict[str, object]:
    """The table could not be read, or the line could not be kept. The second
    does not say whether the table changed."""
    return {"structuredContent": {"code": "unavailable", "message": message}, "isError": True,
            "content": [{"type": "text", "text": message}],
            "_meta": {FAILURE: {"class": "runtime_failure",
                                "effect": "effect_outcome_unknown" if written else "proven_pre_effect"}}}


def object_arg(value: object, label: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise InvalidInput(f"{label} must be an object")
    return cast(dict[str, object], value)


def exact(value: object, schema: Mapping[str, object], label: str) -> dict[str, object]:
    """An object with every field the closed [schema] requires, and none it does
    not describe."""
    typed = object_arg(value, label)
    problem = problem_of(schema, typed)
    if problem is not None:
        raise InvalidInput(f"{label}: {problem}")
    return typed


def arguments_of(tool: str, value: object) -> dict[str, object]:
    """The arguments of [tool], by the schema tools/list gives for it."""
    return exact(value, INPUTS[tool], f"{tool} arguments")


def string(value: object, label: str) -> str:
    """A field that must be text. Whether the text can be used is the table's
    to say, so its refusal names the rule and not the type."""
    if not isinstance(value, str):
        raise InvalidInput(f"{label} must be text")
    return value


def text_of(value: object, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise InvalidInput(f"{label} must be a non-blank string")
    return value


def theme_of(fields: dict[str, object]) -> str:
    """The theme a campaign is opened under. One that names none is played under
    the default one."""
    return string(fields["theme"], "theme") if "theme" in fields else DEFAULT_THEME


def then_of(fields: dict[str, object]) -> Then:
    """What follows a campaign once it ends. One that names nothing stops."""
    if "then" not in fields:
        return Then.STOP
    then = named(Then, fields["then"])
    if then is None:
        raise InvalidInput(f"then is one of {', '.join(Then)}")
    return then


def design_of_open(fields: dict[str, object]) -> ProposalId | None:
    """Which way an open goes: from the proposal `design` names, or directly
    from `premise` and `goal`. A call that gives a proposal and any of what it
    holds, or neither way, is refused, naming the fields (designer RFC §4.4)."""
    if "design" in fields:
        given = [name for name in ("premise", "goal", "ruleset") if name in fields]
        if given:
            raise InvalidInput(f"an open from a design takes no {', '.join(given)}: the proposal holds them")
        try:
            return proposal_id_of(fields["design"], "design")
        except LogError as error:
            raise InvalidInput(str(error)) from error
    missing = [name for name in ("premise", "goal") if name not in fields]
    if missing:
        raise InvalidInput(f"an open without a design needs {' and '.join(missing)}")
    return None


def pictures_of(fields: dict[str, object]) -> bool:
    """Whether a campaign draws its scenes. One that says nothing draws none."""
    if "pictures" not in fields:
        return False
    if not isinstance(fields["pictures"], bool):
        raise InvalidInput("pictures is true or false")
    return fields["pictures"]


def ruleset_of(fields: dict[str, object]) -> str:
    """The ruleset a campaign is opened with. One that names none is played by
    the package's default one."""
    return string(fields["ruleset"], "ruleset") if "ruleset" in fields else DEFAULT_RULESET


def tool_result(output: dict[str, object], summary: str) -> dict[str, object]:
    return {"content": [{"type": "text", "text": summary}], "structuredContent": output, "isError": False}


def keeper_reply(view: dict[str, object]) -> dict[str, object]:
    """A Keeper's answer. A Keeper reads the text of a tool result and nothing
    else of it, so the table is that text. The structured content is the same
    table, for a caller that reads it."""
    return tool_result(view, encode_output(view))


def reply(request_id: object, result: dict[str, object]) -> str:
    return encode_output({"jsonrpc": "2.0", "id": request_id, "result": result})


class Worker:
    def __init__(self, state: Path, prompts: Prompts, max_reply_bytes: int,
                 screen: Callable[[], dict[str, object]]):
        self.max_reply_bytes = max_reply_bytes
        self.flow = Flow(Campaigns(state), prompts, self.fits, self.holds)
        self.context: dict[str, object] | None = None
        self.screen = screen

    def shown(self, table: Table | None, tallies: tuple[Tally, ...], designs: Designs | str,
              number: int, screen: dict[str, object]) -> list[dict[str, object]]:
        """The table's rows, a row for each campaign shown, the rows of the
        designs for campaign [number], the next to open, and [screen], the
        row that says where its screen is."""
        return [*rows(table), *campaign_rows(tallies), *design_rows(designs, number), screen]

    def served(self, lines: tuple[e.Event, ...], designs: Designs | str,
               screen: dict[str, object]) -> tuple[Table | None, list[dict[str, object]], dict[str, object]]:
        """Everything a reply serves once [lines] are written to the campaign
        and the design log holds [designs]: the table, its rows with the
        screen's row [screen], and what trpg_table adds to the table as a
        Keeper sees it. No lines is the table as it stands."""
        if lines:
            after: Table | None = self.flow.table_after(lines)
            tallies, opens = self.flow.tallies_after(lines), self.flow.opens_next_after(lines)
            designing = self.flow.designs_next_after(lines)
        else:
            after, tallies = self.flow.table(), self.flow.tallies()
            opens, designing = self.flow.opens_next(), self.flow.designs_next()
        number = self.flow.next_after(lines)
        added = {**exports.campaigns_of(tallies, opens), "design": exports.design_of(designs, number, designing)}
        return after, self.shown(after, tallies, designs, number, screen), added

    def fits(self, request: dict[str, object]) -> bool:
        return self.listing_bytes([request]) <= self.max_reply_bytes

    def listing_bytes(self, requests: list[dict[str, object]]) -> int:
        line = reply(WIDEST_ID, tool_result({"requests": requests}, f"{len(requests)} host requests"))
        return len((line + "\n").encode("utf-8"))

    def bind(self, raw: object) -> None:
        context = exact(raw, CONTEXT, "context")
        if self.context is not None and self.context != context:
            raise InvalidInput("request targets a different worker incarnation")
        self.context = context

    def observation(self) -> dict[str, object]:
        """The table's rows. A log that cannot be read is an error, so the host
        shows it instead of an empty table."""
        try:
            return {"rows": self.served((), self.flow.designs_now(), self.screen())[1], "coverage": []}
        except LogError as error:
            raise InvalidInput(f"the table's log cannot be read: {error}") from error

    def listing(self) -> tuple[dict[str, object], ...]:
        try:
            return self.flow.listing()
        except LogError as error:
            raise InvalidInput(f"the table's log cannot be read: {error}") from error

    def observe(self, args: object) -> dict[str, object]:
        typed = arguments_of(Tool.OBSERVE, args)
        self.bind(typed["context"])
        if exact(typed["binding"], EMPTY_BINDING, "binding")["sources"] != [] or typed["sources"] != []:
            raise InvalidInput("this table binds no sources")
        return self.observation()

    def refuse(self, request_id: str | None, reason: str) -> dict[str, object]:
        try:
            output: dict[str, object] = self.observation()
        except InvalidInput:
            output = {"rows": [], "coverage": []}
        return {"status": FAILED_BEFORE_EFFECT, "result": {"reason": reason, "request_id": request_id},
                "output": output}

    def act(self, args: object) -> dict[str, object]:
        request_id: str | None = None
        try:
            typed = arguments_of(Tool.ACT, args)
            self.bind(typed["context"])
            request_id = text_of(typed["request_id"], "request_id")
            action = object_arg(typed["action"], "action")
            if "action_id" in action:
                action = cabled(action)
        except InvalidInput as error:
            return self.refuse(request_id, str(error))
        kind = named(Action, action.get("kind"))
        if kind is None:
            return self.refuse(request_id, f"{action.get('kind')!r} is not an action of this table")
        try:
            fields = exact(action, ACTIONS[kind], kind)
            match kind:
                case Action.OPEN:
                    design = design_of_open(fields)
                    language, party = string(fields["language"], "language"), party_of_json(fields["party"])
                    if design is None:
                        outcome = self.flow.open(request_id, string(fields["premise"], "premise"),
                                                 string(fields["goal"], "goal"), then_of(fields), language, party,
                                                 time.time(), theme_of(fields), ruleset_of(fields),
                                                 pictures_of(fields))
                    else:
                        outcome = self.flow.open_designed(request_id, design, then_of(fields), language, party,
                                                          time.time(), theme_of(fields), pictures_of(fields))
                case Action.DECLARE:
                    outcome = self.flow.declare(string(fields["seat"], "seat"), integer(fields["option"], "option"),
                                                string(fields["intent"], "intent"), time.time())
                case Action.RESOLVE:
                    outcome = self.flow.resolve(time.time(), integer(fields["round"], "action.round")
                                                if "round" in fields else None)
                case Action.SIT:
                    outcome = self.flow.sit(*sit_of_json(fields), time.time())
                case Action.THEN:
                    outcome = self.flow.set_then(then_of(fields), time.time())
                case Action.END:
                    outcome = self.flow.end(time.time())
                case Action.EXPORT:
                    picked = fields.get("campaign")
                    path = self.flow.log_path(None if picked is None else integer(picked, "action.campaign"))
                    if isinstance(path, Refused):
                        return self.refuse(request_id, path.reason)
                    return self.exported(request_id, path)
                case _:
                    assert_never(kind)
            if isinstance(outcome, Refused):
                return self.refuse(request_id, outcome.reason)
            return self.written(request_id, outcome)
        except Unfit as unfit:
            return self.refuse(request_id, unwritten(unfit))
        except (InvalidInput, LogError, OSError) as error:
            return self.refuse(request_id, str(error))

    def answer(self, lines: tuple[e.Event, ...]) -> dict[str, object]:
        """An action's reply once [lines] are written: the receipt and the
        table's rows, which observe then answers too."""
        return confirmed(lines, self.served(lines, self.flow.designs_now(), self.screen())[1])

    def overflow(self, lines: tuple[e.Event, ...], times: int, designs: Designs | str,
                 receipt: tuple[e.Event, ...]) -> str | None:
        """Which reply outgrows max_reply_bytes once [lines] are written and
        the design log holds [designs], or None: the reply to the write of
        [receipt] with the table's rows and the screen's row at its widest,
        trpg_table as a Keeper then reads it, every seat at the table and one
        not seated under the longest name, or a request the host then lists.
        [times] is how much longer than written each time of the end may be:
        one in each row and two in the last campaign's result, which
        trpg_table carries twice, as text and as structured content."""
        after, rows, added = self.served(lines, designs, dict(WIDEST_ROW))
        size = len((reply(WIDEST_ID, tool_result(confirmed(receipt, rows), CONFIRMED)) + "\n").encode("utf-8"))
        if size + times * (len(rows) + 2) > self.max_reply_bytes:
            return "the table's rows"
        seats = () if after is None else tuple(member.seat for member in after.characters)
        for caller in (WIDEST_UNSEATED, *seats):
            read = {**exports.view(after, caller), **added}
            if len((reply(WIDEST_ID, keeper_reply(read)) + "\n").encode("utf-8")) + times * 4 > self.max_reply_bytes:
                return "trpg_table"
        if any(not self.fits(request) for request in self.flow.listing_of(after)):
            return "a host request"
        return None

    def room(self, lines: tuple[e.Event, ...], designs: Designs | str) -> str | None:
        """Why the replies cannot hold the table [lines] leave with the design
        log holding [designs], or None. Every write is measured as written
        and, while the campaign it leaves is played, with each end that may
        follow it on its own (ESCAPES): the operator's, and each broken one,
        or the end once it is decided. So whichever of them comes next fits,
        and leaves a table the next write can be measured against."""
        written = self.overflow(lines, 0, designs, lines)
        if written is not None:
            return f"{written} would exceed max_reply_bytes"
        after = self.flow.table_after(lines) if lines else self.flow.table()
        if after is None or after.ended is not None:
            return None
        for end in dict.fromkeys(ending(after, escape) for escape in ESCAPES):
            # The end is written on its own, so its reply's receipt names it alone.
            ended = e.Ended(end, after.at)
            then = self.overflow((*lines, ended), TIME_TEXT_MOST, designs, (ended,))
            if then is not None:
                return f"{then} would exceed max_reply_bytes once the campaign ends"
        return None

    def holds(self, lines: tuple[e.Event, ...]) -> str | None:
        """Why the replies cannot hold the table [lines] leave, or None: the
        measure Flow.write takes before each write of the campaign."""
        return self.room(lines, self.flow.designs_now())

    def designed(self, design: Design) -> None:
        """Write a proposal or a note once the replies hold it."""
        reason = self.room((), design_step(self.flow.read_designs(), design))
        if reason is not None:
            raise Unfit(reason)
        try:
            self.flow.write_design(design)
        except OSError as error:
            # The line may or may not be on disk.
            raise Unkept(str(error)) from error

    def written(self, request_id: str, lines: tuple[e.Event, ...]) -> dict[str, object]:
        """Write an action's lines and answer with the table as they leave it."""
        answer = self.answer(lines)
        self.flow.write(lines)
        return answer

    def keeper_call(self, args: object) -> dict[str, object]:
        """One exported tool, as a Keeper called it. The host names the caller,
        and that name is the seat. A write answers with the table as the caller
        then sees it."""
        typed = arguments_of(Tool.CALL, args)
        # A verified webhook delivery is optional in the envelope. This table binds no source.
        if "webhook_event_id" in typed:
            raise Refusal("this table binds no sources")
        caller = object_arg(typed["caller"], "caller")
        if caller.get("kind") != "keeper":
            raise Refusal("a Keeper identity is required")
        # The name is a Keeper's: what a Keeper declaration may hold, and so text
        # every later write can keep. Anything else seats nobody.
        seat = string(caller.get("name"), "caller.name")
        if not SEAT.fullmatch(seat):
            raise Refusal("the caller is not named as a Keeper is")
        arguments = object_arg(typed["arguments"], "arguments")
        now = time.time()

        def argued(reader: Callable[..., _T], value: object) -> _T:
            """Read one argument. A reader of arguments and a reader of the log raise
            the same error; only the first is the Keeper's to answer for."""
            try:
                return reader(value)
            except LogError as error:
                raise Refusal(str(error)) from error

        def round_of(value: object) -> int:
            return integer(value, "round")

        def option_of(value: object) -> int:
            return integer(value, "option")

        def proposal_of(value: object) -> ProposalId:
            return proposal_id_of(value, "proposal")

        def difficulty(value: object) -> Difficulty:
            return difficulty_of(value, "difficulty")

        match typed["tool"]:
            case exports.OPEN:
                fields = arguments_of(exports.OPEN, arguments)
                language, design = string(fields["language"], "language"), design_of_open(fields)
                # The campaign's number is in the hash: the same Keeper asking the same
                # open twice is refused the second time, as a campaign is then being played.
                opens = self.flow.campaigns.current().opens

                def asked(words: str) -> str:
                    return "keeper-" + hashlib.sha256(
                        f"{opens}\n{seat}\n{language}\n{words}".encode("utf-8", "surrogatepass")).hexdigest()

                if design is None:
                    premise, goal = string(fields["premise"], "premise"), string(fields["goal"], "goal")
                    outcome = self.flow.open(asked(f"{premise}\n{goal}"), premise, goal, then_of(fields), language, (),
                                             now, theme_of(fields), ruleset_of(fields), pictures_of(fields))
                else:
                    outcome = self.flow.open_designed(asked(f"design {design}"), design, then_of(fields), language,
                                                      (), now, theme_of(fields), pictures_of(fields))
            case exports.TABLE:
                arguments_of(exports.TABLE, arguments)
                table, _, added = self.served((), self.flow.designs_now(), self.screen())
                return {**exports.view(table, seat), **added}
            case exports.DESIGN:
                fields = arguments_of(exports.DESIGN, arguments)
                proposed = self.flow.propose(seat, now, string(fields["premise"], "premise"),
                                             string(fields["goal"], "goal"), string(fields["ruleset"], "ruleset"),
                                             argued(difficulty, fields["difficulty"]), string(fields["reason"], "reason"))
                if isinstance(proposed, Refused):
                    raise Refusal(proposed.reason)
                self.designed(proposed)
                return {"proposal": str(proposed.proposal), "campaign": proposed.proposal.campaign}
            case exports.NOTE:
                fields = arguments_of(exports.NOTE, arguments)
                noted = self.flow.note(seat, now, argued(proposal_of, fields["proposal"]), string(fields["note"], "note"))
                if isinstance(noted, Refused):
                    raise Refusal(noted.reason)
                self.designed(noted)
                return {"proposal": str(noted.proposal), "noted": True}
            case exports.TURN:
                fields = arguments_of(exports.TURN, arguments)
                outcome = self.flow.declare(seat, argued(option_of, fields["option"]), string(fields["intent"], "intent"),
                                            now, argued(round_of, fields["round"]))
            case exports.RESOLVE:
                fields = arguments_of(exports.RESOLVE, arguments)
                outcome = self.flow.resolve(now, argued(round_of, fields["round"]))
            case other:
                raise Refusal(f"{other!r} is not a tool of this table")
        if isinstance(outcome, Refused):
            raise Refusal(outcome.reason)
        # This reply is the table without the campaigns, which the write measures with them.
        seen = exports.view(self.flow.table_after(outcome), seat)
        try:
            self.flow.write(outcome)
        except OSError as error:
            # The line may or may not be on disk.
            raise Unkept(str(error)) from error
        return seen

    def exported(self, request_id: str, path: Path | None) -> dict[str, object]:
        """The log at [path], or an empty one before the first campaign. A
        campaign that was opened has a log: one gone since the folders were
        read is refused, not sent as if the campaign had written nothing."""
        try:
            data = b"" if path is None else path.read_bytes()
        except FileNotFoundError as error:
            raise LogError(f"the log {path} is gone") from error
        # Only newline-terminated writes belong to the recovered table.
        # Leave an interrupted write on disk for the log's next append.
        data = data[:data.rfind(b"\n") + 1]
        output = self.observation()  # an unreadable log is not exported as if it were the record
        artifact = {"id": "log", "mime_type": "application/x-ndjson",
                    "data_base64": base64.b64encode(data).decode("ascii")}
        return {"status": CONFIRMED,
                "result": {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), "request_id": request_id},
                "output": {**output, "artifacts": [artifact]}}

    def host_requests(self, args: object) -> dict[str, object]:
        arguments_of(Tool.HOST_REQUESTS, args)
        listed: list[dict[str, object]] = []
        for request in self.listing():
            # A request that does not fit with those before it is listed in the
            # next reply. One that does not fit alone is an error: dropped, the
            # table would wait for it for ever and show nothing.
            if self.listing_bytes([request]) > self.max_reply_bytes:
                raise InvalidInput(f"a host request does not fit the frame of {self.max_reply_bytes} bytes")
            if self.listing_bytes(listed + [request]) <= self.max_reply_bytes:
                listed.append(request)
        return {"requests": listed}

    def host_result(self, args: object) -> dict[str, object]:
        typed = arguments_of(Tool.HOST_RESULT, args)
        if not isinstance(typed["request_id"], str):
            raise InvalidInput("request_id must be a string")
        try:
            return {"accepted": self.flow.deliver(typed["request_id"], typed["result"], time.time())}
        except (LogError, InvalidResult, Unfit) as error:
            raise InvalidInput(str(error)) from error


def confirmed(lines: tuple[e.Event, ...], rows: list[dict[str, object]]) -> dict[str, object]:
    """The reply to an action that wrote [lines] and left [rows]."""
    return {"status": CONFIRMED, "result": result_of(lines), "output": {"rows": rows, "coverage": []}}


def result_of(lines: tuple[e.Event, ...]) -> dict[str, object]:
    """What the receipt says of the lines an action wrote."""
    declared = next((line for line in lines if isinstance(line, e.Declared)), None)
    if declared is not None:
        match declared.taken:
            case e.Chose(option, roll):
                return {"round": declared.round_no, "seat": declared.seat, "option": option,
                        "check": exports.check_of(roll)}
            case e.HeldBack():
                return {"round": declared.round_no, "seat": declared.seat, "option": None, "check": None}
    first = lines[0] if lines else None
    if isinstance(first, e.CampaignOpened):
        return {"campaign": first.campaign_id, "round": 1}
    if isinstance(first, e.SeatJoined):
        return {"seat": first.seat, "joined": True}
    if isinstance(first, e.RoundClosed):
        return {"round": first.round_no, "closed": True}
    if isinstance(first, e.Ended):
        return {"ended": ending_to_json(first.ending)}
    return {}


def port(text: str) -> int:
    """A TCP port; 0 lets the system pick a free one."""
    value = int(text)
    if not 0 <= value <= 65535:
        raise argparse.ArgumentTypeError(f"{text} is not a port")
    return value


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--screen-port", type=port, required=True)
    options = parser.parse_args()
    manifest = tomllib.loads((HERE / "lane.toml").read_text(encoding="utf-8"))
    resources = cast(dict[str, object], manifest["resources"])
    # A new name each start: a page that followed the worker before this one starts over.
    frames = Frames(options.state_dir, secrets.token_hex(8))
    frames.refresh()
    watch = Watch(frames, options.screen_port, time.time)
    watch.start()
    problem = schema_file_problem()
    if problem is not None:
        raise LogError(problem)
    prompts = Prompts(template_of((HERE / "prompts" / "narrate.md").read_text(encoding="utf-8")),
                      draws.prompt_of((HERE / "prompts" / "draw.md").read_text(encoding="utf-8")))
    worker = Worker(options.state_dir, prompts, cast(int, resources["max_reply_bytes"]), watch.observed)
    for line in sys.stdin.buffer:
        request_id = None
        try:
            request = object_arg(decode_json(line.decode("utf-8")), "request")
            request_id = reply_id(request.get("id"))
            if "id" not in request or "method" not in request:
                continue
            method, params = request["method"], object_arg(request.get("params", {}), "params")
            result: dict[str, object]
            if method == "initialize":
                result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                          "serverInfo": {"name": "masc-trpg-table", "version": cast(str, manifest["revision"])}}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": TOOLS}
            elif method == "tools/call":
                result = call(worker, params)
            else:
                print(encode_output({"jsonrpc": "2.0", "id": request_id,
                                     "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                continue
            encoded = reply(request_id, result)
            if method == "tools/call" and len((encoded + "\n").encode("utf-8")) > worker.max_reply_bytes:
                encoded = reply(request_id, {"content": [{"type": "text", "text":
                                "the reply exceeds the declared max_reply_bytes; nothing was sent"}], "isError": True})
        except (json.JSONDecodeError, UnicodeDecodeError):
            encoded = encode_output({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
        except InvalidInput as error:
            encoded = encode_output({"jsonrpc": "2.0", "id": request_id, "error": {"code": -32602, "message": str(error)}})
        print(encoded, flush=True)
        # After the answer, so the host does not wait for the screen.
        frames.refresh()


def call(worker: Worker, params: dict[str, object]) -> dict[str, object]:
    """One tools/call. A request the worker cannot read or keep is an error
    reply, so the host shows it, keeps its result, and the worker lives on.
    The worker never ends on one request: the host would start it again with
    the same request and nothing to show why."""
    tool, arguments = named(Tool, params.get("name")), params.get("arguments")
    try:
        match tool:
            case Tool.OBSERVE:
                output = worker.observe(arguments)
                return tool_result(output, f"{len(cast(list[object], output['rows']))} rows")
            case Tool.ACT:
                output = worker.act(arguments)
                return tool_result(output, cast(str, output["status"]))
            case Tool.HOST_REQUESTS:
                output = worker.host_requests(arguments)
                return tool_result(output, f"{len(cast(list[object], output['requests']))} host requests")
            case Tool.HOST_RESULT:
                return tool_result(worker.host_result(arguments), "consumed")
            case Tool.CALL:
                return keeper_tool(worker, arguments)
            case Tool.TOOL_EFFECTS:
                arguments_of(Tool.TOOL_EFFECTS, arguments)
                return tool_result({"tools": exports.EFFECTS}, "declared")
            case None:
                raise InvalidInput("unknown tool")
            case _:
                assert_never(tool)
    except (InvalidInput, LogError, OSError, InvalidResult) as error:
        return {"content": [{"type": "text", "text": str(error)}], "isError": True}


def keeper_tool(worker: Worker, arguments: object) -> dict[str, object]:
    """One exported tool for a Keeper. What the table refuses is an error the
    Keeper can act on; what the worker failed to do is one it cannot."""
    try:
        return keeper_reply(worker.keeper_call(arguments))
    except Unfit as unfit:
        return rejected(said(unwritten(unfit)))
    except (Refusal, InvalidInput) as error:
        return rejected(said(str(error)))
    except Unkept as error:
        return failed(f"the line could not be kept: {error}", written=True)
    except DesignLogError as error:
        return failed(str(error), written=False)
    except (LogError, OSError, InvalidResult) as error:
        return failed(f"the table cannot be read: {error}", written=False)


if __name__ == "__main__":
    main()
