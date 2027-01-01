"""The letters of a page that hardly stand out from what lies behind them.

The styles of an element do not say what its reader sees: a layer above it, a
picture below it or the opacity of a box around it changes that. So the screen is
drawn four times. In black and in white letters it differs where the reader looks
at a letter, without them it shows what is behind, and as it is it shows the color.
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
  globalThis.textsOfThePage = texts
})()"""

# Only the letters: borders and marks in the color of the text stay. Without
# numbers, those of every text. An outline is as much of a letter as what fills it:
# white letters in a black outline can be read on white. What a pattern of an SVG
# leaves clear stays so, for only the pattern says where it draws.
COLOR_LETTERS = """((numbers, color) => {
  const canvas = new OffscreenCanvas(1, 1).getContext('2d'), known = new Map([['none', true]])
  // What no reader is meant to see.
  const isNothing = paint => {
    if (!known.has(paint)) {
      canvas.clearRect(0, 0, 1, 1)
      canvas.fillStyle = paint
      canvas.fillRect(0, 0, 1, 1)
      known.set(paint, canvas.getImageData(0, 0, 1, 1).data[3] === 0)
    }
    return known.get(paint)
  }
  const paintsOf = (box, background) => {
    const style = getComputedStyle(box), drawing = box instanceof SVGGraphicsElement
    const [fill, outline, width] = drawing ? [style.fill, style.stroke, style.strokeWidth]
      : [style.webkitTextFillColor, style.webkitTextStrokeColor, style.webkitTextStrokeWidth]
    if ([fill, outline].some(paint => paint !== 'none' && !CSS.supports('color', paint))) return 'pattern'
    return [
      background !== null || !isNothing(fill) ? 'fill' : '',
      parseFloat(width) > 0 && !isNothing(outline) ? 'outline' : '',
    ].join(' ').trim()
  }
  const wanted = numbers && new Set(numbers)
  // Every style is read before the first one changes.
  const marks = globalThis.textsOfThePage.flatMap(({ box, background }, number) =>
    wanted && !wanted.has(number) ? [] : [{ box, background, paints: paintsOf(box, background) }])
  for (const { box, background, paints } of marks) {
    // A filter takes all of an SVG text, and not a part of it.
    const colored = paints === 'pattern' ? box.closest('text') : box
    if (paints) colored?.setAttribute('data-masc-letters', paints)
    background?.setAttribute('data-masc-shown-through', '')
  }
  const filter = { transparent: 'opacity(0)', black: 'brightness(0)', white: 'brightness(0) invert(1)' }[color]
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(`*, *::before, *::after { transition: none !important }
    [data-masc-letters~=fill] { -webkit-text-fill-color: ${color} !important }
    [data-masc-letters~=outline] { -webkit-text-stroke-color: ${color} !important }
    svg [data-masc-letters~=fill] { fill: ${color} !important }
    svg [data-masc-letters~=outline] { stroke: ${color} !important }
    svg [data-masc-letters~=pattern] { filter: ${filter} !important }
    [data-masc-shown-through] { background: none !important }`)
  globalThis.otherLetters = sheet
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
})(%s, %s)"""
RESTORE_LETTERS = """(() => {
  document.adoptedStyleSheets = document.adoptedStyleSheets.filter(sheet => sheet !== globalThis.otherLetters)
  for (const name of ['data-masc-letters', 'data-masc-shown-through'])
    for (const box of document.querySelectorAll(`[${name}]`)) box.removeAttribute(name)
})()"""

# Hands a picture of the screen to the page. The browser closes its pipe on a command
# of 100 MB, which a few pictures of a large screen could make together.
KEEP_PICTURE = """(async (name, data) => {
  const image = await createImageBitmap(new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: 'image/png' }))
  const canvas = new OffscreenCanvas(image.width, image.height).getContext('2d')
  canvas.drawImage(image, 0, 0)
  globalThis.screenWithLetters = { ...globalThis.screenWithLetters, [name]: canvas.getImageData(0, 0, image.width, image.height) }
})(%s, %s)"""

# Of each text, the letter that stands out least: what is behind a text can change
# from one letter to the next. A letter under a veil that leaves the others of its
# text clear is not read, since a thin one looks the same.
READ_LETTERS = """(numbers => {
  const { asDrawn: { data: on, width, height }, transparent: { data: off }, black: { data: dark }, white: { data: lit } } = globalThis.screenWithLetters
  // WCAG 2.2, relative luminance.
  const linear = Float64Array.from({ length: 256 }, (_, value) => {
    const part = value / 255
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4
  })
  const light = (from, i) => 0.2126 * linear[from[i]] + 0.7152 * linear[from[i + 1]] + 0.0722 * linear[from[i + 2]]
  const color = (from, i) => '#' + [0, 1, 2].map(k => from[i + k].toString(16).padStart(2, '0')).join('')
  // A phone zooms out until a wide page fits, and innerWidth says how far.
  const scale = width / innerWidth
  const through = (boxes, use) => {
    for (const box of boxes) {
      // A point on the edge may belong to the letter beside it.
      const right = Math.min(width, Math.floor(box.right * scale)), bottom = Math.min(height, Math.floor(box.bottom * scale))
      for (let y = Math.max(0, Math.ceil(box.top * scale)); y < bottom; y++)
        for (let x = Math.max(0, Math.ceil(box.left * scale)); x < right; x++) use((y * width + x) * 4)
    }
  }
  const wanted = numbers && new Set(numbers), segmenter = new Intl.Segmenter()
  return globalThis.textsOfThePage.flatMap(({ text, box }, number) => {
    // A folded box still has a place for what it holds.
    if (wanted && !wanted.has(number) || !box.checkVisibility()) return []
    const range = document.createRange()
    range.selectNodeContents(text)
    const lines = [...range.getClientRects()]
    let most = 0
    through(lines, i => { most = Math.max(most, lit[i] - dark[i]) })
    if (most === 0) return []
    let least = null
    for (const { index, segment } of segmenter.segment(text.data)) {
      if (!segment.trim()) continue
      range.setStart(text, index)
      range.setEnd(text, index + segment.length)
      let best = 0, at = 0
      through(range.getClientRects(), i => {
        // At its edge a letter is mixed with what is behind it. Under opacity the
        // same share of a letter can be rounded one step apart.
        const share = lit[i] - dark[i]
        if (share === 0 || share < most - 1) return
        const a = light(on, i), b = light(off, i), contrast = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
        if (contrast > best) { best = contrast; at = i }
      })
      if (best > 0 && (least === null || best < least.contrast)) least = { contrast: best, at, index }
    }
    if (least === null) return []
    const style = getComputedStyle(box)
    const size = parseFloat(style.fontSize) * (box instanceof SVGGraphicsElement ? box.getScreenCTM().a : 1)
    const central = lines.every(({ top, right, bottom, left }) =>
      top >= innerHeight / 4 && bottom <= innerHeight * 3 / 4 && left >= 0 && right <= innerWidth)
    return [[number, text.data.trim(), size, Number(style.fontWeight), central, least.contrast, color(on, least.at), color(off, least.at), least.index]]
  })
})(%s)"""

TO_THE_MIDDLE = """((number, index) => {
  const { text, box } = globalThis.textsOfThePage[number]
  box.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })
  // The box of a long text is taller than the screen, or than a box that it scrolls in.
  const range = document.createRange(), page = document.scrollingElement
  range.setStart(text, index)
  for (let at = box; at !== null; at = at.parentElement) {
    if (at !== page && !['auto', 'scroll'].includes(getComputedStyle(at).overflowY)) continue
    const letter = range.getBoundingClientRect(), frame = at === page ? { top: 0, bottom: innerHeight } : at.getBoundingClientRect()
    at.scrollBy({ top: (letter.top + letter.bottom - frame.top - frame.bottom) / 2, behavior: 'instant' })
  }
})(%d, %d)"""


@dataclass(frozen=True, slots=True)
class Letters:
    """One text as the screen showed it, by its letter that stands out least."""

    text: str
    needs: float
    # Whether all of the text was in the middle half of the screen.
    central: bool
    contrast: float
    color: str
    behind: str
    # Where that letter begins in the text.
    index: int

    @property
    def faint(self) -> bool:
        return self.contrast < self.needs


@dataclass(frozen=True, slots=True)
class Faint:
    """Texts of one color on one color."""

    # Those of COLORS with which they look like this.
    colors: tuple[str, ...]
    color: str
    behind: str
    contrast: float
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


def keep_picture(browser: PageBrowser, name: str) -> None:
    data = base64.b64encode(browser.screen_picture()).decode("ascii")
    browser.run(KEEP_PICTURE % (json.dumps(name), json.dumps(data)))


def read_letters(browser: PageBrowser, only: set[int] | None = None) -> dict[int, Letters]:
    """The texts on the screen, by their number in the page."""
    numbers = json.dumps(None if only is None else sorted(only))
    browser.end_entrances()
    keep_picture(browser, "asDrawn")
    for color in ("transparent", "black", "white"):
        browser.run(COLOR_LETTERS % (numbers, json.dumps(color)))
        keep_picture(browser, color)
        browser.run(RESTORE_LETTERS)
        browser.end_entrances()
    found: dict[int, Letters] = {}
    match browser.run(READ_LETTERS % numbers):
        case [*texts]:
            for read in texts:
                match read:
                    case [int(number), str(text), int() | float() as size, int() | float() as weight, bool(central),
                          int() | float() as contrast, str(color), str(behind), int(index)]:
                        found[number] = Letters(text, needed(size, weight), central, contrast, color, behind, index)
                    case _:
                        raise PageError("the letters of the page could not be read")
        case _:
            raise PageError("the letters of the page could not be read")
    return found


def faint_among(browser: PageBrowser, seen: dict[int, Letters]) -> Iterator[tuple[int, Letters]]:
    """Those of the texts that are faint wherever they stand, as soon as that is sure."""
    # At the edge of a screen, under a bar or on its way in, a text shows less than its
    # reader gets, and letters that lie in its place can pass for its own. So each is
    # looked at again, in the middle and with only the faint ones in other colors.
    doubtful = {number for number, letters in seen.items() if letters.faint}
    while doubtful:
        asked = min(doubtful)
        browser.run(TO_THE_MIDDLE % (asked, seen[asked].index))
        drawn = read_letters(browser, doubtful)
        sure = {asked, *(number for number, letters in drawn.items() if letters.central)}
        doubtful -= sure
        for number in sorted(sure & drawn.keys()):
            if drawn[number].faint:
                yield number, drawn[number]


def grouped(found: dict[str, dict[int, Letters]], pictures: dict[int, int]) -> tuple[Faint, ...]:
    """The faint texts of each of COLORS, those that look alike together, the faintest
    first. The pictures are the first one that shows each text."""
    groups: dict[tuple[str, str, float], Faint] = {}
    for colors, texts in found.items():
        for number, letters in texts.items():
            look = (letters.color, letters.behind, letters.needs)
            group = groups.get(look) or Faint((), letters.color, letters.behind, letters.contrast, letters.needs, {}, None)
            shown = [screen for screen in (group.screen, pictures.get(number)) if screen is not None]
            groups[look] = replace(
                group,
                colors=tuple(dict.fromkeys((*group.colors, colors))),
                # As the page has them, whichever was sure first.
                texts=dict(sorted({**group.texts, number: letters.text}.items())),
                screen=min(shown, default=None),
            )
    return tuple(sorted(groups.values(), key=lambda group: (group.contrast, min(group.texts))))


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
                        seen[number] = min(seen.get(number, letters), letters, key=lambda each: each.contrast)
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
            "letters": group.color,
            "behind": group.behind,
            # Cut, not rounded: 4.496 is not enough, and must not read as 4.5.
            "contrast": int(group.contrast * 100) / 100,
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
