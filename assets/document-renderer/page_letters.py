"""The letters of a page that hardly stand out from what lies behind them.

The styles of an element do not say what its reader sees: a layer above it, a
picture below it or the opacity of a box around it changes that. So the screen is
drawn twice, the second time without its letters, and every point that differs
belongs to a letter.
"""

import base64
import json
from collections.abc import Callable, Iterator
from dataclasses import dataclass, replace

from page_browser import PageBrowser, PageError

# What a reader's device asks a page for (prefers-color-scheme). The pictures of a
# look are drawn in the first of them.
COLORS = ("light", "dark")
# A thin letter reaches its full color only with more than one point for a pixel.
POINTS_FOR_A_PIXEL = 2
# WCAG 2.2, success criterion 1.4.3 (AA): large is 18pt, or 14pt and bold.
CONTRAST, CONTRAST_OF_LARGE = 4.5, 3
LARGE_PX, LARGE_BOLD_PX, BOLD = 18 * 96 / 72, 14 * 96 / 72, 700
# Letters in the very color of what is behind them.
NO_CONTRAST = 1

# The pictures are drawn before the letters are read, and must not wait for long.
LONGEST_SECONDS = 60

# One rule of the page's styles makes one of these, so a few show where it is.
MOST_TOLD = 12
TEXTS_OF_EACH = 3
LONGEST_TEXT = 40

# The texts of the page in its order. Scripts do not run, so a number always means
# the same one. What is marked as decoration, or cannot be used, need not be read.
LIST_TEXTS = """(() => {
  // Letters can be holes through which a background shows (background-clip: text).
  const shownThrough = box => box === null ? null
    : getComputedStyle(box).backgroundClip.split(', ').includes('text') ? box : shownThrough(box.parentElement)
  const texts = []
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  while (walker.nextNode()) {
    const text = walker.currentNode, box = text.parentElement
    if (text.data.trim() && !box.closest('title, desc, script, style, [aria-hidden="true"], :disabled'))
      texts.push({ text, box, background: shownThrough(box) })
  }
  const points = async data => {
    const image = await createImageBitmap(new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: 'image/png' }))
    const canvas = new OffscreenCanvas(image.width, image.height).getContext('2d')
    canvas.drawImage(image, 0, 0)
    return canvas.getImageData(0, 0, image.width, image.height)
  }
  // Goes through the points of a text on the screen and says whether there are any.
  const through = (lines, { width, height }, use) => {
    // A phone zooms out until a wide page fits, and innerWidth says how far.
    const scale = width / innerWidth
    let any = false
    for (const line of lines) {
      // A point on the edge may belong to the word beside it.
      const right = Math.min(width, Math.floor(line.right * scale)), bottom = Math.min(height, Math.floor(line.bottom * scale))
      for (let y = Math.max(0, Math.ceil(line.top * scale)); y < bottom; y++)
        for (let x = Math.max(0, Math.ceil(line.left * scale)); x < right; x++) { any = true; use((y * width + x) * 4) }
    }
    return any
  }
  const linesOf = text => { const range = document.createRange(); range.selectNodeContents(text); return [...range.getClientRects()] }
  const color = ({ data }, i) => '#' + [0, 1, 2].map(k => data[i + k].toString(16).padStart(2, '0')).join('')
  globalThis.lettersOfThePage = { texts, points, through, linesOf, color }
})()"""

# Only the letters: borders and marks in the color of the text stay. Without
# numbers, those of every text.
COLOR_LETTERS = """((numbers, color) => {
  const { texts } = globalThis.lettersOfThePage, wanted = new Set(numbers ?? texts.keys())
  texts.forEach(({ box, background }, number) => {
    if (!wanted.has(number)) return
    box.setAttribute('data-masc-letters', '')
    background?.setAttribute('data-masc-shown-through', '')
  })
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(`*, *::before, *::after { transition: none !important }
    [data-masc-letters] { -webkit-text-fill-color: ${color} !important; -webkit-text-stroke-color: ${color} !important }
    svg [data-masc-letters] { fill: ${color} !important; stroke: ${color} !important }
    [data-masc-shown-through] { background: none !important }`)
  globalThis.otherLetters = sheet
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
})(%s, %s)"""
RESTORE_LETTERS = """(() => {
  document.adoptedStyleSheets = document.adoptedStyleSheets.filter(sheet => sheet !== globalThis.otherLetters)
  for (const name of ['data-masc-letters', 'data-masc-shown-through'])
    for (const box of document.querySelectorAll(`[${name}]`)) box.removeAttribute(name)
})()"""

# Of each text, the point that stands out most. No point of a letter has more
# contrast than the letter's own color, so this never makes one look fainter.
READ_LETTERS = """(async (drawn, bare, numbers) => {
  const { texts, points, through, linesOf, color } = globalThis.lettersOfThePage
  const on = await points(drawn), off = await points(bare)
  // WCAG 2.2, relative luminance.
  const linear = Float64Array.from({ length: 256 }, (_, value) => {
    const part = value / 255
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4
  })
  const light = ({ data }, i) => 0.2126 * linear[data[i]] + 0.7152 * linear[data[i + 1]] + 0.0722 * linear[data[i + 2]]
  const canvas = new OffscreenCanvas(1, 1).getContext('2d')
  // What no reader is meant to see: a canvas takes no color from "none" or "transparent".
  const isNothing = paint => {
    canvas.clearRect(0, 0, 1, 1)
    canvas.fillStyle = 'transparent'
    canvas.fillStyle = paint
    canvas.fillRect(0, 0, 1, 1)
    return canvas.getImageData(0, 0, 1, 1).data[3] === 0
  }
  const wanted = new Set(numbers ?? texts.keys())
  return texts.flatMap(({ text, box, background }, number) => {
    // A folded box still has a place for what it holds.
    if (!wanted.has(number) || !box.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return []
    const lines = linesOf(text)
    let best = 0, at = 0
    const shown = through(lines, on, i => {
      if (on.data[i] === off.data[i] && on.data[i + 1] === off.data[i + 1] && on.data[i + 2] === off.data[i + 2]) return
      const a = light(on, i), b = light(off, i), contrast = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
      if (contrast > best) { best = contrast; at = i }
    })
    if (!shown) return []
    const drawing = box instanceof SVGGraphicsElement, style = getComputedStyle(box)
    if (best === 0 && background === null && isNothing(drawing ? style.fill : style.webkitTextFillColor)) return []
    const size = parseFloat(style.fontSize) * (drawing ? box.getScreenCTM().a : 1)
    const central = lines.every(({ top, right, bottom, left }) =>
      top >= innerHeight / 4 && bottom <= innerHeight * 3 / 4 && left >= 0 && right <= innerWidth)
    return [[number, text.data.trim(), size, Number(style.fontWeight), central, best === 0 ? null : [best, color(on, at), color(off, at)]]]
  })
})(%s, %s, %s)"""

# Where black and white letters differ, the reader looks at a letter of this text.
FIND_LETTER = """(async (drawn, black, white, number) => {
  const { texts, points, through, linesOf, color } = globalThis.lettersOfThePage
  const on = await points(drawn), dark = await points(black), light = await points(white)
  let most = 0, at = 0
  through(linesOf(texts[number].text), on, i => {
    const apart = Math.abs(light.data[i] - dark.data[i])
    if (apart > most) { most = apart; at = i }
  })
  return most === 0 ? null : color(on, at)
})(%s, %s, %s, %d)"""

TO_THE_MIDDLE = """globalThis.lettersOfThePage.texts[%d].box
  .scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })"""


@dataclass(frozen=True, slots=True)
class Ink:
    """The point of a text that stands out most."""

    contrast: float
    color: str
    behind: str


@dataclass(frozen=True, slots=True)
class Letters:
    """One text as the screen showed it."""

    text: str
    needs: float
    # Whether all of it was in the middle half of the screen.
    central: bool
    # None when the screen looked the same without it: something covers it, or it
    # has the color of what is behind it.
    ink: Ink | None

    @property
    def contrast(self) -> float:
        return NO_CONTRAST if self.ink is None else self.ink.contrast

    @property
    def faint(self) -> bool:
        return self.contrast < self.needs


@dataclass(frozen=True, slots=True)
class Faint:
    """Texts of one color on one color."""

    # Those of COLORS with which they look like this.
    colors: tuple[str, ...]
    ink: Ink
    needs: float
    # The texts by their number in the page.
    texts: dict[int, str]
    # The first picture that shows one of them, if any does.
    screen: int | None


@dataclass(frozen=True, slots=True)
class Read:
    groups: tuple[Faint, ...]
    # Why the letters were not read to the end.
    stopped: str | None


def needed(size: float, weight: float) -> float:
    return CONTRAST_OF_LARGE if size >= LARGE_PX or (size >= LARGE_BOLD_PX and weight >= BOLD) else CONTRAST


def picture(browser: PageBrowser) -> str:
    """The screen as a string of a program."""
    return json.dumps(base64.b64encode(browser.screen_picture()).decode("ascii"))


def picture_with(browser: PageBrowser, numbers: str, color: str) -> str:
    """The screen with the letters of these texts in that color."""
    browser.run(COLOR_LETTERS % (numbers, json.dumps(color)))
    drawn = picture(browser)
    browser.run(RESTORE_LETTERS)
    browser.end_entrances()
    return drawn


def read_letters(browser: PageBrowser, only: set[int] | None = None) -> dict[int, Letters]:
    """The texts on the screen, by their number in the page."""
    numbers = json.dumps(None if only is None else sorted(only))
    browser.end_entrances()
    drawn, bare = picture(browser), picture_with(browser, numbers, "transparent")
    found: dict[int, Letters] = {}
    match browser.run(READ_LETTERS % (drawn, bare, numbers)):
        case [*texts]:
            for read in texts:
                match read:
                    case [int(number), str(text), int() | float() as size, int() | float() as weight, bool(central), None]:
                        found[number] = Letters(text, needed(size, weight), central, None)
                    case [int(number), str(text), int() | float() as size, int() | float() as weight, bool(central),
                          [int() | float() as contrast, str(color), str(behind)]]:
                        found[number] = Letters(text, needed(size, weight), central, Ink(contrast, color, behind))
                    case _:
                        raise PageError("the letters of the page could not be read")
        case _:
            raise PageError("the letters of the page could not be read")
    return found


def hidden_by_its_color(browser: PageBrowser, number: int) -> Ink | None:
    """Of a text that the screen does not show: the color it shares with what is
    behind it, or None when something covers it."""
    only = json.dumps([number])
    drawn = picture(browser)
    black, white = (picture_with(browser, only, color) for color in ("black", "white"))
    match browser.run(FIND_LETTER % (drawn, black, white, number)):
        case str(color):
            return Ink(NO_CONTRAST, color, color)
        case _:
            return None


def faint_among(browser: PageBrowser, seen: dict[int, Letters]) -> Iterator[tuple[int, Letters]]:
    """Those of the texts that are faint wherever they stand, as soon as that is sure."""
    # At the edge of a screen, under a bar or on its way in, a text shows less than its
    # reader gets, and one that is not drawn takes the letters in its place for its
    # own. So each is looked at again, in the middle and with only the faint ones hidden.
    doubtful = {number for number, letters in seen.items() if letters.faint}
    while doubtful:
        asked = min(doubtful)
        browser.run(TO_THE_MIDDLE % asked)
        drawn = read_letters(browser, doubtful)
        if asked in drawn and drawn[asked].ink is None:
            drawn[asked] = replace(drawn[asked], ink=hidden_by_its_color(browser, asked))
        # Anywhere on the screen shows that a text can be read, and only the middle
        # that it cannot.
        sure = {asked, *(number for number, letters in drawn.items()
                         if not letters.faint or (letters.central and letters.ink is not None))}
        doubtful -= sure
        for number in sorted(sure & drawn.keys()):
            if drawn[number].faint and drawn[number].ink is not None:
                yield number, drawn[number]


def grouped(found: dict[str, dict[int, Letters]], pictures: dict[int, int]) -> tuple[Faint, ...]:
    """The faint texts of each of COLORS, those that look alike together, the faintest
    first. The pictures are the first one that shows each text."""
    groups: dict[tuple[str, str, float], Faint] = {}
    for colors, texts in found.items():
        for number, letters in texts.items():
            if letters.ink is None:
                continue
            look = (letters.ink.color, letters.ink.behind, letters.needs)
            group = groups.get(look) or Faint((), letters.ink, letters.needs, {}, None)
            shown = [screen for screen in (group.screen, pictures.get(number)) if screen is not None]
            groups[look] = replace(
                group,
                colors=tuple(dict.fromkeys((*group.colors, colors))),
                # As the page has them, whichever was sure first.
                texts=dict(sorted({**group.texts, number: letters.text}.items())),
                screen=min(shown, default=None),
            )
    return tuple(sorted(groups.values(), key=lambda group: (group.ink.contrast, min(group.texts))))


def read_faint_letters(
    browser: PageBrowser, shown: range, screens: int, lay_the_way: Callable[[], int], go_to: Callable[[int], None]
) -> Read:
    """Reads the letters on the screens of the pictures, and on the same ones in the
    other colors. It leaves the page in those, sharper, and scrolled elsewhere."""
    pictures: dict[int, int] = {}
    found: dict[str, dict[int, Letters]] = {colors: {} for colors in COLORS}
    if not shown:
        return Read((), None)
    try:
        with browser.within(LONGEST_SECONDS):
            browser.draw_with(POINTS_FOR_A_PIXEL)
            for colors in COLORS:
                last = shown[-1]
                if colors != COLORS[0]:
                    browser.prefer(colors)
                    browser.end_entrances()
                    # Other colors can come with other sizes, and then with other screens.
                    # Nobody asks for one after the last picture, so its look reads them all.
                    count = lay_the_way()
                    last = count if last == screens else min(last, count)
                browser.run(LIST_TEXTS)
                seen: dict[int, Letters] = {}
                for screen in range(shown[0], last + 1):
                    go_to(screen)
                    for number, letters in read_letters(browser).items():
                        if colors == COLORS[0]:
                            pictures.setdefault(number, screen)
                        seen[number] = max(seen.get(number, letters), letters, key=lambda each: each.contrast)
                for number, letters in faint_among(browser, seen):
                    found[colors][number] = letters
    except PageError as exc:
        return Read(grouped(found, pictures), str(exc))
    return Read(grouped(found, pictures), None)


def told(read: Read) -> dict[str, object]:
    def shorter(text: str) -> str:
        line = " ".join(text.split())
        return line if len(line) <= LONGEST_TEXT else line[: LONGEST_TEXT - 1] + "…"

    def one(group: Faint) -> dict[str, object]:
        return {
            "colors": list(group.colors),
            "letters": group.ink.color,
            "behind": group.ink.behind,
            # Cut, not rounded: 4.496 is not enough, and must not read as 4.5.
            "contrast": int(group.ink.contrast * 100) / 100,
            "needs": group.needs,
            "texts": len(group.texts),
            "examples": [shorter(text) for text in list(group.texts.values())[:TEXTS_OF_EACH]],
            **({} if group.screen is None else {"screen": group.screen}),
        }

    return {
        "count": len(read.groups),
        "listed": [one(group) for group in read.groups[:MOST_TOLD]],
        **({} if read.stopped is None else {"stopped": read.stopped}),
    }
