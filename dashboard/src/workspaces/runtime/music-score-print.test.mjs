import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { afterEach, expect, it, onTestFinished, vi } from 'vitest'
import { mountScorePrint } from '../../../../tools/alphatex/studio-web/score-print.mjs'

const measure = 1920
const fontUrl = '/dashboard/assets/Bravura.woff2'

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function editor() {
  const host = document.createElement('div')
  document.body.append(host)
  const note = { id: 'edited', tick: measure, pitch: 64, velocity: 80, duration: 480 }
  const guitar = { id: 'lead', name: 'Guitar', notes: [note], channel: 0, program: 27 }
  const bass = { id: 'low', name: 'Bass', notes: [], channel: 1, program: 33 }
  const source = {
    song: {
      ppq: 480, title: '빛 & <그림자>', tempos: [{ tick: 0, bpm: 72 }],
      meters: [{ tick: 0, numerator: 4, denominator: 4 }],
    },
    tracks: [guitar, bass], track: guitar, horizon: 20 * measure, profile: 'score-tab',
    range: { firstBar: 2, lastBar: 2, startTick: measure, endTick: 2 * measure },
  }
  const before = structuredClone(source)
  const panel = mountScorePrint(host, () => source, fontUrl)
  onTestFinished(() => {
    panel.destroy()
    host.remove()
  })
  const field = name => {
    const node = host.querySelector('[data-print="' + name + '"]')
    if (!node) throw new Error('Missing print control ' + name + ' · ' + host.textContent)
    return node
  }
  function change(name, value) {
    const input = field(name)
    input.value = value
    input.dispatchEvent(new Event(input.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  const press = name => field(name).click()
  press('open')
  return { source, before, field, change, press, panel, host }
}

it('prints the chosen tracks and edited measure, keeps song data out of markup and leaves the editor unchanged', () => {
  const { host, field, source, before, press, change } = editor()
  const preview = field('preview')
  const shown = () => Array.from(preview.querySelectorAll('[data-bar]'), el => el.getAttribute('data-bar'))
  // Twenty sparse bars can fit on a single A4 page at the default spacing.
  // Make a multi-page part by choosing two measures per system.
  change('perLine', '2')
  expect(shown()).toContain('1')
  expect(field('next').disabled).toBe(false)
  press('next')
  expect(shown()).not.toContain('1')
  press('prev')
  press('all')
  change('range', 'selected')
  expect(shown()).toEqual(['2', '2'])
  expect(preview.querySelector('[data-part="tab"] text').textContent).toBe('0')
  expect(preview.querySelector('[data-part="staff"]')).not.toBeNull()
  expect(source.song.title).toBe(field('title').value)
  change('title', '<script>Study</script>')
  expect(preview.querySelector('script')).toBeNull()
  expect(preview.querySelector('text').textContent).toBe('<script>Study</script>')
  change('profile', 'tab')
  expect(preview.querySelector('[data-part="staff"]')).toBeNull()
  expect(preview.querySelector('[data-part="tab"]')).not.toBeNull()
  change('profile', 'numbered')
  expect(preview.querySelector('[data-part="numbered"] text').textContent).toBe('3')
  change('profile', 'slash')
  expect(preview.querySelector('[data-part="slash"] path')).not.toBeNull()
  expect(preview.querySelector('[data-part="numbered"]')).toBeNull()
  press('current')
  expect(shown()).toEqual(['2'])
  const track = field('tracks').querySelector('input')
  track.click()
  expect(preview.firstElementChild).toBeNull()
  expect(field('print').disabled).toBe(true)
  track.click()
  expect(shown()).toEqual(['2'])
  change('margin', '')
  expect(preview.firstElementChild).toBeNull()
  expect(field('svg').disabled).toBe(true)
  change('margin', '10')
  expect(field('svg').disabled).toBe(false)
  press('close')
  expect(host.querySelector('dialog')).toBeNull()
  expect(source).toEqual(before)
})

function printer(print) {
  const old = Object.getOwnPropertyDescriptor(document, 'fonts')
  Object.defineProperty(document, 'fonts', { value: { load: async () => [{}] }, configurable: true })
  onTestFinished(() => {
    if (old) Object.defineProperty(document, 'fonts', old)
    else Reflect.deleteProperty(document, 'fonts')
  })
  vi.stubGlobal('print', print)
}

it('stages every page once and removes the print document on return, browser failure or editor teardown', async () => {
  const { host, press, field, panel, change } = editor()
  change('perLine', '2')
  const batch = () => document.querySelector('body > .ms-print-batch')
  const print = vi.fn()
  printer(print)
  press('print')
  await vi.waitFor(() => expect(print).toHaveBeenCalledTimes(1))
  expect(batch().children.length).toBeGreaterThan(1)
  const bars = Array.from(batch().querySelectorAll('[data-bar]'), el => Number(el.getAttribute('data-bar')))
  expect(bars).toEqual(Array.from({ length: 20 }, (_, i) => i + 1))
  expect(host.isConnected).toBe(true)
  window.dispatchEvent(new Event('afterprint'))
  expect(batch()).toBeNull()
  const failed = new Error('dialog refused')
  print.mockImplementationOnce(() => { throw failed })
  press('print')
  await vi.waitFor(() => expect(field('status').textContent).toBe(failed.message))
  expect(batch()).toBeNull()
  expect(field('print').disabled).toBe(false)
  const shortcut = new KeyboardEvent('keydown', { code: 'KeyP', metaKey: true, bubbles: true, cancelable: true })
  field('title').dispatchEvent(shortcut)
  expect(shortcut.defaultPrevented).toBe(true)
  await vi.waitFor(() => expect(print).toHaveBeenCalledTimes(3))
  panel.destroy()
  expect(batch()).toBeNull()
  expect(host.isConnected).toBe(true)
})

function downloads() {
  const bytes = readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/font/Bravura.woff2'))
  const fetch = vi.fn(async () => new Response(bytes))
  vi.stubGlobal('fetch', fetch)
  vi.stubGlobal('FontFace', class {
    async load() { return this }
  })
  const create = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:page')
  const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
  return { fetch, create, click, bytes }
}

it('downloads only the displayed page with its music font and no interactive targets', async () => {
  const { press, change, field } = editor()
  const { create, click, fetch, bytes } = downloads()
  change('paper', 'A4')
  change('orientation', 'landscape')
  press('next')
  const bars = root => Array.from(root.querySelectorAll('[data-bar]'), b => b.getAttribute('data-bar'))
  const visible = bars(field('preview'))
  press('svg')
  await vi.waitFor(() => expect(click).toHaveBeenCalledOnce())
  expect(fetch).toHaveBeenCalledWith(fontUrl, expect.objectContaining({ mode: 'same-origin' }))
  const [[file]] = create.mock.calls
  const score = new DOMParser().parseFromString(await file.text(), 'image/svg+xml')
  expect(file.type).toBe('image/svg+xml')
  expect(score.documentElement.getAttribute('width')).toBe('297mm')
  expect(score.querySelector('[data-note-id]')).toBeNull()
  expect(bars(score)).toEqual(visible)
  const data = score.querySelector('style').textContent.split('base64,')[1].split('"')[0]
  expect(Buffer.from(data, 'base64').equals(bytes)).toBe(true)
})

it('reports failed PNG decoding, releases its SVG and never downloads an empty image', async () => {
  const { press, field } = editor()
  const { click } = downloads()
  const revoke = vi.spyOn(URL, 'revokeObjectURL')
  const failed = new Error('image refused')
  vi.stubGlobal('Image', class {
    async decode() { throw failed }
  })
  press('png')
  await vi.waitFor(() => expect(field('status').textContent).toBe(failed.message))
  expect(revoke).toHaveBeenCalledWith('blob:page')
  expect(click).not.toHaveBeenCalled()
  expect(field('png').disabled).toBe(false)
})

it('closing a pending export aborts the font request and prevents a late download', async () => {
  const { press } = editor()
  const { fetch, click, bytes } = downloads()
  let finish
  fetch.mockReturnValueOnce(new Promise(resolve => { finish = resolve }))
  press('svg')
  const [, { signal }] = fetch.mock.calls[0]
  press('close')
  expect(signal.aborted).toBe(true)
  finish(new Response(bytes))
  press('open')
  press('svg')
  await vi.waitFor(() => expect(click).toHaveBeenCalledOnce())
})
