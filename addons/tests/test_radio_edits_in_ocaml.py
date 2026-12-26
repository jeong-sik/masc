"""The OCaml station changes station.toml as the Python station does.

Each case is a station.toml made from a seed, with comments and with the same
settings written in many ways, and a change that a person asks for on a page.
radio-store-driver must refuse what addons/radio refuses. The text that it gives
back must have the change and nothing else, and all the comments.
"""

from __future__ import annotations

from collections.abc import Callable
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

import station_settings  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import SpeechProfile, StationConfig  # noqa: E402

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
    station = document["station"]
    assert isinstance(station, dict)
    return {key: value for key, value in station.items() if station_settings._scalar(value)}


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
        cases = (("raced", ["another", theirs], theirs, "started", False),
                 ("file failure", "file", before, "started", False),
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
                self.assertEqual(answer, {"ok": {"saved": saved, "changed": state}})
                self.assertEqual(tomllib.loads(path.read_text()), tomllib.loads(wanted))
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertTrue(stale.is_symlink())
                self.assertEqual(unrelated.read_text(), "untouched")
                self.assertEqual(set(parent.iterdir()), {path, unrelated, stale})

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
        self.assertEqual(answers[0], {"ok": {"saved": True, "changed": "nothing"}})
        self.assertEqual(answers[1], {"ok": {"saved": False, "changed": "nothing"}})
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


if __name__ == "__main__":
    unittest.main()
