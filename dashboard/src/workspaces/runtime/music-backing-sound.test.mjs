import { expect, it } from 'vitest'
import { decodeAlignment, encodeAlignment, filteredClip, originalSound, playbackOptions }
  from '../../../../tools/alphatex/studio-web/backing-sound.mjs'

const clip = { sampleRate: 48000, channels: [new Float32Array(48000)] }
const clock = { timing: { bars: [{ tick: 0, end: 120 }, { tick: 120, end: 240 }] }, maxTick: 240 }
const settings = originalSound(1)
const markers = [{ bar: 1, seconds: -0.08 }, { bar: 2, seconds: 0.21 }]

it('exports the playback map and settings without names, samples, project data or private fields', async () => {
  const local = 'private/recording.wav'
  const record = { clip, name: local, bytes: [85, 127], markers: markers.map(m => ({ ...m, name: local })),
    settings: { ...settings, name: local } }
  const file = encodeAlignment(record, { ...clock, song: { title: local } }, 82, false)
  const json = await file.text()
  const data = JSON.parse(json)
  expect(data).toEqual({ format: 'masc-studio-backing', frames: 48000, rate: 48000, channels: 1,
    markers, settings, volume: 82, muted: false })
  expect(decodeAlignment(json, clip, clock)).toEqual({ markers, settings, volume: 82, muted: false })
  expect(playbackOptions(settings, 1)).toEqual({})
  expect(await filteredClip(clip, settings)).toBe(clip)
})

it('keeps fractional positions but never stores the private measure anchor in settings', async () => {
  const offsets = [markers[0], { bar: 1, position: 1 / 3, seconds: 0.1 }, { bar: 1, position: 0.5, seconds: 0.2 }]
  const data = offsets.map(point => ({ ...point, anchor: { pass: 2, key: 'private' } }))
  const json = await encodeAlignment({ clip, settings, markers: data }, clock, 50, false).text()
  expect(JSON.parse(json).markers).toEqual(offsets)
  expect(decodeAlignment(json, clip, clock).markers).toEqual(offsets)
  for (const position of [null, -1, 1, 1 / 3, '0.5']) {
    const source = JSON.parse(json)
    source.markers[2].position = position
    expect(() => decodeAlignment(JSON.stringify(source), clip, clock)).toThrow()
  }
})

it('refuses unreadable and incompatible settings and points outside playback order', async () => {
  const ok = JSON.parse(await encodeAlignment({ clip, markers, settings }, clock, 50, false).text())
  expect(() => decodeAlignment('{', clip, clock)).toThrow()
  for (const patch of [
    { format: 'other' }, { frames: 1 }, { channels: 2 }, { rate: 12000 }, { volume: -1 }, { muted: 1 },
    { markers: [] }, { markers: [markers[1]] }, { markers: [markers[0], { bar: 4, seconds: 0.9 }] },
    { markers: [markers[0], { bar: 2, seconds: -1 }] }, { markers: [markers[0], markers[0]] },
    { settings: { ...settings, solo: true }, muted: true },
    ...[{ cents: 5 }, { cents: 1300, mode: 'elastic' }, { filter: 'unknown' }, { mode: 'new' },
      { filter: '__proto__' }, { pan: -2 }, { inSeconds: 1 }, { outSeconds: 2 }, { mid: 15 },
      { bass: '0' }, { treble: null }].map(item => ({ settings: { ...settings, ...item } })),
  ]) expect(() => decodeAlignment(JSON.stringify({ ...ok, ...patch }), clip, clock)).toThrow()
})
