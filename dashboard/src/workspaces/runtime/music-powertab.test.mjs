// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { powerTabFixture } from '../../../../tools/alphatex/test/powertab-fixture.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
import { scorePerformance } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { powerTabCopy } from '../../../../tools/alphatex/studio-web/score-formats.mjs'
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'

const position = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const short = () => powerTabFixture({ guitar: { systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 2 }] }] }, {}] } })
const file = (name, bytes, folder = '') => ({
  name, size: bytes.length, webkitRelativePath: folder && folder + '/' + name,
  arrayBuffer: vi.fn(async () => bytes.slice().buffer),
})
const encode = bytes => Buffer.from(bytes).toString('base64')
const decode = text => Uint8Array.from(Buffer.from(text, 'base64'))
const reopen = bytes => openGpArchive(bytes, { engine, zip }).current.score

// The in-memory command boundary keeps the original and GP data separate.
// Construct the playback clock from the actual conversion for both choices.
function project({ name, data, firstBar }, id) {
  const raw = decode(data)
  const gp = name.toLowerCase().endsWith('.gp')
  const copy = gp ? { bytes: raw, score: reopen(raw), warnings: [] } : powerTabCopy(engine, raw, { firstBar })
  const { midi, bars } = scorePerformance(engine, { score: copy.score, settings: new engine.Settings() },
    { preserveSilentTracks: true })
  const info = { kind: 'gp', bars, trackNames: copy.score.tracks.map(t => t.name) }
  return {
    ...describePerformance(info, midi), midi, id, kind: info.kind, title: copy.score.title,
    revision: 'revision', source: { name, data }, parts: [], warnings: copy.warnings, firstBar,
    ...(!gp && { gpSource: { name: name.slice(0, -4) + '.gp', data: encode(copy.bytes) } }),
  }
}

function provide(target, key, value) {
  const descriptor = Object.getOwnPropertyDescriptor(target, key)
  Object.defineProperty(target, key, { configurable: true, value })
  return () => {
    if (descriptor) Object.defineProperty(target, key, descriptor)
    else Reflect.deleteProperty(target, key)
  }
}

function studio() {
  const host = document.createElement('main')
  document.body.append(host)
  const restoreShow = provide(HTMLDialogElement.prototype, 'showModal', function () { this.open = true })
  const restoreClose = provide(HTMLDialogElement.prototype, 'close', function () {
    this.open = false
    this.dispatchEvent(new Event('close'))
  })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  let dispose
  function close() {
    const cleanup = dispose
    dispose = undefined
    cleanup?.()
  }
  onTestFinished(() => {
    try { close() } finally {
      host.remove()
      restoreShow()
      restoreClose()
      vi.restoreAllMocks()
      vi.unstubAllGlobals()
    }
  })
  const controller = new AbortController(), projects = []
  const command = vi.fn(async input => {
    if (input.op === 'list') return { projects }
    if (input.op === 'import') {
      const saved = project(input, 'project-' + projects.length)
      projects.push(saved)
      return saved
    }
    const saved = projects.find(item => item.id === input.id)
    if (input.op === 'open') return saved
    if (input.op === 'export' && input.format === 'gp') return saved.gpSource
    throw new Error(input.op)
  })
  const load = vi.fn(async () => zip)
  const drawn = new Map()
  dispose = mountStudio(host, {
    signal: controller.signal, notationEngine: engine, loadScoreArchive: load, command, encode,
    remember() {}, recall() {}, recordDiagnostic: async () => {},
    createPlayer: () => ({ play() {}, stop() {}, close() {}, move() {}, change() {}, setBacking() {}, setBackingVolume() {} }),
    drawScore(element, score) {
      drawn.set(element, score)
      element.replaceChildren()
      return new Map(score.masterBars.map(bar => [bar.index, { x: 10 + 90 * bar.index, y: 5, w: 90, h: 40 }]))
    },
  })
  const lookup = group => key => host.querySelector('[data-' + group + '="' + key + '"]')
  const ui = lookup('el'), ptb = lookup('ptb')
  function pick(files, input = ui('file')) {
    Object.defineProperty(input, 'files', { configurable: true, value: files })
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const idle = () => vi.waitFor(() => expect(ui('import').disabled).toBe(false))
  const ask = path => vi.waitFor(() => expect(ptb('path')?.textContent).toBe(path))
  return { ui, ptb, batch: lookup('batch'), gp: lookup('gp'), command, load, projects, drawn,
    pick, idle, ask, close, controller, imports: () => command.mock.calls.map(([input]) => input).filter(i => i.op === 'import') }
}

async function download(button) {
  let file, name
  const restoreCreate = provide(URL, 'createObjectURL', blob => { file = blob; return 'blob:local' })
  const restoreRevoke = provide(URL, 'revokeObjectURL', () => {})
  const link = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function () { name = this.download })
  vi.useFakeTimers()
  try {
    button.click()
    await vi.advanceTimersByTimeAsync(1000)
    expect(link).toHaveBeenCalledOnce()
  } finally {
    link.mockRestore()
    vi.useRealTimers()
    restoreCreate()
    restoreRevoke()
  }
  const bytes = await new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(new Uint8Array(reader.result))
    reader.onerror = () => reject(reader.error)
    reader.readAsArrayBuffer(file)
  })
  return { name, bytes }
}

it('requires an explicit first-bar decision before import, then reopens and edits the chosen GP without changing the PTB', async () => {
  const { ui, ptb, gp, command, load, projects, drawn, pick, idle, ask, imports } = studio()
  const bytes = short(), original = bytes.slice()
  const input = file('Study.PTB', bytes)
  pick([input])
  await ask(input.name)
  expect(ptb('ticks').textContent).toContain('960')
  expect(ptb('ticks').textContent).toContain('3840')
  const stale = ptb('full')
  ptb('cancel').click()
  await idle()
  stale.click()
  expect(imports()).toEqual([])
  expect(document.activeElement).toBe(ui('import'))

  pick([input])
  await ask(input.name)
  ptb('pickup').click()
  await idle()
  expect(imports()).toEqual([{ op: 'import', name: input.name, data: encode(original), firstBar: 'pickup' }])
  expect(projects[0].bars[1].tick).toBe(960)
  expect(load).toHaveBeenCalledOnce()
  expect(ui('sourceView').hidden).toBe(false)
  expect(ui('original').hidden).toBe(false)
  expect(drawn.get(ui('score')).masterBars[0].isAnacrusis).toBe(true)
  expect([...ui('warningList').children].map(n => n.textContent)).toEqual(projects[0].warnings)
  expect(await download(ui('original'))).toEqual({ name: input.name, bytes: original })
  expect(ui('exportGp').hidden).toBe(false)
  const gpFile = await download(ui('exportGp'))
  expect(gpFile.name).toBe('Study.gp')
  expect(noteAt(reopen(gpFile.bytes), position).fret).toBe(2)
  ui('reload').click()
  await idle()
  expect(command.mock.calls.some(([request]) => request.op === 'open' && request.id === projects[0].id)).toBe(true)
  expect(ptb('firstBar')).toBeNull()
  expect(drawn.get(ui('score')).masterBars[0].isAnacrusis).toBe(true)

  expect(ui('gpEditor').hidden).toBe(false)
  ui('gpEditor').click()
  await idle()
  expect(noteAt(drawn.get(gp('paper')), position).fret).toBe(2)
  gp('paper').dispatchEvent(new KeyboardEvent('keydown', { key: '4', bubbles: true, cancelable: true }))
  gp('save').click()
  await vi.waitFor(() => expect(gp('save').disabled).toBe(false))
  expect(imports()[1]).toMatchObject({ op: 'import', gpCopy: true })
  expect(imports()[1]).not.toHaveProperty('firstBar')
  expect(noteAt(reopen(decode(imports()[1].data)), position).fret).toBe(4)
  expect(noteAt(reopen(decode(projects[0].gpSource.data)), position).fret).toBe(2)
  expect(projects[0].source.data).toBe(encode(original))
  expect(bytes).toEqual(original)
})

it('keeps the current score on a broken import and asks only when the first bar is short', async () => {
  const { ui, ptb, drawn, imports, projects, pick, idle, ask } = studio()
  const complete = file('Complete.ptb', powerTabFixture({ bass: true }))
  pick([complete])
  await idle()
  expect(imports()).toHaveLength(1)
  expect(imports()[0]).not.toHaveProperty('firstBar')
  const score = drawn.get(ui('score'))
  pick([file('broken.ptb', short().subarray(0, -1))])
  await idle()
  expect(ui('message').textContent).toContain('PowerTab')
  expect(imports()).toHaveLength(1)
  expect(ptb('firstBar')).toBeNull()
  expect(drawn.get(ui('score'))).toBe(score)
  const input = file('<img src=x>.ptb', short())
  pick([input])
  await ask(input.name)
  expect(ptb('path').querySelector('img')).toBeNull()
  ptb('full').click()
  await idle()
  expect(imports()[1].firstBar).toBe('full')
  expect(projects[1].bars[1].tick).toBe(3840)
  expect(drawn.get(ui('score')).masterBars[0].isAnacrusis).toBe(false)

  const gp = file('Independent.gp', powerTabCopy(engine, short(), { firstBar: 'pickup' }).bytes)
  pick([gp])
  await idle()
  expect(imports()[2]).not.toHaveProperty('firstBar')
  expect(ui('exportGp').hidden).toBe(true)
  expect(drawn.get(ui('score')).masterBars[0].isAnacrusis).toBe(true)
})

it.each(['unmount', 'abort', 'Escape'])('releases a pending first-bar question on %s and ignores a late answer', async reason => {
  const { ptb, pick, ask, close, imports, controller } = studio()
  pick([file('Later.ptb', short())])
  await ask('Later.ptb')
  const answer = ptb('pickup')
  if (reason === 'abort') controller.abort()
  else if (reason === 'Escape') {
    const cancel = new Event('cancel', { cancelable: true })
    ptb('firstBar').dispatchEvent(cancel)
    expect(cancel.defaultPrevented).toBe(true)
  } else close()
  expect(ptb('firstBar')).toBeNull()
  answer.click()
  await Promise.resolve()
  expect(imports()).toEqual([])
})

it('removes an unusable first-bar dialog and lets the user try the same file again', async () => {
  const { ui, ptb, ask, pick, idle, imports } = studio()
  const restore = provide(HTMLDialogElement.prototype, 'showModal', () => { throw new Error('Cannot show dialog') })
  const input = file('Retry.ptb', short())
  try {
    pick([input])
    await idle()
    expect(ui('message').textContent).toContain('Cannot show dialog')
    expect(ptb('firstBar')).toBeNull()
    expect(imports()).toEqual([])
  } finally { restore() }
  pick([input])
  await ask(input.name)
  ptb('full').click()
  await idle()
  expect(imports()[0].firstBar).toBe('full')
})

it('does not open a question or import a file whose read finished after unmounting', async () => {
  const { ptb, pick, close, imports } = studio()
  let release
  const read = new Promise(resolve => { release = resolve })
  pick([{ name: 'Late.ptb', arrayBuffer: () => read }])
  close()
  release(short().buffer)
  await read
  await Promise.resolve()
  expect(ptb('firstBar')).toBeNull()
  expect(imports()).toEqual([])
})

it('applies pickup, skip and full independently and keeps the finished ZIP when the next batch is cancelled', async () => {
  const { ui, ptb, batch, pick, ask, imports } = studio()
  ui('batch').click()
  const inputs = ['Pick.ptb', 'Skip.ptb', 'Full.PTB'].map(name => file(name, short(), 'folder'))
  pick(inputs, batch('folder'))
  batch('run').click()
  await ask('folder/Pick.ptb')
  ptb('pickup').click()
  await ask('folder/Skip.ptb')
  ptb('cancel').click()
  await ask('folder/Full.PTB')
  ptb('full').click()
  await vi.waitFor(() => expect(batch('download').hidden).toBe(false))
  expect(batch('succeeded').textContent).toBe('2')
  expect(batch('failed').textContent).toBe('1')
  expect(imports()).toEqual([])
  for (const source of inputs) expect(source.arrayBuffer).toHaveBeenCalledOnce()
  const first = await download(batch('download'))
  const files = zip.unzipSync(first.bytes)
  for (const [name, tick] of [['Pick', 960], ['Full', 3840]]) {
    const bytes = files['folder/' + name + '.gp']
    expect(openGpArchive(bytes, { engine, zip }).performance().bars[1].tick).toBe(tick)
  }
  expect(files['folder/Skip.gp']).toBeUndefined()
  const report = JSON.parse(zip.strFromU8(files['conversion-report.json']))
  expect(report.results[1]).toMatchObject({ path: 'folder/Skip.ptb', outputs: [], error: expect.any(String) })

  batch('run').click()
  await ask('folder/Pick.ptb')
  const old = ptb('full')
  ptb('stop').click()
  old.click()
  expect(ptb('firstBar')).toBeNull()
  expect(batch('run').disabled).toBe(false)
  expect(await download(batch('download'))).toEqual(first)
  expect(inputs[1].arrayBuffer).toHaveBeenCalledOnce()
  batch('run').click()
  await ask('folder/Pick.ptb')
  batch('close').click()
  expect(ptb('firstBar')).toBeNull()
  expect(batch('run')).toBeNull()
  expect(imports()).toEqual([])
})
