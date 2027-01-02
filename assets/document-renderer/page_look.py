"""A published page as its reader meets it: one screen after another.

One tall picture would show a page nobody sees. A layer that follows the
scroll, a bar that stays at the top and a scene that fills the screen each
take their place from where the reader has scrolled to.
"""

from dataclasses import dataclass

import page_browser
import page_export
import page_letters

SCREENS = {
    "phone": page_browser.Screen(width=390, height=844, scale=2, mobile=True, motion=True),
    "laptop": page_browser.Screen(width=1280, height=800, scale=1, mobile=False, motion=True),
    "desktop": page_browser.Screen(width=1920, height=1080, scale=1, mobile=False, motion=True),
}
# One answer holds this many pictures; the reader asks for the next ones.
PICTURES_IN_ONE_LOOK = 4

# The way of a reader: down the page, and through slides laid side by side once
# the first one was seen. Slides are what the author made to turn one by one
# (scroll-snap-type), so a wide table is none. Slides inside a slide stay at
# their first one. The way is laid once, so a number always means one screen.
LAY_THE_WAY = """(() => {
  const page = document.scrollingElement ?? document.documentElement
  const everything = [...document.querySelectorAll('*')]
  // A phone zooms out until a wide page fits, so only innerHeight and innerWidth
  // say how much of the page is on screen.
  const AXES = {
    top: { edge: 'scrollTop', size: 'height', snaps: ['y', 'block', 'both'], align: aligns => aligns[0],
      shown: box => box === page ? innerHeight : box.clientHeight, length: box => box.scrollHeight, border: box => box.clientTop },
    left: { edge: 'scrollLeft', size: 'width', snaps: ['x', 'inline', 'both'], align: aligns => aligns.at(-1),
      shown: box => box === page ? innerWidth : box.clientWidth, length: box => box.scrollWidth, border: box => box.clientLeft },
  }
  const SHARE = { start: 0, center: 0.5, end: 1 }
  const snaps = (box, side) => AXES[side].snaps.includes(getComputedStyle(box).scrollSnapType.split(' ')[0])
  // Where the element begins in what the box scrolls.
  const place = (element, box, side) => element.getBoundingClientRect()[side] + box[AXES[side].edge]
    - (box === page ? 0 : box.getBoundingClientRect()[side] + AXES[side].border(box))

  // Every place where the box comes to rest on the way from its start to its end,
  // with nothing left out between two of them. The browser says where that is.
  const walk = (box, side) => {
    const { edge, size, align } = AXES[side]
    const shown = AXES[side].shown(box), length = AXES[side].length(box)
    const go = to => { box.scrollTo({ [side]: to, behavior: 'instant' }); return box[edge] }
    const start = go(0)
    // A page written from right to left counts down from 0.
    const onward = go(length) - start >= 1 ? 1 : -1
    const end = go(onward * length)
    const rests = [end]
    if (snaps(box, side)) for (const slide of everything) {
      const share = SHARE[align(getComputedStyle(slide).scrollSnapAlign.split(' '))]
      if (share === undefined || slide === box || !box.contains(slide)) continue
      rests.push(go(place(slide, box, side) - (shown - slide.getBoundingClientRect()[size]) * share))
    }
    const way = [start]
    for (let at = start; onward * (end - at) >= 1; way.push(at)) {
      const ahead = rests.map(rest => onward * (rest - at)).filter(far => far >= 1)
      const near = ahead.filter(far => far <= shown)
      if (near.length > 0) { at += onward * Math.max(...near); continue }
      // In a slide larger than the box the reader stops anywhere.
      const next = Math.min(...ahead), free = onward * (go(at + onward * shown) - at)
      at += onward * (free >= 1 && free < next ? free : next)
    }
    go(start)
    return way
  }

  // A box lies under what it holds, so the last one holds the others.
  const goesDown = box => ['auto', 'scroll'].includes(getComputedStyle(box).overflowY) && walk(box, 'top').length > 1
  const down = page.scrollHeight > innerHeight ? page
    : document.elementsFromPoint(innerWidth / 2, innerHeight / 2).filter(goesDown).at(-1) ?? page
  const shown = AXES.top.shown(down)
  const tops = walk(down, 'top')

  // Hidden, or scrolled out of a box that the reader is not led through.
  const inSight = box => {
    const { top, bottom, left, right } = box.getBoundingClientRect()
    const x = (Math.max(left, 0) + Math.min(right, innerWidth)) / 2, y = (Math.max(top, 0) + Math.min(bottom, innerHeight)) / 2
    return document.elementsFromPoint(x, y).includes(box)
  }
  const slides = []
  for (const box of everything) {
    const scrolls = box === page || ['auto', 'scroll'].includes(getComputedStyle(box).overflowX)
    if (!scrolls || !snaps(box, 'left') || slides.some(other => other.box.contains(box))) continue
    const lefts = walk(box, 'left')
    if (lefts.length === 1) continue
    const height = box.getBoundingClientRect().height, top = place(box, down, 'top')
    // A box that fits is turned in the middle of the screen; a taller one is
    // shown from its top to its bottom on every slide.
    const screens = Math.ceil((height - 1) / shown)
    const heights = screens <= 1 ? [top - (shown - height) / 2]
      : Array.from({ length: screens }, (_, n) => Math.min(top + n * shown, top + height - shown))
    down.scrollTo({ top: heights[0], behavior: 'instant' })
    if (box !== down && !inSight(box)) continue
    // Turned once the whole first slide was seen.
    const seen = tops.findIndex(at => at + shown >= top + height - 1)
    slides.push({ box, lefts, heights, after: seen === -1 ? tops.length - 1 : seen })
  }
  const stops = tops.flatMap((top, n) => [{ top, turned: null, left: 0 }, ...slides.flatMap(({ box, lefts, heights, after }) =>
    box !== down && after !== n ? []
      : lefts.slice(1).flatMap(left => (box === down ? [top] : heights).map(at => ({ top: at, turned: box, left }))))])
  globalThis.wayOfTheLook = { down, slides, stops }
  return [stops.length, slides.some(({ box }) => box === page) ? 0 : page.scrollWidth - %d]
})()"""

GO_TO = """(() => {
  const { down, slides, stops } = globalThis.wayOfTheLook
  const { top, turned, left } = stops[%d]
  for (const { box, lefts } of slides) box.scrollTo({ left: box === turned ? left : lefts[0], behavior: 'instant' })
  down.scrollTo({ top, behavior: 'instant' })
})()"""

# pandoc drops the "data-" of a name, so the export reads both of these. Each
# attribute is one formula there, and one here.
COUNT_FORMULAS = """document.evaluate(
  'count(//@data-masc-formula | //@masc-formula)', document, null, XPathResult.NUMBER_TYPE
).numberValue"""

# A browser leaves out a pattern that it cannot read, and a field of numbers and a
# textarea have none. Each of them takes every answer for the right one and says
# nothing, so each is asked about a digit and about a character that nobody writes.
FIND_OPEN_QUESTIONS = """(() => {
  const open = [...document.querySelectorAll('.masc-quiz > label > :is(input, textarea)[pattern]')].filter((field) => {
    const asked = field.cloneNode()
    return ['0', '\\u{10fffd}'].every((answer) => {
      asked.value = answer
      return !asked.validity.patternMismatch
    })
  })
  return [open.length, open.slice(0, %d).map((field) => [field.parentElement.textContent, field.getAttribute('pattern')])]
})()"""


@dataclass(frozen=True, slots=True)
class OpenQuestions:
    """The fields of a lesson that take any answer for the right one."""

    count: int
    # The words around the first of them, each with its pattern.
    listed: tuple[tuple[str, str], ...]

    def told(self) -> dict[str, object]:
        return {
            "count": self.count,
            "listed": [
                {"label": page_letters.shorter(label), "pattern": page_letters.shorter(pattern)}
                for label, pattern in self.listed
            ],
        }


@dataclass(frozen=True, slots=True)
class Look:
    # Each with its number. Empty when the page ends before the first one asked.
    pictures: tuple[tuple[int, bytes], ...]
    # How many screens the whole page takes.
    screens: int
    # How far the page reaches past the right edge, in CSS pixels.
    wider_by: int
    # How many formulas for its Excel file the page carries, in a cell or elsewhere.
    formulas: int
    open_questions: OpenQuestions
    # The letters on the screens in the pictures that hardly stand out.
    faint: page_letters.Read


def open_questions(browser: page_browser.PageBrowser) -> OpenQuestions:
    match browser.run(FIND_OPEN_QUESTIONS % page_letters.MOST_TOLD):
        case [int(count), list(listed)]:
            return OpenQuestions(count, tuple((str(label), str(pattern)) for label, pattern in listed))
        case _:
            raise page_browser.PageError("the questions of the page could not be read")


def look(files: dict[str, str], workdir: str, screen: page_browser.Screen, first: int) -> Look:
    with page_export.open_page(files, workdir, screen) as browser:
        page_export.finish_loading(browser)
        # A slide that is still coming in stands somewhere else.
        browser.end_entrances()

        def lay_the_way() -> tuple[int, int]:
            match browser.run(LAY_THE_WAY % screen.width):
                case [int(stops), int(past_the_edge)]:
                    return stops, past_the_edge
                case _:
                    raise page_browser.PageError("the page could not be measured")

        def go_to(number: int) -> None:
            browser.run(GO_TO % (number - 1))

        screens, wider_by = lay_the_way()
        shown = range(first, min(screens, first + PICTURES_IN_ONE_LOOK - 1) + 1)
        pictures: list[tuple[int, bytes]] = []
        for number in shown:
            go_to(number)
            browser.end_entrances()
            pictures.append((number, browser.screen_picture()))
        formulas = browser.run(COUNT_FORMULAS)
        if not isinstance(formulas, int):
            raise page_browser.PageError("the formulas of the page could not be counted")
        questions = open_questions(browser)
        faint = page_letters.read_faint_letters(browser, shown, screens, lambda: lay_the_way()[0], go_to)
    return Look(tuple(pictures), screens, max(0, wider_by), formulas, questions, faint)
