"""The letters of a page that hardly stand out from what lies behind them.

The styles of an element do not say what its reader sees: a layer above it, a
picture below it or the opacity of a box around it changes that. So the screen is
drawn twice, the second time without its letters, and every point that differs
belongs to a letter.
"""

import base64
import json
from collections.abc import Callable, Iterable
from dataclasses import dataclass

from page_browser import PageBrowser, PageError

# What a reader's device asks a page for (prefers-color-scheme).
COLORS = ("light", "dark")
# A thin letter reaches its full color only with more than one point for a pixel.
POINTS_FOR_A_PIXEL = 2
# WCAG 2.2, success criterion 1.4.3 (AA): large is 18pt, or 14pt and bold.
CONTRAST, CONTRAST_OF_LARGE = 4.5, 3
LARGE_PX, LARGE_BOLD_PX, BOLD = 18 * 96 / 72, 14 * 96 / 72, 700

# One rule of the page's styles makes one of these, so a few show where it is.
MOST_TOLD = 12
TEXTS_OF_EACH = 3
LONGEST_TEXT = 40

# Only the letters: borders and marks in the color of the text stay. Without
# numbers, those of the whole page.
HIDE_LETTERS = """(numbers => {
  for (const number of numbers ?? []) globalThis.textsOfThePage[number].parentElement.setAttribute('data-masc-unsure', '')
  const [all, drawn] = numbers === null ? ['*, *::before, *::after', 'svg text, svg tspan, svg textPath']
    : ['[data-masc-unsure]', 'svg [data-masc-unsure]']
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(`*, *::before, *::after { transition: none !important }
    ${all} { -webkit-text-fill-color: transparent !important; -webkit-text-stroke-color: transparent !important }
    ${drawn} { fill: transparent !important; stroke: transparent !important }`)
  globalThis.withoutLetters = sheet
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
})(%s)"""
SHOW_LETTERS = """(() => {
  document.adoptedStyleSheets = document.adoptedStyleSheets.filter(sheet => sheet !== globalThis.withoutLetters)
  for (const box of document.querySelectorAll('[data-masc-unsure]')) box.removeAttribute('data-masc-unsure')
})()"""

# The texts of the page in its order. Scripts do not run, so a number always means
# the same one. What is marked as decoration, or cannot be used, need not be read.
LIST_TEXTS = """(() => {
  const texts = []
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  while (walker.nextNode()) {
    const { data, parentElement } = walker.currentNode
    if (data.trim() && !parentElement.closest('title, desc, script, style, [aria-hidden="true"], :disabled')) texts.push(walker.currentNode)
  }
  globalThis.textsOfThePage = texts
})()"""

# Of each text, the point that stands out most. No point of a letter has more
# contrast than the letter's own color, so this never makes one look fainter.
READ_LETTERS = """(async (drawn, bare, numbers) => {
  const points = async data => {
    const image = await createImageBitmap(new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: 'image/png' }))
    const canvas = new OffscreenCanvas(image.width, image.height).getContext('2d')
    canvas.drawImage(image, 0, 0)
    return canvas.getImageData(0, 0, image.width, image.height)
  }
  const { data: on, width, height } = await points(drawn), { data: off } = await points(bare)
  // WCAG 2.2, relative luminance.
  const linear = Float64Array.from({ length: 256 }, (_, value) => {
    const part = value / 255
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4
  })
  const light = (from, i) => 0.2126 * linear[from[i]] + 0.7152 * linear[from[i + 1]] + 0.0722 * linear[from[i + 2]]
  const color = (from, i) => '#' + [0, 1, 2].map(k => from[i + k].toString(16).padStart(2, '0')).join('')
  // A phone zooms out until a wide page fits, and innerWidth says how far.
  const scale = width / innerWidth
  return globalThis.textsOfThePage.flatMap((text, number) => {
    const box = text.parentElement
    // A folded box still has a place for what it holds.
    if (numbers !== null && !numbers.includes(number) || !box.checkVisibility()) return []
    const range = document.createRange()
    range.selectNodeContents(text)
    const lines = [...range.getClientRects()]
    let best = 0, at = 0
    for (const line of lines) {
      // A point on the edge may belong to the word beside it.
      const right = Math.min(width, Math.floor(line.right * scale)), bottom = Math.min(height, Math.floor(line.bottom * scale))
      for (let y = Math.max(0, Math.ceil(line.top * scale)); y < bottom; y++)
        for (let x = Math.max(0, Math.ceil(line.left * scale)); x < right; x++) {
          const i = (y * width + x) * 4
          if (on[i] === off[i] && on[i + 1] === off[i + 1] && on[i + 2] === off[i + 2]) continue
          const a = light(on, i), b = light(off, i), contrast = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
          if (contrast > best) { best = contrast; at = i }
        }
    }
    if (best === 0) return []
    const { fontSize, fontWeight } = getComputedStyle(box)
    const size = parseFloat(fontSize) * (box instanceof SVGGraphicsElement ? box.getScreenCTM().a : 1)
    const central = lines.every(({ top, right, bottom, left }) =>
      top >= innerHeight / 4 && bottom <= innerHeight * 3 / 4 && left >= 0 && right <= innerWidth)
    return [[number, text.data.trim(), best, size, Number(fontWeight), color(on, at), color(off, at), central]]
  })
})(%s, %s, %s)"""

TO_THE_MIDDLE = """globalThis.textsOfThePage[%d].parentElement
  .scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })"""


@dataclass(frozen=True, slots=True)
class Letters:
    """One text as the screen showed it."""

    text: str
    contrast: float
    needs: float
    color: str
    behind: str
    # Whether all of it was in the middle half of the screen.
    central: bool

    @property
    def faint(self) -> bool:
        return self.contrast < self.needs


@dataclass(frozen=True, slots=True)
class Faint:
    """Texts of one color on one color."""

    # Those of COLORS with which they look like this.
    colors: tuple[str, ...]
    letters: str
    behind: str
    contrast: float
    needs: float
    # The texts by their number in the page.
    texts: dict[int, str]
    # The first screen that shows one of them.
    screen: int


def needed(size: float, weight: float) -> float:
    return CONTRAST_OF_LARGE if size >= LARGE_PX or (size >= LARGE_BOLD_PX and weight >= BOLD) else CONTRAST


def read_letters(browser: PageBrowser, only: set[int] | None = None) -> dict[int, Letters]:
    """The texts on the screen, by their number in the page."""
    numbers = json.dumps(None if only is None else sorted(only))
    browser.end_entrances()
    drawn = browser.screen_picture()
    browser.run(HIDE_LETTERS % numbers)
    bare = browser.screen_picture()
    browser.run(SHOW_LETTERS)
    pictures = tuple(json.dumps(base64.b64encode(picture).decode("ascii")) for picture in (drawn, bare))
    found: dict[int, Letters] = {}
    match browser.run(READ_LETTERS % (*pictures, numbers)):
        case [*texts]:
            for read in texts:
                match read:
                    case [int(number), str(text), int() | float() as contrast, int() | float() as size,
                          int() | float() as weight, str(color), str(behind), bool(central)]:
                        found[number] = Letters(text, contrast, needed(size, weight), color, behind, central)
                    case _:
                        raise PageError("the letters of the page could not be read")
        case _:
            raise PageError("the letters of the page could not be read")
    return found


def faint_in(browser: PageBrowser, screens: Iterable[int], go_to: Callable[[int], None]) -> dict[int, tuple[int, Letters]]:
    """The faint texts of these screens by number, each with the screen that shows it first."""
    seen: dict[int, tuple[int, Letters]] = {}
    for screen in screens:
        go_to(screen)
        for number, letters in read_letters(browser).items():
            first, clearest = seen.get(number, (screen, letters))
            seen[number] = (first, max(clearest, letters, key=lambda each: each.contrast))
    # At the edge of a screen, under a bar or on its way in, a text shows less than its
    # reader gets, and one that is not drawn takes the letters in its place for its
    # own. So each is looked at again, in the middle and with only the faint ones hidden.
    doubtful = {number for number, (_, letters) in seen.items() if letters.faint}
    faint: dict[int, tuple[int, Letters]] = {}
    while doubtful:
        asked = min(doubtful)
        browser.run(TO_THE_MIDDLE % asked)
        drawn = read_letters(browser, doubtful)
        # Anywhere on the screen shows that a text can be read, and only the middle
        # that it cannot.
        doubtful -= {asked, *(number for number, letters in drawn.items() if letters.central or not letters.faint)}
        for number, letters in drawn.items():
            if number not in doubtful and letters.faint:
                faint[number] = (seen[number][0], letters)
    return faint


def grouped(found: dict[str, dict[int, tuple[int, Letters]]]) -> tuple[Faint, ...]:
    """The faint texts of each of COLORS, those that look alike together, the faintest first."""
    groups: dict[tuple[str, str, float], Faint] = {}
    for colors, texts in found.items():
        for number, (screen, letters) in texts.items():
            look = (letters.color, letters.behind, letters.needs)
            group = groups.get(look)
            groups[look] = Faint(
                colors=(colors,) if group is None else tuple(dict.fromkeys((*group.colors, colors))),
                letters=letters.color,
                behind=letters.behind,
                contrast=letters.contrast,
                needs=letters.needs,
                texts={number: letters.text} if group is None else {**group.texts, number: letters.text},
                screen=screen if group is None else min(group.screen, screen),
            )
    return tuple(sorted(groups.values(), key=lambda group: (group.contrast, group.screen)))


def faint_letters(browser: PageBrowser, screens: Iterable[int], go_to: Callable[[int], None]) -> tuple[Faint, ...]:
    """Leaves the page sharper than it was, in the last of COLORS and scrolled elsewhere."""
    numbers = tuple(screens)
    browser.draw_with(POINTS_FOR_A_PIXEL)
    browser.run(LIST_TEXTS)
    found: dict[str, dict[int, tuple[int, Letters]]] = {}
    for colors in COLORS:
        browser.prefer(colors)
        found[colors] = faint_in(browser, numbers, go_to)
    return grouped(found)


def told(groups: tuple[Faint, ...]) -> dict[str, object]:
    def shorter(text: str) -> str:
        line = " ".join(text.split())
        return line if len(line) <= LONGEST_TEXT else line[: LONGEST_TEXT - 1] + "…"

    return {
        "count": len(groups),
        "listed": [
            {
                "colors": list(group.colors),
                "letters": group.letters,
                "behind": group.behind,
                # Cut, not rounded: 4.496 is not enough, and must not read as 4.5.
                "contrast": int(group.contrast * 100) / 100,
                "needs": group.needs,
                "screen": group.screen,
                "texts": len(group.texts),
                "examples": [shorter(text) for text in list(group.texts.values())[:TEXTS_OF_EACH]],
            }
            for group in groups[:MOST_TOLD]
        ],
    }
