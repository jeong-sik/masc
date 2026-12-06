import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'
import { arrangeView } from '../studio-web/cubase-arrange.mjs'
import { filePeaks } from '../studio-web/cubase-audio.mjs'
import { encodeSummary, peaksSummary, summaryFrames } from '../studio-web/cubase-wave-summary.mjs'
import { cubaseProject, string, uint, wave } from './cubase-fixture.mjs'

const second = 48000
const folder = '/Volumes/Song/Audio/'
const take = level => wave(Array(summaryFrames * 2).fill(level), { channels: 2, bits: 16 })
const summary = async level => encodeSummary(peaksSummary(await filePeaks(take(level))), { bytes: 1, modified: 1 })
const song = files => inspectCubaseProject(cubaseProject(4, {}, w => {
  w.a.put(uint(1))
  w.track('MAudioTrackEvent', 'Vox', files.map((file, i) => () => w.audio(i * second, second, 0, () => w.clip('Take ' + i, file))))
}), 'song.cpr')

// The arrange view on a fake page, enough to read its status line.
const saved = Object.fromEntries(['requestAnimationFrame', 'devicePixelRatio', 'ResizeObserver', 'document', 'window'].map(k => [k, globalThis[k]]))
test.after(() => Object.assign(globalThis, saved))
const ctx = new Proxy({}, { get: (own, key) => key in own ? own[key] : () => {}, set: (own, key, value) => { own[key] = value; return true } })
ctx.canvas = { width: 1000 }
const element = () => ({ dataset: {}, style: { setProperty() {} }, hidden: false, textContent: '', clientWidth: 1000, clientHeight: 600,
  scrollLeft: 0, scrollTop: 0, scrollTo() {}, addEventListener() {}, replaceChildren() {}, append() {},
  getContext: () => ctx, getBoundingClientRect: () => ({ left: 0, top: 0 }), click() {} })
Object.assign(globalThis, { requestAnimationFrame: () => 1, devicePixelRatio: 1, ResizeObserver: class { observe() {} disconnect() {} },
  document: { createElement: element }, window: {} })
function mount() {
  const host = { hidden: false,
    set innerHTML(html) { this.found = [...html.matchAll(/data-a="(\w+)"/g)].map(m => Object.assign(element(), { dataset: { a: m[1] } })) },
    querySelectorAll() { return this.found } }
  const view = arrangeView(host, () => ({ surface: '#111', bar: '#222', grid: '#333', secondary: '#444', accent: '#555', page: '#666', ink: '#777', tracks: ['#888'] }))
  const el = name => host.found.find(e => e.dataset.a === name)
  const pick = files => { el('folder').files = files; el('folder').onchange() }
  return { view, status: () => el('waves').textContent, pick }
}
const until = async (check, ms = 2000) => {
  for (const end = Date.now() + ms; Date.now() < end; await new Promise(r => setTimeout(r, 5))) if (check()) return
  assert.fail('timed out')
}
const never = new Promise(() => {})

test('a muted part draws the waves of its events grey, and a part that plays draws them in its track color', async () => {
  const doc = inspectCubaseProject(cubaseProject(4, {}, w => {
    w.a.put(uint(1))
    const part = (name, start, muted) => () => w.a.object('MAudioPartEvent', () => {
      w.place(start, 960, 0, muted ? 2 : 0)
      w.a.object('MAudioPart', () => {
        w.a.put(string(name), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(1))
        w.audio(0, second, 0, () => w.clip('A', 'a.wav'))
      })
    })
    w.track('MAudioTrackEvent', 'Vox', [part('Muted', 0, true), part('Open', 1920, false)])
  }), 'song.cpr')
  // A second of sound, so each part's wave spans its window.
  const long = wave(Array(second * 2).fill(0.5), { channels: 2, bits: 16 })
  const ready = { status: 'ready', data: encodeSummary(peaksSummary(await filePeaks(long)), { bytes: 1, modified: 1 }) }, painted = []
  let frame
  globalThis.requestAnimationFrame = run => { frame = run; return 1 }
  ctx.fillRect = function (x, y, width) { if (width === 1) painted.push([x, this.fillStyle]) }
  try {
    const { view, status } = mount()
    view.show(doc, { load: async () => ready, keep: () => never })
    await until(() => !status().includes('읽는 중'))
    painted.length = 0
    frame()
  } finally {
    delete ctx.fillRect
    globalThis.requestAnimationFrame = () => 1
  }
  // The track has no color of its own, so it plays in Cubase's grey.
  const xs = color => painted.filter(([, c]) => c === color).map(([x]) => x)
  const [muted, open] = [xs('#444'), xs('#929395')]
  assert.ok(muted.length > 50 && open.length > 50 && Math.max(...muted) < Math.min(...open), JSON.stringify([muted.length, open.length]))
})

test('a library project draws from the host summaries, one file after another, and one failure does not stop the rest', async () => {
  const asked = [], replies = { 'a.wav': Promise.reject(new Error('route down')), 'b.wav': { status: 'ready', data: await summary(0.5) }, 'c.wav': { status: 'missing' } }
  replies['a.wav'].catch(() => {})
  const { view, status } = mount()
  view.show(song(['a.wav', 'b.wav', 'c.wav']), { load: async ({ folder: at, file }) => { assert.equal(at, folder); asked.push(file); return replies[file] }, keep: () => never })
  await until(() => asked.length === 3 && !status().includes('읽는 중'))
  assert.deepEqual([asked, status()], [['a.wav', 'b.wav', 'c.wav'], '파형 1/3 · 파일 없음 1 · 읽지 못함 1'])
})

test('a folder picked while the host still reads keeps the host for the files it lacks, and draws before its uploads finish', async () => {
  const kept = []
  let answer
  const late = new Promise(resolve => { answer = resolve })
  const { view, status, pick } = mount()
  view.show(song(['a.wav', 'b.wav', 'c.wav']), {
    load: async ({ file }) => file === 'b.wav' ? late : file === 'a.wav' ? { status: 'ready', data: await summary(0.5) } : { status: 'missing' },
    // An upload that never returns.
    keep: ({ file }) => { kept.push(file); return never },
  })
  pick([new File([await take(0.25).arrayBuffer()], 'a.wav'), new File([await take(0.25).arrayBuffer()], 'c.wav')])
  await until(() => status() === '파형 읽는 중 2/3')
  // Uploads go one after another, behind the drawing.
  assert.deepEqual(kept, ['a.wav'])
  // The host's answer for the file the folder lacks still arrives.
  answer({ status: 'ready', data: await summary(0.5) })
  await until(() => status() === '파형 3/3')
})

test('a picked file that cannot be used leaves the clip its host summary, and a summary that cannot be kept is counted', async () => {
  const { view, status, pick } = mount()
  view.show(song(['a.wav', 'b.wav']), { load: async () => ({ status: 'ready', data: await summary(0.5) }), keep: async () => { throw new Error('refused') } })
  await until(() => status() === '파형 2/2')
  pick([new File([Buffer.from('not audio')], 'a.wav'), new File([await take(0.25).arrayBuffer()], 'b.wav')])
  await until(() => status() === '파형 2/2 · 라이브러리에 남기지 못함 1')
})

test('without a library project, a clip the picked folder lacks has no wave', async () => {
  const { view, status, pick } = mount()
  view.show(song(['a.wav', 'b.wav']))
  pick([new File([await take(0.25).arrayBuffer()], 'a.wav')])
  await until(() => status() === '파형 1/2 · 파일 없음 1')
})
