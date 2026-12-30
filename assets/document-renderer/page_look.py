"""A published page as its reader meets it: one screen after another.

One tall picture would show a page nobody sees. A layer that follows the
scroll, a bar that stays at the top and a scene that fills the screen each
take their place from where the reader has scrolled to.
"""

from dataclasses import dataclass

import page_browser
import page_export

SCREENS = {
    "phone": page_browser.Screen(width=390, height=844, scale=2, mobile=True, motion=True),
    "laptop": page_browser.Screen(width=1280, height=800, scale=1, mobile=False, motion=True),
}
# One answer holds this many pictures; the reader asks for the next ones.
PICTURES_IN_ONE_LOOK = 4

# The way of a reader: down the page, and through slides laid side by side where
# they stand in the middle of the screen. Down moves the page, or the box that
# holds everything when the page itself has nothing more to show. Slides are what
# the author made to turn one by one (scroll-snap-type), so a wide table is none.
# A phone zooms out until a wide page fits, so only innerHeight says how much of
# it is on screen. The way is laid once, so a number always means one screen.
LAY_THE_WAY = """(() => {
  const page = document.scrollingElement ?? document.documentElement
  const moves = (box, side, edge, length) => {
    box.scrollTo({ [side]: length, behavior: 'instant' })
    const moved = box[edge] > 0
    box.scrollTo({ [side]: 0, behavior: 'instant' })
    return moved
  }
  // A box lies under what it holds, so the last one holds the others.
  const outermost = kind =>
    document.elementsFromPoint(innerWidth / 2, innerHeight / 2).filter(box => kind(box, getComputedStyle(box))).at(-1)
  const goesDown = (box, { overflowY }) =>
    (overflowY === 'auto' || overflowY === 'scroll') && moves(box, 'top', 'scrollTop', box.scrollHeight)
  const turns = (box, { scrollSnapType }) =>
    ['x', 'inline', 'both'].includes(scrollSnapType.split(' ')[0]) && moves(box, 'left', 'scrollLeft', box.scrollWidth)

  const down = page.scrollHeight > innerHeight ? page : outermost(goesDown) ?? page
  const shown = down === page ? innerHeight : down.clientHeight
  const slides = new Set()
  const stops = []
  for (let top = 0; top === 0 || top < down.scrollHeight; top += shown) {
    down.scrollTo({ top, behavior: 'instant' })
    stops.push({ top, turned: null, left: 0 })
    const turned = outermost(turns)
    if (turned === undefined || slides.has(turned)) continue
    slides.add(turned)
    let last = 0
    for (let left = turned.clientWidth; left < turned.scrollWidth; left += turned.clientWidth) {
      turned.scrollTo({ left, behavior: 'instant' })
      // The end, or the slide that it snapped back to, was already seen.
      if (turned.scrollLeft === last) continue
      last = turned.scrollLeft
      stops.push({ top, turned, left: last })
    }
    turned.scrollTo({ left: 0, behavior: 'instant' })
  }
  globalThis.wayOfTheLook = { down, slides, stops }
  return [stops.length, slides.has(page) ? 0 : page.scrollWidth - %d]
})()"""

GO_TO = """(() => {
  const { down, slides, stops } = globalThis.wayOfTheLook
  const { top, turned, left } = stops[%d]
  for (const box of slides) box.scrollTo({ left: box === turned ? left : 0, behavior: 'instant' })
  down.scrollTo({ top, behavior: 'instant' })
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
        match browser.run(LAY_THE_WAY % screen.width):
            case [int(screens), int(wider_by)]:
                pass
            case _:
                raise page_browser.PageError("the page could not be measured")
        pictures: list[tuple[int, bytes]] = []
        for number in range(first, min(screens, first + PICTURES_IN_ONE_LOOK - 1) + 1):
            browser.run(GO_TO % (number - 1))
            browser.run(END_ENTRANCES)
            pictures.append((number, browser.screen_picture()))
    return Look(tuple(pictures), screens, max(0, wider_by))
