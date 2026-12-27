import { paintScore } from './score-engraving.mjs'
import { staffSpace } from './score-layout.mjs'
import { printPapers } from './score-print-layout.mjs'

export function fillPaperSizes(select) {
  for (const name of printPapers.keys()) {
    const option = document.createElement('option')
    option.value = option.textContent = name
    select.append(option)
  }
}

const ns = 'http://www.w3.org/2000/svg'
export const scorePrintFont = 'MASC Bravura'
const musicSize = 4 * staffSpace
const pixelsPerMm = 300 / 25.4

function add(parent, tag, attributes, content) {
  const el = document.createElementNS(ns, tag)
  for (const [key, value] of Object.entries(attributes)) el.setAttribute(key, String(value))
  if (content !== undefined) el.textContent = content
  parent.append(el)
  return el
}

function label(sheet, name, x, y, size, room, anchor = 'start') {
  const text = add(sheet, 'text', { x, y, 'font-size': size, 'text-anchor': anchor }, name)
  if (name.length * size > room) {
    text.setAttribute('textLength', String(room))
    text.setAttribute('lengthAdjust', 'spacingAndGlyphs')
  }
  return text
}

// Paper and downloads must work without the editor's theme, stylesheet or
// overlays. Keep each piece of notation as a vector, including the TAB halo.
function stave(sheet, part, barNumbers) {
  const { x, y, state, page, scale } = part
  const group = add(sheet, 'g', { transform: 'translate(' + x + ' ' + y + ') scale(' + scale + ')' })
  paintScore(group, page, state)
  const drawing = group.firstElementChild
  drawing.querySelectorAll('.ms-sheet-range,.ms-sheet-hit,.ms-sheet-markers').forEach(el => el.remove())
  if (!barNumbers) drawing.querySelectorAll('.ms-sheet-bar-number').forEach(el => el.remove())
  const styles = [
    ['.ms-sheet-glyph', { 'font-family': scorePrintFont, 'font-size': musicSize }],
    ['.ms-sheet-rules', { color: '#555' }],
    ['.ms-sheet-dynamic,.ms-sheet-bar-number,.ms-sheet-tuplet', { 'font-family': 'Georgia,serif', 'font-style': 'italic', 'font-weight': 600 }],
    ['.ms-sheet-dynamic', { 'font-size': 14 }],
    ['.ms-sheet-tab', { 'font-size': 15, 'font-weight': 700 }],
    ['.ms-sheet-degree', { 'font-size': 18, 'font-weight': 600 }],
    ['.ms-sheet-alter', { 'font-size': 15, 'font-weight': 500 }],
    ['.ms-sheet-harmony', { 'font-weight': 600 }],
    ['.ms-sheet-number,.ms-sheet-unplaced', {
      'font-family': 'monospace', 'font-weight': 600, 'font-size': 13, stroke: 'white',
      'stroke-width': 4, 'stroke-linejoin': 'round', 'paint-order': 'stroke fill',
    }],
    ['.ms-sheet-unplaced,.ms-sheet-fine', { 'font-size': 11 }],
  ]
  for (const [selector, attrs] of styles) {
    for (const node of drawing.querySelectorAll(selector))
      for (const [name, value] of Object.entries(attrs)) node.setAttribute(name, String(value))
  }
  drawing.removeAttribute('class')
  drawing.querySelectorAll('[class]').forEach(el => el.removeAttribute('class'))
  drawing.querySelectorAll('[data-note-id]').forEach(el => el.removeAttribute('data-note-id'))
}

export function paperPage({ width, height, widthMm, heightMm }, title, index) {
  const sheet = add(document.createDocumentFragment(), 'svg', {
    width: widthMm + 'mm', height: heightMm + 'mm', viewBox: '0 0 ' + width + ' ' + height,
    color: '#161616', fill: '#161616', 'font-family': 'system-ui,sans-serif', 'font-size': 12,
    role: 'img', 'aria-label': title + ' · ' + (index + 1) + '쪽',
  })
  add(sheet, 'rect', { x: 0, y: 0, width, height, fill: 'white' })
  return sheet
}

export function printPage(book, { title, credit, pageNumbers, barNumbers }, index) {
  const { pages, width, height, inset } = book
  const sheet = paperPage(book, title, index)
  const room = width - 2 * inset
  label(sheet, title, width / 2, inset + 32, 28, room, 'middle').setAttribute('font-weight', 'bold')
  const first = pages[index][0]
  const tick = first.page.rows[0].bars[0].startTick
  const tempo = first.state.song.tempos?.findLast(t => t.tick <= tick)
  if (tempo) label(sheet, Math.round(tempo.bpm) + ' BPM', inset, inset + 57, 14, room / 3)
  label(sheet, credit, width - inset, inset + 57, 14, room * 2 / 3, 'end')
  add(sheet, 'line', { x1: inset, y1: inset + 67, x2: width - inset, y2: inset + 67, stroke: '#999' })
  for (const part of pages[index]) {
    const { track, instrument, fretboard } = part.state
    const capo = fretboard.stringed && instrument.capo ? ' · Capo ' + instrument.capo : ''
    label(sheet, track.name + capo, inset, part.y - 3, 14, room).setAttribute('font-weight', 600)
    stave(sheet, part, barNumbers)
  }
  if (pageNumbers) label(sheet, (index + 1) + ' / ' + pages.length, width / 2, height - inset - 6, 13, room, 'middle')
  return sheet
}

// The original document stays mounted. An afterprint event can arrive
// after print() returns. Closing the preview also disposes an abandoned job.
export async function printBook(book, options, signal, drawPage = printPage) {
  const faces = await document.fonts.load(musicSize + 'px "' + scorePrintFont + '"')
  signal.throwIfAborted()
  if (!faces.length) throw new Error('악보 글꼴을 불러오지 못했습니다.')
  const batch = document.createElement('div')
  batch.className = 'ms-print-batch'
  batch.dataset.paper = book.paper
  batch.dataset.orientation = book.orientation
  book.pages.forEach((_, i) => batch.append(drawPage(book, options, i)))
  function cleanup() {
    window.removeEventListener('afterprint', cleanup)
    signal.removeEventListener('abort', cleanup)
    batch.remove()
    batch.replaceChildren()
  }
  window.addEventListener('afterprint', cleanup)
  signal.addEventListener('abort', cleanup)
  document.body.append(batch)
  try {
    window.print()
    return cleanup
  } catch (error) {
    cleanup()
    throw error
  }
}

async function musicFont(url, signal) {
  if (!url) throw new Error('악보 글꼴을 제공하는 Dashboard에서 내보내세요.')
  const response = await fetch(url, { mode: 'same-origin', signal })
  if (!response.ok) throw new Error('악보 글꼴을 불러오지 못했습니다. HTTP ' + response.status)
  const bytes = await response.arrayBuffer()
  signal.throwIfAborted()
  await new FontFace(scorePrintFont, bytes).load()
  signal.throwIfAborted()
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onerror = () => reject(reader.error)
    reader.onload = () => resolve(reader.result)
    reader.readAsDataURL(new Blob([bytes], { type: 'font/woff2' }))
  })
}

async function rasterize(svg, width, height, signal) {
  const image = new Image()
  const url = URL.createObjectURL(svg)
  // A large page can still be decoding when the preview closes.
  // Detach it and release the URL as soon as the user cancels.
  function cancel() {
    image.removeAttribute('src')
    URL.revokeObjectURL(url)
  }
  signal.addEventListener('abort', cancel, { once: true })
  try {
    image.src = url
    await image.decode()
    signal.throwIfAborted()
    const canvas = document.createElement('canvas')
    canvas.width = width
    canvas.height = height
    const context = canvas.getContext('2d')
    if (!context) throw new Error('이 브라우저에서 PNG를 만들 수 없습니다.')
    context.drawImage(image, 0, 0)
    return await new Promise((resolve, reject) => canvas.toBlob(blob => {
      if (blob) resolve(blob)
      else reject(new Error('PNG 파일을 만들지 못했습니다.'))
    }, 'image/png'))
  } finally {
    signal.removeEventListener('abort', cancel)
    if (!signal.aborted) URL.revokeObjectURL(url)
  }
}

export async function savePage(book, options, index, format, fontUrl, signal, drawPage = printPage) {
  const source = await musicFont(fontUrl, signal)
  signal.throwIfAborted()
  const page = drawPage(book, options, index)
  add(page, 'style', {}, '@font-face{font-family:"' + scorePrintFont + '";src:url("' + source + '") format("woff2")}')
  const width = Math.round(book.widthMm * pixelsPerMm), height = Math.round(book.heightMm * pixelsPerMm)
  if (format === 'png') {
    page.setAttribute('width', String(width))
    page.setAttribute('height', String(height))
  }
  const svg = new Blob([new XMLSerializer().serializeToString(page)], { type: 'image/svg+xml' })
  const file = format === 'png' ? await rasterize(svg, width, height, signal) : svg
  signal.throwIfAborted()
  const anchor = document.createElement('a')
  const url = URL.createObjectURL(file)
  try {
    anchor.href = url
    anchor.download = (options.title || 'score') + '-' + (index + 1) + '.' + format
    anchor.click()
  } finally {
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
}
