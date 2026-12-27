import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { afterEach, expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { readScore } from '../../../../tools/alphatex/score-reader.mjs'
import { studioGp } from '../../../../tools/alphatex/studio-web/gp-staff-input.mjs'
import { openGpPrint } from '../../../../tools/alphatex/studio-web/gp-print.mjs'

const fontUrl = '/dashboard/assets/Bravura.woff2'
const symbols = engine.model.MusicFontSymbol
const nextFrame = () => new Promise(resolve => requestAnimationFrame(resolve))
const batch = () => document.querySelector('body > .ms-print-batch')
const snapshot = score => engine.model.JsonConverter.scoreToJson(score)

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function fixture(count) {
  const bars = note => Array(count).fill(':4 ' + note + ' r r r').join(' | ')
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Guitar" \\instrument 25 \\voice ' + bars('0.1') + ' \\voice ' + bars('3.6') +
    ' \\track "Keyboard" \\staff{score} \\tuning piano \\instrument acousticgrandpiano ' + bars('c4'), new engine.Settings())
  const score = input.readScore()
  score.title = 'Study'
  score.masterBars[0].isRepeatStart = true
  score.masterBars[1].repeatCount = 2
  const bytes = studioGp(engine, zip, score)
  // Print the score read back from the file. The editable XML tree is
  // covered by the archive tests in a case-sensitive XML DOM.
  const { score: current } = readScore(bytes)
  expect(current.tracks[1].staves[0].isStringed).toBe(false)
  current.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].isStaccato = true
  return current
}

function editor(count = 2, { profile = 'score', prepare, tracks, selection } = {}) {
  const score = fixture(count)
  prepare?.(score)
  const before = snapshot(score)
  const host = document.createElement('div')
  document.body.append(host)
  const closed = vi.fn(), lifetime = new AbortController()
  const bridge = { signal: lifetime.signal, scoreFontUrl: fontUrl, notationEngine: engine }
  const panel = openGpPrint(host, { bridge, score, profile, track: 0, tracks, selection, title: 'Original', closed })
  onTestFinished(() => {
    panel.destroy()
    host.remove()
  })
  const field = key => host.querySelector('[data-gp-print="' + key + '"]')
  const press = key => field(key).click()
  const change = (key, value) => {
    const el = field(key)
    el.value = String(value)
    el.dispatchEvent(new Event(el.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  async function preview() {
    await nextFrame()
    const svg = field('preview').querySelector('svg')
    if (!svg) throw new Error('Could not preview GP · ' + field('status').textContent)
    return svg
  }
  return { host, score, before, lifetime, closed, panel, field, press, change, preview }
}

const glyphs = node => Array.from(node.querySelectorAll('g[font-family="MASC Bravura"] > text'))
  .flatMap(text => Array.from(text.textContent, character => character.codePointAt(0)))
const bars = node => [...node.querySelectorAll('[data-first-bar]')].flatMap(row => {
  const first = Number(row.dataset.firstBar), last = Number(row.dataset.lastBar)
  return Array.from({ length: last + 1 - first }, (_, i) => first + i)
})

it('renders both GP voices, the edited staccato and the written repeat once without touching the editable score', async () => {
  const { score, before, press, change, preview, closed } = editor()
  const page = await preview()
  const heads = glyphs(page)
  expect(bars(page)).toEqual([1, 2])
  expect(heads).toContain(symbols.RepeatDot)
  expect(heads).toContain(symbols.ArticStaccatoAbove)
  const voices = score.tracks[0].staves[0].bars[0].voices
  expect(voices).toHaveLength(2)
  expect(heads.filter(code => code === symbols.NoteheadBlack)).toHaveLength(voices.length * 2)
  const title = '서주 <script>test</script> & 악보'
  change('title', title)
  change('profile', 'tab')
  press('all')
  const mixed = await preview()
  expect(mixed.querySelector('script')).toBeNull()
  expect(mixed.textContent).toContain(title)
  expect(glyphs(mixed)).toContain(symbols.SixStringTabClef)
  expect(glyphs(mixed)).toContain(symbols.NoteheadBlack)
  press('current')
  expect(glyphs(await preview())).not.toContain(symbols.NoteheadBlack)
  press('close')
  expect(snapshot(score)).toEqual(before)
  expect(closed).toHaveBeenCalledOnce()
})

it('starts with the saved staff and keeps the original breaks when an excerpt begins mid-system', async () => {
  const { score, before, change, preview } = editor(6, {
    profile: 'score-tab',
    prepare(score) {
      const track = score.tracks[0]
      track.systemsLayout = [3, 2, 1]
      track.staves[0].showStandardNotation = false
      track.staves[0].showTablature = true
    },
  })
  change('first', 2)
  change('last', 5)
  change('layout', 'source')
  const excerpt = await preview()
  const ranges = [...excerpt.querySelectorAll('[data-first-bar]')].map(row =>
    [Number(row.dataset.firstBar), Number(row.dataset.lastBar)])
  expect(ranges).toEqual([[2, 3], [4, 5]])
  expect(glyphs(excerpt)).toContain(symbols.SixStringTabClef)
  expect(glyphs(excerpt)).not.toContain(symbols.NoteheadBlack)
  change('profile', 'score-tab')
  const both = glyphs(await preview())
  expect(both).toContain(symbols.NoteheadBlack)
  expect(both).toContain(symbols.SixStringTabClef)
  expect(snapshot(score)).toEqual(before)
})

function printer(load = async () => [{}]) {
  const old = Object.getOwnPropertyDescriptor(document, 'fonts')
  Object.defineProperty(document, 'fonts', { configurable: true, value: { load } })
  onTestFinished(() => {
    if (old) Object.defineProperty(document, 'fonts', old)
    else Reflect.deleteProperty(document, 'fonts')
  })
  const print = vi.fn()
  vi.stubGlobal('print', print)
  return print
}

it('prints the chosen written bars across whole systems and cleans up after a print, error or editor abort', async () => {
  const { press, field, change, host, preview, lifetime, closed, panel } = editor(10)
  const print = printer()
  press('all')
  change('layout', '1')
  change('orientation', 'landscape')
  change('staff', 10)
  change('first', 2)
  change('last', 9)
  const first = await preview()
  expect(first.getAttribute('width')).toBe('297mm')
  expect(first.dataset.tracks).toBe('0 1')
  expect(field('next').disabled).toBe(false)
  press('next')
  const next = await preview()
  expect(bars(next)[0]).toBe(bars(first).at(-1) + 1)
  const outside = vi.fn()
  host.addEventListener('keydown', outside)
  const shortcut = new KeyboardEvent('keydown', { code: 'KeyP', metaKey: true, bubbles: true, cancelable: true })
  field('preview').dispatchEvent(shortcut)
  expect(shortcut.defaultPrevented).toBe(true)
  expect(outside).not.toHaveBeenCalled()
  await vi.waitFor(() => expect(print).toHaveBeenCalledOnce())
  expect(batch().children.length).toBeGreaterThan(1)
  expect(bars(batch())).toEqual([2, 3, 4, 5, 6, 7, 8, 9])
  for (const sheet of batch().children) {
    expect(sheet.getAttribute('width')).toBe('297mm')
    for (const row of sheet.querySelectorAll('[data-first-bar]')) {
      expect(row.dataset.firstBar).toBe(row.dataset.lastBar)
      expect(glyphs(row).filter(code => code === symbols.NoteheadBlack)).toHaveLength(3)
    }
  }
  window.dispatchEvent(new Event('afterprint'))
  expect(batch()).toBeNull()
  expect(field('preview').firstElementChild).toBe(next)
  const failure = new Error('No printer')
  print.mockImplementationOnce(() => { throw failure })
  press('print')
  await vi.waitFor(() => expect(field('status').textContent).toBe(failure.message))
  expect(batch()).toBeNull()
  press('print')
  await vi.waitFor(() => expect(print).toHaveBeenCalledTimes(3))
  lifetime.abort()
  panel.destroy()
  expect(batch()).toBeNull()
  expect(host.querySelector('dialog')).toBeNull()
  expect(closed).toHaveBeenCalledOnce()
})

it('blocks stale exports on empty tracks, invalid ranges or incomplete render, and recovers on correction', async () => {
  const { field, press, change, preview } = editor()
  await preview()
  const invalid = async () => {
    await nextFrame()
    expect(field('preview').firstElementChild).toBeNull()
    for (const name of ['print', 'svg', 'png']) expect(field(name).disabled).toBe(true)
    expect(field('status').textContent).not.toBe('')
  }
  field('tracks').querySelector('input').click()
  await invalid()
  press('current')
  change('first', 3)
  await invalid()
  const renderer = engine.rendering.ScoreRenderer.prototype
  const dispose = vi.spyOn(renderer, 'destroy')
  vi.spyOn(renderer, 'renderScore').mockImplementationOnce(function () { this.renderFinished.trigger({}) })
  change('first', 1)
  await invalid()
  expect(dispose).toHaveBeenCalledOnce()
  change('last', 1)
  expect(bars(await preview())).toEqual([1])
  expect(field('print').disabled).toBe(false)
})

function downloads(url = 'blob:print') {
  const font = readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/font/Bravura.woff2'))
  const fetch = vi.fn(async () => new Response(font))
  vi.stubGlobal('fetch', fetch)
  vi.stubGlobal('FontFace', class { async load() { return this } })
  const create = vi.spyOn(URL, 'createObjectURL').mockReturnValue(url)
  const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
  return { create, click, fetch, font }
}

it('embeds the score font and the displayed GP systems in SVG and rasterizes that same page at print resolution', async () => {
  const { field, press, change, preview } = editor(10)
  change('layout', '1')
  change('profile', 'score-tab')
  await preview()
  expect(field('next').disabled).toBe(false)
  press('next')
  const displayed = await preview()
  const { create, click, font } = downloads()
  press('svg')
  await vi.waitFor(() => expect(click).toHaveBeenCalledOnce())
  const file = create.mock.calls[0][0]
  const page = new DOMParser().parseFromString(await file.text(), 'image/svg+xml')
  expect(file.type).toBe('image/svg+xml')
  expect(bars(page)).toEqual(bars(displayed))
  expect(glyphs(page)).toEqual(glyphs(displayed))
  const data = page.querySelector('style').textContent.split('base64,')[1].split('"')[0]
  expect(Buffer.from(data, 'base64').equals(font)).toBe(true)

  const drawImage = vi.fn()
  vi.stubGlobal('Image', class { async decode() {} })
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({ drawImage })
  const encoded = new Blob([new Uint8Array([1])], { type: 'image/png' })
  const encode = vi.spyOn(HTMLCanvasElement.prototype, 'toBlob').mockImplementation(done => done(encoded))
  press('png')
  await vi.waitFor(() => expect(click).toHaveBeenCalledTimes(2))
  const raster = new DOMParser().parseFromString(await create.mock.calls[1][0].text(), 'image/svg+xml')
  expect(bars(raster)).toEqual(bars(displayed))
  expect(Number(raster.documentElement.getAttribute('width'))).toBe(Math.round(210 * 300 / 25.4))
  expect(drawImage).toHaveBeenCalledOnce()
  expect(encode).toHaveBeenCalledWith(expect.any(Function), 'image/png')
  expect(create.mock.calls[2][0]).toBe(encoded)
})

it('cancel closes immediately and discards a late font response without downloading', async () => {
  const { press, preview, closed, host, panel } = editor()
  await preview()
  const { fetch, click, font } = downloads()
  let finish
  fetch.mockReturnValueOnce(new Promise(resolve => { finish = resolve }))
  press('svg')
  const [, { signal }] = fetch.mock.calls[0]
  host.querySelector('dialog').dispatchEvent(new Event('cancel', { cancelable: true }))
  expect(signal.aborted).toBe(true)
  finish(new Response(font))
  await nextFrame()
  expect(click).not.toHaveBeenCalled()
  panel.destroy()
  expect(closed).toHaveBeenCalledOnce()
})

it('releases a pending raster page on close before the image decoder finishes', async () => {
  const { press, preview } = editor()
  await preview()
  const url = 'blob:pending'
  const { click } = downloads(url)
  const revoke = vi.spyOn(URL, 'revokeObjectURL')
  let finish
  const decode = vi.fn(() => new Promise(resolve => { finish = resolve }))
  const detach = vi.fn()
  vi.stubGlobal('Image', class { decode = decode; removeAttribute = detach })
  press('png')
  await vi.waitFor(() => expect(decode).toHaveBeenCalledOnce())
  press('close')
  expect(detach).toHaveBeenCalledWith('src')
  expect(revoke).toHaveBeenCalledWith(url)
  finish()
  await nextFrame()
  expect(click).not.toHaveBeenCalled()
  expect(revoke.mock.calls.filter(([released]) => released === url)).toHaveLength(1)
})

it('uses the visible parts and custom line breaks for both preview and the browser print job', async () => {
  const { score, before, field, press, change, preview } = editor(8, {
    tracks: [0, 1], selection: { first: 1, last: 6 },
    prepare(score) { score.music = '작곡자' },
  })
  const print = printer()
  change('paper', 'A3')
  change('staff', 5)
  change('layout', 'custom')
  change('barsPerRow', 3)
  change('breakAfter', '3')
  change('keepAfter', '6')
  press('separateMargins')
  change('marginLeft', 18)
  change('marginRight', 7)
  change('font', 'serif')
  change('textScale', 125)
  change('header', '%TITLE% · %MUSIC%')
  const first = await preview()
  expect(first.dataset.tracks).toBe('0 1')
  expect(first.getAttribute('width')).toBe('297mm')
  const heading = first.querySelector('[data-page-text=header]')
  expect(heading.textContent).toBe('Study · 작곡자')
  expect(Number(heading.getAttribute('x'))).toBeCloseTo(Number(first.getAttribute('viewBox').split(' ')[2]) * 18 / 297)
  expect(Number(heading.getAttribute('font-size'))).toBe(15)
  press('print')
  await vi.waitFor(() => expect(print).toHaveBeenCalledOnce())
  const rows = [...batch().querySelectorAll('[data-first-bar]')]
  expect(rows.map(row => [Number(row.dataset.firstBar), Number(row.dataset.lastBar)]))
    .toEqual([[2, 3], [4, 5], [6, 7]])
  for (const svg of batch().children)
    expect(svg.querySelector('[data-page-text=header]').textContent).toBe(heading.textContent)
  window.dispatchEvent(new Event('afterprint'))
  change('keepAfter', '3')
  await nextFrame()
  expect(field('svg').disabled).toBe(true)
  expect(field('preview').children.length).toBe(0)
  change('keepAfter', '')
  press('current')
  expect((await preview()).dataset.tracks).toBe('0')
  expect(snapshot(score)).toEqual(before)
})

it('selects a page in a horizontal strip and grid and downloads precisely the selected SVG', async () => {
  const { press, field, change, preview } = editor(10)
  change('layout', '1')
  change('orientation', 'landscape')
  change('paper', 'A5')
  change('staff', 10)
  press('all')
  await preview()
  press('next')
  const second = await preview()
  const pages = field('preview')
  const selected = () => pages.querySelector('[aria-current=page] svg')
  change('view', 'row')
  expect(bars(selected())).toEqual(bars(second))
  expect(pages.querySelectorAll('svg').length).toBeGreaterThan(1)
  expect(pages.querySelectorAll('button').length).toBeGreaterThan(2)
  change('view', 'grid')
  expect(bars(selected())).toEqual(bars(second))
  const buttons = pages.querySelectorAll('button')
  buttons[buttons.length - 1].click()
  const last = selected()
  expect(bars(last).at(-1)).toBe(10)
  expect(field('next').disabled).toBe(true)
  const { click, create } = downloads()
  press('svg')
  await vi.waitFor(() => expect(click).toHaveBeenCalledOnce())
  const page = new DOMParser().parseFromString(await create.mock.calls[0][0].text(), 'image/svg+xml')
  expect(bars(page)).toEqual(bars(last))
  expect(glyphs(page)).toEqual(glyphs(last))
  expect(page.querySelector('[data-page-text=number]').textContent)
    .toBe(last.querySelector('[data-page-text=number]').textContent)
  change('view', 'page')
  expect(bars(await preview())).toEqual(bars(last))
})

it('keeps the selected system during layout edits and ignores a former grid viewport after it closes', async () => {
  const { press, field, change, preview } = editor(10)
  change('layout', '1')
  change('paper', 'A5')
  change('orientation', 'landscape')
  change('staff', 10)
  press('all')
  await preview()
  const changes = []
  vi.stubGlobal('IntersectionObserver', class {
    constructor(callback) { changes.push(callback) }
    observe() {}
    disconnect() {}
  })
  change('view', 'grid')
  const host = field('preview')
  const old = [...host.querySelectorAll('button')].at(-1)
  expect(old.querySelector('svg')).toBeNull()
  changes[0]([{ target: old, isIntersecting: true }])
  expect(bars(old).at(-1)).toBe(10)
  changes[0]([{ target: old, isIntersecting: false }])
  expect(old.querySelector('svg')).toBeNull()
  host.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true }))
  const first = bars(old)[0]
  change('header', '쪽 %PAGE%')
  await nextFrame()
  const selected = host.querySelector('[aria-current=page]')
  expect(bars(selected)).toContain(first)
  expect(selected.querySelector('[data-page-text=header]').textContent).toContain('쪽')
  change('view', 'page')
  const current = host.firstElementChild
  changes[0]([{ target: old, isIntersecting: true }])
  expect(host.firstElementChild).toBe(current)
  expect(bars(current)).toContain(first)
})

it('inserts a credit token where the cursor is and allows hiding the automatic page number', async () => {
  const { press, field, change, preview } = editor(2, { tracks: [1], prepare(score) { score.artist = '연주자' } })
  change('header', 'A / B')
  field('header').setSelectionRange(0, 1)
  change('token', '%ARTIST%')
  press('addHeader')
  press('pageNumbers')
  const page = await preview()
  expect(page.querySelector('[data-page-text=header]').textContent).toBe('연주자 / B')
  expect(page.querySelector('[data-page-text=number]')).toBeNull()
  expect(page.dataset.tracks).toBe('1')
})

it('prints a TAB part alongside a standard staff and places full part names on selected systems', async () => {
  const { press, field, change, preview, score, before } = editor(2, { tracks: [0, 1] })
  change('paper', 'A3')
  change('staff', 5)
  change('layout', '1')
  change('trackNames', 'all')
  const part = index => field('tracks').querySelector('[data-gp-print-profile="' + index + '"]')
  const guitar = value => {
    part(0).value = value
    part(0).dispatchEvent(new Event('change', { bubbles: true }))
  }
  guitar('tab')
  const page = await preview()
  const rows = page.querySelectorAll('[data-first-bar]')
  expect(rows).toHaveLength(2)
  for (const row of rows) {
    expect(glyphs(row)).toContain(symbols.SixStringTabClef)
    expect(glyphs(row).filter(code => code === symbols.NoteheadBlack)).toHaveLength(1)
    expect(row.textContent).toContain('Guitar')
    expect(row.textContent).toContain('Keyboard')
  }
  change('trackNames', 'first')
  const first = (await preview()).querySelectorAll('[data-first-bar]')
  expect(first[0].textContent).toContain('Keyboard')
  expect(first[1].textContent).not.toContain('Keyboard')
  press('current')
  expect(part(1).disabled).toBe(true)
  expect(glyphs(await preview())).not.toContain(symbols.NoteheadBlack)
  guitar('')
  expect(glyphs(await preview())).not.toContain(symbols.SixStringTabClef)
  expect(snapshot(score)).toEqual(before)
})
