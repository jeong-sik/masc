// @vitest-environment jsdom
import { afterEach, expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { openGpPrint } from '../../../../tools/alphatex/studio-web/gp-print.mjs'
import { gpPrintLayout, gpPrintPage } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { scaleRows, setDiagram } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { scaleSize } from '../../../../tools/alphatex/studio-web/gp-scale-svg.mjs'
import { downloadBlob } from '../../../../tools/alphatex/studio-web/score-download.mjs'
import { savePage } from '../../../../tools/alphatex/studio-web/score-print-page.mjs'

vi.mock('../../../../tools/alphatex/studio-web/score-download.mjs', () => ({ downloadBlob: vi.fn() }))
afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

const at = (bar, beat = 0, track = 0, voice = 0) => ({ track, staff: 0, voice, bar, beat, note: 0 })
const location = (sheet, key) => [...sheet.querySelectorAll('[data-scale-bar]')].map(g => g.getAttribute(key))
const parser = new DOMParser()
const readPage = svg => parser.parseFromString(new XMLSerializer().serializeToString(svg), 'image/svg+xml')
const transform = node => node.getAttribute('transform').match(/-?[\d.]+(?:e[+-]?\d+)?/gu).map(Number)
const open = source => openGpArchive(source, { engine, zip })
const options = {
  scales: true, title: '연습', first: 2, last: 4, tracks: [0], profile: 'score-tab', layout: '1',
  paper: 'A5', orientation: 'landscape', staff: 10, margin: 10, barNumbers: true, pageNumbers: true,
  header: '%TITLE% · %PAGE% / %PAGES%', footer: '%TRACKS%', font: 'serif',
}

function example() {
  const archive = open('\\track "One" \\instrument 25 :4 0.1 r | 0.2 r | 0.3 r'
    + ' \\track "Two" \\instrument 25 :4 2.1 r | 2.2 r | 2.3 r')
  const point = { string: 1, fret: 2, symbol: 'diamond', fill: '#aa3423', ink: '#ffffff', text: 'R' }
  const diagram = { strings: 6, first: 0, frets: 24, vertical: true, markers: true, points: [point] }
  archive.edit(setDiagram(at(0), { ...diagram, name: 'Before' }))
  archive.edit(setDiagram(at(1), { ...diagram, name: 'Scale <script>test</script>' }))
  archive.edit(setDiagram(at(1, 0, 1), { ...diagram, name: 'Second guitar' }))
  archive.edit(editBeat(at(1), 'voice', { duration: 'Half' }))
  archive.edit(setDiagram(at(1, 0, 0, 1), { ...diagram, name: 'Second voice' }))
  archive.edit(setDiagram(at(2, 1), { ...diagram, name: 'Wide', vertical: false }))
  archive.edit(editMeasure(2, 'duplicate'))
  return open(archive.current.bytes).current
}

it('appends selected written occurrences including a shared row, without changing part notation or score data', () => {
  const { score, tree } = example()
  const original = engine.model.JsonConverter.scoreToJson(score), diagrams = scaleRows(tree)
  const before = gpPrintLayout(engine, score, { ...options, scales: false }, tree)
  const book = gpPrintLayout(engine, score, options, tree)
  expect(book.scorePages).toBe(before.pages.length)
  expect(book.pages.length).toBeGreaterThan(book.scorePages)
  for (let index = 0; index < book.scorePages; index++) {
    const page = gpPrintPage(book, options, index)
    expect(page.querySelector('[data-first-bar]')).not.toBeNull()
    expect(page.querySelector('[data-scale-bar]')).toBeNull()
    expect(page.querySelector('[data-page-text=header]').textContent)
      .toBe('연습 · ' + (index + 1) + ' / ' + book.pages.length)
  }
  const sheets = book.pages.slice(book.scorePages).map((_, i) => readPage(gpPrintPage(book, options, book.scorePages + i)))
  expect(sheets.flatMap(sheet => location(sheet, 'data-scale-bar'))).toEqual(['2', '2', '3', '4'])
  expect(sheets.flatMap(sheet => location(sheet, 'data-scale-voice'))).toEqual(['1', '2', '1', '1'])
  expect(sheets.flatMap(sheet => location(sheet, 'data-scale-beat'))).toEqual(['1', '1', '2', '2'])
  for (const [i, sheet] of sheets.entries()) {
    expect(sheet.documentElement.getAttribute('data-appendix')).toBe('scales')
    expect(sheet.querySelector('script, [data-first-bar], [role=button]')).toBeNull()
    expect(sheet.querySelectorAll('path[fill="#aa3423"]').length).toBe(sheet.querySelectorAll('[data-scale-bar]').length)
    expect(sheet.querySelector('[data-page-text=footer]').textContent).toBe('One')
    expect(sheet.querySelector('text[fill="#ffffff"]').textContent).toBe('R')
    const placed = []
    for (const [j, group] of [...sheet.querySelectorAll('[data-scale-bar]')].entries()) {
      const [x, y] = transform(group)
      const [dx, dy, scale] = transform(group.querySelector('[role=img]'))
      const size = scaleSize(book.pages[book.scorePages + i][j].diagram)
      const right = x + dx + size.width * scale, bottom = y + dy + size.height * scale
      expect(x + dx).toBeGreaterThanOrEqual(book.left - 0.001)
      expect(right).toBeLessThanOrEqual(book.width - book.right + 0.001)
      expect(y).toBeGreaterThan(book.top + book.text.top)
      expect(bottom).toBeLessThanOrEqual(book.height - book.bottom - book.text.bottom + 0.001)
      expect(placed.every(prev => prev.right <= x || prev.bottom <= y)).toBe(true)
      placed.push({ right, bottom })
    }
  }
  expect(sheets[0].documentElement.textContent).toContain('Scale <script>test</script>')
  expect(sheets.at(-1).documentElement.textContent).toContain('Wide')
  expect(engine.model.JsonConverter.scoreToJson(score)).toEqual(original)
  expect(scaleRows(tree)).toEqual(diagrams)
})

it('keeps part ordering across multiple tracks and skips the appendix if the selected range has none', () => {
  const { score, tree } = example()
  const all = { ...options, tracks: [0, 1], last: 2, paper: 'A3', staff: 6 }
  const book = gpPrintLayout(engine, score, all, tree)
  const parts = book.pages.slice(book.scorePages)
    .flatMap((_, i) => location(gpPrintPage(book, all, book.scorePages + i), 'data-scale-track'))
  expect(parts).toEqual(['1', '1', '2'])
  const empty = gpPrintLayout(engine, score, { ...options, tracks: [1], first: 3 }, tree)
  expect(empty.pages.length).toBe(empty.scorePages)
  expect(() => gpPrintLayout(engine, score, options)).toThrow(/음계도/)
})

it('keeps GP chord shapes on the score while restricting a printed excerpt to the referenced diagrams', () => {
  const archive = open('\\track "Guitar" \\instrument 25 :1 0.1 | :1 1.1')
  const shape = { strings: [1, 1, 2, 3, 3, 1], firstFret: 1,
    fingers: ['Index', 'Index', 'Middle', 'Pinky', 'Ring', 'Index'] }
  archive.edit(setChord(at(0), { ...shape, name: 'First shape' }))
  archive.edit(setChord(at(1), { ...shape, name: 'Second shape' }))
  archive.edit(setDiagram(at(1), { strings: 6, first: 0, frets: 5, vertical: false,
    markers: true, points: [], name: 'Practice board' }))
  const { score, tree } = open(archive.current.bytes).current
  score.stylesheet.globalDisplayChordDiagramsOnTop = true
  score.stylesheet.globalDisplayChordDiagramsInScore = false
  score.stylesheet.perTrackChordDiagramsOnTop = new Map([[0, true]])
  const original = engine.model.JsonConverter.scoreToJson(score)
  const range = { ...options, last: 2, staff: 7, paper: 'A4' }
  const excerpt = gpPrintLayout(engine, score, range, tree)
  const sheet = gpPrintPage(excerpt, range, 0)
  expect(sheet.textContent).not.toContain('First shape')
  expect(sheet.textContent).toContain('Second shape')
  expect(sheet.textContent).toContain(String.fromCodePoint(engine.model.MusicFontSymbol.FretboardFilledCircle))
  expect(sheet.textContent).not.toContain('Practice board')
  const appendix = gpPrintPage(excerpt, range, excerpt.scorePages)
  expect(appendix.textContent).toContain('Practice board')
  expect(appendix.textContent).not.toContain('Second shape')
  const full = { ...range, first: 1 }
  const whole = gpPrintPage(gpPrintLayout(engine, score, full, tree), full, 0)
  expect(whole.textContent).toContain('First shape')
  expect(whole.textContent).toContain('Second shape')
  expect(engine.model.JsonConverter.scoreToJson(score)).toEqual(original)
})

function svgOf(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(parser.parseFromString(reader.result, 'image/svg+xml'))
    reader.onerror = () => reject(reader.error)
    reader.readAsText(file)
  })
}

it('exports the final diagram and its page number as SVG and sends that vector to the PNG encoder', async () => {
  const { score, tree } = example()
  const book = gpPrintLayout(engine, score, options, tree)
  const last = book.pages.length - 1
  const save = format => savePage(book, options, last, format, '/font.woff2', new AbortController().signal, gpPrintPage)
  vi.stubGlobal('fetch', async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(1) }))
  vi.stubGlobal('FontFace', class { async load() { return this } })
  await save('svg')
  const [file, name] = downloadBlob.mock.calls[0]
  expect(name).toBe('연습-' + book.pages.length + '.svg')
  const svg = await svgOf(file)
  expect(svg.querySelector('[data-page-text=header]').textContent)
    .toBe('연습 · ' + book.pages.length + ' / ' + book.pages.length)
  expect(location(svg, 'data-scale-bar').at(-1)).toBe('4')
  let raster
  vi.stubGlobal('URL', class extends URL {
    static createObjectURL(source) { raster = source; return 'blob:diagram' }
    static revokeObjectURL() {}
  })
  vi.stubGlobal('Image', class { async decode() {} })
  const encoded = new Blob(['ok'], { type: 'image/png' })
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({ drawImage: vi.fn() })
  vi.spyOn(HTMLCanvasElement.prototype, 'toBlob').mockImplementation(done => done(encoded))
  await save('png')
  const source = await svgOf(raster)
  expect(location(source, 'data-scale-bar')).toEqual(location(svg, 'data-scale-bar'))
  expect(Number(source.documentElement.getAttribute('width'))).toBe(Math.round(210 * 300 / 25.4))
  expect(downloadBlob.mock.calls[1][0]).toBe(encoded)
})

it('keeps a selected diagram after changing margins, prints it last and removes it when unchecked', async () => {
  const { tree, score } = example()
  const host = document.createElement('section')
  document.body.append(host)
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  const close = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'close')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', { configurable: true, value() { this.open = true } })
  Object.defineProperty(HTMLDialogElement.prototype, 'close', { configurable: true, value() { this.open = false } })
  const fonts = Object.getOwnPropertyDescriptor(document, 'fonts')
  Object.defineProperty(document, 'fonts', { configurable: true, value: { load: async () => [{}] } })
  const print = vi.spyOn(window, 'print').mockImplementation(() => {})
  const signal = new AbortController().signal
  const bridge = { notationEngine: engine, signal }
  const panel = openGpPrint(host, { bridge, tree, score, track: 0, selection: { first: 1, last: 3 }, closed() {} })
  onTestFinished(() => {
    window.dispatchEvent(new Event('afterprint'))
    panel.destroy()
    host.remove()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'showModal')
    if (close) Object.defineProperty(HTMLDialogElement.prototype, 'close', close)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'close')
    if (fonts) Object.defineProperty(document, 'fonts', fonts)
    else Reflect.deleteProperty(document, 'fonts')
  })
  const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
  const ui = key => host.querySelector('[data-gp-print="' + key + '"]')
  await frame()
  expect(ui('scales').checked).toBe(false)
  ui('scales').click()
  await frame()
  ui('preview').dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true }))
  const last = ui('preview').querySelector('[data-scale-bar]')
  expect(last).not.toBeNull()
  ui('margin').value = '20'
  ui('margin').dispatchEvent(new Event('input', { bubbles: true }))
  await frame()
  expect(location(ui('preview'), 'data-scale-bar')).toContain(last.dataset.scaleBar)
  ui('print').click()
  await vi.waitFor(() => expect(print).toHaveBeenCalledOnce())
  const batch = document.querySelector('body > .ms-print-batch')
  expect(batch.firstElementChild.querySelector('[data-first-bar]')).not.toBeNull()
  expect(batch.lastElementChild.dataset.appendix).toBe('scales')
  expect(location(batch, 'data-scale-bar')).toEqual(['2', '2', '3', '4'])
  window.dispatchEvent(new Event('afterprint'))
  ui('scales').click()
  await frame()
  expect(ui('preview').querySelector('[data-appendix]')).toBeNull()
  expect(ui('preview').querySelector('[data-first-bar]')).not.toBeNull()
})
