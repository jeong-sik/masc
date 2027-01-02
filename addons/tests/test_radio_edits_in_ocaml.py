"""Operator edits of station.toml through the OCaml station.

Exercise the settings and timetable pages and check the file they write.
Generated files also cover different TOML spellings of the same settings.
The station must preserve unrelated values and comments on every edit.
"""

from __future__ import annotations

from collections.abc import Callable
import hashlib
import json
from pathlib import Path
import random
import re
import shutil
import sys
import tempfile
import tomllib
import unittest
from zoneinfo import ZoneInfoNotFoundError

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import SpeechProfile, StationConfig  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_station_in_ocaml import SOURCE, STATION_KNOBS, TIMETABLE  # noqa: E402
from worker import StationHost  # noqa: E402

type Document = dict[str, object]

CHANGES = 300
SPEAKERS = 300
TEXTS = ("늦은 밤의 노래", "새 이름 # 아님", 'say "hi"', "a\\b", "it's", "", "on_failure", "KR", "sangsu", "Two\nlines",
         "a\x7f", "x" * 700, "https://example.org/a", "Asia/Tokyo", "[station]")
WRONG_PROFILES: tuple[Document, ...] = (
    {"models": []}, {"models": ["runtime", {"model": "runtime"}]}, {"dialect": "x" * 81}, {"direction": "[크게]"},
    {"models": [{"model": "studio-box", "voice": "high"}]}, {"tone": "밝게"},
    {"models": ["eleven_flash_v2_5"], "backchannel_models": ["nobody"]})


class Notes:
    """Comments, each with a number of its own."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.count = 0

    def note(self) -> str:
        self.count += 1
        return f'# note {self.count}; "a" = [1] # more'

    def behind(self) -> str:
        return self.rng.choice(("", "", " ", "   ")) + self.note() if self.rng.random() < 0.4 else ""

    def between(self) -> str:
        return self.rng.choice(("\n", f"{self.note()}\n", f"  {self.note()}\n\n")) if self.rng.random() < 0.3 else ""


def written(rng: random.Random, value: object) -> str:
    """One of the ways to write a value."""
    match value:
        case bool():
            return stations.toml(value)
        case int() if value >= 0:
            return rng.choice((str(value), str(value), f"+{value}", hex(value), f"{value:_}"))
        case str() if value.isprintable() and "'" not in value:
            plain = stations.toml(value)
            return rng.choice((plain, plain, f"'{value}'", f"'''{value}'''",
                               f"'''\n{value}'''"))
        case list() if value and rng.random() < 0.3:
            return "[\n" + "".join(f"  {stations.toml(item)}, # ]\n" for item in value) + "]"
        case _:
            return stations.toml(value)


def lines(rng: random.Random, notes: Notes, table: Document) -> str:
    text = ""
    for key, value in table.items():
        name = rng.choice((key, key, key, f'"{key}"', f"'{key}'"))
        text += notes.between() + rng.choice(("", "", "  ")) + name + rng.choice((" = ", " = ", "=", "  =  "))
        text += written(rng, value) + notes.behind() + "\n"
    return text + notes.between()


def station_toml(rng: random.Random, notes: Notes, document: Document) -> str:
    """The tables in some order. The settings and the speakers are written in many ways."""
    parts: list[str] = []
    first = notes.between()
    for name, value in document.items():
        if name == "station" and rng.random() < 0.15:
            assert isinstance(value, dict)
            if rng.random() < 0.5:
                first += f"station = {stations.toml(value)}{notes.behind()}\n"
            else:
                for key, item in value.items():
                    first += f"station.{key} = {written(rng, item)}{notes.behind()}\n"
        elif name in ("station", "participants"):
            assert isinstance(value, dict)
            inner = {key: item for key, item in value.items() if key != "speech"}
            header = rng.choice((f"[{name}]", f"[{name}]", f"[ {name} ]", f'  ["{name}"]'))
            parts.append(f"{header}{notes.behind()}\n{lines(rng, notes, inner)}")
            speakers = value.get("speech")
            if speakers and rng.random() < 0.3:
                parts[-1] += f"speech = {stations.toml(speakers)}{notes.behind()}\n"
            elif speakers:
                assert isinstance(speakers, dict)
                parts += [f'[participants.speech."{who}"]{notes.behind()}\n{lines(rng, notes, table)}'
                          for who, table in speakers.items()]
        else:
            first += f"{name} = {stations.toml(value)}{notes.behind()}\n"
    rng.shuffle(parts)
    return first + "\n".join(parts)


def taken(document: Document) -> bool:
    try:
        StationConfig._parse_station_doc(document)
    except (KeyError, TypeError, ValueError, ZoneInfoNotFoundError):
        return False
    return True


def some_station(rng: random.Random) -> Document:
    while not taken(document := json.loads(json.dumps(stations.station(rng)))):
        pass
    participants = document["participants"]
    assert isinstance(participants, dict)
    if not participants.get("speech"):
        # A file without speakers has no table for them.
        participants.pop("speech", None)
    return document


def another(rng: random.Random, value: object) -> object:
    if rng.random() < 0.08:
        return rng.choice((True, 7, "a text"))
    match value:
        case bool():
            return rng.random() < 0.5
        case int():
            return rng.choice((value + 1, value + 1, max(0, value - 1), 60, 60, -1, 100_000, 2**53))
        case _:
            return rng.choice(TEXTS)


def settings_of(document: Document) -> dict[str, bool | int | str]:
    """The page can carry text, flags and JavaScript-safe integers."""
    station = document["station"]
    assert isinstance(station, dict)
    return {key: value for key, value in station.items()
            if isinstance(value, str | bool) or (isinstance(value, int) and abs(value) < 2**53)}


def changed(document: Document, values: Document) -> Document | None:
    """What the file says after the change. None when it is refused."""
    now = settings_of(document)
    if any(key not in now or type(now[key]) is not type(value) for key, value in values.items()):
        return None
    station = document["station"]
    assert isinstance(station, dict)
    after = {**document, "station": {**station, **values}}
    return after if taken(after) else None


def some_change(rng: random.Random, document: Document) -> Document:
    now = settings_of(document)
    values = {key: another(rng, now[key]) for key in rng.sample(sorted(now), min(len(now), rng.randint(1, 3)))}
    if rng.random() < 0.08:
        values[rng.choice(("no_such_key", "timed_minutes", "name", "motto"))] = "말"
    return values


def some_profile(rng: random.Random, document: Document) -> Document:
    profile = stations.speech(rng) if rng.random() < 0.8 else {}
    if "local_voices" not in document and rng.random() < 0.9:
        profile["models"] = ["supertonic", "runtime"] if "models" in profile else []
        if not profile["models"]:
            del profile["models"]
    if rng.random() < 0.15:
        profile.update(rng.choice(WRONG_PROFILES))
    return profile


def profile_of(document: Document, who: str) -> SpeechProfile:
    return StationConfig._parse_station_doc(document).speech.get(who, SpeechProfile())


def without(document: Document, who: str) -> Document:
    """Everything but how this one speaks."""
    copy: Document = json.loads(json.dumps(document))
    participants = copy.setdefault("participants", {})
    assert isinstance(participants, dict)
    participants.setdefault("speech", {}).pop(who, None)
    return copy


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class EditsInOcaml(unittest.TestCase):
    def folder(self) -> Path:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        return Path(folder.name).resolve()

    def files(self, seed: int, count: int) -> list[tuple[random.Random, Document, str]]:
        made: list[tuple[random.Random, Document, str]] = []
        for number in range(count):
            rng = random.Random(seed + number)
            document = some_station(rng)
            text = station_toml(rng, Notes(rng), document)
            self.assertEqual(tomllib.loads(text), document)
            made.append((rng, document, text))
        return made

    def test_a_setting_changes_and_nothing_else(self) -> None:
        files = self.files(81_000, CHANGES)
        changes = [some_change(rng, document) for rng, document, _ in files]
        said = records.ask(self.folder(), [request for (_, _, text), values in zip(files, changes, strict=True)
                                           for request in (["settings", text], ["change settings", text, values])])
        for number, ((_, document, text), values) in enumerate(zip(files, changes, strict=True)):
            shown, answer = said[2 * number:2 * number + 2]
            wanted = changed(document, values)
            with self.subTest(number, text=text, values=values, refused=answer.get("refused")):
                self.assertEqual(shown, {"ok": settings_of(document)})
                if wanted is None:
                    self.assertIn("refused", answer)
                    self.assertNotIn("ok", answer)
                else:
                    after = answer["ok"]
                    self.assertEqual(tomllib.loads(after), wanted)
                    self.assertEqual([note for note in re.findall("# note [0-9]+;", text) if note not in after], [])

    def test_a_settings_batch_is_validated_as_a_whole(self) -> None:
        source = ('[station]\nname = "첫 방송"\ntimezone = "Asia/Seoul"\n'
                  '[participants]\nhosts = ["dj"]\n')
        same = {"name": "첫 방송", "timezone": "Asia/Seoul"}
        both = {"name": "다음 방송", "timezone": "America/New_York"}
        invalid = [both | {"timezone": "No/Such_Zone"}, both | {"timezone": True}, both | {"absent": 1}]
        kept, saved, *refused = records.ask(self.folder(), [
            ["change settings", source, values] for values in (same, both, *invalid)])
        self.assertEqual(kept, {"ok": source})
        self.assertEqual(tomllib.loads(saved["ok"]), {"station": both, "participants": {"hosts": ["dj"]}})
        for values, answer in zip(invalid, refused, strict=True):
            with self.subTest(values=values):
                self.assertIn("refused", answer)
                self.assertNotIn("ok", answer)

    def test_a_speaker_changes_and_nobody_else(self) -> None:
        files = self.files(82_000, SPEAKERS)
        asked: list[tuple[str, Document]] = []
        for rng, document, _ in files:
            participants = document["participants"]
            assert isinstance(participants, dict)
            who = rng.choice([*participants.get("speech", {}), *stations.KEEPERS[:3]])
            same = profile_of(document, who).document() if rng.random() < 0.1 else None
            asked.append((who, some_profile(rng, document) if same is None else same))
        said = records.ask(self.folder(), [["change speaker", text, who, f"speech = {stations.toml(profile)}"]
                                           for (_, _, text), (who, profile) in zip(files, asked, strict=True)])
        for number, ((_, document, text), (who, profile), answer) in enumerate(zip(files, asked, said, strict=True)):
            before = profile_of(document, who)
            try:
                wanted = SpeechProfile.parse(profile, StationConfig._parse_station_doc(document).local_voices)
            except ValueError:
                wanted = None
            kind = "refused" if wanted is None else "the same" if wanted == before else "changed"
            with self.subTest(number, text=text, who=who, profile=profile, refused=answer.get("refused")):
                after = answer.get("ok")
                match kind:
                    case "refused":
                        self.assertIn("refused", answer)
                        self.assertNotIn("ok", answer)
                    case "the same":
                        self.assertEqual(after, text)
                    case _:
                        assert isinstance(after, str)
                        self.assertEqual(profile_of(tomllib.loads(after), who), wanted)
                        self.assertEqual(without(tomllib.loads(after), who), without(document, who))

    def test_changing_direction_preserves_the_existing_models_and_preset(self) -> None:
        source = ('[station]\ntimezone = "Asia/Seoul"\n[participants.speech.ann]\n'
                  'models = [ "supertonic", "runtime" ] # in this order\n'
                  'backchannel_models = ["eleven_v4_turbo"]\nsupertonic_voice = "F1"\ndirection = "보통"\n')
        before = tomllib.loads(source)["participants"]["speech"]["ann"]
        same_models = {**before, "direction": "천천히"}
        different = {"models": ["runtime"], "direction": "천천히"}
        asked = [same_models, before, different, {"models": []}]
        changed, kept, replaced, refused = records.ask(self.folder(), [
            ["change speaker", source, "ann", f"speech = {stations.toml(profile)}"] for profile in asked])
        after = tomllib.loads(changed["ok"])
        self.assertEqual(after["participants"]["speech"]["ann"], same_models)
        self.assertEqual(profile_of(after, "ann"), SpeechProfile.parse(same_models, {}))
        self.assertEqual(kept, {"ok": source})
        updated = tomllib.loads(replaced["ok"])
        self.assertEqual(profile_of(updated, "ann"), SpeechProfile.parse(different, {}))
        self.assertNotIn("supertonic_voice", updated["participants"]["speech"]["ann"])
        self.assertIn("refused", refused)

    def test_the_original_is_checked_after_sync_and_staging_files_are_private(self) -> None:
        root = self.folder()
        before, ours, theirs = (f'[station]\nname = "{name}"\n' for name in ("첫 방송", "새 편성", "다른 편성"))
        # Only a rename can publish our change. A stale station or a failure
        # syncing the private staging file is still a proven refusal.
        cases = (("raced", ["another", theirs], theirs, "nothing", False),
                 ("superseded", ["after rename", theirs], theirs, "started", False),
                 ("file failure", "file", before, "nothing", False),
                 ("directory failure", "directory", ours, "started", False),
                 ("saved", None, ours, "done", True))
        for label, event, wanted, state, saved in cases:
            with self.subTest(case=label):
                parent = root / label
                parent.mkdir(mode=0o700)
                path = parent / "station.toml"
                path.write_text(before)
                path.chmod(0o600)
                unrelated = parent / "unrelated"
                unrelated.write_text("untouched")
                stale = parent / "station.toml.new"
                stale.symlink_to(unrelated)
                [answer] = records.ask(root / "store", [["observe save", str(path), before, ours, event]])
                self.assertEqual(answer, {"ok": {"failure": None if saved else "private", "changed": state}})
                self.assertEqual(tomllib.loads(path.read_text()), tomllib.loads(wanted))
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertTrue(stale.is_symlink())
                self.assertEqual(unrelated.read_text(), "untouched")
                self.assertEqual(set(parent.iterdir()), {path, unrelated, stale})

    def test_opening_a_regular_file_as_the_station_directory_is_not_lock_contention(self) -> None:
        root = self.folder()
        parent = root / "station"
        parent.write_bytes(b"keep this")
        [answer] = records.ask(root / "store", [
            ["observe save", str(parent / "station.toml"), "", "[station]\n", None]])
        self.assertEqual(answer, {"ok": {"failure": "private", "changed": "nothing"}})
        self.assertEqual(parent.read_bytes(), b"keep this")

    def test_a_no_op_keeps_the_original_and_still_checks_the_revision(self) -> None:
        root = self.folder()
        path = root / "station.toml"
        text = '[station]\ntimezone = "Asia/Seoul"\n'
        path.write_text(text)
        path.chmod(0o600)
        old_inode = path.stat().st_ino
        other = '[station]\ntimezone = "Asia/Tokyo"\n'
        answers = records.ask(root / "store", [
            ["observe save", str(path), text, text, "file"],
            ["observe save", str(path), other, other, None],
            ["change settings", text, {"timezone": False}],
            ["change settings", text, {"unknown": False}],
        ])
        self.assertEqual(answers[0], {"ok": {"failure": None, "changed": "nothing"}})
        self.assertEqual(answers[1], {"ok": {"failure": "private", "changed": "nothing"}})
        self.assertIn("refused", answers[2])
        self.assertIn("refused", answers[3])
        self.assertEqual(path.stat().st_ino, old_inode)
        self.assertEqual(path.read_text(), text)

    def test_a_file_that_somebody_else_changed_is_not_overwritten(self) -> None:
        folder = self.folder()
        old, new = '[station]\nname = "하나"\n', '[station]\nname = "둘"\n'
        cases: dict[str, tuple[Callable[[Path], object], str, str, str | None]] = {
            "saved": (lambda file: file.chmod(0o644), old, new, new),
            "changed-meanwhile": (lambda file: file.write_text(old + "# more\n"), old, new, old + "# more\n"),
            "open-to-others": (lambda file: file.chmod(0o666), old, new, old),
            "gone": (lambda file: file.unlink(), old, new, None),
        }
        paths = {name: folder / name / "station.toml" for name in cases}
        for name, (prepare, *_) in cases.items():
            paths[name].parent.mkdir(mode=0o700)
            paths[name].write_text(old)
            paths[name].chmod(0o600)
            prepare(paths[name])
        said = records.ask(folder / "state", [["save settings", str(paths[name]), was, text]
                                              for name, (_, was, text, _) in cases.items()])
        for (name, (_, _, _, wanted)), answer in zip(cases.items(), said, strict=True):
            with self.subTest(name, answer=answer):
                self.assertEqual("ok" in answer, name == "saved")
                self.assertEqual(paths[name].read_text() if paths[name].exists() else None, wanted)
                left = [file.name for file in paths[name].parent.iterdir()]
                self.assertEqual(left, ["station.toml"] if wanted else [])
        self.assertEqual(paths["saved"].stat().st_mode & 0o777, 0o600)


@unittest.skipUnless(shutil.which(stations.PROGRAM), f"{stations.PROGRAM} is not built")
class StationEditor(unittest.IsolatedAsyncioTestCase):
    """One private station and one native operator connection per test."""

    def setUp(self) -> None:
        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.path = folder / "station.toml"
        self.path.write_text(SOURCE, encoding="utf-8")
        self.path.chmod(0o600)
        state = folder / "state"
        store = RadioStore(state)
        self.addCleanup(store.close)
        self.host = StationHost(stations.PROGRAM, state, folder, 1_000_000)
        self.addAsyncCleanup(self.host.close)

    async def request(self, arguments: Document, *, read_only: bool = True, refusal: str | None = None) -> dict:
        before, inode = self.path.read_bytes(), self.path.stat().st_ino
        reply, changed = await self.host.operator(
            {"tool": "radio_settings", "arguments": arguments}, previous_pending=False)
        self.assertIs(reply["isError"], False, reply)
        data = reply["structuredContent"]
        self.assertEqual(data["status"], "confirmed" if refusal is None else "failed_before_effect", data)
        result = data["result"]
        after = self.path.read_bytes()
        if refusal is None:
            self.assertEqual(result["revision"], hashlib.sha256(after).hexdigest())
        else:
            self.assertEqual(result["code"], refusal, result)
        if read_only or refusal is not None:
            self.assertFalse(changed)
        self.assertIs(changed, before != after)
        if not changed:
            self.assertEqual(self.path.stat().st_ino, inode)
        return result

    async def submit(self, action: str, *, refusal: str | None = None, **fields: object) -> None:
        revision = hashlib.sha256(self.path.read_bytes()).hexdigest()
        await self.request({"action": action, "revision": revision, **fields}, read_only=False, refusal=refusal)


class EditSettingsTests(StationEditor):
    async def test_only_the_changed_lines_differ_and_their_comments_stay(self) -> None:
        await self.submit("save", values=[
            {"key": "prefer_auto_sources", "boolean": False}, {"key": "name", "text": "새 이름 # 아님"},
        ])
        updated = self.path.read_text(encoding="utf-8")
        wanted = tomllib.loads(SOURCE)
        wanted["station"].update(name="새 이름 # 아님", prefer_auto_sources=False)
        self.assertEqual(tomllib.loads(updated), wanted)
        self.assertEqual(updated, SOURCE.replace('name = "연습실"', 'name = "새 이름 # 아님"').replace(
            "prefer_auto_sources = true", "prefer_auto_sources = false"))

    async def test_refuses_another_kind_an_unknown_key_a_list_and_a_value_the_station_rejects(self) -> None:
        for item in (
            {"key": "prefer_auto_sources", "text": "false"},
            {"key": "song_cooldown_hours", "boolean": True},
            {"key": "panel_start_seconds", "integer": 3},
            {"key": "unavailable_youtube_embeds", "text": "x"},
            {"key": "song_cooldown_hours", "integer": -1},
            {"key": "station_music", "text": "always"},
            {"key": "name", "text": "a\x7f"},
        ):
            with self.subTest(item=item):
                await self.submit("save", values=[item], refusal="refused")

    async def test_each_value_carries_exactly_one_field_of_its_kind(self) -> None:
        for values in (
            [],
            [{"key": "name"}],
            [{"key": "name", "text": "a", "boolean": True}],
            [{"key": "song_cooldown_hours", "integer": True}],
            [{"key": "song_cooldown_hours", "integer": 2**53}],
            [{"key": "song_cooldown_hours", "integer": -(2**53)}],
        ):
            with self.subTest(values=values):
                await self.submit("save", values=values, refusal="invalid_input")
        await self.submit("save", refusal="refused",
                          values=[{"key": "name", "text": "a"}, {"key": "name", "text": "b"}])
        await self.submit("save", values=[{"key": "song_cooldown_hours", "integer": 2**53 - 1}])
        updated = tomllib.loads(self.path.read_text(encoding="utf-8"))
        self.assertEqual(updated["station"]["song_cooldown_hours"], 2**53 - 1)

    async def test_only_values_the_save_can_rewrite_are_listed(self) -> None:
        dotted = 'station.name = "연습실"\nstation.prefer_auto_sources = true\n\n[participants]\nhosts = ["radio.dj"]\n'
        self.path.write_text(dotted, encoding="utf-8")
        shown = await self.request({"action": "status"})
        self.assertEqual(shown["settings"], [
            {"key": "name", "kind": "text", "value": "연습실"},
            {"key": "prefer_auto_sources", "kind": "boolean", "value": True},
        ])
        await self.submit("save", values=[{"key": "prefer_auto_sources", "boolean": False}])
        self.assertEqual(self.path.read_text(encoding="utf-8"), dotted.replace("= true", "= false"))

        inline = SOURCE.replace('name = "연습실"   # shown on the page', 'name = """연습실"""')
        inline = inline.replace("song_cooldown_hours = 30", "song_cooldown_hours = 9007199254740992")
        self.path.write_text(inline, encoding="utf-8")
        shown = await self.request({"action": "status"})
        self.assertEqual([row["key"] for row in shown["settings"]], ["name", "prefer_auto_sources", "station_music"])
        await self.submit("save", values=[{"key": "song_cooldown_hours", "integer": 30}], refusal="refused")

    async def test_edit_settings_round_trips_all_new_integer_knobs(self) -> None:
        lines = ["[station]", 'name = "연습실"']
        lines.extend(f"{key} = {default} # tuned" for key, default, *_ in STATION_KNOBS)
        self.path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        shown = await self.request({"action": "status"})
        listed = {row["key"]: row for row in shown["settings"]}
        for key, default, *_ in STATION_KNOBS:
            self.assertEqual(listed[key], {"key": key, "kind": "integer", "value": default})
        changes = [{"key": key, "integer": override} for key, *_, override in STATION_KNOBS]
        await self.submit("save", values=changes)
        updated = self.path.read_text(encoding="utf-8")
        parsed = StationConfig._parse_station_doc(tomllib.loads(updated))
        for key, _, minimum, _, override in STATION_KNOBS:
            with self.subTest(key=key):
                self.assertEqual(getattr(parsed, key), override)
                self.assertIn(f"{key} = {override} # tuned", updated.splitlines())
                await self.submit("save", values=[{"key": key, "integer": minimum - 1}], refusal="refused")


def change(channel: str, at: int, *values: Document) -> Document:
    return {"channel": channel, "start_hour": at, "values": list(values)}


def remove(channel: str, at: int) -> Document:
    return {"channel": channel, "start_hour": at, "remove": True}


def add(channel: str, start: int, end: int, title: str, *values: Document) -> Document:
    return {"channel": channel, "values": [
        {"key": "start_hour", "hour": start}, {"key": "end_hour", "hour": end}, {"key": "title", "text": title},
        *values,
    ]}


class AddPersonTests(StationEditor):
    async def test_a_person_goes_behind_the_others_and_every_other_line_stays(self) -> None:
        self.path.write_text(TIMETABLE, encoding="utf-8")
        await self.submit("add_person", name="cho", roles=["newsroom", "host", "panel"], credit="초")
        updated = self.path.read_text(encoding="utf-8")
        document = tomllib.loads(TIMETABLE)
        document["participants"] = {"hosts": ["radio.dj", "cho"], "panelists": ["ann", "ben", "cho"],
                                    "newsroom": ["cho"], "credits": {"ann": "앤", "cho": "초"}}
        self.assertEqual(tomllib.loads(updated), document)
        above, _, below = TIMETABLE.partition("[participants]\n")
        self.assertTrue(updated.startswith(above))
        self.assertTrue(updated.endswith(below[below.index("[[channels]]"):]))

    async def test_a_host_of_one_programme_stays_after_it_goes(self) -> None:
        self.path.write_text(TIMETABLE, encoding="utf-8")
        for _ in range(2):  # The second time it changes nothing.
            await self.submit("add_person", name="ben", roles=["host", "panel"])
            participants = tomllib.loads(self.path.read_text(encoding="utf-8"))["participants"]
            self.assertEqual(participants["hosts"], ["radio.dj", "ben"])
            self.assertEqual(participants["panelists"], ["ann", "ben"])
        await self.submit("save_programmes", programmes=[remove("cinema", 8)])
        people = (await self.request({"action": "programmes"}))["people"]
        self.assertIn({"name": "ben", "credit": "ben", "host": True, "panel": True, "newsroom": False}, people)

    async def test_the_roster_can_be_written_in_other_ways_or_missing(self) -> None:
        for source, hosts in (
            ('[station]\nname = "a"\n', []),
            ('participants = { hosts = ["radio.dj"] } # all\n[station]\nname = "a"\n', ["radio.dj"]),
            ('[station]\nname = "a"\n[participants]\nhosts = [\n  "radio.dj", # first\n]\n'
             '[participants.credits]\n"radio.dj" = "디제이"\n', ["radio.dj"]),
        ):
            with self.subTest(source=source):
                self.path.write_text(source, encoding="utf-8")
                await self.submit("add_person", name="new.host", roles=["host"], credit="새 진행자")
                updated = self.path.read_text(encoding="utf-8")
                expected = tomllib.loads(source)
                participants = expected.setdefault("participants", {})
                participants["hosts"] = [*hosts, "new.host"]
                participants.setdefault("credits", {})["new.host"] = "새 진행자"
                self.assertEqual(tomllib.loads(updated), expected)
                self.assertEqual(re.findall("#.*", updated), re.findall("#.*", source))


class EditTimetableTests(StationEditor):
    async def edit(self, *edits: Document, source: str = TIMETABLE, refusal: str | None = None) -> str:
        self.path.write_text(source, encoding="utf-8")
        await self.submit("save_programmes", programmes=list(edits), refusal=refusal)
        return self.path.read_text(encoding="utf-8")

    async def test_one_programme_changes_and_every_other_line_stays(self) -> None:
        updated = await self.edit(change("main", 8, {"key": "concept", "text": "기사로 따져 보는 대담"},
                                         {"key": "panelists", "names": ["ben"]}, {"key": "aim", "text": "출처까지 짚는다"}))
        document = tomllib.loads(TIMETABLE)
        document["channels"][0]["shows"][0].update(concept="기사로 따져 보는 대담", panelists=["ben"], aim="출처까지 짚는다")
        self.assertEqual(tomllib.loads(updated), document)
        # The list's element comment stays just above the list and its closing comment stays on it.
        before = ('  concept = "둘이 따져 묻는 풍자 대담"\n  panelists = [\n'
                  '    "ann", # first\n    "ben",\n  ] # both\n')
        above, below = TIMETABLE.split(before)
        self.assertEqual(updated[:len(above)], above)
        self.assertEqual(updated[-len(below):], below)
        edited = updated[len(above):-len(below)]
        self.assertEqual([line.lstrip() for line in edited.splitlines()], [
            'concept = "기사로 따져 보는 대담"', '# first', 'panelists = ["ben"] # both', 'aim = "출처까지 짚는다"'])

    async def test_the_same_hour_of_another_channel_is_another_programme(self) -> None:
        updated = await self.edit(change("cinema", 8, {"key": "title", "text": "둘째 상영"},
                                         {"key": "sound", "text": "영화음악"}))
        document = tomllib.loads(updated)
        self.assertEqual(document["channels"][0], tomllib.loads(TIMETABLE)["channels"][0])
        self.assertEqual(document["channels"][1]["shows"], [
            {"start_hour": 8, "end_hour": 9, "title": "둘째 상영", "host": "ben", "sound": "영화음악"}])

    async def test_programmes_change_places_in_one_edit(self) -> None:
        updated = await self.edit(
            change("main", 8, {"key": "start_hour", "hour": 14}, {"key": "end_hour", "hour": 16}),
            change("main", 14, {"key": "start_hour", "hour": 8}, {"key": "end_hour", "hour": 10}))
        shows = tomllib.loads(updated)["channels"][0]["shows"]
        self.assertEqual([(show["title"], show["start_hour"], show["end_hour"]) for show in shows],
                         [("아침 대담", 14, 16), ("낭독", 8, 10)])

    async def test_a_programme_leaves_and_another_takes_its_hours(self) -> None:
        updated = await self.edit(remove("main", 8), add(
            "main", 8, 11, "새 아침", {"key": "panelists", "names": []}, {"key": "host", "text": ""},
            {"key": "aim", "text": "짧게"}))
        document = tomllib.loads(updated)
        self.assertEqual(document["channels"][0]["shows"], [
            {"index": 1, "start_hour": 14, "end_hour": 16, "title": "낭독", "format": "reading"},
            {"index": 2, "start_hour": 8, "end_hour": 11, "title": "새 아침", "aim": "짧게"}])
        self.assertEqual(document["channels"][1], tomllib.loads(TIMETABLE)["channels"][1])
        # What is written above a programme can be about more than that programme.
        self.assertEqual([line for line in updated.splitlines() if line.strip().startswith("#")],
                         ["# station notes stay", "  # the morning", "  # a book"])

    async def test_a_guest_cannot_be_booked_for_another_programme_by_its_number(self) -> None:
        source = TIMETABLE.replace("  start_hour = 14", "  index = 0\n  start_hour = 14").replace(
            "  start_hour = 8\n  end_hour = 10", "  index = 2\n  start_hour = 8\n  end_hour = 10")
        updated = await self.edit(add("main", 20, 21, "밤"), add("main", 21, 22, "밤"), source=source)
        self.assertEqual([show["index"] for show in tomllib.loads(updated)["channels"][0]["shows"]], [2, 0, 1, 3])

    async def test_removing_a_show_does_not_move_a_booking_or_invalidate_its_script(self) -> None:
        original = TIMETABLE.replace(
            "  # a book", '  [[channels.shows]]\n  start_hour = 10\n  end_hour = 12\n  title = "정오"\n\n  # a book'
        ).replace("  start_hour = 14", "  index = 0\n  start_hour = 14").replace(
            "  start_hour = 8\n  end_hour = 10", "  index = 3\n  start_hour = 8\n  end_hour = 10")
        updated = await self.edit(remove("main", 8), add("main", 8, 9, "대체"), source=original)
        before = StationConfig._parse_station_doc(tomllib.loads(original)).channel("main").shows
        after = StationConfig._parse_station_doc(tomllib.loads(updated)).channel("main").shows
        self.assertEqual({s.index: s for s in before if s.start_hour != 8},
                         {s.index: s for s in after if s.start_hour != 8})
        self.assertEqual(next(s.index for s in after if s.start_hour == 8), 2)

    async def test_a_channel_loses_its_last_programme_and_gets_a_first_one(self) -> None:
        emptied = await self.edit(remove("cinema", 8))
        self.assertNotIn("shows", tomllib.loads(emptied)["channels"][1])
        filled = await self.edit(add("cinema", 0, 24, "종일"), source=emptied)
        self.assertEqual(tomllib.loads(filled)["channels"][1]["shows"], [
            {"index": 0, "start_hour": 0, "end_hour": 24, "title": "종일"}])

    async def test_a_station_of_one_channel_keeps_its_programmes_in_shows(self) -> None:
        source = SOURCE + '[[shows]]\nstart_hour = 0\nend_hour = 1\ntitle = "밤"'
        dawn = add("main", 1, 2, "새벽")
        updated = await self.edit(change("main", 0, {"key": "concept", "text": "조용히"}), dawn, source=source)
        self.assertEqual(tomllib.loads(updated)["shows"], [
            {"start_hour": 0, "end_hour": 1, "title": "밤", "concept": "조용히"},
            {"index": 1, "start_hour": 1, "end_hour": 2, "title": "새벽"}])
        first = await self.edit(dawn, source=SOURCE)
        self.assertEqual(tomllib.loads(first)["shows"], [
            {"index": 0, "start_hour": 1, "end_hour": 2, "title": "새벽"}])

    async def test_refuses_what_the_station_would_not_load_or_the_editor_cannot_place(self) -> None:
        channel = SOURCE + '[[channels]]\nid = "main"\nname = "메인"\n'
        inline = channel + 'shows = [{ start_hour = 0, end_hour = 1, title = "밤" }]\n'
        night = add("main", 20, 21, "밤")
        for source, edit in (
            (TIMETABLE, change("main", 9, {"key": "title", "text": "없는 시각"})),
            (TIMETABLE, change("night", 8, {"key": "title", "text": "없는 채널"})),
            (TIMETABLE, change("main", 8, {"key": "title", "text": ""})),
            (TIMETABLE, change("main", 8, {"key": "concept", "text": "x" * 161})),
            (TIMETABLE, change("main", 8, {"key": "host", "text": "ben"})),
            (TIMETABLE, change("main", 8, {"key": "panelists", "names": ["bad name"]})),
            (TIMETABLE, change("main", 14, {"key": "host", "text": "ann"})),
            (TIMETABLE, change("main", 8, {"key": "end_hour", "hour": 15})),
            (TIMETABLE, change("main", 8, {"key": "end_hour", "hour": 8})),
            (TIMETABLE, remove("main", 9)),
            (TIMETABLE, add("main", 15, 21, "밤")),
            (TIMETABLE, add("main", 20, 21, "")),
            (TIMETABLE, add("night", 20, 21, "밤")),
            (inline, change("main", 0, {"key": "title", "text": "새 제목"})),
            (inline, remove("main", 0)),
            (inline, night),
            (channel + "shows = []\n", night),
        ):
            with self.subTest(source=source, edit=edit):
                await self.edit(edit, source=source, refusal="refused")


if __name__ == "__main__":
    unittest.main()
