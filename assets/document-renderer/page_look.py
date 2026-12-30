"""A published page as its reader meets it: one screen after another.

One tall picture would show a page nobody sees. A layer that follows the
scroll, a bar that stays at the top and a scene that fills the screen each
take their place from where the reader has scrolled to.
"""

import math
from dataclasses import dataclass

import page_browser
import page_export

SCREENS = {
    "phone": page_browser.Screen(width=390, height=844, scale=2, mobile=True, motion=True),
    "laptop": page_browser.Screen(width=1280, height=800, scale=1, mobile=False, motion=True),
}
# One answer holds this many pictures; the reader asks for the next ones.
PICTURES_IN_ONE_LOOK = 4

# What a wheel in the middle of the screen moves: the page, or the box around
# that point when the page itself has nothing more to show. A phone zooms out
# until a wide page fits, so only innerHeight says how much of it is on screen.
SCROLLER = """(() => {
  const page = document.scrollingElement ?? document.documentElement
  if (page.scrollHeight > innerHeight) return page
  let box = document.elementFromPoint(innerWidth / 2, innerHeight / 2)
  for (; box !== null && box !== page; box = box.parentElement) {
    const flow = getComputedStyle(box).overflowY
    if ((flow === 'auto' || flow === 'scroll') && box.scrollHeight > box.clientHeight) return box
  }
  return page
})()"""

# The box is chosen once, at the top: another one may stand in the middle of a
# screen further down.
MEASURE = """(() => {
  const box = globalThis.boxOfTheLook = %s
  const page = document.scrollingElement ?? document.documentElement
  return [box.scrollHeight, box === page ? innerHeight : box.clientHeight, page.scrollWidth - %d]
})()"""

GO_TO = """(() => {
  globalThis.boxOfTheLook.scrollTo({ top: %d, behavior: 'instant' })
})()"""

# An entrance is over when the reader looks. One that repeats has no end.
END_ENTRANCES = """(() => {
  for (const change of document.getAnimations()) {
    if (!(change.timeline instanceof DocumentTimeline)) continue
    if (change.effect.getComputedTiming().endTime !== Infinity) change.finish()
  }
})()"""


@dataclass(frozen=True, slots=True)
class Look:
    # Each with its number. Empty when the page ends before the first one asked.
    pictures: tuple[tuple[int, bytes], ...]
    # How many screens the whole page takes.
    screens: int
    # How far the page reaches past the right edge, in CSS pixels.
    wider_by: int


def look(files: dict[str, str], workdir: str, screen: page_browser.Screen, first: int) -> Look:
    with page_export.open_page(files, workdir, screen) as browser:
        page_export.finish_loading(browser)
        match browser.run(MEASURE % (SCROLLER, screen.width)):
            case [int(height), int(shown), int(wider_by)] if shown > 0:
                screens = max(1, math.ceil(height / shown))
            case _:
                raise page_browser.PageError("the page could not be measured")
        pictures: list[tuple[int, bytes]] = []
        for number in range(first, min(screens, first + PICTURES_IN_ONE_LOOK - 1) + 1):
            browser.run(GO_TO % ((number - 1) * shown))
            browser.run(END_ENTRANCES)
            pictures.append((number, browser.screen_picture()))
    return Look(tuple(pictures), screens, max(0, wider_by))
