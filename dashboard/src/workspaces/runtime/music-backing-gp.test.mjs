// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { embedBacking, embeddedAudio, embeddedBacking } from '../../../../tools/alphatex/studio-web/backing-gp.mjs'
import { alignmentOf } from '../../../../tools/alphatex/studio-web/backing-track-grid.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { append, attr, child, children, field, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const path = 'Content/score.gpif'
const open = source => openGpArchive(source, { engine, zip })
const raw = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
const write = score => new engine.exporter.Gp7Exporter().export(score)
const readXml = files => new DOMParser().parseFromString(zip.strFromU8(files[path]), 'application/xml')
const events = root => children(one(one(root, 'MasterTrack'), 'Automations'), 'Automation')
const syncs = root => events(root).filter(event => textOf(event, 'Type') === 'SyncPoint')

// A short mono PCM pulse. The recording's clock differs from GPIF's.
function pulse(rate = 8000, length = rate * 2) {
  const bytes = new Uint8Array(44 + length)
  const view = new DataView(bytes.buffer)
  const tag = (offset, label) => bytes.set(zip.strToU8(label), offset)
  tag(0, 'RIFF')
  view.setUint32(4, length + 36, true)
  tag(8, 'WAVEfmt ')
  view.setUint32(16, 16, true)
  view.setUint16(20, 1, true)
  view.setUint16(22, 1, true)
  view.setUint32(24, rate, true)
  view.setUint32(28, rate, true)
  view.setUint16(32, 1, true)
  view.setUint16(34, 8, true)
  tag(36, 'data')
  view.setUint32(40, length, true)
  bytes.fill(128, 44)
  bytes.set([176, 80], 44)
  return bytes
}

function fixture() {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Test" \\instrument 25 :4 0.1 | r | 0.1', new engine.Settings())
  const score = input.readScore()
  for (const bar of score.masterBars) bar.timeSignatureNumerator = 1
  score.masterBars[0].isRepeatStart = true
  score.masterBars[1].repeatCount = 2
  score.masterBars[1].tempoAutomations.push(engine.model.Automation.buildTempoAutomation(true, 0.5, 84, 2))
  const source = write(score)
  const { bars } = open(source).performance()
  const markers = [-0.1234, 0.312, 0.615, 1.107, 1.451].map((seconds, i) => ({ bar: i + 1, seconds }))
  const options = { engine, zip, bars, markers, bytes: pulse(), duration: 2, name: '시작 & 끝.wav' }
  return { source, options, bars, markers }
}

function edit(source, change) {
  const files = zip.unzipSync(source)
  const doc = readXml(files)
  change(doc.documentElement, files)
  files[path] = zip.strToU8(new XMLSerializer().serializeToString(doc))
  return zip.zipSync(files)
}

it('reads the GP writer’s padding and maps sync points for each pass back into played order', () => {
  const { source, bars, options } = fixture()
  expect(bars.map(bar => bar.index)).toEqual([0, 1, 0, 1, 2])
  const score = raw(source)
  expect(embeddedAudio(score)).toBeNull()
  expect(embeddedBacking(score, bars)).toBeNull()
  score.backingTrack = new engine.model.BackingTrack()
  score.backingTrack.rawAudioFile = options.bytes
  score.applyFlatSyncPoints([
    { barIndex: 0, barOccurence: 0, barPosition: 0, millisecondOffset: 250 },
    { barIndex: 1, barOccurence: 0, barPosition: 0, millisecondOffset: 500 },
    { barIndex: 0, barOccurence: 1, barPosition: 0, millisecondOffset: 1000 },
  ])
  const loaded = raw(write(score))
  const audio = embeddedBacking(loaded, bars)
  expect(audio.markers).toEqual([{ bar: 1, seconds: 0.25 }, { bar: 2, seconds: 0.5 }, { bar: 3, seconds: 1 }])
  expect(audio.bytes).toEqual(options.bytes)
  expect(audio.name).toBe('backing-track.wav')
  audio.bytes.fill(0)
  expect(loaded.backingTrack.rawAudioFile).toEqual(options.bytes)
  score.applyFlatSyncPoints([])
  expect(embeddedBacking(raw(write(score)), bars).markers).toEqual([{ bar: 1, seconds: 0 }])
})

it('keeps a stored third-party attachment readable after adding audio', () => {
  const { source, options } = fixture()
  const name = 'Content/extra.json'
  const data = zip.strToU8(JSON.stringify([{ group: 'mix', enabled: true, value: 'preserve', index: 0 }]))
  const input = zip.zipSync({ ...zip.unzipSync(source), [name]: [data, { level: 0 }] })
  const result = embedBacking(input, options)
  const stored = zip.unzipSync(result, { filter: entry => entry.name === name && entry.compression === 0 })
  expect([...stored[name]]).toEqual([...data])
  expect(embeddedAudio(raw(result)).bytes).toEqual(options.bytes)
})

it('keeps unrelated GPIF, assets, tempo and the original bytes while embedding all five visits', () => {
  const { source, options, bars, markers } = fixture()
  const prior = 'Content/Assets/backing-track'
  const input = edit(source, (root, files) => {
    const old = append(child(root, 'Assets'), 'Asset')
    old.setAttribute('id', '0')
    append(old, 'EmbeddedFilePath', prior)
    files[prior] = new Uint8Array([1, 2, 3])
    const opaque = append(one(root, 'Notes').firstElementChild, 'OtherEditor')
    opaque.append(root.ownerDocument.createCDATASection('A & <B>'))
    files['Content/opaque.dat'] = new Uint8Array([0, 42, 255])
  })
  const before = input.slice(), audio = options.bytes.slice()
  const editor = open(input)
  const midi = editor.performance().bytes
  const result = embedBacking(input, options)
  expect(input).toEqual(before)
  expect(options.bytes).toEqual(audio)
  expect(editor.dirty).toBe(false)
  expect(embeddedBacking(editor.current.score, bars)).toBeNull()
  const files = zip.unzipSync(result)
  for (const [key, bytes] of Object.entries(zip.unzipSync(before))) if (key !== path) expect(files[key]).toEqual(bytes)
  const reopened = open(result)
  expect(reopened.performance().bytes).toEqual(midi)
  expect(reopened.performance().bars).toEqual(bars)
  const { score, tree } = reopened.current
  const backing = one(tree.root, 'BackingTrack')
  expect(textOf(backing, 'Name')).toBe(options.name)
  expect(Number(textOf(backing, 'FramePadding'))).toBe(-Math.round(markers[0].seconds * 44100))
  const assets = children(one(tree.root, 'Assets'), 'Asset')
  expect(assets).toHaveLength(2)
  const added = assets.find(asset => attr(asset, 'id') === textOf(backing, 'AssetId'))
  expect(attr(added, 'id')).not.toBe('0')
  expect(files[textOf(added, 'EmbeddedFilePath')]).toEqual(audio)
  const offsets = syncs(tree.root).map(node => one(node, 'Value'))
  expect(offsets.map(v => [Number(textOf(v, 'BarIndex')), Number(textOf(v, 'BarOccurrence'))]))
    .toEqual([[0, 0], [0, 1], [1, 0], [1, 1], [2, 0]])
  for (const point of offsets) expect(Number(textOf(point, 'ModifiedTempo'))).toBeGreaterThan(0)
  const extracted = embeddedBacking(score, bars)
  expect(extracted.bytes).toEqual(audio)
  expect(extracted.markers.map(m => m.bar)).toEqual(markers.map(m => m.bar))
  // The five fixture times are exact multiples of 1/10000 second.
  // In particular 0.615 s lands halfway between frames 27121 and 27122.
  expect(extracted.markers.map(point => Math.round(point.seconds * 44100)))
    .toEqual([-5442, 13759, 27122, 48819, 63989])
  // Taking the new nodes back out must leave all original nodes intact,
  // including the unknown CDATA and tempo automation between two beats.
  const saved = readXml(files).documentElement
  one(saved, 'BackingTrack').remove()
  for (const event of syncs(saved)) event.remove()
  children(one(saved, 'Assets'), 'Asset')[1].remove()
  expect(saved.isEqualNode(readXml(zip.unzipSync(before)).documentElement)).toBe(true)
  expect(() => embedBacking(result, options)).toThrow(/기존 GP/)
})

it('adds the GP8 audio lane to a GP7 copy while retaining the container and private header fields', () => {
  const { source, options, bars } = fixture()
  const old = edit(source, root => {
    field(root, 'GPVersion', '7.5.0')
    one(root, 'GPRevision').setAttribute('vendor', 'keep')
    field(one(root, 'Encoding'), 'EncodingDescription', 'GP7')
  })
  const result = embedBacking(old, { ...options, markers: [{ bar: 1, seconds: 0.312 }] })
  const reopened = open(result)
  const { tree, score } = reopened.current
  expect(textOf(tree.root, 'GPVersion').split('.')[0]).toBe('8')
  expect(attr(one(tree.root, 'GPRevision'), 'vendor')).toBe('keep')
  expect(zip.unzipSync(result).VERSION).toEqual(zip.unzipSync(old).VERSION)
  const audio = embeddedBacking(score, bars)
  expect(audio.bytes).toEqual(options.bytes)
  expect(audio.markers).toHaveLength(1)
  expect(audio.markers[0].seconds).toBeCloseTo(0.312, 4)
  expect(textOf(open(old).current.tree.root, 'GPVersion')).toBe('7.5.0')
})

it('reads a native point inside a measure and rejects invalid visits without changing the extracted audio', () => {
  const { source, options, bars } = fixture(), score = raw(source)
  score.backingTrack = new engine.model.BackingTrack()
  score.backingTrack.rawAudioFile = options.bytes
  const first = { barIndex: 0, barOccurence: 0, barPosition: 0, millisecondOffset: 0 }
  const later = { ...first, barIndex: 1, millisecondOffset: 1000 }
  score.applyFlatSyncPoints([first, { ...later, barPosition: 0.25 }])
  const midBar = raw(write(score))
  const { markers } = embeddedBacking(midBar, bars)
  expect(markers).toEqual([{ bar: 1, seconds: 0 }, { bar: 2, position: 0.25, seconds: 1 }])
  expect(alignmentOf({ timing: { bars }, maxTick: bars.at(-1).end }, markers, 2))
    .toEqual([{ tick: 0, seconds: 0 }, { tick: 1200, seconds: 1 }])
  const download = embeddedAudio(midBar)
  expect(download.name).toBe('backing-track.wav')
  expect(download.bytes).toEqual(options.bytes)
  download.bytes.fill(0)
  expect(embeddedAudio(midBar).bytes).toEqual(options.bytes)
  const unknown = options.bytes.slice(44)
  score.backingTrack.rawAudioFile = unknown
  expect(embeddedAudio(score)).toEqual({ bytes: unknown, name: 'backing-track.bin' })
  score.backingTrack.rawAudioFile = options.bytes
  for (const points of [[first, { ...later, barOccurence: 3 }], [later], [first, first],
    [first, { ...later, millisecondOffset: 0 }], [first, { ...later, millisecondOffset: NaN }]]) {
    score.applyFlatSyncPoints(points)
    expect(() => embeddedBacking(score, bars)).toThrow()
  }
  expect(score.backingTrack.rawAudioFile).toEqual(pulse())
})

it('keeps multiple points on one visit distinct from points on later visits to the same bar', () => {
  const { source, options, bars } = fixture()
  const before = source.slice()
  const markers = [
    { bar: 1, seconds: -0.25 },
    { bar: 1, position: 0.25, seconds: 0 },
    { bar: 1, position: 0.5, seconds: 0.25 },
    { bar: 2, position: 0.25, seconds: 0.5 },
    { bar: 3, position: 0.75, seconds: 1 },
    { bar: 4, position: 0.25, seconds: 1.25 },
    { bar: 5, seconds: 1.5 },
  ]
  const copy = embedBacking(source, { ...options, markers })
  const restored = embeddedBacking(raw(copy), bars)
  expect(restored.markers).toEqual(markers)
  expect(restored.bytes).toEqual(options.bytes)
  expect(source).toEqual(before)
  const points = alignmentOf({ timing: { bars }, maxTick: bars.at(-1).end }, restored.markers, 2)
  expect(points.map(point => point.tick)).toEqual([0, 240, 480, 1200, 2640, 3120, 3840])
  const master = raw(copy).masterBars[0]
  expect(master.syncPoints.map(point => [point.syncPointValue.barOccurence, point.ratioPosition]))
    .toEqual([[0, 0], [0, 0.25], [0, 0.5], [1, 0.75]])
})

it('converts the actual pickup fraction to full meter time and rejects a point past the pickup', () => {
  const { options } = fixture()
  const song = open('\\track "Part" \\instrument 25 \\ac \\ts 4 4 :4 0.1 0.1 | :1 0.1')
  const { bars } = song.performance()
  expect(bars[0].end).toBe(1920)
  const markers = [{ bar: 1, seconds: 0 }, { bar: 1, position: 0.5, seconds: 0.5 }, { bar: 2, seconds: 1 }]
  const copy = embedBacking(song.current.bytes, { ...options, markers, bars })
  const saved = raw(copy)
  expect(saved.masterBars[0].syncPoints[1].ratioPosition).toBe(0.25)
  expect(embeddedBacking(saved, bars).markers).toEqual(markers)
  saved.masterBars[0].syncPoints[1].ratioPosition = 0.625
  expect(() => embeddedBacking(saved, bars)).toThrow(/위치/)
})

it('keeps the leading grace before the first downbeat when converting an interior sync point', () => {
  const { options } = fixture()
  const song = open('\\track "Part" \\instrument 25 :4 0.1{gr} 0.2 1.2 r r | :1 0.1')
  const { bars, lookup } = song.performance()
  expect(lookup.shift).toBeGreaterThan(0)
  const at = lookup.shift + 960
  const markers = [{ bar: 1, seconds: 0 }, { bar: 1, position: at / bars[0].end, seconds: 0.5 }]
  const saved = raw(embedBacking(song.current.bytes, { ...options, markers, bars }))
  expect(saved.masterBars[0].syncPoints[1].ratioPosition).toBeCloseTo(0.25)
  const clock = { timing: { bars }, maxTick: bars.at(-1).end }
  expect(alignmentOf(clock, embeddedBacking(saved, bars).markers, 2)[1].tick).toBe(at)
  markers[1].position = lookup.shift / (2 * bars[0].end)
  expect(() => embedBacking(song.current.bytes, { ...options, markers, bars })).toThrow(/기보 구간/)
})

it('refuses missing starts, reversed points, collapsed GP frames and a stale performance before saving', () => {
  const { source, options, markers, bars } = fixture()
  const first = { bar: 1, seconds: 0 }
  const changes = [
    { markers: [] }, { markers: markers.slice(1) }, { markers: [first, first] },
    { markers: [{ ...first, position: 0.5 }] },
    ...[-0.01, 0.00001, 0.99999, 1, NaN, null, '0.5'].map(position => ({
      markers: [first, { bar: 1, position, seconds: 1 }],
    })),
    { markers: [first, { bar: 1, position: 0.5, seconds: 0.2 }, { bar: 1, position: 0.50001, seconds: 0.3 }] },
    { markers: [first, { bar: 1, position: 0.5, seconds: 0.2 }, { bar: 1, position: 0.75, seconds: 0.200001 }] },
    { markers: [{ bar: 1, seconds: -1000000 }] },
    { markers: [first, { bar: 6, seconds: 1 }] }, { markers: [first, { bar: 2, seconds: 0.000001 }] },
    { markers: [first, { bar: 2, seconds: Infinity }] }, { markers: [markers[0], { bar: 2, seconds: -0.01 }] },
    { markers: [first, markers[2], markers[1]] }, { bars: bars.slice(0, -1), markers: [first] },
    { bars: bars.map((bar, i) => i === 1 ? { ...bar, index: 0 } : bar) },
    { bars: bars.map((bar, i) => i === 1 ? { ...bar, tick: bar.tick - 1 } : bar) },
    { name: '../pulse.wav' }, { bytes: new Uint8Array() }, { bytes: zip.strToU8('not a recording') },
  ]
  const before = source.slice()
  for (const change of changes) expect(() => embedBacking(source, { ...options, ...change })).toThrow()
  expect(source).toEqual(before)
  expect(embeddedAudio(raw(source))).toBeNull()
})

it('does not replace disabled tracks, orphaned sync points, ambiguous assets or unsafe ZIP paths', () => {
  const { source, options } = fixture()
  const invalid = [
    root => field(append(root, 'BackingTrack'), 'Enabled', 'false'),
    root => append(child(root, 'AudioTracks'), 'AudioTrack'),
    root => field(append(child(one(root, 'MasterTrack'), 'Automations'), 'Automation'), 'Type', 'SyncPoint'),
    root => {
      const assets = child(root, 'Assets')
      for (let i = 0; i < 2; i++) append(assets, 'Asset').setAttribute('id', '1')
    },
    root => {
      const item = append(child(root, 'Assets'), 'Asset')
      item.setAttribute('id', '1')
      append(item, 'EmbeddedFilePath', 'Content/missing')
    },
    root => field(root, 'GPVersion', '6.0'),
  ]
  for (const change of invalid) expect(() => embedBacking(edit(source, change), options)).toThrow()
  const files = zip.unzipSync(source)
  for (const bad of ['Content/../escape', '/outside', 'C:\\file', 'Content//file', 'other/score.gpif',
    'Content/SCORE.GPIF', 'Content', 'Content/Assets']) {
    const unsafe = zip.zipSync({ ...files, [bad]: new Uint8Array([1]) })
    expect(() => embedBacking(unsafe, options)).toThrow()
  }
  expect(() => embedBacking(files[path], options)).toThrow(/GP7/)
  expect(() => embedBacking(zip.zipSync({ 'other.xml': files[path] }), options)).toThrow(/score.gpif/)
  const mismatch = zip.zipSync({ 'one.dat': new Uint8Array([1]), ...files })
  // Change just the first local filename. Leave its central entry alone.
  const localNameOffset = 30
  mismatch.set(zip.strToU8('two.dat'), localNameOffset)
  expect(() => embedBacking(mismatch, options)).toThrow()
})

it('counts both new audio and enlarged GPIF against the decoder limit and rejects damaged output', () => {
  const { source, options } = fixture(), before = source.slice()
  const total = Object.values(zip.unzipSync(source)).reduce((size, value) => size + value.length, 0)
  for (const limit of [total - 1, total + options.bytes.length - 1, total + options.bytes.length]) {
    class Settings extends engine.Settings {
      constructor() { super(); this.importer.maxDecodingBufferSize = limit }
    }
    expect(() => embedBacking(source, { ...options, engine: { ...engine, Settings } })).toThrow(/한도/)
  }
  const damaged = {
    ...zip, zipSync(files) {
      return zip.zipSync({ ...files, VERSION: new Uint8Array([0]) })
    },
  }
  expect(() => embedBacking(source, { ...options, zip: damaged })).toThrow(/첨부/)
  expect(source).toEqual(before)
})

it('keeps the last point inside the decoded 48 kHz file after conversion to GP frames', () => {
  const { source, options, bars } = fixture()
  const duration = 48001 / 48000, bytes = pulse(48000, 48001)
  const clock = { timing: { bars }, maxTick: bars.at(-1).end }
  const markers = [{ bar: 1, seconds: -0.25 }, { bar: 2, seconds: duration }]
  expect(Math.round(duration * 44100) / 44100).toBeGreaterThan(duration)
  const copy = embedBacking(source, { ...options, markers, duration, bytes })
  const restored = embeddedBacking(raw(copy), bars)
  expect(restored.markers[1].seconds).toBe(1)
  expect(alignmentOf(clock, restored.markers, duration)[1]).toEqual({ tick: bars[1].tick, seconds: 1 })
  const last = [{ bar: 1, seconds: 1.999999 }]
  const nearEnd = embedBacking(source, { ...options, markers: last })
  const first = embeddedBacking(raw(nearEnd), bars).markers[0]
  expect(first.seconds).toBe((2 * 44100 - 1) / 44100)
  for (const times of [[duration], [0, duration + 1 / 48000], [1, duration]]) {
    const invalid = times.map((seconds, index) => ({ bar: index + 1, seconds }))
    expect(() => embedBacking(source, { ...options, markers: invalid, duration, bytes })).toThrow()
  }
})

it('requires a saved start at zero to reopen as an explicit sync point', () => {
  const { source, options, bars } = fixture()
  const markers = [{ bar: 1, seconds: 0 }]
  const copy = embedBacking(source, { ...options, markers })
  const saved = raw(copy)
  expect(saved.exportFlatSyncPoints()).toEqual([
    { barIndex: 0, barOccurence: 0, barPosition: 0, millisecondOffset: 0 },
  ])
  expect(embeddedBacking(saved, bars).markers).toEqual(markers)
  class DropsSync extends engine.importer.ScoreLoader {
    static loadScoreFromBytes(bytes, settings) {
      const score = super.loadScoreFromBytes(bytes, settings)
      if (score.backingTrack) score.applyFlatSyncPoints([])
      return score
    }
  }
  const losesStart = { ...engine, importer: { ...engine.importer, ScoreLoader: DropsSync } }
  expect(() => embedBacking(source, { ...options, markers, engine: losesStart })).toThrow(/동기화점/)
})
