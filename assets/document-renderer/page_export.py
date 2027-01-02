"""Prepare a published page for paper and for editable documents.

Paper shows the page as the browser draws it. The other formats read its
content, so whatever only the browser can draw becomes a picture first.
"""

import base64
from dataclasses import dataclass
import json
import os
import re
import time

import page_browser
import page_color

PICTURES_POLL_SECONDS = 0.05
# A stored picture in one of these is used as it is; Word and Hangul take both.
KEPT_PICTURES = (".png", ".jpg")
# The server finds the same addresses with Media_ref_scan: one starts after a
# space or an opening mark, so an address on another site is not one of them.
PICTURE_ADDRESS = re.compile(
    r"(?<![^(<\"'=\s])(?:" + "|".join(map(re.escape, page_browser.PICTURE_PATHS)) + ")"
    r"([0-9a-f]{64})(?!\w)(?:[?#][^\s\"'()<>]*)?"
)

CHARTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "charts.js")
# The Dashboard draws a chart from its table in every page that takes the
# foundation, whose style sheet has the colours of the chart.
DRAW_CHARTS = """(() => {
  if (document.querySelector('style[data-masc-artifact-foundation]') === null) return
  %s
  mascCharts.enhanceMascChartFigures(document)
  globalThis.colorsOfCharts = mascCharts.CHART_PALETTE
})()"""

LOAD_PICTURES = """(() => {
  if (document.URL !== %s) throw new Error('the page moved to another address')
  for (const picture of document.images) picture.loading = 'eager'
})()"""

# Paper cannot be clicked, so nothing on it may stay folded.
UNFOLD = "for (const folded of document.querySelectorAll('details')) folded.open = true"

# Six digits of a color of the style sheet as it is where [holder] stands. Only a
# canvas says what light-dark() and oklch() come to.
PAINTED = """((color, holder) => {
  const probe = document.createElement('i')
  probe.style.color = color
  holder.append(probe)
  const canvas = new OffscreenCanvas(1, 1).getContext('2d')
  // A file has no see-through colors, so each is what it comes to on paper.
  for (const layer of ['#fff', getComputedStyle(probe).color]) {
    canvas.fillStyle = layer
    canvas.fillRect(0, 0, 1, 1)
  }
  probe.remove()
  return [...canvas.getImageData(0, 0, 1, 1).data.slice(0, 3)].map(part => part.toString(16).padStart(2, '0')).join('')
})"""

# The Dashboard folds the table of a chart that it drew. A document has no part
# to unfold, so the table says for itself that a chart shows its numbers. What
# the author folded keeps the name that the author gave it.
# The table of every drawn chart also takes the colors that the chart has where
# it stands, one for each series in turn.
MARK_CHART_TABLES = """(() => {
  const painted = %s
  for (const chart of document.querySelectorAll('figure[data-masc-chart] .masc-chart-wrap')) {
    const colors = (globalThis.colorsOfCharts ?? []).map(color => painted(color, chart)).join(' ')
    chart.closest('figure[data-masc-chart]').querySelector('table')?.setAttribute('data-masc-chart-colors', colors)
  }
  for (const fold of document.querySelectorAll('figure[data-masc-chart] details.masc-chart-data')) {
    const table = fold.querySelector(':scope > table')
    table.setAttribute('data-masc-chart-table', '')
    fold.replaceWith(table)
  }
})()""" % PAINTED

# A document has no field to write in. Its reader writes on a line.
LEAVE_BLANKS = "for (const field of document.querySelectorAll('.masc-quiz > label > input[pattern]')) field.replaceWith('________')"

PICTURES_READY = "[...document.images].every((picture) => picture.complete)"

# A browser shows a broken picture; paper and an editor would show nothing.
NAME_MISSING_PICTURES = """(() => {
  for (const picture of [...document.images]) {
    if (picture.naturalWidth !== 0 || getComputedStyle(picture).display === 'none') continue
    const said = picture.alt.trim()
    picture.replaceWith(said === '' ? '[그림을 불러오지 못했습니다]' : `[그림을 불러오지 못했습니다: ${said}]`)
  }
})()"""

# role="img" makes one picture of a drawing and the names that stand on it. A box
# of words stays text, and so does all that stands in a table: a sheet reads no
# pictures, and a row that has a picture in place of a cell is a cell short.
MARK_PICTURE_BOXES = """(() => {
  for (const box of document.querySelectorAll('[role="img"]:has(svg, img):not(:has(table), table, table *)')) {
    box.setAttribute('data-masc-picture-box', '')
  }
})()"""

# A reader of the text cannot see that CSS put two pieces on their own lines, or
# side by side with nothing written between them.
SEPARATE_PIECES = """(() => {
  const phrasing = 'a,abbr,b,bdi,cite,code,data,dfn,em,i,kbd,label,mark,q,s,samp,'
    + 'small,span,strong,sub,sup,time,u,var'
  const joins = (node) => node !== null
    && (node.nodeType === Node.TEXT_NODE ? node.data.trim() !== '' : node.nodeType === Node.ELEMENT_NODE
      && node.matches(phrasing))
  const beside = (node, step) => {
    let next = node[step]
    while (next !== null && next.nodeType !== Node.ELEMENT_NODE && !joins(next)) next = next[step]
    return next
  }
  const within = (low, high, place) => low <= place && place <= high
  const sameHeight = (box, other) => within(box.top, box.bottom, (other.top + other.bottom) / 2)
    || within(other.top, other.bottom, (box.top + box.bottom) / 2)
  const overlaps = (box, other) => box.left < other.right && other.left < box.right
  // The box of a piece that is written on one line. A piece of several lines
  // is a column of its own, whatever stands level with its last line.
  const oneLine = (node) => {
    const held = document.createRange()
    const boxes = []
    const appendTextBoxes = (text) => {
      if (!text.data.trim()) return
      held.selectNodeContents(text)
      for (const box of held.getClientRects()) {
        if (box.width > 0 && box.height > 0) boxes.push(box)
      }
    }
    // A descendant element's box can cover every line of wrapped text.
    if (node.nodeType === Node.TEXT_NODE) {
      appendTextBoxes(node)
    } else {
      const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT)
      for (let text = walker.nextNode(); text !== null; text = walker.nextNode()) {
        appendTextBoxes(text)
      }
    }
    if (boxes.length === 0) return null
    const highest = boxes.reduce((first, box) => box.top < first.top ? box : first)
    const lowest = boxes.reduce((last, box) => box.bottom > last.bottom ? box : last)
    if (!sameHeight(highest, lowest)) return null
    return {
      top: Math.min(...boxes.map((box) => box.top)), bottom: Math.max(...boxes.map((box) => box.bottom)),
      left: Math.min(...boxes.map((box) => box.left)), right: Math.max(...boxes.map((box) => box.right)),
    }
  }
  // The pieces of a flex row are blocks too, so only where they stand tells.
  const sideBySide = (left, right) => {
    const [box, other] = [oneLine(left), oneLine(right)]
    return box !== null && other !== null && sameHeight(box, other) && !overlaps(box, other)
  }
  const apart = [...document.body.querySelectorAll(phrasing)].filter((element) => {
    const display = getComputedStyle(element).display
    return element.closest('svg, pre, [data-masc-picture-box]') === null
      && !/^(inline|none|contents|ruby)/.test(display)
  })
  // Every place is measured before the first change moves the others.
  const gaps = new Map()
  for (const element of apart) {
    const [left, right] = [beside(element, 'previousSibling'), beside(element, 'nextSibling')]
    if (joins(left)) gaps.set(element, sideBySide(left, element))
    if (joins(right)) gaps.set(right, sideBySide(element, right))
  }
  for (const [piece, joined] of gaps) piece.before(joined ? ' ' : document.createElement('br'))
})()"""

# Pandoc takes a first row of <th> for the head only where <tbody> is left out,
# and a browser writes every <tbody>.
MARK_TABLE_HEADS = """(() => {
  for (const table of document.querySelectorAll('table')) {
    const body = table.tBodies[0]
    if (table.tHead !== null || body === undefined) continue
    const rows = [...body.rows]
    const count = rows.findIndex((row) => [...row.cells].some((cell) => cell.localName !== 'th'))
    // A cell that reaches down into the values names them; it is no part of a head.
    const reaches = rows.slice(0, Math.max(0, count)).some((row, at) =>
      [...row.cells].some((cell) => cell.rowSpan === 0 || at + cell.rowSpan > count))
    if (count > 0 && !reaches) table.createTHead().append(...rows.slice(0, count))
  }
})()"""

# A page shares out the width of a table by what its cells hold. Without these
# numbers a document would make every column as wide as the next one.
KEEP_TABLE_SHAPES = """(() => {
  for (const table of document.querySelectorAll('table')) {
    const room = table.parentElement.getBoundingClientRect().width
    const rows = [...table.rows].map((row) => [...row.cells])
    const span = (cells) => cells.reduce((sum, cell) => sum + cell.colSpan, 0)
    const columns = Math.max(0, ...rows.map(span))
    const whole = rows.find((cells) => cells.length === columns && span(cells) === columns)
    for (const cell of rows.flat()) {
      const side = getComputedStyle(cell).textAlign
      if (side === 'right' || side === 'end') cell.style.textAlign = 'right'
      else if (side === 'center' || side === '-webkit-center') cell.style.textAlign = 'center'
      else cell.style.textAlign = 'left'
    }
    if (whole === undefined || room === 0) continue
    const widths = whole.map((cell) => cell.getBoundingClientRect().width)
    const all = widths.reduce((sum, width) => sum + width, 0)
    if (widths.includes(0)) continue
    for (const group of table.querySelectorAll(':scope > colgroup')) group.remove()
    const group = document.createElement('colgroup')
    for (const width of widths) {
      const column = document.createElement('col')
      column.style.width = `${(100 * width / Math.max(all, room)).toFixed(2)}%`
      group.append(column)
    }
    if (table.caption === null) table.prepend(group)
    else table.caption.after(group)
  }
})()"""

# The reader of the page forgets what most elements say beside their words, and
# not what a span says. A span holds no blocks, so it goes into the one block
# that has all the words, and nowhere if there are more.
NAME_LINKED_WORDS = """(() => {
  const block = 'address,article,aside,blockquote,dd,details,div,dl,dt,fieldset,figcaption,figure,footer,form,'
    + 'h1,h2,h3,h4,h5,h6,header,hr,li,main,nav,ol,p,pre,section,summary,table,ul'
  for (const name of ['data-masc-formula', 'masc-formula']) {
    for (const element of document.querySelectorAll(`[${name}]:not(span, table, table *)`)) {
      let holder = element
      while (holder.firstElementChild?.matches(block)
        && holder.firstElementChild.textContent.trim() === holder.textContent.trim()) holder = holder.firstElementChild
      if (holder.matches('table') || holder.querySelector(block) !== null) continue
      const words = document.createElement('span')
      words.setAttribute(name, element.getAttribute(name))
      words.append(...holder.childNodes)
      holder.append(words)
    }
  }
})()"""

# The color that the page takes from its subject, or else the one of the shared
# look. Artifact_foundation gives its style sheet to a page that does not ask for
# the look, too: such a page has colors of its own, and only says one by name.
# The answer is '' where there is none to take.
READ_ACCENT = """(() => {
  if (document.querySelector('style[data-masc-artifact-foundation]') === null) return ''
  const holder = document.querySelector('.masc-story') ?? document.querySelector('main') ?? document.body
  const asked = ['on', 'theme'].includes(document.documentElement.getAttribute('data-masc-foundation')?.trim().toLowerCase())
  if (!asked && getComputedStyle(holder).getPropertyValue('--accent').trim() === '') return ''
  return %s('var(--accent, var(--brass-1))', holder)
})()""" % PAINTED

# Number the drawings and open what hides them. A stored picture only notes its
# file here: the browser cannot open that address, and a picture that is gone
# would change the size of the others. A page that glides from one look to the
# next would be caught on the way, so nothing in it does from here on.
FIND_DRAWINGS = """((kept) => {
  const still = new CSSStyleSheet()
  still.replaceSync('*, ::before, ::after { transition: none !important }')
  document.adoptedStyleSheets.push(still)
  const drawings = []
  for (const element of document.body.querySelectorAll('svg, img, [data-masc-picture-box]')) {
    if (element.parentElement.closest('svg, [data-masc-picture-box]') !== null) continue
    if (element.localName === 'img') {
      if (element.naturalWidth === 0) {
        element.remove()
        continue
      }
      const address = new URL(element.src)
      const file = kept[address.origin + address.pathname]
      if (file !== undefined) {
        element.setAttribute('data-masc-file', file)
        continue
      }
    // Where a box says what its drawing shows, the drawing in it is hidden from
    // a screen reader. Only a box that is hidden itself is there for looks.
    } else if ((element.parentElement.closest('[role="img"]') ?? element).closest('[aria-hidden="true"]') !== null
      || getComputedStyle(element).display === 'none') {
      element.remove()
      continue
    }
    for (let hidden = element.parentElement; hidden !== null; hidden = hidden.parentElement) {
      if (getComputedStyle(hidden).display === 'none') hidden.style.setProperty('display', 'block', 'important')
    }
    drawings.push(element)
  }
  for (const [number, element] of drawings.entries()) element.setAttribute('data-masc-drawing', String(number))
  return drawings.length
})(%s)"""

# Paper has nothing to scroll. What a scrolling box holds is moved until this
# drawing is in sight, and a drawing larger than that box is shrunk to fit in it.
# The box is not scrolled: the browser resizes the page for a moment to take a
# picture, and a box forgets then how far it was scrolled.
SHOW_DRAWING = """((number) => {
  const drawing = document.querySelector(`[data-masc-drawing="${number}"]`)
  const measure = () => {
    // A name may reach past the box of the picture it stands on, unless the box cuts it off.
    const whole = getComputedStyle(drawing).overflow !== 'visible'
    const boxes = [drawing, ...(whole ? [] : drawing.querySelectorAll('*'))]
      .filter((piece) => piece === drawing || piece.parentElement.closest('svg') === null)
      .map((piece) => piece.getBoundingClientRect())
      .filter((box) => box.width > 0 && box.height > 0)
    if (boxes.length === 0) return null
    const left = Math.min(...boxes.map((box) => box.left))
    const top = Math.min(...boxes.map((box) => box.top))
    return { left, top, width: Math.max(...boxes.map((box) => box.right)) - left,
      height: Math.max(...boxes.map((box) => box.bottom)) - top }
  }
  const scrolls = (box) => {
    const { overflowX, overflowY } = getComputedStyle(box)
    return [overflowX, overflowY].some((kind) => kind === 'auto' || kind === 'scroll')
  }
  const place = (element, name, value) => {
    if (!element.hasAttribute('data-masc-style')) {
      element.setAttribute('data-masc-style', element.getAttribute('style') ?? '')
    }
    element.style.setProperty(name, value, 'important')
  }
  // A piece of a line can be neither moved nor shrunk.
  const loosen = (element) => {
    if (getComputedStyle(element).display === 'inline') place(element, 'display', 'inline-block')
  }
  const holders = []
  // The window takes the scrolling of <body>, unless <html> has its own.
  const last = getComputedStyle(document.documentElement).overflow === 'visible'
    ? document.body : document.documentElement
  for (let box = drawing.parentElement; box !== last; box = box.parentElement) {
    if (scrolls(box)) holders.push(box)
  }
  const rooms = holders.map((box) => [box.clientWidth, box.clientHeight])
  if (scrolls(drawing)) {
    rooms.push([drawing.clientWidth, drawing.clientHeight])
    place(drawing, 'overflow', 'visible')
  }
  if (rooms.length > 0) loosen(drawing)
  const full = measure()
  if (full === null) return null
  const shrunk = Math.min(1, ...rooms.filter(([width, height]) => width > 0 && height > 0)
    .flatMap(([width, height]) => [width / full.width, height / full.height]))
  if (shrunk < 1) {
    place(drawing, 'transform-origin', '0 0')
    place(drawing, 'scale', String(shrunk))
  }
  const beyond = (start, end, low, high) => start < low ? start - low : Math.max(0, end - high)
  for (const box of holders) {
    const away = () => {
      const [at, edge] = [measure(), box.getBoundingClientRect()]
      const [left, top] = [edge.left + box.clientLeft, edge.top + box.clientTop]
      return [beyond(at.left, at.left + at.width, left, left + box.clientWidth),
        beyond(at.top, at.top + at.height, top, top + box.clientHeight)]
    }
    if (away().every((step) => step === 0)) continue
    for (const piece of box.children) {
      loosen(piece)
      place(piece, 'translate', '0px 0px')
    }
    const [across, down] = away()
    for (const piece of box.children) place(piece, 'translate', `${-across}px ${-down}px`)
  }
  const { left, top, width, height } = measure()
  return { x: left + scrollX, y: top + scrollY, width, height, shrunk: width / full.width }
})(%d)"""

# The next drawing, and the width of every stored picture, are measured on the page as it was.
PUT_BACK = """(() => {
  for (const changed of document.querySelectorAll('[data-masc-style]')) {
    const style = changed.getAttribute('data-masc-style')
    if (style === '') changed.removeAttribute('style')
    else changed.setAttribute('style', style)
    changed.removeAttribute('data-masc-style')
  }
})()"""

PLACE_DRAWINGS = """((made) => {
  const said = (drawing) => {
    const names = (drawing.getAttribute('aria-labelledby') ?? '').split(/\\s+/)
      .map((id) => document.getElementById(id)?.textContent.trim() ?? '').filter((name) => name !== '')
    const title = drawing.localName === 'svg' ? drawing.querySelector(':scope > title')?.textContent.trim() : undefined
    return drawing.getAttribute('alt') ?? drawing.getAttribute('aria-label')
      ?? (names.length > 0 ? names.join(' ') : title ?? drawing.getAttribute('title') ?? '')
  }
  // A box in a table stayed what it was, so its first drawing says its name.
  const drawings = '[data-masc-drawing], [data-masc-file]'
  const names = new Map([...document.querySelectorAll(drawings)].map((drawing) => {
    const box = drawing.parentElement.closest('[role="img"]')
    const spoken = box !== null && box.querySelector(drawings) === drawing ? said(box) : ''
    return [drawing, spoken === '' ? said(drawing) : spoken]
  }))
  const stored = [...document.querySelectorAll('img[data-masc-file]')]
    .map((picture) => [picture, Math.round(picture.getBoundingClientRect().width)])
  for (const [picture, width] of stored) {
    if (width > 0) picture.setAttribute('width', String(width))
    picture.alt = names.get(picture)
    picture.removeAttribute('height')
    picture.removeAttribute('srcset')
    picture.setAttribute('src', picture.dataset.mascFile)
    picture.removeAttribute('data-masc-file')
  }
  made.forEach((drawn, number) => {
    const drawing = document.querySelector(`[data-masc-drawing="${number}"]`)
    if (drawn === null) return drawing.remove()
    const picture = document.createElement('img')
    picture.alt = names.get(drawing)
    picture.width = drawn.width
    picture.setAttribute('src', drawn.file)
    drawing.replaceWith(picture)
  })
  // pandoc would hand on a style sheet inside the body as if it were content.
  for (const unread of document.querySelectorAll('style, script')) unread.remove()
  // The page's own first heading already says what its title says.
  if (document.querySelector('h1') !== null) document.querySelector('title')?.remove()
  return '<!DOCTYPE html>' + document.documentElement.outerHTML
})(%s)"""


def stored_pictures(files: dict[str, str]) -> dict[str, str]:
    """The pictures that came with the page, by the digest its addresses use."""
    found: dict[str, str] = {}
    for name, path in files.items():
        folder, _, picture = name.partition("/")
        if folder == "media":
            digest, extension = os.path.splitext(picture)
            if extension not in page_browser.PICTURE_TYPES:
                raise ValueError(f"unexpected picture type in export tar: {name}")
            found[digest] = path
    return found


def data_uri(path: str) -> str:
    with open(path, "rb") as picture:
        data = base64.b64encode(picture.read()).decode("ascii")
    return f"data:{page_browser.PICTURE_TYPES[os.path.splitext(path)[1]]};base64,{data}"


def page_with_pictures(files: dict[str, str]) -> str:
    """The page as it was written, holding its stored pictures."""
    pictures = stored_pictures(files)

    def inside(address: re.Match[str]) -> str:
        path = pictures.get(address[1])
        return address[0] if path is None else data_uri(path)

    # newline="" keeps the page's own line ends.
    with open(files["page.html"], encoding="utf-8", newline="") as page:
        return PICTURE_ADDRESS.sub(inside, page.read())


def finish_loading(browser: page_browser.PageBrowser) -> None:
    """The page as the Dashboard shows it: charts drawn and pictures in place."""
    with open(CHARTS, encoding="utf-8") as charts:
        browser.run(DRAW_CHARTS % charts.read())
    browser.run(LOAD_PICTURES % json.dumps(page_browser.PAGE_URL))
    while browser.run(PICTURES_READY) is not True:
        time.sleep(PICTURES_POLL_SECONDS)


def settle(browser: page_browser.PageBrowser) -> None:
    browser.run(UNFOLD)
    finish_loading(browser)
    browser.run(NAME_MISSING_PICTURES)


def open_page(
    files: dict[str, str], workdir: str, screen: page_browser.Screen = page_browser.PAPER
) -> page_browser.PageBrowser:
    with open(files["page.html"], "rb") as page:
        return page_browser.PageBrowser(
            page.read(), stored_pictures(files), os.path.join(workdir, "browser"), screen
        )


def print_page(files: dict[str, str], workdir: str) -> bytes:
    with open_page(files, workdir) as browser:
        settle(browser)
        return browser.pdf()


@dataclass(frozen=True, slots=True)
class Readable:
    path: str  # the page with every drawing as a file
    pictures: dict[str, str]  # those files by their address
    title: str  # what the page calls itself, which it leaves out where a heading says it
    accent: page_color.Color | None


def readable_page(files: dict[str, str], workdir: str) -> Readable:
    pictures = stored_pictures(files)
    kept: dict[str, str] = {}
    placed: dict[str, str] = {}
    for digest, path in pictures.items():
        name = "media/" + os.path.basename(path)
        if path.endswith(KEPT_PICTURES):
            placed[name] = path
            for prefix in page_browser.PICTURE_PATHS:
                kept[page_browser.ORIGIN + prefix + digest] = name
    with open_page(files, workdir) as browser:
        settle(browser)
        title = str(browser.run("document.title"))
        accent = page_color.read(str(browser.run(READ_ACCENT)))
        browser.run(MARK_CHART_TABLES)
        browser.run(LEAVE_BLANKS)
        browser.run(MARK_PICTURE_BOXES)
        browser.run(SEPARATE_PIECES)
        browser.run(MARK_TABLE_HEADS)
        browser.run(KEEP_TABLE_SHAPES)
        count = browser.run(FIND_DRAWINGS % json.dumps(kept))
        if not isinstance(count, int):
            raise page_browser.PageError("the page's drawings could not be counted")
        os.makedirs(os.path.join(workdir, "media"), exist_ok=True)
        drawn: list[dict[str, str | int] | None] = []
        for number in range(count):
            match browser.run(SHOW_DRAWING % number):
                case None:
                    # A drawing without a size is a store of symbols for the others.
                    drawn.append(None)
                case {
                    "x": float() | int() as x, "y": float() | int() as y, "width": float() | int() as width,
                    "height": float() | int() as height, "shrunk": float() | int() as shrunk,
                }:
                    name = f"media/drawing-{number}.png"
                    path = os.path.join(workdir, name)
                    with open(path, "wb") as picture:
                        picture.write(browser.picture_of(x, y, width, height, shrunk))
                    placed[name] = path
                    drawn.append({"file": name, "width": round(width / shrunk)})
                case _:
                    raise page_browser.PageError("a drawing of the page could not be measured")
            browser.run(PUT_BACK)
        browser.run(NAME_LINKED_WORDS)
        page = browser.run(PLACE_DRAWINGS % json.dumps(drawn))
    if not isinstance(page, str):
        raise page_browser.PageError("the page could not be read back")
    readable = os.path.join(workdir, "readable.html")
    with open(readable, "w", encoding="utf-8") as out:
        out.write(page)
    return Readable(readable, placed, title, accent)
