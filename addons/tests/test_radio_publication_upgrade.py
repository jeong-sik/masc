"""Exercise upgrades and guest wiring against a private station."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shlex
import shutil
import socket
import tomllib
import unittest

import test_radio_publication as publication
from radio_fixture import MULTI_CHANNEL_TOML, RADIO_DIR, station_plan
import clock_decider
import recording_decider


class PublicationUpgradeTests(publication.PublicationFixture):
    def test_an_upgrade_changes_the_code_and_keeps_options_webhooks_and_cables(self):
        self.assertIn("No radio is installed", self.upgrade())
        self.assertFalse(self.declaration.exists())
        data = self.base / "station"
        data.mkdir(mode=0o700)
        (data / "station.toml").write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        (data / "station.toml").chmod(0o600)
        programs = ["--decide", self.program("masc-radio-decide", clock_decider.names_line()),
                    "--recording", self.program("masc-radio-recording", recording_decider.names_line())]
        self.install("--data-dir", str(data), "--web-port", "19424", "--no-youtube", "--steer", *programs)
        # The operator took a cable out and wrote why.
        cables = self.patch.read_text(encoding="utf-8")
        kept = cables[:cables.rindex("[[cables]]")] + "# This presenter reads the page.\n"
        self.patch.write_text(kept, encoding="utf-8")
        before = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        old = Path(before["manifest_path"])
        self.assertTrue([w for w in before["webhooks"] if w["id"].startswith("return-")])
        self.git("fetch", "-q", "origin")
        self.assertIn("already", self.upgrade(*programs))
        # Three more packages are the most that a publish keeps by default.
        spare = old.parents[1] / ("0" * 64)
        for kept_name in ("0", "1", "2", "3"):
            package = old.parents[1] / (kept_name * 64)
            package.mkdir(mode=0o700)
            os.utime(package, (int(kept_name), int(kept_name)))

        self.release("A newer worker")
        self.release("What main holds by the time the build is done")
        # MASC is built and installed from a detached commit.
        self.git("switch", "-q", "--detach", "HEAD~1")
        programs = ["--decide", self.program("masc-radio-decide", clock_decider.names_line()),
                    "--recording", self.program("masc-radio-recording", recording_decider.names_line())]
        self.assertIn("Published the radio of " + self.git("rev-parse", "HEAD")[:11], self.upgrade(*programs))

        after = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        new = Path(after.pop("manifest_path"))
        # Nobody asked this install to remove a package, so none is.
        self.assertTrue(old.is_file())
        self.assertTrue(spare.is_dir())
        del before["manifest_path"]
        self.assertEqual(after, before)
        self.assertEqual(self.patch.read_text(encoding="utf-8"), kept)
        commands = [tomllib.loads(path.read_text(encoding="utf-8"))["command"] for path in (old, new)]
        self.assertEqual(commands[0], commands[1])
        self.assertEqual(commands[1].count("--presenter-review"), 1)
        self.assertEqual(commands[1][commands[1].index("--presenter-review") + 1], "script_review")
        self.assertIn("# A newer worker", (new.parent / "worker.py").read_text(encoding="utf-8"))
        self.assertIn("already", self.upgrade(*programs))

    def test_a_new_publication_wins_while_an_upgrade_prepares_its_preview(self):
        # Keep a second valid declaration ready to publish, with its own port.
        other = self.install("--web-port", "19425")
        pending = self.base / "new-station.toml"
        shutil.copy(self.declaration, pending)
        winner = pending.read_bytes()
        decide = self.program("masc-radio-decide", clock_decider.names_line())
        current = ["--web-port", "19424", "--decide", decide]
        plan = self.install(*current, "--dry-run")
        self.install(*current, "--publish", plan["publish_id"])
        self.release("Prepare an upgrade from the first port")

        # The new program gives its greeting after the old options were read,
        # before the upgrade has a preview ID. Publish once at that exact point.
        decide = self.program("masc-radio-decide", clock_decider.names_line())
        with Path(decide).open("a", encoding="utf-8") as stream:
            move = shlex.join(["mv", str(pending), str(self.declaration)])
            stream.write(f"if test -f {shlex.quote(str(pending))}; then {move}; fi\n")
        self.upgrade("--decide", decide, refused=True)
        self.assertFalse(pending.exists())
        self.assertEqual(self.declaration.read_bytes(), winner)
        manifest = Path(tomllib.loads(winner.decode())["manifest_path"])
        self.assertEqual(manifest, Path(other["manifest_path"]))
        command = tomllib.loads(manifest.read_text(encoding="utf-8"))["command"]
        self.assertEqual(command[command.index("--web-port") + 1], "19425")

    def test_an_upgrade_cannot_give_an_ordinary_line_a_guest(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent))
        text = self.declaration.read_text(encoding="utf-8")
        # Keep the names, targets and keys intact. The operator withdrew
        # just the permission to offer private questions on these lines.
        ordinary = text.replace('fork = { kind = "radio_panel", guest = "guest-c" }\n', '')
        connections = tomllib.loads(ordinary)["webhooks"]
        guest, = (hook for hook in connections if hook["id"] == "panel-guest-c")
        self.assertNotIn("fork", guest)
        self.declaration.write_text(ordinary, encoding="utf-8")
        before = self.patch.read_bytes()
        self.release("An upgrade with the same outputs")
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), ordinary)
        self.assertEqual(self.patch.read_bytes(), before)

    def test_an_upgrade_does_not_restore_a_removed_webhook(self):
        self.install()
        # Leave every output in the station, but take one webhook out of its declaration.
        declaration = self.declaration.read_text(encoding="utf-8")
        first = declaration.index("[[webhooks]]")
        edited = declaration[:first] + declaration[declaration.index("[[webhooks]]", first + 1):]
        self.declaration.write_text(edited, encoding="utf-8")
        self.release("An upgrade with the same outputs")
        self.assertIn("would change: add cue. Publish", self.upgrade(refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), edited)

    def test_omitted_request_webhook_and_tampered_package_block_an_upgrade(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")
        patch = self.patch.read_bytes()
        original = self.declaration.read_text(encoding="utf-8")
        package = Path(tomllib.loads(original)["manifest_path"])
        header, *hooks = original.split("[[webhooks]]")
        without = "[[webhooks]]".join([header] + [
            hook for hook in hooks if tomllib.loads(hook)["id"] != "request_received"
        ])
        self.declaration.write_text(without, encoding="utf-8")
        self.release("A newer worker with listener request notices")

        # Removing a webhook by hand must survive an attempted upgrade.
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), without)
        self.assertEqual(self.patch.read_bytes(), patch)

        # Editing the immutable package cannot impersonate a previous release.
        manifest = package.read_text(encoding="utf-8")
        start = manifest.index("[world.outputs.request_received]")
        package.write_text(manifest[:start] + manifest[manifest.index("\n[", start):], encoding="utf-8")
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), without)
        self.assertEqual(self.patch.read_bytes(), patch)

    def test_upgrade_adds_the_request_and_programme_outputs_to_a_verified_older_release(self):
        station = self.multi_channel_station()
        source = self.repo / "addons/radio/lane.toml"
        policy = self.repo / "addons/radio/patchbay.toml"
        current, current_policy = source.read_text(), policy.read_text()
        missing = {"request_received", "programme_ended"}
        earlier = current
        for name in sorted(missing):
            start = earlier.index(f"[world.outputs.{name}]")
            earlier = earlier[:start] + earlier[earlier.index("\n[", start):]
        source.write_text(earlier)
        hooks = tomllib.loads(current_policy)["shared"]["webhooks"]
        policy.write_text(current_policy.replace(json.dumps(hooks), json.dumps([h for h in hooks if h not in missing])))
        self.release("An earlier release without listener or programme notices")
        self.install("--data-dir", str(station.parent), "--steer")
        patch = self.patch.read_bytes()
        old = tomllib.loads(self.declaration.read_text())
        self.assertFalse(missing.intersection(h["id"] for h in old["webhooks"]))
        source.write_text(current)
        policy.write_text(current_policy)
        self.release("A release with both notices")
        self.upgrade()
        updated = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        current = tomllib.loads(Path(updated["manifest_path"]).read_text(encoding="utf-8"))
        self.assertTrue(missing.issubset(current["world"]["outputs"]))
        self.assertEqual([h for h in updated["webhooks"] if h["id"] not in missing], old["webhooks"])
        self.assertEqual([h["id"] for h in updated["webhooks"] if h["id"] in missing],
                         [name for name in hooks if name in missing])
        self.assertEqual(self.patch.read_bytes(), patch)

    def test_an_upgrade_names_reordered_or_duplicate_webhooks_and_keeps_the_installation(self):
        self.install()
        patch = self.patch.read_bytes()
        original = self.declaration.read_text(encoding="utf-8")
        header, cue, requests, rest = original.split("[[webhooks]]", 3)
        self.release("A newer worker with the same bindings")
        for blocks, explanation in (
            ((requests, cue), "reorder cue, requests"),
            ((cue, cue, requests), "duplicate webhook id: cue"),
            ((cue.replace('id = "cue"', 'id = ""', 1), requests), "webhook without an id"),
        ):
            with self.subTest(explanation=explanation):
                edited = "[[webhooks]]".join((header, *blocks, rest))
                self.declaration.write_text(edited, encoding="utf-8")
                refusal = self.upgrade(refused=True)
                self.assertEqual(self.declaration.read_text(encoding="utf-8"), edited)
                self.assertEqual(self.patch.read_bytes(), patch)
                self.assertIn(explanation, refusal)
        malformed = 'webhooks = ["cue"]\n' + header
        self.declaration.write_text(malformed, encoding="utf-8")
        self.assertIn("webhooks must be a list of tables", self.upgrade(refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), malformed)
        self.assertEqual(self.patch.read_bytes(), patch)
        self.declaration.write_text(original, encoding="utf-8")
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.patch.read_bytes(), patch)

    def cables(self) -> dict[str, tuple[str, str]]:
        rows = tomllib.loads(self.patch.read_text(encoding="utf-8"))["cables"]
        return {row["id"]: (row["to"], row["wake"]) for row in rows}

    def test_an_upgrade_follows_the_people_of_the_station(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent), "--steer"]
        self.install(*options)
        # The operator moved one cable, drew another and wrote notes.
        drawn = ('\n# A second reader of the page.\n[[cables]]\nid = "mine"\n'
                 'from = "addon:radio/radio.out.script-host-b"\nto = "keeper:reader.in.inbox"\n'
                 'wake = "now"\nwhen = "any"\nexclude_actor = false\n# The end of my notes.\n')
        moved = self.patch.read_text(encoding="utf-8").replace(
            'out.mic-host-a"\nto = "keeper:host-a.in', 'out.mic-host-a"\nto = "keeper:desk.in')
        self.patch.write_text(moved + drawn, encoding="utf-8")
        before = self.cables()
        # One presenter leaves, who also was on the panel, and another one comes. A guest comes too.
        station.write_text(MULTI_CHANNEL_TOML.replace("host-b", "host-d").replace(
            'panelists = ["host-d", "guest-c"]\n\n[part', 'panelists = ["host-d", "guest-c", "guest-e"]\n\n[part'),
            encoding="utf-8")
        self.release("A newer worker")
        said = self.upgrade()

        self.assertIn("panel-guest-e", said)
        # The same as what a publish by hand would leave, so the next one has nothing to do.
        self.assertFalse(self.install(*options, "--dry-run")["changed"])
        after = self.cables()
        self.assertEqual({name: cable for name, cable in before.items() if name not in after}, {
            name: ("keeper:host-b.in.inbox", wake) for name, wake in (
                ("mic-host-b", "now"), ("script-host-b", "now"), ("panel-host-b", "now"), ("return-host-b", "steer"),
                ("requests-host-b", "carry"))})
        self.assertEqual({name: cable for name, cable in after.items() if name not in before}, {
            **{name: ("keeper:host-d.in.inbox", wake) for name, wake in (
                ("mic-host-d", "now"), ("script-host-d", "now"), ("panel-host-d", "now"), ("return-host-d", "steer"),
                ("requests-host-d", "carry"))},
            "panel-guest-e": ("keeper:guest-e.in.inbox", "now"),
            "return-guest-e": ("keeper:guest-e.in.inbox", "steer")})
        self.assertEqual({name: after[name] for name in before if name in after},
                         {name: before[name] for name in before if name in after})
        self.assertIn(drawn, self.patch.read_text(encoding="utf-8"))
        self.release("One more worker")
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.cables(), after)

    def test_upgrade_observes_the_previous_roles_and_preserves_edited_lines(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        initial = self.install(*args)
        record = Path(initial["manifest_path"]).with_name("radio-ports.toml")
        roles = tomllib.loads(record.read_text())
        self.assertTrue(roles["steer"])
        self.assertIn("guest-c", roles["panelists"])
        # An unrelated removal and a wake mode change are both operator edits.
        original = self.patch.read_text()
        header, *blocks = original.split("[[cables]]")
        keep = []
        for block in blocks:
            cable, = tomllib.loads("[[cables]]" + block)["cables"]
            if cable["id"] == "mic-host-a":
                continue
            if cable["id"] == "return-guest-c":
                block = block.replace('wake = "steer"', 'wake = "now"')
            keep.append(block)
        edited = "[[cables]]".join([header, *keep])
        self.patch.write_text(edited)
        station.write_text(MULTI_CHANNEL_TOML.replace("guest-c", "guest-d"))
        self.release("A new guest")
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        plan = json.loads(self.upgrade("--dry-run"))
        self.assertEqual([c["id"] for c in plan["removed_cables"]], ["panel-guest-c"])
        self.assertCountEqual([c["id"] for c in plan["added_cables"]], ["panel-guest-d", "return-guest-d"])
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.patch.write_text(edited.replace('id = "panel-guest-c"', 'id = "panel-guest-c" # local note'))
        self.upgrade(refused=True)
        self.assertIn("# local note", self.patch.read_text())
        self.assertEqual(self.declaration.read_bytes(), before[0])
        self.patch.write_text(edited)
        record.write_text(record.read_text().replace("steer = true", "steer = false"))
        self.assertIn("digest", self.upgrade(refused=True))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)

    def test_first_upgrade_reproduces_the_published_ports_before_changing_a_guest(self):
        source = (RADIO_DIR / "lane.toml").read_text()
        station = MULTI_CHANNEL_TOML
        old = station_plan(station, steer=True)
        outputs = list(tomllib.loads(source + old["outputs"])["world"]["outputs"])
        command = tomllib.loads(source)["command"]
        request = dict(action="upgrade", source=source, command=command, patch=old["patch"],
                       published_outputs=outputs, declaration=old["webhooks"])
        adopted = station_plan(station, **request)
        self.assertTrue(tomllib.loads(adopted["ports"])["steer"])
        self.assertEqual(adopted["added_cables"], [])
        self.assertEqual(adopted["removed_cables"], [])
        self.assertEqual(adopted["patch"], old["patch"])
        next_station = station.replace("guest-c", "guest-d")
        updated = station_plan(next_station, **request)
        expected = station_plan(next_station, steer=True)
        self.assertEqual(tomllib.loads(updated["webhooks"]), tomllib.loads(expected["webhooks"]))
        self.assertEqual(tomllib.loads(updated["ports"])["panelists"], ["host-b", "guest-d"])
        self.assertEqual({c["id"] for c in updated["removed_cables"]}, {"panel-guest-c", "return-guest-c"})
        self.assertEqual({c["id"] for c in updated["added_cables"]}, {"panel-guest-d", "return-guest-d"})
        self.assertEqual({c["to"] for c in updated["added_cables"]}, {"keeper:guest-d.in.inbox"})
        # A guest grant gives the original name even when there is no patch.
        without_patch = {k: v for k, v in request.items() if k != "patch"}
        updated = station_plan(next_station, **without_patch)
        self.assertIsNone(updated["patch"])
        self.assertEqual(updated["webhooks"], expected["webhooks"])
        for edited in (
            old["webhooks"].replace('guest = "guest-c"', 'guest = "another-guest"', 1),
            old["webhooks"].replace('output_id = "panel-guest-c"', 'output_id = "panel-guest-d"'),
            old["webhooks"].replace('secret_name = "signing"', 'secret_name = "mine"', 1),
            station_plan(next_station, steer=True)["webhooks"],
        ):
            with self.subTest(edited=edited), self.assertRaises(ValueError):
                station_plan(next_station, **{**request, "declaration": edited})
        with self.assertRaises(ValueError):
            station_plan(station, **{**request, "published_outputs": [p for p in outputs if p != "panel-guest-c"]})
        # Without returns, a departing host can be identified by its
        # actual patch destination. A missing destination is inconclusive.
        plain = station_plan(station)
        request.update(declaration=plain["webhooks"], patch=plain["patch"],
                       published_outputs=list(tomllib.loads(source + plain["outputs"])["world"]["outputs"]))
        replacement = station.replace("host-a", "host-z")
        next_plan = station_plan(replacement, **request)
        self.assertFalse(tomllib.loads(next_plan["ports"])["steer"])
        self.assertEqual(next_plan["webhooks"], station_plan(replacement)["webhooks"])
        del request["patch"]
        with self.assertRaises(ValueError):
            station_plan(replacement, **request)

    def test_guest_connections_keep_edits_and_only_grant_the_selected_panelists(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        original = self.install(*args)
        # A return that the operator removed must stay disconnected.
        edited = """[patch]
name = "Evening"
enabled = true
operator_authority = true
# Let this editor finish a turn.
[[cables]]
id = "edited"
from = "addon:radio/radio.out.script_review"
to = "keeper:desk.in.inbox"
wake = "steer"
when = "any"
exclude_actor = false
"""
        self.patch.write_text(edited)
        prior = self.declaration.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace(
            '["host-b", "guest-c"]', '["host-b", "guest-c", "guest-d", "guest-e"]'))
        self.release("Two more guests")
        self.assertTrue(json.loads(self.upgrade("--dry-run"))["changed"])
        self.install(*args, "--connect-guest", "guest-d", "--dry-run", refused=True)
        select = ["--connect-guest", "guest-d", "--connect-guest", "guest-e"]
        self.install(*args, *select, "--connect-guest", "host-a", "--dry-run", refused=True)
        self.install(*args[:-1], *select, "--dry-run", refused=True)
        plan = self.install(*args, *select, "--dry-run")
        self.assertEqual(self.declaration.read_bytes(), prior)
        self.assertEqual(self.patch.read_text(), edited)
        cables = plan["added_cables"]
        people = ("guest-d", "guest-e")
        self.assertCountEqual(cables, [
            {"id": f"{role}-{who}", "from": f"addon:radio/radio.out.{role}-{who}",
             "to": f"keeper:{who}.in.inbox", "wake": wake}
            for who in people for role, wake in (("panel", "now"), ("return", "steer"))
        ])
        self.assertEqual(set(plan["webhooks"]) - set(original["webhooks"]), {c["id"] for c in cables})
        self.patch.write_text(edited + "# another edit\n")
        self.install(*args, *select, "--publish", plan["publish_id"], refused=True)
        self.assertEqual(self.declaration.read_bytes(), prior)
        self.assertEqual(self.patch.read_text(), edited + "# another edit\n")
        self.patch.write_text(edited)
        published = self.install(*args, *select, "--publish", plan["publish_id"])
        self.assertEqual(published["added_cables"], cables)
        self.assertTrue(self.patch.read_text().startswith(edited))
        actual = tomllib.loads(self.patch.read_text())["cables"]
        self.assertEqual(actual, tomllib.loads(edited)["cables"] + [
            {**c, "when": "any", "exclude_actor": False} for c in cables
        ])
        hooks = tomllib.loads(self.declaration.read_text())["webhooks"]
        for who in people:
            self.assertCountEqual([h["id"] for h in hooks if h.get("fork") == {"kind": "radio_panel", "guest": who}],
                                  [f"panel-{who}", f"return-{who}"])
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        self.assertFalse(self.install(*args, *select, "--dry-run")["changed"])
        self.assertFalse(json.loads(self.upgrade("--dry-run"))["changed"])
        self.release("A newer package")
        preview = json.loads(self.upgrade("--dry-run"))
        self.assertTrue(preview["changed"])
        self.assertEqual(preview["added_cables"], [])
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.patch.read_bytes(), before[1])

    def test_guest_connection_refuses_wrong_receivers_and_duplicate_outputs(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        self.install(*args)
        original = self.patch.read_text()
        declaration = self.declaration.read_bytes()
        duplicate = """
[[cables]]
id = "alternate"
from = "addon:radio/radio.out.panel-guest-c"
to = "keeper:guest-c.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
"""
        for edited in (original + duplicate, original.replace("keeper:guest-c.in.inbox", "keeper:other.in.inbox")):
            self.patch.write_text(edited)
            self.install(*args, "--connect-guest", "guest-c", "--dry-run", refused=True)
            self.assertEqual(self.declaration.read_bytes(), declaration)
            self.assertEqual(self.patch.read_text(), edited)

    def test_a_presenter_who_joins_the_panel_is_asked_on_the_return_line_too(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")

        def returns() -> dict[str, object]:
            return {hook["id"]: hook.get("fork") for hook in
                    tomllib.loads(self.declaration.read_text(encoding="utf-8"))["webhooks"]
                    if hook["id"].startswith("return-")}

        def guest(name: str) -> dict[str, str]:
            return {"kind": "radio_panel", "guest": name}

        self.assertEqual(returns(), {
            "return-host-a": None, "return-host-b": guest("host-b"), "return-guest-c": guest("guest-c")})
        for panel, asked in ((["host-a", "host-b", "guest-c"], ("host-a", "host-b", "guest-c")),
                             (["guest-c"], ("guest-c",))):
            station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', json.dumps(panel)), encoding="utf-8")
            self.release(f"A panel of {len(panel)}")
            self.assertIn("Published", self.upgrade())
            self.assertEqual(returns(), {f"return-{name}": guest(name) if name in asked else None
                                         for name in ("host-a", "host-b", "guest-c")})

    def test_a_station_without_return_lines_gets_none_when_people_change(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent)]
        self.install(*options)
        for panel in (["guest-d"], ["guest-d", "host-b"], ["host-b", "guest-d"]):
            with self.subTest(panel=panel):
                station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', json.dumps(panel))
                                   .replace("guest-c", "guest-d"), encoding="utf-8")
                self.release(f"The panel {panel}")
                self.assertIn("Published", self.upgrade())
                self.assertFalse(self.install(*options, "--dry-run")["changed"])
                self.assertEqual({name for name in self.cables() if name.startswith(("panel-", "return-"))},
                                 {f"panel-{name}" for name in panel})

    def test_people_do_not_change_over_the_operators_own_webhooks(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")
        live, patch = self.declaration.read_text(encoding="utf-8"), self.patch.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', '["host-b", "guest-c", "guest-d"]'),
                           encoding="utf-8")
        self.release("A newer worker")
        header, *blocks = live.split("[[webhooks]]")
        taken_out, added = blocks[1:], [' \nid = "mine"\n', *blocks]
        for edited, named in ((taken_out, "add cue, "), (added, "remove mine")):
            with self.subTest(named=named):
                text = "[[webhooks]]".join((header, *edited))
                self.declaration.write_text(text, encoding="utf-8")
                refusal = self.upgrade(refused=True)
                self.assertIn(named, refusal)
                self.assertIn("by hand with its options and --steer", refusal)
                self.assertEqual((self.declaration.read_text(encoding="utf-8"), self.patch.read_bytes()), (text, patch))

    def test_a_new_roster_does_not_guess_the_return_option(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent)]
        self.install(*options, "--steer")
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace("host-", "new-").replace("guest-c", "new-c"),
                           encoding="utf-8")
        self.release("New presenters")
        refusal = self.upgrade(refused=True)
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.assertIn("Without --steer", refusal)
        self.assertIn("If you used --steer, keep it", refusal)
        with_returns = self.install(*options, "--steer", "--dry-run")
        plain = self.install(*options, "--dry-run")
        added = [name for name in with_returns["webhooks"] if name not in plain["webhooks"]]
        self.assertEqual(added, ["return-new-a", "return-new-b", "return-new-c"])
        self.assertIn(", ".join(added), refusal)

    def test_checkout_moving_back_after_ancestry_check_cannot_downgrade_the_station(self):
        older = self.git("rev-parse", "HEAD")
        self.release("Already live")
        current = self.install()
        files = self.declaration, self.patch, Path(current["manifest_path"])
        before = [path.read_bytes() for path in files]
        real = shlex.quote(shutil.which("git", path=self.env["PATH"]))
        switch = shlex.join(["-C", str(self.repo), "switch", "-q", "--detach", older])
        moved = shlex.quote(str(self.base / "moved"))
        wrapper = self.installer.with_name("git")
        wrapper.write_text(f"""#!/bin/sh
set -eu
for arg do
    if [ "$arg" = merge-base ] && [ ! -f {moved} ]; then
        {real} "$@"
        {real} {switch}
        : > {moved}
        exit 0
    fi
done
exec {real} "$@"
""")
        wrapper.chmod(0o700)
        self.assertIn("HEAD changed during staging", self.upgrade(refused=True))
        self.assertEqual(self.git("rev-parse", "HEAD"), older)
        self.assertEqual([path.read_bytes() for path in files], before)

    def test_an_upgrade_that_could_lose_something_leaves_the_station_alone(self):
        first = self.git("rev-parse", "HEAD")
        self.release("What the station runs")
        decide = ["--decide", self.program("masc-radio-decide", clock_decider.names_line())]
        self.install(*decide)
        live = self.declaration.read_bytes()

        self.assertIn("--decide", self.upgrade(refused=True))
        self.git("switch", "-q", "--detach", first)
        self.assertIn("changes that this checkout lacks", self.upgrade(*decide, refused=True))
        self.git("switch", "-qc", "unmerged", "main")
        worker = self.repo / "addons/radio/worker.py"
        worker.write_bytes(worker.read_bytes() + b"\n# unmerged\n")
        self.git("commit", "-qam", "Unmerged")
        unmerged_decide = ["--decide", self.program("masc-radio-decide", clock_decider.names_line())]
        self.assertIn("not merged", self.upgrade(*unmerged_decide, refused=True))
        self.git("switch", "-q", "main")
        self.release("A newer worker")
        decide = ["--decide", self.program("masc-radio-decide", clock_decider.names_line())]

        # A station that is turned off is no trouble to report on every install.
        self.declaration.write_text("enabled = false\n" + live.decode(), encoding="utf-8")
        self.assertIn("turned off", self.upgrade(*decide))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), "enabled = false\n" + live.decode())

        # A webhook that this station does not offer would be gone after the upgrade.
        declared = live.decode() + '\n[[webhooks]]\nid = "mine"\n'
        self.declaration.write_text(declared, encoding="utf-8")
        self.assertIn("would change: remove mine. Publish", self.upgrade(*decide, refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), declared)
        self.declaration.write_bytes(live)

        # A package from before the record cannot say whether it is older.
        record = Path(tomllib.loads(live.decode())["manifest_path"]).with_name("source.json")
        written = record.read_bytes()
        record.unlink()
        self.assertIn("which commit it came from", self.upgrade(*decide, refused=True))
        record.write_bytes(written)
        self.assertEqual(self.declaration.read_bytes(), live)
        self.assertIn("Published", self.upgrade(*decide))

        # A station service would stay on the package that the controller leaves.
        self.git("switch", "-q", "main")
        socket_dir = self.base / "link"
        socket_dir.mkdir(mode=0o700)
        apart = [*decide, "--station-socket", str(socket_dir / "air.sock")]
        self.install(*apart, "--publish", self.install(*apart, "--dry-run")["publish_id"])
        linked = self.declaration.read_bytes()
        self.release("One more worker")
        decide = ["--decide", self.program("masc-radio-decide", clock_decider.names_line())]
        self.assertIn("separate service", self.upgrade(*decide, refused=True))
        self.assertEqual(self.declaration.read_bytes(), linked)

    def test_an_update_keeps_the_separate_station_until_the_clock_returns_explicitly(self):
        socket_dir = self.base / "link"
        socket_dir.mkdir(mode=0o700)
        link = str(socket_dir / "air.sock")
        manifest = Path(self.install("--station-socket", link)["manifest_path"])
        live = self.declaration.read_bytes()
        plan = self.install("--embedded-clock", "--dry-run")
        # Even the exact previewed replacement needs the flag that moves the clock.
        for mode in (["--dry-run"], ["--publish", plan["publish_id"]]):
            self.assertIn(f"--station-socket {shlex.quote(link)}", self.refusal(*mode))
        self.assertEqual(self.declaration.read_bytes(), live)
        self.install("--station-socket", link, "--embedded-clock", "--dry-run", refused=True)
        self.assertFalse(self.install("--station-socket", link, "--dry-run")["changed"])
        moved = str(socket_dir / "moved.sock")
        with socket.socket(socket.AF_UNIX) as station:
            station.bind(link)
            station.listen(1)
            refusal = self.refusal("--station-socket", moved, "--dry-run")
            self.assertIn(f"--station-socket {shlex.quote(link)}", refusal)
        os.unlink(link)
        self.assertTrue(self.install("--station-socket", moved, "--dry-run")["changed"])
        # An unreadable live manifest blocks only the update that names no owner.
        hidden = manifest.with_name("lane.toml.hidden")
        manifest.rename(hidden)
        refusal = self.refusal("--dry-run")
        self.assertIn("--embedded-clock", refusal)
        self.assertIn("--station-socket", refusal)
        self.install("--station-socket", link, "--dry-run")
        hidden.rename(manifest)
        result = self.install("--embedded-clock", "--publish", plan["publish_id"])
        command = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
        self.assertNotIn("--station-socket", command)
        self.assertFalse(self.install("--dry-run")["changed"])


if __name__ == "__main__":
    unittest.main()
