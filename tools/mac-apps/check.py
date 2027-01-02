#!/usr/bin/env python3
"""Uses apps through the mac-apps worker and compares what reached them with what the worker said.

It puts up windows and moves the pointer for some minutes, so it runs on machines of GitHub: mode mac_apps of
lane-addon-images.yml. What it saw goes into --out: report.json, every answer, every picture and what the apps wrote.
"""

from __future__ import annotations

import argparse
import contextlib
import dataclasses
import functools
import itertools
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import traceback
from collections import Counter
from collections.abc import Callable, Generator
from pathlib import Path
from typing import NamedTuple

from stage import (
    ARROW_RIGHT, ASKS_FOR_PASSWORDS, BLUE, GREEN, HERE, KEY_X, OVER_ALL, RED, Answer, Colour, Diary, Report, Row, Spot,
    Stage, Worker, build_apps, choose, click, click_by_hand, hide, in_the_dock, is_plain, middle_of, on_the_screen,
    open_by_hand, place, pointer, press, put_pointer, put_up_cover, row_in, rows_in, runs, seconds_since_a_hand,
    slide_by_hand, step, switch_by_hand, ticket_of, type_by_hand, type_from_afar, wait_for, write,
)

Scenario = Callable[[Stage], None]
ELECTRON = "electron@45.8.3"
CALCULATOR = Path("/System/Applications/Calculator.app")
MIXED = "Rye & 호밀빵 👩‍🍳 é"

LINES = ["Rye", "귀리", "", "Oat"] * 3
"""An input method can answer for a line break later than for the letter behind it."""

PATIENCE_OF_MASC = 2.0
"""So long after it has asked a worker to end, in seconds, it does not ask any more."""

PATIENCE_WITH_AN_APP = 30.0
"""Seconds for bringing the pointer to everything in one of its windows."""

LET_GO = 60.0
"""An app takes itself for the one in front for so many seconds after a run in it: Active.while_."""

SOON = 0.3
"""Seconds between coming to an app and typing there, for somebody who is quick."""


def a_press_brings_a_window_up() -> bool:
    """On macOS 26 the window that gets the keyboard by a press can come up over all others."""
    told = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True, check=True).stdout
    return told.startswith("26.")


def behind(scenario: Scenario) -> Scenario:
    """Whoever works in the app in front goes on working there."""

    def stays(over: tuple[object, object, float | None]) -> bool:
        _, layer, seconds = over
        return layer == 0 and seconds is None

    @functools.wraps(scenario)
    def checked(s: Stage) -> None:
        before = pointer()
        scenario(s)
        moves = s.cover.rows("came to the front", "went to the back")
        s.expect(not moves, "the app in front stays there", moves)
        s.expect(not s.cover.rows("another space"), "no other space comes", s.cover.rows("another space"))
        s.expect(not s.cover.rows("input"), "it gets no input", s.cover.rows("input"))
        # A system can put a window of the other app on top, and the worker sees to it after the step.
        s.expect(wait_for(lambda: not any(map(stays, s.covers())), 1), "no window stays over it", s.covers())
        if over := s.covers():
            s.fact("what comes over it, and for so many seconds", over)
        s.expect(pointer() == before, "the pointer stays where it is", (before, pointer()))

    return checked


def is_in_front_again(s: Stage) -> bool:
    """An alert of macOS takes the front when it comes up, and gives it back when it goes."""
    return wait_for(s.cover.is_in_front, 5) or (s.put_away_alerts() and wait_for(s.cover.is_in_front, 5))


def seconds_away(turns: list[Row]) -> list[float]:
    times = [float(str(row["at"])) for row in turns]
    return [round(back - gone, 2) for gone, back in zip(times[::2], times[1::2])]


def given_back(scenario: Scenario) -> Scenario:
    """The app in front before is in front afterwards, and the pointer is where it was."""

    @functools.wraps(scenario)
    def checked(s: Stage) -> None:
        before = pointer()
        scenario(s)
        s.expect(is_in_front_again(s), "the app that was in front is there again", s.cover.rows())
        s.expect(wait_for(s.cover.shows, 3), "and so is its window", s.cover.rows("its space shows"))
        s.fact("away for so many seconds", seconds_away(s.cover.rows("came to the front", "went to the back")))
        s.expect(not s.cover.rows("input"), "it gets no input", s.cover.rows("input"))
        s.expect(pointer() == before, "the pointer is back", (before, pointer()))

    return checked


@contextlib.contextmanager
def keyboard(s: Stage, name: str) -> Generator[None]:
    """The Mac has this keyboard for a while."""
    look = s.look()
    s.went_well(s.run(click(look.number(f'button "{name}"'))))
    s.expect(name in str(s.target.names("input source")), f"the keyboard is a {name} one", s.target.rows("input source"))
    keys = subprocess.run([s.worker.program, "mac-apps-keyboard"], capture_output=True, text=True, check=False)
    s.fact(f"its first keys: {name}", keys.stdout.split("\n")[:13])
    s.target.forget()
    try:
        yield
    finally:
        s.run(click(look.number('button "American"')))


def near(row: Row, x: float, y: float) -> bool:
    return abs(float(str(row["x"])) - x) <= 1.5 and abs(float(str(row["y"])) - y) <= 1.5


def ends_near(rows: list[Row], x: float, y: float) -> bool:
    return bool(rows) and near(rows[-1], x, y)


# -- Behind another app.


@behind
def a_window_tells_what_is_in_it(s: Stage) -> None:
    look = s.look()
    for called in ('text field "Name"', 'secure text field "Secret"', 'text area "Notes"', 'button "Save"',
                   'button "Locked"', 'check box "Loud"', 'pop up button "Size"', 'slider "Volume"',
                   'table row "Row 5"'):
        s.expect(look.tells(called), f"it lists {called}")
    s.expect(not look.tells('table row "Row 250"'), "and no row that is out of view")
    locked = look.words.partition('button "Locked"')[2].partition("\n")[0]
    s.expect("disabled" in locked, "Locked is disabled", locked)
    mark = middle_of(look.pictures[0], RED)
    s.expect(mark is not None, "the picture shows what is under another window")
    if mark:
        part = {"x": round(mark.x) - 40, "y": round(mark.y) - 30, "width": 80, "height": 60}
        close = middle_of(s.look(region=part).pictures[0], RED)
        s.expect(close is not None and close.x > 80, "a part is drawn larger", close)
    s.fact("first look, next look", [round(look.seconds, 2), round(s.look().seconds, 2)])
    s.fact("windows", round(s.worker.call("mac_windows", {}).seconds, 2))


@behind
def elements_are_pressed(s: Stage) -> None:
    look = s.look()
    ran = s.run(click(look.number('check box "Loud"')), click(look.number('button "Save"')),
                step("waitForText", text="Saved"))
    s.went_well(ran)
    s.expect(s.target.names("pressed") == ["Loud", "Save"], "each is pressed once", s.target.rows("pressed"))
    s.expect('check box "Loud"' in ran.words and '= "on"' in ran.words, "the answer tells what has changed", ran.words)
    s.expect(s.run(click(look.number('button "Locked"'))).failure is not None, "a disabled one is refused")
    s.went_well(s.run(step("fill", element=look.number('slider "Volume"'), text="70")))
    turned = [row["to"] for row in s.target.rows("turned")]
    s.expect(turned[-1:] == [70], "a slider goes where it is told", turned)
    s.fact("three steps", round(ran.seconds, 2))


@behind
def what_lies_over_a_button_is_not_pressed_for_it(s: Stage) -> None:
    look = s.look()
    below, at = look.number('button "Below"'), look.place("Below")
    # A single press is one that the app does to the button itself. Two go by the pointer.
    refused = s.run(click(below, count=2))
    s.expect('button "Above" lies over' in str(refused.failure), "it is said what lies there", refused.words)
    s.expect(not s.target.rows("pressed"), "and nothing is pressed", s.target.rows("pressed"))
    s.went_well(s.run(click(below), click(Spot(at.x - 28, at.y))))
    s.expect(s.target.names("pressed") == ["Below"] * 2, "its app and a place where it shows both do", s.target.rows())


@behind
def whoever_approves_a_run_reads_what_it_presses(s: Stage) -> None:
    look = s.look()
    arguments: Row = {"window": s.window, "steps": [
        click(look.number('button "Save"')), click(look.place("Loud")),
        step("drag", **{"from": place(look.place("Save")), "to": place(look.number('table row "Row 5"'))})]}
    began = time.monotonic()
    told = s.worker.explain("mac_run", arguments)
    s.fact("told after so many seconds", round(time.monotonic() - began, 3))
    save, loud, drag = rows_in(row_in(told["arguments"])["steps"])
    s.expect('button "Save"' in str(save["element"]), "an element by its name", save)
    s.expect('check box "Loud"' in str(loud["y"]), "a place by what is there", loud)
    s.expect("Save" in str(row_in(drag["from"])["y"]) and "Row 5" in str(row_in(drag["to"])["element"]),
             "and both ends of a drag", drag)
    s.expect("Target" in str(row_in(told["window"])["app"]), "in the window of its app", told["window"])
    s.expect(s.worker.explain("mac_run", arguments) == told, "the same call reads the same", told)
    s.expect(not s.target.rows("pressed", "down", "dragged"), "nothing of it is done", s.target.rows())


@behind
def texts_go_in_as_they_are(s: Stage) -> None:
    look = s.look()
    name, notes = look.number('text field "Name"'), look.number('text area "Notes"')
    lines = f"{MIXED}\nsecond line"
    s.went_well(s.run(step("fill", element=name, text=MIXED), step("fill", element=notes, text=lines),
                      step("fill", element=look.number('secure text field "Secret"'), text="s3cret"),
                      click(look.number('button "Save"'))))
    s.expect(s.texts() == {"Name": MIXED, "Notes": lines, "Secret": "s3cret"}, "fill replaces what is there", s.texts())
    s.expect(s.target.names("pressed") == ["Save"], "and the run goes on after a field that hides it", s.target.rows())
    secret = look.number('secure text field "Secret"')
    s.went_well(s.run(click(secret), press("Meta+a"), write("h1dden"), write("!")))
    s.expect(s.texts().get("Secret") == "h1dden!", "so does a password that is typed", s.texts())
    s.went_well(s.run(click(notes), press("Meta+ArrowDown"), write(" 셋"), press("Backspace"), write("3")))
    s.expect(s.texts().get("Notes") == f"{lines} 3", "keys go where the caret is", s.texts())
    s.went_well(s.run(click(name), press("Meta+a"), write("Oat")))
    s.expect(s.texts().get("Name") == "Oat", "Meta+a selects all of it", s.texts())


@behind
def what_ignores_a_text_gets_keys_the_next_time(s: Stage) -> None:
    """It says that it takes one. The Keeper looks before the text goes in again."""
    look = s.look()
    steps = click(look.number('text area "Keys only"')), write("aB 한"), click(look.number('button "Save"'))
    first = s.run(*steps)
    s.expect(first.failure is not None and not s.target.rows("text", "pressed"), "the first run goes no further",
             [first.failure, s.target.rows("text", "pressed")])
    s.went_well(s.run(*steps))
    s.expect([row["text"] for row in s.target.rows("ignored")] == ["aB 한"], "only the first text comes as a whole",
             s.target.rows())
    s.expect(s.texts() == {"Keys only": "aB 한"}, "the field has it once", s.texts())
    s.expect(s.target.names("pressed") == ["Save"], "before the next step", s.target.rows("pressed", "text"))


@behind
def the_pointer_reaches_a_canvas(s: Stage) -> None:
    here, there = s.spot(100, 200), s.spot(200, 300)
    s.went_well(s.run(click(here), click(there, count=2, modifiers=["Shift", "Meta"]), click(here, button="middle")))
    downs = [(row["button"], row["clicks"], row["held"], near(row, 100, 200) or near(row, 200, 300))
             for row in s.target.rows("down")]
    both = ["Meta", "Shift"]
    s.expect(downs == [("left", 1, [], True), ("left", 1, both, True), ("left", 2, both, True), ("middle", 1, [], True)],
             "presses land where and how they were meant", s.target.rows("down"))
    s.target.forget()
    s.went_well(s.run(step("drag", **{"from": place(here), "to": place(there)})))
    way = s.target.rows("down", "dragged", "up")
    kinds = [row["what"] for row in way]
    s.expect(kinds[:1] == ["down"] and kinds[-1:] == ["up"] and "dragged" in kinds and ends_near(way, 200, 300),
             "a drag goes from one place to the other", way)
    s.target.forget()
    s.expect(s.run(step("hover", **place(here))).failure is not None, "a pointer that only rests there is refused")
    s.went_well(s.run(step("scroll", **place(here), right=20, down=50)))
    turned = s.target.rows("scrolled")
    s.expect(len(turned) == 1 and (turned[0]["right"], turned[0]["down"]) == (20, 50), "a wheel turns as far", turned)


@behind
def keys_reach_what_takes_no_text(s: Stage) -> None:
    s.went_well(s.run(click(s.spot(100, 200)), write("aB 한"), press("ArrowDown"), press("F5"), press("Shift+Tab")))
    keys = [(row["text"], row["code"], row["held"]) for row in s.target.rows("key")]
    s.expect([text for text, _, _ in keys[:4]] == ["a", "B", " ", "한"], "letters come as they are written", keys)
    s.expect([code for _, code, _ in keys[4:]] == [125, 96, 48], "and keys by their number", keys)


@behind
def a_list_scrolls_and_opens(s: Stage) -> None:
    look = s.look()
    s.went_well(s.run(click(look.number('table row "Row 5"'), count=2)))
    opened = [row["row"] for row in s.target.rows("opened")]
    s.expect(opened == [5], "a double click opens the row", opened)
    ran = s.run(step("scroll", **place(look.number('table "Rows"')), down=2000))
    s.went_well(ran)
    rows = [int(row) for row in re.findall(r'table row "Row (\d+)"', ran.words)]
    s.expect(bool(rows) and min(rows) > 40, "what comes into view is told", ran.words)


@behind
def the_menu_bar_is_chosen_from(s: Stage) -> None:
    bar = s.look(menu=[])
    s.expect("Format" in bar.words and "Recent" in bar.words, "the bar is listed", bar.words)
    s.went_well(s.run(choose("File", "Export..."), choose("Format", "Font", "Bold")))
    s.expect(s.target.names("chosen") == ["Export…", "Bold"], "items are chosen by their titles", s.target.rows())
    s.expect("checked" in s.look(menu=["Format", "Font"]).words, "a checked item is told")
    s.target.forget()
    s.went_well(s.run(choose("Recent", "Yesterday")))
    s.expect(s.target.names("chosen") == ["Yesterday"], "also from a menu that is filled when it opens", s.target.rows())
    s.target.forget()
    s.went_well(s.run(press("Meta+e")))
    s.expect(s.target.names("chosen") == ["Export…"], "a shortcut chooses, too", s.target.rows())


@behind
def what_has_no_target_finds_the_window(s: Stage) -> None:
    """As the buttons of a tool bar and most of a menu bar do. An app in the back has no window for them."""
    s.went_well(s.run(click(s.look().number('button "Stamp"')), choose("File", "Stamp"), press("Meta+t")))
    by = [row["by"] for row in s.target.rows("stamped")]
    s.expect(by == ["button", "menu", "menu"], "a button, a menu item and a shortcut work on it", by)


@behind
def pop_up_menus_open(s: Stage) -> None:
    look = s.look()
    s.expect(not look.tells('menu item "Large"'), "a closed one lists no items", look.words)
    ran = s.run(choose("Large", element=look.number('pop up button "Size"')))
    s.went_well(ran)
    s.expect(s.target.names("sized") == ["Large"], "a pop up button takes the choice", s.target.rows("sized"))
    s.fact("a pop up button takes", round(ran.seconds, 2))
    subprocess.run(["pbcopy"], input=b"pasted", check=True)
    s.went_well(s.run(choose("Paste", element=look.number('text area "Notes"'))))
    s.expect("pasted" in str(s.texts().get("Notes")), "so does the menu of a right click", s.texts())
    s.target.forget()
    opened = s.run(click(s.spot(100, 200), button="right"))
    s.went_well(opened)
    # The menu is still open when the next run begins.
    s.went_well(s.run(click(opened.number('menu item "Paint"'))))
    s.expect(s.target.names("chosen") == ["Paint"], "and one that a canvas opens", s.target.rows())


@behind
def a_combo_box_is_filled_in_and_chosen_from(s: Stage) -> None:
    look = s.look()
    box = look.number('combo box "Choices"')
    ran = s.run(step("fill", element=box, text="Oat"))
    s.went_well(ran)
    s.expect('= "Oat"' in ran.words, "it holds what it was given", ran.words)
    at = re.search(rf"\[{box}\] .*? at (\d+),(\d+)", look.words)
    if at:
        opened = s.run(click(Spot(int(at[1]) + 88, int(at[2]))))
        s.fact("its list", [opened.failure, opened.doubts, opened.words])
        s.went_well(s.run(click(opened.holding("Spelt"))))
        now = s.look().words
        s.expect(f'[{box}] combo box "Choices"' in now and '= "Spelt"' in now, "a choice from its list is taken", now)


@behind
def sheets_and_popovers_belong_to_their_window(s: Stage) -> None:
    look = s.look()

    def press_as_drawn(ran: Answer, colour: Colour, right: float, down: float) -> None:
        """A button, by where the picture has the patch of colour that is so far from it."""
        patch = middle_of(ran.pictures[-1], colour)
        s.expect(patch is not None, "the picture has it", ran.pictures)
        if patch:
            s.went_well(s.run(click(Spot(patch.x + right, patch.y + down))))

    ran = s.run(click(look.number('button "Sheet…"')))
    s.went_well(s.run(step("fill", element=ran.number('text field "Reason"'), text=MIXED)))
    press_as_drawn(ran, GREEN, 220, 5)
    s.expect([row["holds"] for row in s.target.rows("text")][-1:] == [MIXED] and "Send" in s.target.names("pressed"),
             "a sheet is filled in and sent", s.target.rows())
    ran = s.run(click(look.number('button "Popover…"')))
    press_as_drawn(ran, BLUE, 30, -40)
    s.went_well(s.run(click(ran.number('button "Inside"'))))
    pressed = s.target.names("pressed")
    s.expect(pressed[-2:] == ["Inside"] * 2, "what is in a popover is pressed", pressed)


@behind
def a_run_goes_on_in_another_window(s: Stage) -> None:
    look = s.look()
    ran = s.run(click(look.number('button "Second…"')), step("waitForWindow"))
    s.went_well(ran)
    second = s.worker.look(ran.window)
    s.expect(second.window != s.window and second.tells('text field "Detail"'), "it ends in the new one", ran.words)
    detail, name = second.number('text field "Detail"'), look.number('text field "Name"')
    s.went_well(s.worker.run(second.window, click(detail), write("two")))
    s.went_well(s.run(click(name), write("one")))
    s.went_well(s.worker.run(second.window, click(detail), write(" and more")))
    s.expect(s.texts() == {"Name": "one", "Detail": "two and more"}, "each window gets its own text", s.texts())


@behind
def a_closed_window_is_gone_until_it_opens_again(s: Stage) -> None:
    open_it = [click(s.look().number('button "Second…"')), step("waitForWindow")]
    first = s.run(*open_it)
    s.went_well(first)
    s.went_well(s.worker.run(first.window, click(first.number("close button"))))
    gone = s.worker.look(first.window)
    s.expect(gone.failure is not None, "it is not there", gone.words)
    named = f'{first.window} "Details"'
    listed = s.worker.call("mac_windows", {})
    s.expect(named not in listed.words, "and not among the windows", listed.words)
    again = s.run(*open_it)
    s.went_well(again)
    s.expect(again.window == first.window, "the app shows the one that it kept", (first.window, again.window))


@behind
def tabs_of_a_window_take_turns(s: Stage) -> None:
    ran = s.run(click(s.look().number('button "Tab…"')), step("waitForWindow"))
    s.went_well(ran)
    s.expect(ran.window != s.window and "Other" in ran.words, "a run goes on in the new tab", ran.words)
    behind_it = s.look()
    s.expect(behind_it.failure is not None, "the one behind it cannot be used", behind_it.words)
    back = s.worker.run(ran.window, click(ran.named("Things")))
    s.went_well(back)
    s.expect(back.window == s.window, "a press on its tab brings it back", back.words)


@given_back
def an_app_that_comes_up_by_itself_goes_back(s: Stage) -> None:
    s.went_well(s.run(click(s.look().number('button "Front"'))))
    s.expect(s.target.names("pressed") == ["Front"], "it is pressed", s.target.rows("pressed"))


@given_back
def another_app_that_a_step_brings_up_goes_back(s: Stage) -> None:
    """As the browser does that a link opens in. Nobody is at the Mac."""
    s.went_well(s.worker.run(None, step("open", app="Calculator")))
    link = click(s.look().number('button "Link"'))
    for front in (False, True):
        s.cover.forget()
        s.went_well(s.run(link, step("waitForTimeout", milliseconds=1500), front=front))
        s.expect(wait_for(s.cover.is_in_front, 5), f"after a run with front {front}", s.cover.rows())
        s.expect(s.cover.rows("went to the back") != [], f"it had come up with front {front}", s.cover.rows())


KEYS = 30
"""They take longer than the steps do that somebody types meanwhile."""


def run_while_they_type(s: Stage, *steps: Row) -> Answer:
    call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
    for _ in range(KEYS):
        type_by_hand(KEY_X)
        time.sleep(0.1)
    return s.worker.finish(call)


def an_alert_goes_back_while_somebody_types(s: Stage) -> None:
    """Its app comes up with it, and their keys are not for it."""
    ran = run_while_they_type(s, click(s.look().number('button "Alert…"')), step("waitForWindow"))
    s.went_well(ran)
    moves = [row["what"] for row in s.cover.rows("came to the front", "went to the back")]
    s.expect(moves == ["went to the back", "came to the front"], "their app is in front again", moves)
    s.fact("keys that went into the alert", KEYS - len(s.cover.rows("input")))
    s.went_well(s.worker.run(ran.window, click(ran.number('button "Throw away"'))))
    s.expect(s.target.names("answered") == ["Throw away"], "the run goes on in the alert", s.target.rows())


def an_app_goes_back_while_somebody_types(s: Stage) -> None:
    """It comes up with nothing new to show."""
    look = s.look()
    front, save = click(look.number('button "Front"')), click(look.number('button "Save"'))
    s.went_well(run_while_they_type(s, front, step("waitForTimeout", milliseconds=500), save))
    s.expect(s.cover.rows("went to the back") != [], "it has come up", s.cover.rows())
    s.expect(wait_for(s.cover.is_in_front, 2), "their app is in front again", s.cover.rows())
    s.fact("keys that went into the other app", KEYS - len(s.cover.rows("input")))
    s.cover.forget()
    type_by_hand(KEY_X)
    s.expect(wait_for(lambda: s.cover.rows("input") != [], 2), "and has the keyboard", s.cover.rows())


def whoever_goes_to_another_app_stays_there(s: Stage) -> None:
    """To the one that a run works in, or to another one, at any moment of the half seconds that macOS counts in."""
    s.went_well(s.worker.run(None, step("open", app="Calculator")))
    steps = [step("waitForTimeout", milliseconds=300)] * 12
    try:
        for app, moment in itertools.product((s.app, CALCULATOR), (0.0, 0.25)):
            put_up_cover(s.cover)
            s.cover.forget()
            call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
            time.sleep(1 + moment)
            type_by_hand(KEY_X)
            told = [round(seconds_since_a_hand(), 2)]
            subprocess.run(["open", app], check=True)
            time.sleep(0.6)
            told.append(round(seconds_since_a_hand(), 2))
            s.fact("so long ago was the key, says macOS at once and later", told)
            s.went_well(s.worker.finish(call))
            moves = [row["what"] for row in s.cover.rows("came to the front", "went to the back")]
            s.expect(moves == ["went to the back"], f"{app.stem} stays in front", moves)
    finally:
        put_up_cover(s.cover)


@given_back
def a_question_that_stops_the_app_is_answered(s: Stage) -> None:
    ran = s.run(click(s.look().number('button "Ask…"')), step("waitForWindow"))
    s.fact("the question", round(ran.seconds, 2))
    s.went_well(ran)
    s.went_well(s.worker.run(ran.window, click(ran.number('button "Throw away"'))))
    s.expect(s.target.names("answered") == ["Throw away"], "it is answered", s.target.rows())


@behind
def an_app_that_is_busy_is_waited_for(s: Stage) -> None:
    ran = s.run(click(s.look().number('button "Busy…"')), step("waitForWindow"))
    s.went_well(ran)
    s.expect(ran.tells('text field "Detail"'), "the run ends with what is in the new window", ran.words)
    s.fact("it takes so many seconds", round(ran.seconds, 2))


@behind
def what_never_rests_is_named(s: Stage) -> None:
    ran = s.run(click(s.look().number('button "Spin"')), step("waitForQuiet"))
    s.went_well(ran)
    s.expect(len(ran.doubts) == 1, "it says what still moves", ran.words)
    s.fact("what moves", ran.doubts)


def what_never_rests_holds_a_run_up_once(s: Stage) -> None:
    look = s.look()
    save = click(look.number('button "Save"'))

    def four_more() -> float:
        def timed(presses: int) -> float:
            before = len(s.target.names("pressed"))
            ran = s.run(*[save] * presses)
            s.went_well(ran)
            pressed = s.target.names("pressed")[before:]
            s.expect(pressed == ["Save"] * presses, f"Save reached the app {presses} times", pressed)
            return ran.seconds

        one = timed(1)
        return timed(5) - one

    at_rest = four_more()
    s.went_well(s.run(click(look.number('button "Spin"'))))
    beside_it = four_more()
    s.fact("seconds for four more presses", {"at_rest": at_rest, "beside_motion": beside_it})
    s.expect(beside_it < at_rest + 2, "and not with every step", [at_rest, beside_it])


def a_window_in_the_dock(s: Stage) -> None:
    look = s.look()
    ran = s.run(click(look.number("minimize button")))
    s.fact("the run that puts it there", [ran.failure, ran.words[-400:]])
    time.sleep(1)
    away = s.look()
    s.expect(away.failure is None, "it is still a window of the app", away.words)
    s.fact("a look at it", [away.failure, len(away.pictures), away.words[:300]])
    s.fact("a press in it", s.run(click(look.number('button "Save"'))).failure)
    s.fact("it is pressed", s.target.names("pressed"))
    s.target.forget()
    s.went_well(s.run(click(look.number('button "Save"')), front=True))
    s.expect(s.target.names("pressed") == ["Save"], "front brings it up", s.target.rows())


def go_to_the_other_space(s: Stage) -> None:
    """Somebody goes on in their app, and the space that shows is theirs then."""
    put_up_cover(s.cover)
    time.sleep(2)  # macOS slides from one space to the other.
    s.expect(s.cover.shows(), "the space of their app shows", s.cover.rows())
    s.cover.forget()


def used_from_another_space(s: Stage) -> None:
    """Target is in one space, and Cover is in the other one."""
    go_to_the_other_space(s)
    s.target.forget()
    s.fact("its windows", s.worker.call("mac_windows", {"app": "Target"}).words)
    look = s.look()
    s.expect(look.tells('button "Save"'), "a look lists what is in it", look.words[:600])
    s.expect(len(look.pictures) == 1, "and shows it", len(look.pictures))
    name, save = look.number('text field "Name"'), look.number('button "Save"')

    @behind
    def it_stays_there(s: Stage) -> None:
        s.went_well(s.run(click(save), step("fill", element=name, text=MIXED)))
        s.expect(s.target.names("pressed") == ["Save"], "a button is pressed", s.target.rows())
        s.expect(s.texts().get("Name") == MIXED, "a field is filled in", s.texts())
        typed = s.run(click(name), press("Meta+a"), write("Oat"))
        s.expect(typed.failure is None and s.texts().get("Name") == "Oat", "keys go there",
                 [typed.failure, typed.doubts, s.texts()])
        if mark := middle_of(look.pictures[0], RED):
            pressed = s.run(click(mark))
            s.fact("a click on its canvas", [pressed.failure, pressed.doubts, s.target.rows("down", "up")])

    @given_back
    def it_comes_in_front(s: Stage) -> None:
        # The second run begins while the first one has just given the screen back.
        for _ in range(2):
            s.went_well(s.run(click(save), step("fill", element=name, text="Rye"), front=True))
        s.expect(s.target.names("pressed") == ["Save"] * 2, "front brings it up", s.target.rows())
        s.expect(s.texts().get("Name") == "Rye", "and a field is filled in there", s.texts())
        s.went_well(s.run(step("fill", element=look.number('secure text field "Secret"'), text="s3cret"), front=True))
        s.expect(s.texts().get("Secret") == "s3cret", "so is one for a password", s.texts())

    it_stays_there(s)
    s.target.forget()
    s.cover.forget()
    it_comes_in_front(s)


def fill_the_screen(s: Stage) -> None:
    """macOS gives the window a space of its own."""
    s.went_well(s.run(click(s.look().number("full screen button")), front=True))
    s.expect(wait_for(lambda: s.target.rows("fills the screen") != []), "it fills the screen", s.target.rows())


@behind
def what_a_step_opens_in_another_space_is_used(s: Stage) -> None:
    look = s.look()
    for opener, inside in (("Sheet…", "Send"), ("Popover…", "Inside")):
        ran = s.run(click(look.number(f'button "{opener}"')), step("waitForWindow"))
        s.went_well(ran)
        s.expect(ran.window == s.window, f"{opener} opens a part of the window", ran.words)
        s.went_well(s.run(click(ran.number(f'button "{inside}"'))))
    s.went_well(s.run(click(look.number('table row "Row 5"'), count=2)))
    s.expect([row["row"] for row in s.target.rows("opened")] == [5], "two presses open a row", s.target.rows())
    # Another window of an app that fills the screen opens as a tab.
    stopped = s.run(click(look.number('button "Second…"')), click(look.number('button "Save"'), count=2))
    s.expect("another tab" in str(stopped.failure), "a run stops when another tab has come", stopped.words)
    s.expect(s.target.names("pressed") == ["Send", "Inside"], "nothing is pressed in the one behind it", s.target.rows())


def an_app_that_fills_the_screen_is_used_from_another_one(s: Stage) -> None:
    fill_the_screen(s)
    used_from_another_space(s)
    for scenario in (sheets_and_popovers_belong_to_their_window, what_a_step_opens_in_another_space_is_used):
        s.target.forget()
        s.cover.forget()
        scenario(s)


@behind
def a_window_is_known_when_another_one_has_come(s: Stage) -> None:
    """In another space macOS lists only that one then, and says nothing of what is in the window of the run."""
    s.went_well(s.run(step("waitForQuiet")))
    look = s.look()
    bring_another = click(look.number('button "Second…"'))
    refused = s.run(bring_another, click(look.number('button "Below"'), count=2))
    s.expect("at the same place" in str(refused.failure), "of two in one place none is pressed", refused.words)
    s.went_well(s.run(bring_another, click(look.number('table row "Row 5"'), count=2)))
    s.expect([row["row"] for row in s.target.rows("opened")] == [5], "two presses open a row", s.target.rows())
    s.expect(not s.target.names("pressed"), "and nothing else is pressed", s.target.rows())


def take_turns(s: Stage, second: int) -> None:
    """In another space macOS lists one window of an app, and which one that is changes with each run."""

    def in_each(*, front: bool) -> None:
        for window, field in ((second, "Detail"), (s.window, "Name"), (second, "Detail")):
            s.went_well(s.worker.run(window, step("waitForQuiet"), front=front))
            look = s.worker.look(window)
            s.expect(look.tells(f'text field "{field}"'), f"after a run a look has {field}", look.words)
            s.went_well(s.worker.run(window, step("fill", element=look.named(field), text=MIXED), front=front))
            s.expect(s.texts().get(field) == MIXED, f"{field} is filled in", s.texts())
            typed = s.worker.run(window, click(look.place(field)), press("Meta+a"), write("Oat"), front=front)
            s.expect(typed.failure is None and not typed.doubts and s.texts().get(field) == "Oat",
                     f"a click and keys come to {field}", [typed.failure, typed.doubts, s.texts()])

    behind(lambda _: in_each(front=False))(s)
    s.target.forget()
    s.cover.forget()
    given_back(lambda _: in_each(front=True))(s)


def an_app_on_the_desktop_is_used_from_one_that_fills_the_screen(s: Stage) -> None:
    """That one has a window on the desktop, too, and macOS does not leave the desktop for it by itself."""
    second = s.run(click(s.look().number('button "Second…"')), step("waitForWindow"))
    movie = Diary(s.cover.path.with_name("Movie.jsonl"))
    from_there = dataclasses.replace(s, cover=movie)
    put_up_cover(movie)
    s.expect(wait_for(lambda: movie.rows("fills the screen") != []), "it fills the screen", movie.rows())
    try:
        # A look has the elements of the window that its app works in.
        s.went_well(s.run(step("waitForQuiet")))
        used_from_another_space(from_there)
        s.target.forget()
        movie.forget()
        take_turns(from_there, second.window)
        for scenario in (a_window_is_known_when_another_one_has_come, text_edit_saves_a_file,
                         a_panel_saves_a_file_in_front, a_calculator_calculates):
            s.target.forget()
            movie.forget()
            scenario(from_there)
    finally:
        subprocess.run(["pkill", "-x", "Movie"], check=False)


def an_app_has_windows_in_two_spaces(s: Stage) -> None:
    """One is behind the app that somebody works in, and the other one fills the screen."""
    second = s.run(click(s.look().number('button "Second…"')), step("waitForWindow"))
    fill_the_screen(s)
    go_to_the_other_space(s)
    s.target.forget()
    take_turns(s, second.window)


def bars(s: Stage) -> dict[str, Spot]:
    """Where somebody can click to go to a window of Target."""
    return {str(row["name"]): Spot(float(str(row["x"])), float(str(row["y"]))) for row in s.target.rows("bar")}


def keys(s: Stage) -> Counter[str]:
    """How many each window of Target has had."""
    return Counter(str(row["window"]) for row in s.target.rows("event") if row["type"] == [10, 0])


def windows(s: Stage) -> list[str]:
    """Those of Target, the one on top first."""
    return s.worker.call("mac_windows", {"app": "Target"}).words.splitlines()[1:]


def has_open(s: Stage, window: str) -> bool:
    return any(f'"{window}"' in told for told in windows(s))


def is_on_top(s: Stage, window: str, seconds: float) -> bool:
    """An app puts its window up a moment after it has been asked to."""
    return wait_for(lambda: f'"{window}"' in windows(s)[0], seconds)


def they_come_to_it(s: Stage) -> None:
    """The switcher brings all of its windows with them. To open it can bring one, and makes it the app to switch to."""
    for come in (lambda: open_by_hand(s.app), switch_by_hand):
        put_up_cover(s.cover)
        come()
        s.expect(wait_for(lambda: not s.cover.is_in_front(), 5), "they come to the app", s.cover.rows())
    time.sleep(1)


def they_go_to(s: Stage, window: str) -> None:
    click_by_hand(bars(s)[window])
    s.expect(is_on_top(s, window, 2), f"they go to {window}", windows(s))
    time.sleep(1.5)


def they_are_in(s: Stage, window: str, when: str) -> None:
    s.expect(is_on_top(s, window, 0.5), f"{window} is on top {when}", windows(s))
    before = keys(s)
    type_by_hand(KEY_X)
    wait_for(lambda: keys(s) != before, 2)
    s.expect(keys(s) - before == Counter([window]), f"and has the keyboard {when}", keys(s) - before)


def what_a_run_brings_up_goes_below_the_window_of_somebody_there(s: Stage) -> None:
    """They are in another window of the app that the run uses, and look on or type. Then they go to another one."""
    look = s.look()
    save, second = click(look.number('button "Save"')), click(look.number('button "Second…"'))
    wait = step("waitForTimeout", milliseconds=1500)
    details = s.run(click(look.number('button "Edge…"')), second, step("waitForWindow", title="Details"))
    s.went_well(details)
    pointed = pointer()
    try:
        hide("Cover")
        subprocess.run(["open", s.app], check=True)
        for they_type, is_open, goes_on in itertools.product((False, True), repeat=3):
            if not is_open:
                s.went_well(s.worker.run(details.window, press("Meta+w")))
            s.expect(has_open(s, "Details") == is_open, "the other window is as it is to be", windows(s))
            they_go_to(s, "Edge")
            steps = [second, wait, save] if goes_on else [second]
            before = keys(s)
            s.went_well(run_while_they_type(s, *steps) if they_type else s.run(*steps))
            when = (f"after a run that brings up {'an old' if is_open else 'a new'} window"
                    f"{' and goes on' if goes_on else ''}, while they {'type' if they_type else 'look on'}")
            s.fact(f"where their keys went {when}", dict(keys(s) - before))
            they_are_in(s, "Edge", when)
        for window in ("Details", "Things"):
            they_go_to(s, "Edge")
            call = s.worker.begin("mac_run", {"window": s.window, "steps": [save, wait, wait, save]}, "ada")
            time.sleep(2)
            s.fact(f"the windows as they go to {window}, which lies in the same place as the other one", windows(s))
            click_by_hand(bars(s)[window])
            s.went_well(s.worker.finish(call))
            they_are_in(s, window, "when they have gone there in a run")
    finally:
        put_up_cover(s.cover)
        put_pointer(pointed)


def what_a_run_brings_up_goes_below_a_sheet_of_somebody_there(s: Stage) -> None:
    """A sheet comes up with the window that it hangs from."""
    look = s.look()
    sheet = s.run(click(look.number('button "Sheet…"')), step("waitForWindow"))
    s.went_well(sheet)
    s.went_well(s.run(click(sheet.number('text field "Reason"'))))
    they_come_to_it(s)
    for _ in range(2):
        s.went_well(s.run(click(look.number('button "Second…"')), step("waitForTimeout", milliseconds=1500)))
        s.expect(has_open(s, "Details"), "a run has brought up Details", windows(s))
        s.expect(is_on_top(s, "Things", 0.5), "and the window with the sheet is on top", windows(s))
        before = str(s.texts().get("Reason", ""))
        type_by_hand(KEY_X)
        has_come = wait_for(lambda before=before: s.texts().get("Reason") == f"{before}x", 2)
        s.expect(has_come, "their key goes to the sheet", s.texts())
    put_up_cover(s.cover)


def whoever_comes_back_to_an_app_has_their_window_on_top(s: Stage) -> None:
    """A run brings up another one before they go, and can go on in it. Or it does so while they are away, or the app is
    busy with that one. Or the run has only had the keyboard in its own."""
    look = s.look()
    save, second = click(look.number('button "Save"')), click(look.number('button "Second…"'))
    wait = step("waitForTimeout", milliseconds=1500)
    go_on = step("waitForWindow", title="Details")
    details = s.run(click(look.number('button "Edge…"')), second, go_on)
    s.went_well(details)
    pointed = pointer()

    def they_work_in_edge() -> None:
        if has_open(s, "Details"):
            s.went_well(s.worker.run(details.window, press("Meta+w")))
        they_come_to_it(s)
        they_go_to(s, "Edge")
        s.cover.forget()

    try:
        ways = (("has opened Details before they went", [second, *[wait] * 6]),
                ("has gone on in Details before they went", [second, go_on, *[wait] * 6]),
                ("has opened Details while they were away", [wait, wait, second, *[wait] * 3]),
                ("has pressed Save before they went", [save, *[wait] * 6]))
        for (did, steps), come_back_in_the_run in itertools.product(ways, (True, False)):
            when = f"when they come back {'in' if come_back_in_the_run else 'after'} a run that {did}"
            they_work_in_edge()
            call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
            if steps[0] is second:
                s.expect(wait_for(lambda: has_open(s, "Details"), 5), f"Details is open {when}", windows(s))
            time.sleep(1.5)
            s.fact(f"the windows before they go, {when}", windows(s))
            switch_by_hand()
            s.expect(wait_for(s.cover.is_in_front, 2), f"they go to another app {when}", s.cover.rows())
            time.sleep(3)
            over = s.cover.lies_under("Target")
            s.expect(not over, f"nothing of the run lies over that one {when}", over)
            if come_back_in_the_run:
                switch_by_hand()
                time.sleep(1)
                they_are_in(s, "Edge", f"at once {when}")
            s.went_well(s.worker.finish(call))
            if not come_back_in_the_run:
                time.sleep(0.5)
                over = s.cover.lies_under("Target")
                s.expect(not over, f"nor does anything as the run ends {when}", over)
                switch_by_hand()
                time.sleep(SOON)
            they_are_in(s, "Edge", when)
        they_work_in_edge()
        s.went_well(s.run(click(look.number('button "Busy…"')), *[wait] * 5))
        they_are_in(s, "Edge", "after a run that has kept the app busy")
    finally:
        put_up_cover(s.cover)
        put_pointer(pointed)


def somebody_is_in_the_other_window_of_the_app(s: Stage) -> None:
    """The run works in the one behind it, which fills the screen the second time."""
    look = s.look()
    save, name = look.number('button "Save"'), look.number('text field "Name"')
    sheet = look.number('button "Sheet…"')
    s.went_well(s.run(click(look.number('button "Edge…"'))))
    second = s.run(click(look.number('button "Second…"')), step("waitForWindow"))
    detail = second.number('text field "Detail"')
    pointed, bar = pointer(), bars(s)

    def while_they(*do: Callable[[], None]) -> None:
        """The run has the keyboard in its window first, and takes it there again at the end."""
        steps = [click(save), step("waitForTimeout", milliseconds=3000 * (len(do) + 1)), click(save)]
        call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
        for it in do:
            time.sleep(2)
            it()
        s.went_well(s.worker.finish(call))

    def go_to_another_app() -> None:
        type_by_hand(ARROW_RIGHT)
        put_up_cover(s.cover)

    def come_back() -> None:
        over = s.cover.lies_under("Target")
        s.expect(not over, "nothing of the run lies over the app that they have gone to", over)
        switch_by_hand()

    def on_top() -> str:
        return s.worker.call("mac_windows", {"app": "Target"}).words.splitlines()[1]

    def they_go_on(when: str) -> None:
        before = str(s.texts().get("Detail", ""))
        s.expect(wait_for(lambda: '"Details"' in on_top(), 2), f"their window is on top {when}", on_top())
        type_by_hand(KEY_X)
        has_come = wait_for(lambda: s.texts().get("Detail") == f"{before}x", 2)
        s.expect(has_come, f"their key comes to it {when}", s.texts())
        s.expect(s.cover.shows(), "in the space that they were in", s.cover.rows("its space shows"))

    def come_back_to_write() -> None:
        come_back()
        they_go_on("while the run still waits")

    def they_have_left(what: str) -> None:
        time.sleep(0.5)
        before = s.texts().get("Detail")
        type_by_hand(KEY_X)
        time.sleep(0.5)
        s.expect(s.texts().get("Detail") == before, f"they have left it {what}", s.texts())

    try:
        for where in ("behind theirs", "in another space"):
            if where == "in another space":
                fill_the_screen(s)
                go_to_the_other_space(s)
            s.went_well(s.worker.run(second.window, click(detail)))
            click_by_hand(in_the_dock("Target"))
            s.expect(wait_for(lambda: not s.cover.is_in_front()), "they go to the app", s.cover.rows())
            # The Dock can bring up one of its windows alone, as to open the app does. The switcher brings up all.
            put_up_cover(s.cover)
            switch_by_hand()
            s.expect(wait_for(lambda: not s.cover.is_in_front()), "and come back to it", s.cover.rows())
            time.sleep(1)
            s.cover.forget()
            they_go_on(f"before, with the other one {where}")
            for front in (False, True):
                run = f"a run {where}, with front {front}"
                s.went_well(s.run(click(save), step("fill", element=name, text=run), front=front))
                s.expect(s.texts().get("Name") == run, f"{run}: a field is filled in", s.texts())
                they_go_on(f"after {run}")
            opened = s.run(click(sheet), step("waitForWindow"))
            s.went_well(opened)
            they_go_on(f"after a run {where} that leaves a sheet open")
            s.went_well(s.run(click(opened.number('button "Send"'))))
            they_go_on(f"after a run {where} that closes the sheet")
            click_by_hand(bar["Edge"])
            s.expect(wait_for(lambda: '"Edge"' in on_top(), 2), "they go to a third window", on_top())
            they_have_left("for that one")
            while_they(lambda: click_by_hand(bar["Details"]))
            they_go_on(f"after a run {where} while they went there")
            while_they(go_to_another_app, come_back)
            they_go_on(f"after a run {where} while they were in another app")
            while_they(lambda: click_by_hand(bar["Details"]), go_to_another_app, come_back_to_write)
            they_go_on(f"after a run {where} while they came back to write")
            if where == "behind theirs":
                while_they(lambda: click_by_hand(bar["Things"]))
                s.expect('"Things"' in on_top(), "whoever goes to the window of the run stays there", on_top())
                they_have_left("for that one")
            s.fact("their space is away for so many seconds", seconds_away(s.cover.rows("its space shows")))
        pressed = s.target.names("pressed")
        s.expect(pressed == ["Save", "Save", "Send", *["Save"] * 8, "Save", "Save", "Send", *["Save"] * 6],
                 "every press has arrived", pressed)
        s.cover.forget()
        steps = [step("waitForTimeout", milliseconds=1000)] * 5
        call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
        time.sleep(1.5)
        slide_by_hand()
        s.went_well(s.worker.finish(call))
        moves = [row["now"] for row in s.cover.rows("its space shows")]
        s.expect(moves == [False], "whoever goes to the window of the run stays there", moves)
    finally:
        put_up_cover(s.cover)
        put_pointer(pointed)


def whoever_comes_to_an_app_types_where_they_look(s: Stage) -> None:
    """A run has left the keyboard in the window below theirs, or has it there as they come. On macOS 26 that one can
    lie over theirs since then."""
    fields = {"Things": "Name", "Details": "Detail"}
    look = s.look()
    save = click(look.number('button "Save"'))
    second = s.run(click(look.number('button "Second…"')), step("waitForWindow"))
    s.went_well(s.worker.run(second.window, click(second.number('text field "Detail"'))))
    pointed = pointer()

    def open_it() -> None:
        open_by_hand(s.app)

    def use_the_dock() -> None:
        click_by_hand(in_the_dock("Target"))
        put_pointer(pointed)

    def they_type(when: str) -> None:
        s.expect(wait_for(lambda: not s.cover.is_in_front(), 5), f"they are there {when}", s.cover.rows())
        time.sleep(SOON)
        before = s.texts()
        type_by_hand(KEY_X)
        wait_for(lambda: s.texts() != before, 2)
        got = [title for title, field in fields.items() if s.texts().get(field) != before.get(field)]
        windows = s.worker.call("mac_windows", {"app": "Target"}).words
        on_top = [title for title in fields if f'"{title}"' in windows.splitlines()[1]]
        s.expect(got == on_top, f"their key goes to the window on top {when}", (s.texts(), windows))
        s.expect(on_top == ["Details"] or a_press_brings_a_window_up(), f"which is theirs {when}", windows)
        there = [(by, layer) for by, layer, gone_after in s.covers() if gone_after is None]
        s.expect(("Target", 0) in there, f"and lies over the other app {when}", s.covers())

    # The first of them makes it the app that the switcher goes to.
    for come in (open_it, switch_by_hand, use_the_dock):
        for during in (False, True):
            when = f"{'during' if during else 'after'} a run, when they {come.__name__.replace('_', ' ')}"
            put_up_cover(s.cover)
            s.cover.forget()
            steps = [save, step("waitForTimeout", milliseconds=4000), save] if during else [save]
            call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
            if during:
                time.sleep(2)
                come()
            s.went_well(s.worker.finish(call))
            if not during:
                come()
            they_type(when)
    put_up_cover(s.cover)


def no_window_comes_up_for_somebody_at_the_desktop(s: Stage) -> None:
    """It is Finder's, and a run has left the keyboard in one of its windows, which lies under that of their app."""
    folder = s.worker.out / "desk"
    folder.mkdir()
    (folder / "oat.txt").write_text("oat")
    screen = next(window for window in on_the_screen() if window.app == "Cover")
    hide("Cover")
    subprocess.run(["open", s.app], check=True)
    ran = s.worker.run(None, step("open", app="Finder", file=str(folder)), step("waitForQuiet"))
    s.went_well(ran)
    oat = click(s.worker.look(ran.window).place("oat.txt"))
    windows = on_the_screen()
    apps = [window.app for window in windows]
    s.expect(apps[0] == "Target" and "Finder" in apps, "they work in Target", windows)
    places = (Spot(screen.wide - right, down) for right in range(10, 200, 10) for down in range(200, 500, 50))
    bare = next(spot for spot in places if not any(window.holds(spot) for window in windows))
    for during in (False,) if a_press_brings_a_window_up() else (False, True):
        when = f"when they go there {'during' if during else 'after'} a run"
        subprocess.run(["open", s.app], check=True)
        time.sleep(1)
        steps = [oat, step("waitForTimeout", milliseconds=4000), oat] if during else [oat]
        call = s.worker.begin("mac_run", {"window": ran.window, "steps": steps}, "ada")
        if during:
            time.sleep(2)
            click_by_hand(bare)
        s.went_well(s.worker.finish(call))
        if not during:
            click_by_hand(bare)
        time.sleep(1.5)
        told = s.worker.call("mac_windows", {"app": "Finder"}).words
        s.expect(", in front" in told, f"they are at the desktop {when}", told)
        windows = on_the_screen()
        s.expect(windows[0].app == "Target", f"the window that they saw is on top {when}", windows)
    put_up_cover(s.cover)


def keys_by_hand_go_to_the_app_in_front(s: Stage) -> None:
    """Somebody goes on typing there while a run types in another app."""
    look = s.look()
    name, canvas = look.number('text field "Name"'), s.spot(100, 200)
    steps = [click(name), write("one"), click(canvas), press("a"), choose("Format", "Font", "Bold"), click(name),
             press("Meta+a"), write("two")]
    call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
    by_hand = 25
    for _ in range(by_hand):
        type_by_hand(KEY_X)
        time.sleep(0.1)
    s.went_well(s.worker.finish(call))
    came = [row["what"] for row in s.cover.rows("input", "went to the back", "came to the front")]
    s.expect(came == ["input"] * by_hand, "it gets each key and stays there", came)
    s.fact("what comes over it, and for so many seconds", s.covers())
    s.expect(s.texts() == {"Name": "two"} and [row["text"] for row in s.target.rows("key")] == ["a"],
             "the other app gets only what the run sends", s.target.rows("text", "key"))


@behind
def an_app_hears_when_nobody_uses_it_any_more(s: Stage) -> None:
    look = s.look()
    s.went_well(s.run(click(look.number('button "Second…"')), click(look.number('check box "Loud"'))))
    began = time.monotonic()
    s.expect(bool(s.target.rows("came to the front")), "it takes itself for the app in front", s.target.rows())
    s.expect(wait_for(lambda: bool(s.target.rows("went to the back")), LET_GO + 10), "and after a while not any more")
    seconds = time.monotonic() - began
    s.expect(seconds > LET_GO - 10, "which is time enough for the next run", seconds)
    has_it = [row["keyboard"] for row in s.target.rows("gets the keyboard")]
    if a_press_brings_a_window_up():
        s.expect(has_it[-1:] == ["Things"], "the keyboard stays in the window of the run", has_it)
    else:
        s.expect(has_it[-2:] == ["Things", "Details"], "the window on top has the keyboard by then", has_it)


# -- As if by hand.


@given_back
def a_run_in_front_does_it_by_hand(s: Stage) -> None:
    here, there = s.spot(100, 200), s.spot(200, 300)
    look = s.look()
    # The app takes itself for the one in front already, and has to come there all the same.
    s.went_well(s.run(click(look.number('check box "Loud"'))))
    s.target.forget()
    ran = s.run(click(here), click(there, count=2), step("drag", **{"from": place(here), "to": place(there)}),
                step("hover", **place(s.spot(50, 400))), step("scroll", **place(here), down=40), press("a"),
                click(look.number('button "Save"')), front=True)
    s.went_well(ran)
    time.sleep(0.7)
    s.expect(seconds_since_a_hand() > ran.seconds + 0.7, "macOS takes none of it for a hand at the Mac", seconds_since_a_hand())
    downs = [(row["button"], row["clicks"]) for row in s.target.rows("down")]
    s.expect(downs == [("left", 1), ("left", 1), ("left", 2), ("left", 1)], "presses arrive", s.target.rows("down"))
    all_that_came = s.target.rows()
    s.expect(ends_near(s.target.rows("up"), 200, 300) and bool(s.target.rows("dragged")), "a drag arrives", all_that_came)
    s.expect(any(near(row, 50, 400) for row in s.target.rows("moved")), "the pointer rests there", s.target.rows("moved"))
    s.expect(bool(s.target.rows("scrolled")) and bool(s.target.rows("key")), "the wheel and keys arrive", all_that_came)
    s.expect(s.target.names("pressed") == ["Save"], "a button is pressed", s.target.rows("pressed"))
    s.fact("seven steps", round(ran.seconds, 2))
    refused = s.run(click(s.spot(220, 530)), front=True)
    s.expect("covers this place" in str(refused.failure), "a place under another app is not pressed", refused.failure)
    refused = s.run(click(look.number('button "Below"')), front=True)
    s.expect("lies over" in str(refused.failure), "nor a button under another one", refused.failure)
    s.expect(s.target.names("pressed") == ["Save"], "and neither of the two is", s.target.rows("pressed"))


@given_back
def a_run_in_front_keeps_the_screen(s: Stage) -> None:
    """Another Keeper has begun before it and goes on in the back."""
    calculator = s.worker.run(None, step("open", app="Calculator"))
    save = s.look().number('button "Save"')
    s.target.forget()
    s.cover.forget()
    beside: list[Row] = [step("waitForTimeout", milliseconds=700), press("1")] * 6
    bob = s.worker.begin("mac_run", {"window": calculator.window, "steps": beside}, "bob")
    ran = s.run(step("waitForTimeout", milliseconds=3000), click(save), front=True)
    s.went_well(ran)
    s.expect(s.target.names("pressed") == ["Save"], "it presses what it has in front", s.target.rows("pressed"))
    s.expect(wait_for(s.cover.is_in_front, 5), "their app comes back as it ends", s.cover.rows())
    s.went_well(s.worker.finish(bob))
    moves = [row["what"] for row in s.cover.rows("came to the front", "went to the back")]
    s.expect(moves == ["went to the back", "came to the front"], "and stays there", moves)


@given_back
def a_run_in_front_comes_back_from_an_app_that_it_has_started(s: Stage) -> None:
    """Nobody is at the Mac who could have done that."""
    subprocess.run(["pkill", "-x", CALCULATOR.stem], check=False)
    s.expect(wait_for(lambda: not runs(CALCULATOR.stem)), "it does not run before")
    look = s.look()
    s.target.forget()
    ran = s.run(click(look.number('button "Link"')), step("waitForTimeout", milliseconds=6000),
                step("open", app=str(s.app)), click(look.number('button "Save"')), front=True)
    s.went_well(ran)
    s.expect(runs(CALCULATOR.stem), "the first press has started it")
    s.expect(len(s.target.rows("came to the front")) == 2, "the run goes back from it", s.target.rows())
    s.expect(s.target.names("pressed") == ["Link", "Save"], "and presses in the first app again", s.target.rows())


def a_password_in_front_does_not_keep_the_screen(s: Stage) -> None:
    """No app comes to the front by asking for it itself while a field for a password has the keyboard."""
    secret = s.look().number('secure text field "Secret"')
    s.cover.forget()
    ran = s.run(step("fill", element=secret, text="s3cret"), front=True)
    s.went_well(ran)
    s.fact("a password in front", round(ran.seconds, 2))
    s.expect(s.cover.is_in_front(), "their app is in front as it ends", s.cover.rows())
    type_by_hand(KEY_X)
    s.expect(wait_for(lambda: s.cover.rows("input") != [], 2), "their next key goes to it", s.cover.rows())
    s.expect(s.texts() == {"Secret": "s3cret"}, "and not into the field", s.texts())
    s.went_well(s.run(click(s.look().number('button "Save"')), front=True))
    s.expect(s.target.names("pressed") == ["Save"], "the next run finds the field as it was", s.target.rows())
    s.expect(s.cover.is_in_front(), "and their app is in front after that, too", s.cover.rows())
    s.went_well(s.worker.run(None, step("open", app="Calculator")))
    ran = s.run(step("fill", element=secret, text="an0ther"), step("open", app="Calculator"), press("1"), front=True)
    s.went_well(ran)
    s.fact("a password in front, and then another app", round(ran.seconds, 2))
    s.expect(s.texts() == {"Secret": "an0ther"}, "a run goes on from it to another app", s.texts())
    s.expect(s.cover.is_in_front(), "and back to theirs from there", s.cover.rows())


def nor_does_one_in_the_back(s: Stage) -> None:
    """Its app takes itself for the one in front for a while."""
    calculator = s.worker.run(None, step("open", app="Calculator"))
    s.went_well(calculator)
    look = s.look()
    fill = step("fill", element=look.number('secure text field "Secret"'), text="s3cret")
    wait = step("waitForTimeout", milliseconds=1500)
    for called, run in (
        ("a link opens another app", lambda: s.run(click(look.number('button "Link"')), wait)),
        ("a run is in front in another app", lambda: s.worker.run(calculator.window, press("1"), front=True)),
    ):
        s.went_well(s.run(fill))
        s.cover.forget()
        ran = run()
        s.went_well(ran)
        s.fact(called, round(ran.seconds, 2))
        s.expect(s.cover.rows("went to the back") != [], f"{called}, which comes to the front", s.cover.rows())
        s.expect(s.cover.is_in_front(), f"and theirs is there again after {called}", s.cover.rows())
        put_up_cover(s.cover)


def nobody_is_taken_from_a_password_that_they_type(s: Stage) -> None:
    """They have gone to the app in which a run has left the keyboard in such a field."""
    calculator = s.worker.run(None, step("open", app="Calculator"))
    s.went_well(calculator)
    s.went_well(s.run(step("fill", element=s.look().number('secure text field "Secret"'), text="s3cret")))

    def they_type() -> None:
        before = s.texts()
        type_by_hand(KEY_X)
        s.expect(wait_for(lambda: s.texts() != before, 2), "they type in the field", s.texts())

    try:
        open_by_hand(s.app)
        s.expect(wait_for(s.target.is_in_front, 5), "they are in the app", s.target.rows())
        time.sleep(SOON)
        they_type()
        ran = s.worker.run(calculator.window, press("1"), front=True)
        s.expect("waits for a password" in str(ran.failure), "a run does not take the front from them", ran.words)
        s.expect(s.target.is_in_front(), "they are still there", s.target.rows())
        they_type()
    finally:
        put_up_cover(s.cover)


def whoever_is_asked_for_their_password_again_stays_there(s: Stage) -> None:
    """After Enter the app leaves the text in the field and selects all of it, as it does after a wrong one."""
    secret = s.look().number('secure text field "Secret"')
    s.cover.forget()
    try:
        s.went_well(s.run(step("fill", element=secret, text="s3cret"), press("Enter"), front=True))
        s.expect(s.target.is_in_front(), "the app that asks is still in front", s.target.rows())
        type_by_hand(KEY_X)
        s.expect(wait_for(lambda: len(str(s.texts()["Secret"])) == 1, 2), "they type over all of it", s.texts())
        s.expect(not s.cover.rows("input"), "and nothing of it goes to their other app", s.cover.rows())
    finally:
        put_up_cover(s.cover)


@contextlib.contextmanager
def macos_asks_for_a_password(s: Stage) -> Generator[None]:
    """That of an administrator."""
    def is_there() -> bool:
        return any(window.app == ASKS_FOR_PASSWORDS for window in on_the_screen(OVER_ALL))

    command = ["osascript", "-e", 'do shell script "true" with administrator privileges']
    asks = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        s.expect(wait_for(is_there, 10), "macOS asks for a password")
        yield
    finally:
        asks.kill()
        if not wait_for(lambda: not is_there(), 10):
            sys.exit("macOS goes on asking for a password")


def whoever_answers_macos_writes_into_no_other_app(s: Stage) -> None:
    """Its question gets no key while the app in front has the keyboard in a field for a password."""
    secret = s.look().number('secure text field "Secret"')
    s.cover.forget()
    steps = [step("fill", element=secret, text="s3cret"), step("waitForTimeout", milliseconds=8000)]
    call = s.worker.begin("mac_run", {"window": s.window, "front": True, "steps": steps}, "ada")
    s.expect(wait_for(lambda: s.texts() == {"Secret": "s3cret"}, 5), "the run is in the field", s.texts())
    try:
        with macos_asks_for_a_password(s):
            s.went_well(s.worker.finish(call))
            type_by_hand(KEY_X)
            s.expect(wait_for(lambda: s.texts() == {"Secret": "s3cretx"}, 2), "they write in that field", s.texts())
            s.expect(not s.cover.rows("input"), "and not into their other app", s.cover.rows())
    finally:
        put_up_cover(s.cover)


def whoever_types_their_password_stays_there(s: Stage) -> None:
    """A run in front has brought the keyboard to the field, or has put something there that they correct."""
    secret = s.look().number('secure text field "Secret"')
    window = next(window for window in on_the_screen() if window.app == "Target")
    field = Spot(window.left + 195, window.top + window.high - 534)

    def they_type(types: Callable[[int], None], what: str) -> None:
        before = s.texts()
        types(KEY_X)
        s.expect(wait_for(lambda: s.texts() != before, 2), what, s.texts())

    filled, end = step("fill", element=secret, text="s3cret"), press("End")
    for called, first, last, types, they_go_there in (
        ("an empty field", click(secret), [], type_by_hand, False), ("a filled one", filled, [], type_by_hand, True),
        ("a filled one, from another computer", filled, [], type_from_afar, False),
        ("one that the run goes on in", filled, [end], type_from_afar, False),
    ):
        s.target.forget()
        s.cover.forget()
        steps = [first, step("waitForTimeout", milliseconds=3000), *last]
        call = s.worker.begin("mac_run", {"window": s.window, "front": True, "steps": steps}, "ada")
        try:
            s.expect(wait_for(s.target.is_in_front, 5), f"the run is in front: {called}", s.target.rows())
            time.sleep(1.5)
            if they_go_there:
                click_by_hand(field)
            they_type(types, f"they type in {called}")
            s.went_well(s.worker.finish(call))
            s.expect(s.target.is_in_front(), f"they are still in {called} when the run is over", s.target.rows())
            they_type(types, f"and go on in {called}")
            s.expect(not s.cover.rows("input"), f"nothing for {called} goes to their other app", s.cover.rows())
        finally:
            put_up_cover(s.cover)


def whoever_takes_the_screen_back_keeps_it(s: Stage) -> None:
    """In the app that they were in before the run, which is still at work."""
    save = s.look().number('button "Save"')
    before, theirs = pointer(), Spot(77, 77)
    s.target.forget()
    s.cover.forget()
    steps = [step("waitForTimeout", milliseconds=6000), click(save)]
    call = s.worker.begin("mac_run", {"window": s.window, "front": True, "steps": steps}, "ada")
    s.expect(wait_for(lambda: not s.cover.is_in_front()), "the run is in front", s.cover.rows())
    time.sleep(1)
    type_by_hand(KEY_X)
    put_up_cover(s.cover)
    put_pointer(theirs)
    ran = s.worker.finish(call)
    s.expect("no longer in front" in str(ran.failure), "the run stops", ran.words)
    s.expect(not s.target.names("pressed"), "and presses nothing", s.target.rows("pressed"))
    s.expect(pointer() == theirs, "their cursor stays", pointer())
    put_pointer(before)
    moves = [row["what"] for row in s.cover.rows("came to the front", "went to the back")]
    s.expect(moves == ["went to the back", "came to the front"], "and so does their app", moves)


def hover_over_all(s: Stage, name: str, window: int) -> list[str]:
    """Brings the pointer to all that a look at this window has, and gives why it did not come to some of it."""
    look = s.worker.look(window)
    numbers = [int(number) for number in re.findall(r"\[(\d+)\][^\n]* at \d+,\d+", look.words)]
    left, others, failures = numbers, list[str](), list[str]()
    until = time.monotonic() + PATIENCE_WITH_AN_APP
    while left and time.monotonic() < until:
        ran = s.worker.run(window, *(step("hover", element=number) for number in left[:40]), front=True)
        others += [said for said in ran.done if ", on " in said]
        left = left[len(ran.done):]
        # Chrome names a tab after the memory that it uses, too.
        if ran.failure is not None and "look at the window again" in ran.failure:
            s.worker.look(window)
        elif ran.failure is not None:
            # Safari puts a button in the place of the icon of a tab while the pointer is over it.
            if "no longer there" not in ran.failure:
                failures.append(ran.failure)
            left = left[1:]
    s.fact(f"{name}: elements, and those that nobody tried", [len(numbers), len(left)])
    s.fact(f"{name}: something else is told to be there", others)
    s.fact(f"{name}: the pointer does not come to", failures)
    return failures


@given_back
def the_pointer_comes_to_what_is_listed(s: Stage) -> None:
    failures = hover_over_all(s, "Target", s.window)
    s.expect(any('middle of button "Below"' in why for why in failures), "Below is under Above", failures)
    s.expect(not any(f'button "{name}"' in why for name in ("Save", "Spin", "Stamp") for why in failures),
             "the others are where they are", failures)
    for app, file in (("Calculator", None), ("System Settings", None), ("Finder", "/Applications"), ("Safari", None)):
        ran = s.worker.run(None, step("open", app=app, **({} if file is None else {"file": file})), step("waitForQuiet"))
        s.went_well(ran)
        if ran.failure is None:
            hover_over_all(s, app, ran.window)


@given_back
def what_is_beyond_the_screen_is_pressed_or_refused(s: Stage) -> None:
    ran = s.run(click(s.look().number('button "Edge…"')), step("waitForWindow"))
    s.went_well(ran)
    s.fact("where it is", s.target.rows("edge"))
    far = click(ran.number('button "Far"'))
    by_hand = s.worker.run(ran.window, far, front=True)
    came = s.target.names("pressed")
    s.expect(came == ([] if by_hand.failure else ["Far"]), "the answer says which", [came, by_hand.words])
    s.fact("by hand", by_hand.failure)
    s.target.forget()
    s.went_well(s.worker.run(ran.window, far))
    s.expect(s.target.names("pressed") == ["Far"], "the app presses it in the back", s.target.rows("pressed"))


def texts_and_shortcuts(s: Stage, *, front: bool) -> None:
    """Letters are what they are on every keyboard, and a shortcut goes by its letter."""
    look = s.look()
    s.went_well(s.run(click(look.number('text area "Notes"')), press("Meta+a"), write("aqz gks 1! 한"), press("Meta+e"),
                      front=front))
    s.expect(s.texts() == {"Notes": "aqz gks 1! 한"}, "in a text", s.target.rows("text"))
    s.expect(s.target.names("chosen") == ["Export…"], "in a shortcut", s.target.rows("chosen"))
    s.went_well(s.run(click(s.spot(100, 200)), write("gk1"), front=front))
    keys = [row["text"] for row in s.target.rows("key")]
    s.expect(keys == ["g", "k", "1"], "and key by key", keys)


@behind
def a_french_keyboard_changes_nothing(s: Stage) -> None:
    with keyboard(s, "French"):
        texts_and_shortcuts(s, front=False)


@behind
def a_korean_keyboard_changes_nothing(s: Stage) -> None:
    with keyboard(s, "Korean"):
        texts_and_shortcuts(s, front=False)


@given_back
def nor_does_it_in_front(s: Stage) -> None:
    with keyboard(s, "Korean"):
        texts_and_shortcuts(s, front=True)


@given_back
def a_run_that_is_called_off_lets_go(s: Stage) -> None:
    here, there = s.spot(100, 200), s.spot(200, 300)
    drags = [step("drag", **{"from": place(here), "to": place(there)}) for _ in range(40)]
    s.worker.begin("mac_run", {"window": s.window, "front": True, "steps": drags}, "ada")
    wait_for(lambda: len(s.target.rows("down")) >= 2)
    began = time.monotonic()
    s.worker.process.send_signal(signal.SIGTERM)
    code = s.worker.process.wait(timeout=10)
    seconds = time.monotonic() - began
    s.expect(seconds < PATIENCE_OF_MASC, "the worker ends before masc would make it", seconds)
    s.fact("the worker ends with", [code, round(seconds, 2)])
    time.sleep(0.5)
    downs, ups = len(s.target.rows("down")), len(s.target.rows("up"))
    s.expect(0 < downs == ups < len(drags), "no button stays down", (downs, ups))
    s.worker = s.worker.successor()


def whoever_is_in_the_app_of_a_run_that_is_called_off_types_on(s: Stage) -> None:
    """They are in another window of it. The run has the keyboard in its own one, or has brought up a third over theirs."""
    look = s.look()
    details = s.run(click(look.number('button "Edge…"')), click(look.number('button "Second…"')),
                    step("waitForWindow", title="Details"))
    s.went_well(details)
    pointed = pointer()

    def call_it_off() -> None:
        began = time.monotonic()
        s.worker.process.send_signal(signal.SIGTERM)
        s.worker.process.wait(timeout=10)
        seconds = time.monotonic() - began
        s.expect(seconds < PATIENCE_OF_MASC, "the worker ends before masc would make it", seconds)
        s.worker = s.worker.successor()

    try:
        they_come_to_it(s)
        for theirs, button in (("Details", "Save"), ("Edge", "Second…")):
            if theirs != "Details":
                s.went_well(s.worker.run(details.window, press("Meta+w")))
            they_go_to(s, theirs)
            steps = [click(look.number(f'button "{button}"')), step("waitForTimeout", milliseconds=20_000)]
            s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
            time.sleep(2)
            s.expect(wait_for(lambda: has_open(s, "Details"), 2), f"Details is open when a run has pressed {button}",
                     windows(s))
            s.fact(f"the windows when a run has pressed {button}", windows(s))
            call_it_off()
            they_are_in(s, theirs, f"after a run that has pressed {button}")
            look = s.look()
        they_go_to(s, "Edge")
        steps = [click(look.number('button "Save"')), step("waitForTimeout", milliseconds=20_000)]
        s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
        time.sleep(2)
        switch_by_hand()
        s.expect(wait_for(s.cover.is_in_front, 2), "they go to another app during a run", s.cover.rows())
        time.sleep(1)
        call_it_off()
        time.sleep(0.5)
        over = s.cover.lies_under("Target")
        s.expect(not over, "nothing of the run lies over that one when it has been called off", over)
        switch_by_hand()
        time.sleep(SOON)
        they_are_in(s, "Edge", "as they come back when the run has been called off")
        s.expect(s.target.names("pressed") == ["Save"] * 2, "the runs have worked there", s.target.rows("pressed"))
    finally:
        put_up_cover(s.cover)
        put_pointer(pointed)


@behind
def a_worker_does_not_outlive_masc(s: Stage) -> None:
    """masc dies while it waits for a run. There is no one to answer any more, nor to tell of that."""
    s.worker.end()
    worker = s.worker.successor(errors=subprocess.PIPE)
    steps = [click(worker.look(s.window).number('button "Save"')), step("waitForTimeout", milliseconds=20_000)]
    call = worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
    s.expect(wait_for(lambda: "Save" in s.target.names("pressed")), "a run goes on", s.target.names("pressed"))
    waits = {"name": "lane_wait", "arguments": {"ticket": ticket_of(call.result)}}
    worker.tell({"id": 0, "method": "tools/call", "params": waits})
    for pipe in (worker.process.stdout, worker.process.stderr, worker.process.stdin):
        assert pipe
        pipe.close()
    ended = wait_for(lambda: worker.process.poll() is not None, PATIENCE_OF_MASC)
    s.expect(ended, "the worker ends, too", worker.process.poll())
    if not ended:
        worker.process.kill()
    s.worker = s.worker.successor()


# -- Several Keepers.


@behind
def keepers_take_turns_in_an_app(s: Stage) -> None:
    def steps(look: Answer, text: str) -> list[Row]:
        name = look.number('text field "Name"')
        return [step("fill", element=name, text=text), step("waitForTimeout", milliseconds=600),
                click(look.number('button "Save"'))]

    looks = {keeper: s.worker.call("mac_look", {"window": s.window}, keeper) for keeper in ("ada", "bob")}
    began = [s.worker.begin("mac_run", {"window": s.window, "steps": steps(look, keeper)}, keeper)
             for keeper, look in looks.items()]
    for call in began:
        s.went_well(s.worker.finish(call))
    came = [row.get("holds") or row["name"] for row in s.target.rows("text", "pressed")]
    order = [name for name, _ in itertools.groupby(came)]
    s.expect(order in (["ada", "Save", "bob", "Save"], ["bob", "Save", "ada", "Save"]), "one after the other", order)


# -- Apps that others made.


@behind
def text_edit_saves_a_file(s: Stage) -> None:
    file = s.worker.out / f"{s.report.scenario} - bread.txt"
    file.write_text("Rye\n")
    # Otherwise TextEdit guesses, and asks when it saves a letter that its guess does not have.
    subprocess.run(["xattr", "-w", "com.apple.TextEncoding", "utf-8;134217984", file], check=True)
    ran = s.worker.run(None, step("open", app="TextEdit", file=str(file)), step("waitForQuiet"))
    s.went_well(ran)
    area = ran.number("text area")
    ran = s.worker.run(ran.window, click(area), press("Meta+ArrowDown"), write(MIXED), press("Meta+s"))
    s.went_well(ran)
    s.expect(wait_for(lambda: file.read_text() == f"Rye\n{MIXED}", 3), "the shortcut saves it", file.read_text())
    s.went_well(s.worker.run(ran.window, write(" and oats"), choose("File", "Save")))
    s.expect(wait_for(lambda: file.read_text() == f"Rye\n{MIXED} and oats", 3), "so does the menu", file.read_text())


def save_with_a_panel(s: Stage, name: str, *, front: bool) -> None:
    """A program of macOS draws what is in the panel, and TextEdit has it as a sheet. When all of it opens under another
    window, that program leaves Save off now and then, for as long as the panel does not show."""
    file, saved = s.worker.out / f"{name}.txt", Path.home() / "Documents" / f"{name}, saved.pdf"
    file.write_text("Rye\n")
    left = 4
    while True:
        ran = s.worker.run(None, step("open", app="TextEdit", file=str(file)), choose("File", "Export as PDF…"),
                           step("waitForWindow"), front=front)
        s.went_well(ran)
        ended = s.worker.run(ran.window, step("fill", element=ran.number('text field "Save As:"'), text=saved.stem),
                             click(ran.number('button "Save"')), front=front)
        left -= 1
        if left == 0 or ended.failure is None or "set front to true" not in ended.failure:
            break
        s.fact("Save is off in a panel that does not show", ended.failure)
        s.went_well(s.worker.run(ran.window, click(ran.number('button "Cancel"')), front=front))
    s.went_well(ended)
    s.expect(wait_for(saved.exists, 5), "the panel saves the file", os.listdir(saved.parent))


@behind
def a_panel_saves_a_file(s: Stage) -> None:
    save_with_a_panel(s, "Slow bread", front=False)


@given_back
def a_panel_saves_a_file_in_front(s: Stage) -> None:
    """In another space it has its button off as long as it does not show."""
    save_with_a_panel(s, "Rye bread", front=True)


@behind
def files_of_one_name_are_told_apart(s: Stage) -> None:
    def opened(file: Path) -> Answer:
        ran = s.worker.run(None, step("open", app="TextEdit", file=str(file)))
        s.went_well(ran)
        return ran

    files = [s.worker.out / folder / "same.txt" for folder in ("rye", "oat")]
    for file in files:
        file.parent.mkdir()
        file.write_text(f"{file.parent.name}\n")
    rye, oat = map(opened, files)
    s.expect('= "rye' in rye.words and '= "oat' in oat.words, "each comes with its own text", [rye.words, oat.words])
    s.expect(rye.window != oat.window and opened(files[0]).window == rye.window, "and again when it is open already")
    s.fact("what TextEdit does not say", [rye.doubts, oat.doubts])


@behind
def a_calculator_calculates(s: Stage) -> None:
    ran = s.worker.run(None, step("open", app="Calculator"), step("waitForQuiet"))
    s.went_well(ran)
    s.fact("what it lists", ran.words)
    keys = [press(key) for key in ("Escape", "7", "*", "6", "Enter")]
    s.went_well(s.worker.run(ran.window, *keys, step("waitForText", text="42")))


@behind
def apps_of_macos_are_seen(s: Stage) -> None:
    for app, file in (("System Settings", None), ("Finder", "/Applications"), ("Safari", None)):
        more = {} if file is None else {"file": file}
        ran = s.worker.run(None, step("open", app=app, **more), step("waitForQuiet"))
        s.went_well(ran)
        s.fact(app, [ran.doubts, round(ran.seconds, 2), ran.words])
        if ran.failure is None:
            look = s.worker.look(ran.window)
            s.fact(f"{app}, a look", [round(look.seconds, 2), look.words.count("\n"), len(look.pictures)])


@behind
def a_folder_has_all_of_its_files_for_the_next_step(s: Stage) -> None:
    """A run opens it and chooses them all at once. Without a wait for the new window Finder chose none now and then."""
    folder = s.worker.out / "seeds"
    folder.mkdir()
    names = {f"{number:03d}.txt" for number in range(400)}
    for name in names:
        (folder / name).touch()
    s.went_well(s.worker.run(None, step("open", app="Finder", file=str(folder)), press("Meta+a"), press("Meta+c")))
    copied = set(subprocess.run(["pbpaste"], capture_output=True, text=True, check=True).stdout.split())
    s.expect(copied == names, "all of them are chosen", [len(copied), sorted(copied)[:3]])


@behind
def a_file_is_chosen_by_its_name(s: Stage) -> None:
    """The name of a file looks like a field. A press on it chooses the file, and the next key is for the list."""
    folder = s.worker.out / "breads"
    folder.mkdir()
    for bread in ("oat", "rye"):
        (folder / f"{bread}.txt").write_text(bread)
    ran = s.worker.run(None, step("open", app="Finder", file=str(folder)), step("waitForQuiet"))
    s.went_well(ran)
    for bread, view, column in (("oat", "as List", 240), ("rye", "as Columns", None)):
        s.went_well(s.worker.run(ran.window, choose("View", view), step("waitForQuiet")))
        look = s.worker.look(ran.window)
        s.fact(view, look.words)
        at = look.place(f"{bread}.txt")
        chosen = s.worker.run(ran.window, click(Spot(column or at.x, at.y)), press("Meta+d"))
        s.went_well(chosen)
        s.fact(f"{view}, what a click says", chosen.words)
        s.expect(wait_for((folder / f"{bread} copy.txt").exists, 5), f"{view}: the file is copied", os.listdir(folder))
    s.expect({"oat.txt", "rye.txt"} <= set(os.listdir(folder)), "every file has its name", os.listdir(folder))


# -- Web pages in an app.


class Way(NamedTuple):
    what: str
    steps: list[Row]
    told: str
    """What the page says afterwards of the last thing that has reached it: a pattern."""
    is_refused: bool = False
    """The page does not say so then."""
    is_hidden: bool = False
    """The answer says that the field hides it."""


def shown(lines: list[str]) -> str:
    """A pattern for them as the page tells of them, with a slash for a line break and maybe one space for two."""
    return " */ *".join(lines)


def text_ways(look: Answer) -> list[Way]:
    message, draft = look.named("Message"), look.named("Draft")
    everything = press("Meta+a")
    others = LINES[::-1]
    return [
        Way("types many lines", [click(draft), write("\n".join(LINES))], f"text Draft {shown(LINES)}"),
        Way("fills a field", [step("fill", element=message, text=MIXED)], f"text Message {re.escape(MIXED)}"),
        Way("fills a rich text", [step("fill", element=draft, text=MIXED)], f"text Draft {re.escape(MIXED)}"),
        Way("fills it again, with many lines", [step("fill", element=draft, text="\n".join(LINES))],
            f"text Draft {shown(LINES)}"),
        Way("types over a field", [click(message), everything, write("Oat 귀리")], "text Message Oat 귀리"),
        Way("types over a rich text", [click(draft), everything, write("\n".join(others))], f"text Draft {shown(others)}"),
        Way("empties a rich text", [step("fill", element=draft, text="")], "text Draft[ /]*"),
        Way("empties a field", [step("fill", element=message, text="")], "text Message ?"),
    ]


def password_ways(look: Answer, *, front: bool) -> list[Way]:
    """A field shows as many dots for each of these as its hint has letters, and two for the picture of rice."""
    secret = look.named("Secret")
    ways = [
        Way("fills a password", [step("fill", element=secret, text="s3cret")], "text Secret s3cret", is_hidden=True),
        Way("fills another one", [step("fill", element=secret, text="f1lled")], "text Secret f1lled", is_hidden=True),
        Way("types over it", [click(secret), press("Meta+a"), write("h1🌾en")], "text Secret h1🌾en", is_hidden=True),
    ]
    # In front an empty one can be for somebody to fill in, so their app would not come back.
    return ways if front else [*ways, Way("empties it", [step("fill", element=secret, text="")], "text Secret ?",
                                          is_hidden=True)]


def pointer_ways(s: Stage, name: str, look: Answer, *, rests: bool) -> list[Way]:
    # Some systems of GitHub leave the page out of a picture of Safari. The mark is as far from the first field in all.
    drawn = middle_of(look.pictures[0], RED) if look.pictures else None
    s.fact(f"{name}: the picture shows the page", drawn)
    field = look.place("Message")
    mark = drawn or Spot(field.x + 256, field.y + 62)
    ways = [
        Way("presses a button by its number", [click(look.number('button "Send"'))], "pressed Send"),
        Way("leaves alone what lies over another button", [click(look.number('button "Below"'), count=2)], "pressed .*",
            is_refused=True),
        Way("clicks a canvas", [click(mark)], r"mouseup 5\d 7\d 1"),
        Way("double clicks a canvas", [click(mark, count=2)], r"dblclick 5\d 7\d 2"),
        Way("turns the wheel down", [step("scroll", **place(mark), down=300)], "scrolled 300", is_refused=rests),
    ]
    # Nothing is left of a wheel that was refused, so the page goes on from its top when it shows again.
    return ways if rests else [*ways, Way("turns the wheel up", [step("scroll", **place(mark), down=-300)], "scrolled 0")]


def use_a_page(s: Stage, name: str, window: int, ways: list[Way], *, front: bool = False) -> None:
    for way in ways:
        times_left = len(s.cover.rows("went to the back"))
        ran = s.worker.run(window, *way.steps, front=front)
        said = re.search(r'"last: ([^"]*)"', ran.words)
        last = said[1] if said else ran.words[-500:]
        is_told = re.fullmatch(way.told, last) is not None
        # The answer names the field that has the keyboard, if the app does.
        typed = re.findall(r"typed \d+ letters[^\n]*", ran.words)
        is_known = bool(ran.doubts) == way.is_hidden and all(" into " in where for where in typed)
        is_done = ran.failure is None and is_known and is_told
        s.expect(ran.failure is not None and not is_told if way.is_refused else is_done, f"{name}: {way.what}",
                 [ran.failure, ran.doubts, last, *typed])
        if not front:
            s.expect(len(s.cover.rows("went to the back")) == times_left, f"{name}: their app stays in front",
                     s.cover.rows())
        elif way.is_hidden:
            s.expect(s.cover.is_in_front(), f"{name}: the app that was in front is there again", s.cover.rows())


def rests(s: Stage, name: str, window: int) -> bool:
    """Whether a page of Chromium does. It says so itself, and the worker has to say that its picture can be old."""
    time.sleep(2)  # The page waits for a second before it does.
    says_so = "The page rests" in s.worker.look(window).words
    picture = s.worker.run(window, step("screenshot"))
    s.expect(bool(picture.doubts) or not says_so, f"{name}: a page at rest is known to be", [says_so, picture.doubts])
    return says_so


def use_a_page_in_every_way(s: Stage, name: str, window: int, *, of_chromium: bool) -> list[bool]:
    """Whether the page was at rest each time. Only a page that is does not scroll."""
    look = s.worker.look(window)
    s.expect(look.tells('button "Send"'), f"{name}: the first look has what is in the page", look.words)
    s.expect('"Secret" = ' not in look.words, f"{name}: a hint is not told as a password", look.words)
    at_rest = list[bool]()
    # The app that was in front comes back over the window, so the page can be at rest the second time, too.
    for where in ("in the back", "in front", "behind the other app") if of_chromium else ("in the back", "in front"):
        called, front = f"{name}, {where}", where == "in front"
        at_rest.append(of_chromium and not front and rests(s, called, window))
        ways = [*password_ways(look, front=front), *text_ways(look),
                *pointer_ways(s, called, look, rests=at_rest[-1])]
        use_a_page(s, called, window, ways, front=front)
    s.fact(f"{name}: the page was at rest", at_rest)
    with keyboard(s, "Korean"):
        for front in (False, True):
            called = f"{name} with a Korean keyboard, {'in front' if front else 'in the back'}"
            use_a_page(s, called, window, password_ways(look, front=front) + text_ways(look), front=front)
    return at_rest


@contextlib.contextmanager
def electron(s: Stage) -> Generator[Diary]:
    """An app with the page, in a window that it has just shown."""
    diary = Diary(s.worker.out / f"{s.report.scenario} - electron.jsonl")
    env = {**os.environ, "DIARY": str(diary.path)}
    app = subprocess.Popen(["npx", "--yes", ELECTRON, str(HERE / "electron")], env=env, start_new_session=True)
    try:
        s.expect(wait_for(lambda: bool(diary.rows("shown")), 180), "it starts")
        yield diary
        s.fact("what has reached it", diary.rows())
    finally:
        os.killpg(app.pid, signal.SIGTERM)


def shown_over_the_app_in_front(s: Stage) -> Answer:
    """What a look at the window with the page has. The app is asked for its page while it shows."""
    look = s.worker.call("mac_look", {"app": "Electron"})
    put_up_cover(s.cover)
    s.went_well(s.worker.run(look.window, click(look.number('button "Show"'))))
    return look


def a_run_goes_on_where_a_field_does_not_show_its_text(s: Stage) -> None:
    """It hides a password. A terminal shows its command somewhere else, and the Keeper looks at it before the Enter."""
    with electron(s) as diary:
        look = shown_over_the_app_in_front(s)
        secret, send = look.number('secure text field "Secret"'), click(look.number('button "Send"'))
        for password in ("s3cret", "h1dden"):
            s.went_well(s.worker.run(look.window, step("fill", element=secret, text=password), send))
        rows = [row for row in diary.rows("text", "pressed") if row["name"] in ("Secret", "Send")]
        s.expect([row.get("holds", "Send") for row in rows] == ["s3cret", "Send", "", "h1dden", "Send"],
                 "the page has each password before the button is pressed, and is empty between the two", rows)
        s.went_well(s.worker.run(look.window, click(secret), press("Meta+a"), write("kept 1"), send))
        rows = [row for row in diary.rows("text", "pressed") if row["name"] in ("Secret", "Send")]
        s.expect([row.get("holds", "Send") for row in rows[-2:]] == ["kept 1", "Send"],
                 "and the one that is typed over the last of them", rows[-8:])
        command = click(look.number('text area "Shell"')), write("ls -l"), press("Enter")
        unsure = s.worker.run(look.window, *command)
        s.expect(unsure.failure is not None and not diary.rows("command"), "no Enter goes to a field that stays empty",
                 [unsure.failure, diary.rows("key", "command")])
        s.went_well(s.worker.run(look.window, press("Enter")))
        s.expect([row["holds"] for row in diary.rows("command")] == ["ls -l"], "the next run sends the command, once",
                 diary.rows("key", "command"))
        deaf = s.worker.run(look.window, click(look.number('text field "Deaf"')), write("ls -l"), send)
        cut = s.worker.run(look.window, click(secret), press("Meta+a"), write("far too long"), send)
        s.expect(deaf.failure is not None and cut.failure is not None and diary.names("pressed").count("Send") == 3,
                 "nothing is sent from a field that stays empty, nor a password that is cut short",
                 [deaf.failure, cut.failure, diary.rows("text", "pressed")])
        put_up_cover(s.cover)
        s.expect(rests(s, "Electron", look.window), "the page rests")
        unseen = s.worker.run(look.window, *command)
        s.expect("nothing of this window shows" in (unseen.failure or ""), "the run says why it sees no command there",
                 unseen.failure)
        s.went_well(s.worker.run(look.window, press("Enter"), front=True))
        s.expect([row["holds"] for row in diary.rows("command")] == ["ls -l"] * 2, "it goes on in front",
                 diary.rows("key", "command"))


def an_electron_app_is_used(s: Stage) -> None:
    with electron(s):
        at_rest = use_a_page_in_every_way(s, "Electron", shown_over_the_app_in_front(s).window, of_chromium=True)
        s.expect(at_rest[-1], "the page rests under another app", at_rest)


@contextlib.contextmanager
def busy() -> Generator[None]:
    """Other programs take all that the Mac has."""
    others = [subprocess.Popen(["yes"], stdout=subprocess.DEVNULL) for _ in range(2 * (os.cpu_count() or 1))]
    try:
        yield
    finally:
        for other in others:
            other.kill()


def nothing_else_is_pressed_on_a_busy_mac(s: Stage) -> None:
    """There a page at rest goes on saying what it knew, and that was of another place."""
    with electron(s):
        window = shown_over_the_app_in_front(s).window
        s.expect(rests(s, "Electron", window), "the page rests")
        look = s.worker.look(window)
        steps = [click(look.place("Message")), click(look.number('button "Below"'), count=2)]
        for front in (False, True):
            with busy():
                tries = [s.worker.run(window, *steps, front=front) for _ in range(5)]
            s.expect(all(ran.failure is not None and 'button "Below"' in ran.failure for ran in tries),
                     f"Bar is not pressed for Below, with front {front}", [[ran.failure, ran.words[-200:]] for ran in tries])


def a_window_of_the_same_app_lies_over_the_page(s: Stage) -> None:
    with electron(s):
        look = shown_over_the_app_in_front(s)
        for size in ("as large", "larger"):
            s.went_well(s.worker.run(look.window, click(look.number('button "Cover"'))))
            s.fact(f"the page rests under one that is {size}", rests(s, f"under one that is {size}", look.window))
        use_a_page(s, "under a larger one", look.window, text_ways(look))


def a_page_that_is_covered_from_the_start_comes_in_front(s: Stage) -> None:
    with electron(s) as diary:
        put_up_cover(s.cover)
        s.expect(wait_for(lambda: bool(diary.rows("rests")), 5), "the page rests", diary.rows())
        look = s.worker.call("mac_look", {"app": "Electron"})
        s.fact("the first look has the page", look.tells('button "Send"'))
        s.fact("the first look", look.words)
        ran = s.worker.run(look.window, step("waitForText", text="last: started"), front=True)
        s.went_well(ran)
        s.fact("in front the page comes after", round(ran.seconds, 2))
        s.expect(wait_for(lambda: diary.rows("rests", "draws")[-1]["what"] == "rests", 5), "it rests again", diary.rows())
        look = s.worker.look(look.window)
        s.expect(look.tells('button "Send"'), "it is still told of", look.words)
        use_a_page(s, "covered again", look.window, text_ways(look))


def browsers_are_used(s: Stage) -> None:
    fields = {"Safari": "smart search field", "Google Chrome": "Address and search bar"}
    # Otherwise Chrome begins with questions to whoever has just got it, and macOS with one before it starts.
    begun = Path.home() / "Library/Application Support/Google/Chrome/First Run"
    begun.parent.mkdir(parents=True, exist_ok=True)
    begun.touch()
    chrome = "/Applications/Google Chrome.app"
    asked_for = subprocess.run(["xattr", "-p", "com.apple.quarantine", chrome], capture_output=True, text=True, check=False)
    s.fact("Chrome is asked for", asked_for.stdout)
    subprocess.run(["xattr", "-dr", "com.apple.quarantine", chrome], check=False)
    # At its first start it puts a tab with what is new over the one that it was asked for.
    s.went_well(s.worker.run(None, step("open", app="Google Chrome"), step("waitForQuiet")))
    # Chrome opens a window of almost the size of the screen. macOS does not take that for covered by one as large as the
    # screen, so its page goes on in the back.
    for app, field in fields.items():
        ran = s.worker.run(None, step("open", app=app, file=str(HERE / "electron" / "page.html")),
                           step("waitForWindow", title="Chat"),
                           step("waitForText", text="last: started", milliseconds=10_000))
        s.fact(app, [ran.doubts, round(ran.seconds, 2), ran.failure, ran.words[:600]])
        s.went_well(ran)
        if ran.failure is None:
            use_a_page_in_every_way(s, app, ran.window, of_chromium=app == "Google Chrome")
            look = s.worker.look(ran.window)
            # Somebody has left the keyboard there, so the page is without it.
            for way in (password_ways(look, front=False)[0], text_ways(look)[1]):
                s.went_well(s.worker.run(ran.window, click(look.number(f'text field "{field}"'))))
                use_a_page(s, f"{app}, with the keyboard in the address", ran.window, [way])
            failures = hover_over_all(s, app, ran.window)
            s.expect(all('middle of button "Below"' in why for why in failures),
                     f"{app}: nothing but Below is out of reach", failures)
            address = s.worker.look(ran.window).number(f'text field "{field}"')
            typed = s.worker.run(ran.window, click(address), write("rye"), front=True)
            s.expect(typed.failure is None and re.search(rf'text field "{field}"[^\n]* = "rye', typed.words) is not None,
                     f"{app}: an address is typed in by hand", typed.words)
        if ran.failure is None and app == "Google Chrome":
            # A group without a name lies over its tabs.
            s.went_well(s.worker.run(ran.window, press("Meta+t"), step("waitForQuiet"), front=True))
            back = s.worker.run(ran.window, click(s.worker.look(ran.window).number('tab button "Chat')), front=True)
            s.expect(f'window {ran.window} "Chat"' in back.words, f"{app}: a tab comes up when it is pressed", back.words)


def the_tool_bar_of_safari_comes_on(s: Stage, window: int) -> None:
    """macOS has it in a window of its own. In another space it is off until Safari takes itself for the app in front."""
    look = s.worker.look(window)
    s.fact("its tool bar", [line for line in look.words.split("\n") if 'button "' in line and "disabled" in line])
    opened = s.worker.run(window, click(look.number('button "show sidebar"')), step("waitForText", text="hide sidebar"))
    s.went_well(opened)
    s.went_well(s.worker.run(window, click(opened.number('button "hide sidebar"')),
                             step("waitForText", text="show sidebar")))
    button = look.place("show sidebar")
    part = {"x": round(button.x) - 20, "y": round(button.y) - 20, "width": 40, "height": 40}
    close = s.worker.look(window, region=part)
    s.expect(not is_plain(close.pictures[0]), "a picture has the tool bar", close.pictures)


def use_a_page_from_another_space(s: Stage, name: str, window: int, *, of_chromium: bool) -> None:
    s.went_well(s.worker.run(window, click(s.worker.look(window).number("full screen button")), front=True))
    time.sleep(3)
    go_to_the_other_space(s)
    if not of_chromium:
        the_tool_bar_of_safari_comes_on(s, window)
    called, look = f"{name}, from another space", s.worker.look(window)
    s.expect(look.tells('button "Send"'), f"{called}: a look has what is in the page", look.words)
    at_rest = of_chromium and rests(s, called, window)
    s.fact(f"{called}: the page is at rest", at_rest)
    ways = password_ways(look, front=False) + text_ways(look) + pointer_ways(s, called, look, rests=at_rest)
    use_a_page(s, called, window, ways)


def pages_are_used_from_another_space(s: Stage) -> None:
    """There Chromium can have its page at rest, and Safari does not say what has the keyboard."""
    with electron(s):
        use_a_page_from_another_space(s, "Electron", shown_over_the_app_in_front(s).window, of_chromium=True)
    ran = s.worker.run(None, step("open", app="Safari", file=str(HERE / "electron" / "page.html")),
                       step("waitForWindow", title="Chat"),
                       step("waitForText", text="last: started", milliseconds=10_000))
    s.went_well(ran)
    use_a_page_from_another_space(s, "Safari", ran.window, of_chromium=False)


class Told:
    """What macOS and the apps say, asked from here and not by the worker."""

    def __init__(self) -> None:
        import ctypes

        self.c = ctypes
        self.g = g = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
        self.f = f = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        self.carbon = ctypes.CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
        self.carbon.IsSecureEventInputEnabled.restype = ctypes.c_ubyte
        ref, number = ctypes.c_void_p, ctypes.c_int32

        class Point(ctypes.Structure):
            _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

        class Range(ctypes.Structure):
            _fields_ = [("at", ctypes.c_long), ("length", ctypes.c_long)]

        self.Point, self.Range = Point, Range
        for name, gives, takes in (
            ("AXUIElementCreateApplication", ref, [ctypes.c_int]),
            ("AXUIElementCreateSystemWide", ref, []),
            ("AXUIElementCopyAttributeValue", number, [ref, ref, ref]),
            ("AXUIElementSetAttributeValue", number, [ref, ref, ref]),
            ("AXUIElementGetPid", number, [ref, ref]),
            ("AXValueGetValue", ctypes.c_ubyte, [ref, ctypes.c_uint32, ref]),
            ("CGEventSourceCreate", ref, [number]),
            ("CGEventSourceSecondsSinceLastEventType", ctypes.c_double, [number, ctypes.c_uint32]),
            ("CGEventCreateKeyboardEvent", ref, [ref, ctypes.c_uint16, ctypes.c_bool]),
            ("CGEventCreateMouseEvent", ref, [ref, ctypes.c_uint32, Point, ctypes.c_uint32]),
            ("CGEventPost", None, [ctypes.c_uint32, ref]),
            ("CGEventPostToPid", None, [ctypes.c_int, ref]),
            ("CGPostKeyboardEvent", number, [ctypes.c_uint16, ctypes.c_uint16, ctypes.c_uint32]),
        ):
            function = getattr(g, name)
            function.restype, function.argtypes = gives, takes
        for name, gives, takes in (
            ("CFStringCreateWithCString", ref, [ref, ctypes.c_char_p, ctypes.c_uint32]),
            ("CFStringGetLength", ctypes.c_long, [ref]),
            ("CFStringGetCString", ctypes.c_ubyte, [ref, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]),
            ("CFGetTypeID", ctypes.c_ulong, [ref]),
            ("CFStringGetTypeID", ctypes.c_ulong, []),
        ):
            function = getattr(f, name)
            function.restype, function.argtypes = gives, takes

    def name(self, text: str) -> object:
        return self.f.CFStringCreateWithCString(None, text.encode(), 0x08000100)

    def read(self, element: object, attribute: str) -> object:
        value = self.c.c_void_p()
        status = self.g.AXUIElementCopyAttributeValue(element, self.name(attribute), self.c.byref(value))
        return value.value if status == 0 else None

    def text(self, value: object) -> str | None:
        if value is None or self.f.CFGetTypeID(value) != self.f.CFStringGetTypeID():
            return None
        room = self.c.create_string_buffer(400)
        self.f.CFStringGetCString(value, room, 400, 0x08000100)
        return room.value.decode()

    def pid_in_front(self) -> int:
        serial, pid = (self.c.c_uint32 * 2)(), self.c.c_int()
        self.g.GetFrontProcess(self.c.byref(serial))
        self.g.GetProcessPID(self.c.byref(serial), self.c.byref(pid))
        return pid.value

    def named(self, pid: int) -> str:
        told = subprocess.run(["ps", "-p", str(pid), "-o", "comm="], capture_output=True, text=True, check=False).stdout
        return told.strip().rsplit("/", 1)[-1] or "nobody"

    def in_front(self) -> str:
        return self.named(self.pid_in_front())

    def asked_everywhere(self) -> str:
        app, pid = self.read(self.g.AXUIElementCreateSystemWide(), "AXFocusedApplication"), self.c.c_int()
        if app is None:
            return "unsaid"
        self.g.AXUIElementGetPid(app, self.c.byref(pid))
        return self.named(pid.value)

    def hides(self) -> bool:
        return bool(self.carbon.IsSecureEventInputEnabled())

    def field(self) -> object:
        return self.read(self.g.AXUIElementCreateApplication(self.pid_in_front()), "AXFocusedUIElement")

    def selection(self) -> object:
        """Of the field with the keyboard: what it is, how much it holds, and which part of it is selected."""
        field = self.field()
        if field is None:
            return "no field"
        what, held = self.text(self.read(field, "AXSubrole")), self.text(self.read(field, "AXValue"))
        value, chosen = self.read(field, "AXSelectedTextRange"), self.Range()
        is_told = value is not None and self.g.AXValueGetValue(value, 4, self.c.byref(chosen))
        return (what, None if held is None else len(held), (chosen.at, chosen.length) if is_told else None)

    def ago(self) -> dict[str, object]:
        """In seconds: what the hardware did last, and what anything in the session did last. Keys go down, and the button."""
        since = self.g.CGEventSourceSecondsSinceLastEventType
        return {"hardware key": round(min(since(1, 10), 999), 2), "any key": round(min(since(0, 10), 999), 2),
                "hardware button": round(min(since(1, 1), 999), 2), "any button": round(min(since(0, 1), 999), 2)}



def each_worker(s: Stage) -> Generator[str]:
    """As it was, and then as it is. macOS gives the screen to one of them at a time."""
    for name, called in (("main", "before"), ("masc_addon_worker", "now")):
        s.worker.end()
        program = s.worker.program.with_name(f"{name}.exe")
        program.chmod(0o755)
        s.worker = Worker(program, s.worker.out, numbers=s.worker.answers)
        yield called


class Fronts:
    """Who has been in front, and since when."""

    def __init__(self) -> None:
        import threading

        self.told, self.moves = Told(), list[tuple[float, int]]()
        threading.Thread(target=self.watch, daemon=True).start()

    def watch(self) -> None:
        while True:
            pid = self.told.pid_in_front()
            if not self.moves or self.moves[-1][1] != pid:
                self.moves.append((time.time(), pid))
            time.sleep(0.005)

    def since(self, known: int, began: float) -> list[tuple[float, str]]:
        return [(round(at - began, 2), self.told.named(pid)) for at, pid in self.moves[known:]]


def what_a_field_in_a_frame_does(s: Stage) -> None:
    """It is filled in the back, with the keyboard in the page, in the address, or in this frame or the other one."""
    fronts = Fronts()
    ran = s.worker.run(None, step("open", app="Safari", file=str(HERE / "electron" / "frames.html")),
                       step("waitForWindow", title="Frames"),
                       step("waitForText", text="last: started", milliseconds=10_000))
    s.went_well(ran)
    window = ran.window
    s.fact("the page", s.worker.look(window).words)
    kinds = ("text", "secret", "rich", "pressed")
    names = ["Outside", *(f"{place} {kind}" for place in ("Near", "Far") for kind in kinds)]
    places = {"the page": "Outside", "the address": "smart search field", "near": "Near text", "far": "Far text"}
    totals = Counter[tuple[str, str]]()

    def uses(called: str, *steps: Row, front: bool = False) -> tuple[Answer, list[tuple[float, str]]]:
        known, began = len(fronts.moves), time.time()
        ran = s.worker.run(window, *steps, front=front)
        time.sleep(0.05)
        moves = fronts.since(known, began)
        last = re.search(r'"last: ([^"]*)"', ran.words)
        s.fact(called, [ran.failure, ran.doubts, round(ran.seconds, 2), moves, last[1] if last else None])
        if not s.cover.is_in_front():
            put_up_cover(s.cover)
        return ran, moves

    nth = 0
    for code in each_worker(s):
        look = s.worker.look(window)
        for called, there in places.items():
            for name in names:
                if name == there:
                    continue
                nth += 1
                gone = s.worker.run(window, click(look.named(there)))
                if gone.failure is not None:
                    s.fact(f"{code}: no keyboard in {called}", gone.failure)
                ran, moves = uses(f"{code}: {name}, from {called}", step("fill", element=look.named(name), text=f"rye{nth}"))
                totals[code, "fills"] += 1
                totals[code, "came up"] += bool(moves)
                totals[code, "failed"] += ran.failure is not None
                totals[code, "has the text"] += f"input, {name}, rye{nth}" in ran.words
        for name in names:
            nth += 1
            s.worker.run(window, click(look.named("smart search field")))
            uses(f"{code}, in front: {name}", step("fill", element=look.named(name), text=f"oat{nth}"), front=True)
    s.fact("in all", dict(totals))
    s.worker.run(window, press("Meta+w"))


def what_comes_after_a_password(s: Stage) -> None:
    """Somebody types it in the app that a run has brought up, and goes on to the next field."""
    import threading
    from typing import Any

    fronts = Fronts()
    for code in each_worker(s):
        secret = s.look().number('secure text field "Secret"')
        for seconds in (0.0, 0.7, 1.5, 2.3, 3.1, 3.9, 4.7, 5.5, 6.3, 7.1, 7.9):
            s.went_well(s.run(step("fill", element=secret, text="")))
            s.target.forget()
            s.cover.forget()
            known, began = len(fronts.moves), time.time()
            call = s.worker.begin("mac_run", {"window": s.window, "front": True, "steps": [click(secret)]}, "ada")
            ended = list[tuple[float, Answer]]()

            def end(call: Any = call, ended: list[tuple[float, Answer]] = ended) -> None:
                answer = s.worker.finish(call)
                ended.append((time.time(), answer))

            thread = threading.Thread(target=end)
            thread.start()
            s.expect(wait_for(s.target.is_in_front, 5), "the run is in front", s.target.rows())
            came = time.time()
            if seconds:
                while time.time() - came < seconds:
                    type_by_hand(KEY_X)
                    time.sleep(0.2)
                type_by_hand(48)
                for _ in range(20):
                    time.sleep(0.2)
                    type_by_hand(KEY_X)
            thread.join()
            time.sleep(0.5)
            leaked = len(s.cover.rows("input"))
            s.fact(f"{code}: on after {seconds} seconds" if seconds else f"{code}: nobody types",
                   {"keys in their other app": leaked, "the run took": round(ended[0][0] - began, 2),
                    "fronts": fronts.since(known, began), "texts": s.texts(), "why": ended[0][1].failure})
            put_up_cover(s.cover)


def who_goes_to_a_third_window(s: Stage) -> None:
    """Just before the run presses in the first one, which comes up by that on macOS 26."""
    look = s.look()
    ran = s.run(click(look.number('button "Edge…"')), click(look.number('button "Second…"')), step("waitForWindow", title="Details"))
    s.went_well(ran)
    there = s.spot(150, 200)
    pointed, ends = pointer(), Counter[tuple[str, str]]()
    try:
        hide("Cover")
        subprocess.run(["open", s.app], check=True)
        for code in each_worker(s):
            for nth in range(21 if a_press_brings_a_window_up() else 7):
                they_go_to(s, "Edge")
                steps = [step("waitForTimeout", milliseconds=1000), click(there), step("waitForTimeout", milliseconds=1500)]
                bar, seconds = bars(s)["Details"], 0.9 + (nth * 0.04)
                began = time.time()
                call = s.worker.begin("mac_run", {"window": s.window, "steps": steps}, "ada")
                time.sleep(max(0.0, began + seconds - time.time()))
                click_by_hand(bar)
                ran = s.worker.finish(call)
                time.sleep(0.3)
                top, before = windows(s)[0], keys(s)
                type_by_hand(KEY_X)
                wait_for(lambda before=before: keys(s) != before, 2)
                got = [name for name, count in (keys(s) - before).items() for _ in range(count)]
                name = re.search(r'"([^"]*)"', top)
                ends[code, str(name[1] if name else top)] += 1
                s.fact(f"{code}: they go there after {seconds:.2f} seconds", [name and name[1], got, ran.failure])
        s.fact("where they are", {" ".join(key): count for key, count in ends.items()})
    finally:
        put_up_cover(s.cover)
        put_pointer(pointed)


SCENARIOS: tuple[Scenario, ...] = (
    what_a_field_in_a_frame_does, what_comes_after_a_password, who_goes_to_a_third_window,
    a_window_tells_what_is_in_it, elements_are_pressed, what_lies_over_a_button_is_not_pressed_for_it,
    whoever_approves_a_run_reads_what_it_presses,
    texts_go_in_as_they_are, what_ignores_a_text_gets_keys_the_next_time,
    the_pointer_reaches_a_canvas, keys_reach_what_takes_no_text, a_list_scrolls_and_opens, the_menu_bar_is_chosen_from,
    what_has_no_target_finds_the_window, pop_up_menus_open, a_combo_box_is_filled_in_and_chosen_from,
    sheets_and_popovers_belong_to_their_window, a_run_goes_on_in_another_window,
    a_closed_window_is_gone_until_it_opens_again, tabs_of_a_window_take_turns, an_app_that_comes_up_by_itself_goes_back,
    another_app_that_a_step_brings_up_goes_back, an_alert_goes_back_while_somebody_types,
    an_app_goes_back_while_somebody_types, whoever_goes_to_another_app_stays_there, a_question_that_stops_the_app_is_answered,
    an_app_that_is_busy_is_waited_for, what_never_rests_is_named, what_never_rests_holds_a_run_up_once,
    a_window_in_the_dock, an_app_that_fills_the_screen_is_used_from_another_one,
    an_app_on_the_desktop_is_used_from_one_that_fills_the_screen, an_app_has_windows_in_two_spaces,
    what_a_run_brings_up_goes_below_the_window_of_somebody_there,
    what_a_run_brings_up_goes_below_a_sheet_of_somebody_there, whoever_comes_back_to_an_app_has_their_window_on_top,
    somebody_is_in_the_other_window_of_the_app,
    whoever_comes_to_an_app_types_where_they_look,
    no_window_comes_up_for_somebody_at_the_desktop,
    keys_by_hand_go_to_the_app_in_front, an_app_hears_when_nobody_uses_it_any_more, a_run_in_front_does_it_by_hand,
    a_run_in_front_keeps_the_screen, a_run_in_front_comes_back_from_an_app_that_it_has_started,
    a_password_in_front_does_not_keep_the_screen, nor_does_one_in_the_back,
    nobody_is_taken_from_a_password_that_they_type,
    whoever_is_asked_for_their_password_again_stays_there, whoever_answers_macos_writes_into_no_other_app,
    whoever_types_their_password_stays_there,
    whoever_takes_the_screen_back_keeps_it, the_pointer_comes_to_what_is_listed,
    what_is_beyond_the_screen_is_pressed_or_refused, a_french_keyboard_changes_nothing,
    a_korean_keyboard_changes_nothing, nor_does_it_in_front, keepers_take_turns_in_an_app,
    a_run_that_is_called_off_lets_go, whoever_is_in_the_app_of_a_run_that_is_called_off_types_on,
    a_worker_does_not_outlive_masc, text_edit_saves_a_file, a_panel_saves_a_file, files_of_one_name_are_told_apart,
    a_calculator_calculates, apps_of_macos_are_seen, a_folder_has_all_of_its_files_for_the_next_step,
    a_file_is_chosen_by_its_name, a_run_goes_on_where_a_field_does_not_show_its_text, an_electron_app_is_used,
    nothing_else_is_pressed_on_a_busy_mac,
    a_window_of_the_same_app_lies_over_the_page, a_page_that_is_covered_from_the_start_comes_in_front,
    browsers_are_used, pages_are_used_from_another_space,
)


def play(stage: Stage, scenario: Scenario) -> None:
    """Once more when macOS has asked something in the meantime. Its alert takes the front, and what lies under it gets
    no click."""
    failed = stage.report.failed
    for may_begin_anew in (True, False):
        before = len(failed)
        if not stage.cover.is_in_front():
            put_up_cover(stage.cover)
        try:
            stage.begin()
            scenario(stage)
        except Exception:  # noqa: BLE001  The next scenario begins anew.
            stage.expect(False, "it comes to its end", traceback.format_exc())
        if len(failed) == before:
            return
        stage.tell_all()
        if not (may_begin_anew and stage.put_away_alerts()):
            return
        print("== the same without the question of macOS", flush=True)
        del failed[before:]


def main() -> None:
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("--worker", type=Path, required=True, help="masc-addon-worker")
    options.add_argument("--out", type=Path, required=True)
    options.add_argument("only", nargs="*", help="names of scenarios")
    given = options.parse_args()
    out: Path = given.out.resolve()
    apps, answers = out / "apps", out / "answers"
    build_apps(apps)
    answers.mkdir()
    report = Report(out)
    cover = Diary(apps / "Cover.jsonl")
    worker = Worker(given.worker.resolve(), answers, numbers=itertools.count(1))
    stage = Stage(worker, report, Diary(apps / "Target.jsonl"), cover)
    print(json.dumps(worker.tool("lane_observe", {"binding": {"sources": []}, "sources": []}), ensure_ascii=False))
    put_up_cover(cover)
    put_pointer(Spot(300, 300))
    for scenario in SCENARIOS:
        if given.only and scenario.__name__ not in given.only:
            continue
        report.scenario = scenario.__name__.replace("_", " ")
        print(f"== {report.scenario}", flush=True)
        play(stage, scenario)
        if stage.target.path.exists():
            shutil.copy(stage.target.path, answers / f"{scenario.__name__}.jsonl")
    stage.worker.end()
    report.write()
    print(f"\n{len(report.failed)} were not as expected" + "".join(f"\n  {what}" for what in report.failed))
    sys.exit(1 if report.failed else 0)


if __name__ == "__main__":
    main()
