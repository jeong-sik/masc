import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'
import { curveAt, eventGain } from '../studio-web/cubase-event-details.mjs'
import { cubaseTrackColor, eventName } from '../studio-web/cubase-arrange.mjs'
import { cubaseProject, defaultEventColors, float, uint } from './cubase-fixture.mjs'

const second = 48000
const song = (width, options, tracks) => inspectCubaseProject(cubaseProject(width, options, tracks), 'song.cpr')
const audioTrack = events => w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Take', events(w)) }

for (const width of [4, 8]) {
  const bits = ' (' + width * 8 + '-bit container)'

  test('reads an audio event\'s name, volume, color, fades and mute' + bits, () => {
    const fadeIn = [[0, 0], [4800, 1]], fadeOut = [[0, 1], [1200, 0.5], [2400, 0]]
    const result = song(width, {}, audioTrack(w => [
      () => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { name: 'Lead', volume: 0.5, color: 2, fadeIn, fadeOut, muted: true }),
      () => w.audio(second, second, 0, () => w.clip('B', 'b.wav')),
    ]))
    const [lead, plain] = result.tracks[0].events
    assert.deepEqual({ ...lead, clip: undefined }, {
      type: 'audio', start: 0, length: second, offset: 0, muted: true, clip: undefined, name: 'Lead', volume: 0.5,
      fadeIn: { length: 4800, points: fadeIn }, fadeOut: { length: 2400, points: fadeOut }, colorIndex: 2,
    })
    assert.deepEqual([plain.muted, plain.name, plain.volume, plain.fadeIn, plain.fadeOut, 'colorIndex' in plain], [false, '', 1, null, null, false])
    assert.equal(result.eventColors.length, 16)
    assert.equal(result.eventColors[2], '#e5ba3b')
    assert.equal(result.timelineComplete, true)
  })

  test('reads events of class version 5, which end before a volume curve' + bits, () => {
    const result = song(width, { audioEventVersion: 5 }, audioTrack(w => [
      () => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { name: 'Old', volume: 2 }),
    ]))
    assert.deepEqual(result.tracks[0].events.map(e => [e.name, e.volume]), [['Old', 2]])
    assert.equal(result.timelineComplete, true)
  })

  test('reads a crossfade without following its reference back to the event that holds it' + bits, () => {
    const result = song(width, {}, audioTrack(w => {
      let inner
      return [
        () => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), {
          name: 'First',
          next: () => { inner = w.audio(960, second, 0, () => w.clip('B', 'b.wav'), { name: 'Second', previous: () => w.a.open.at(-2) }) },
        }),
        () => w.a.ref(inner),
      ]
    }))
    assert.deepEqual(result.tracks[0].events.map(e => [e.start, e.name]), [[0, 'First'], [960, 'Second']])
    assert.equal(result.timelineComplete, true)
  })

  test('places an audio event whose details cannot be read, and reports the timeline partial' + bits, () => {
    const broken = {
      'unknown fade curve': w => {
        w.a.put(uint(0), uint(0xffffffff))
        w.a.object('MFadeIn', () => { w.a.object('MSplineInterpolator', () => w.a.put(uint(0))); w.a.put(float(0.5)) })
      },
      'fade above full gain': w => w.eventTail({ fadeIn: [[0, 0], [100, 2]] }),
      'fade going back in time': w => w.eventTail({ fadeOut: [[0, 1], [100, 0.5], [50, 0]] }),
      'volume that is not a number': w => w.eventTail({ volume: NaN }),
      'bytes after the event': w => { w.eventTail({}); w.a.put(uint(0, 1)) },
      'unknown attribute value kind': w => { w.a.put(uint(1), Buffer.from('xxxx'), uint(3, 2)); w.eventTail({}) },
      // A fade slot that points back at an object instead of writing a fade.
      'shared fade': w => { w.a.put(uint(0), uint(0xffffffff)); w.a.ref(w.a.open.at(-1)) },
    }
    for (const [name, tail] of Object.entries(broken)) {
      const result = song(width, {}, audioTrack(w => [() => w.audio(960, second, 0, () => w.clip('A', 'a.wav'), { tail: () => tail(w) })]))
      const [event] = result.tracks[0].events
      assert.deepEqual([event.start, event.clip.file, 'volume' in event], [960, 'a.wav', false], name)
      assert.equal(result.timelineComplete, false, name)
    }
    const future = song(width, { audioEventVersion: 7 }, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'))]))
    assert.deepEqual([future.tracks[0].events.length, 'volume' in future.tracks[0].events[0], future.timelineComplete], [1, false, false])
  })

  test('reads mute on MIDI parts' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      w.track('MInstrumentTrackEvent', 'Keys', [
        () => w.a.object('MMidiPartEvent', () => { w.place(0, 1920, 0, 2); w.midiPart('Muted', []) }),
        () => w.a.object('MMidiPartEvent', () => { w.place(1920, 1920); w.midiPart('Playing', []) }),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => [e.name, e.muted]), [['Muted', true], ['Playing', false]])
  })

  test('reads a track\'s color, and leaves a track without one uncolored' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(2))
      w.track('MAudioTrackEvent', 'Colored', [], 'MListNode', { color: 8 })
      w.track('MAudioTrackEvent', 'Plain', [])
    })
    const [colored, plain] = result.tracks
    assert.deepEqual([colored.colorIndex, 'colorIndex' in plain, result.timelineComplete], [8, false, true])
    assert.equal(cubaseTrackColor(result, colored, 'studio'), '#30cccc')
    assert.equal(cubaseTrackColor(result, plain, 'studio'), '#929395')
    assert.equal(cubaseTrackColor({ eventColors: null }, colored, 'studio'), 'studio')
  })

  test('draws with the first of a project\'s two color lists' + bits, () => {
    // Older projects keep an older color set first and a newer default second;
    // Cubase draws with the first.
    const alternateColors = defaultEventColors.map(c => (c ^ 0x010101) >>> 0)
    const colored = song(width, { alternateColors }, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { color: 1 })]))
    assert.deepEqual([colored.eventColors[1], colored.tracks[0].events[0].colorIndex, colored.timelineComplete], ['#e57636', 1, true])
    const missing = song(width, { colors: null }, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'))]))
    assert.deepEqual([missing.eventColors, missing.timelineComplete], [null, false])
  })
}

test('an event plays at its volume, shaped by its fades', () => {
  const event = { length: 10000, volume: 0.5, fadeIn: { length: 1000, points: [[0, 0], [1000, 1]] }, fadeOut: { length: 2000, points: [[0, 1], [1000, 0.5], [2000, 0]] } }
  assert.equal(eventGain(event, 0), 0)
  assert.equal(eventGain(event, 500), 0.25)
  assert.equal(eventGain(event, 5000), 0.5)
  assert.equal(eventGain(event, 8500), 0.375)
  assert.equal(eventGain(event, 9500), 0.125)
  assert.equal(eventGain(event, 10000), 0)
  assert.equal(eventGain({ length: 10 }, 5), 1)
  assert.equal(curveAt([[0, 1], [10, 1], [10, 0]], 10), 1)
  assert.equal(curveAt([[0, 1], [10, 1], [10, 0]], 10.5), 0)
  assert.equal(curveAt([[0, 0], [10, 1]], 20), 1)
  const ramp = Array.from({ length: 1001 }, (_, i) => [i, i / 1000])
  assert.equal(curveAt(ramp, 250.5), 0.2505)
})

test('an audio event is labelled by its clip, and by its own name too once they differ', () => {
  const clip = { name: 'Vocal_03' }
  assert.equal(eventName({ type: 'audio', name: 'Take 1', clip }), 'Take 1 (Vocal_03)')
  assert.equal(eventName({ type: 'audio', name: 'Vocal_03', clip }), 'Vocal_03')
  assert.equal(eventName({ type: 'audio', name: '', clip }), 'Vocal_03')
  assert.equal(eventName({ type: 'audio', clip }), 'Vocal_03')
  assert.equal(eventName({ type: 'midi-part', name: 'Riff' }), 'Riff')
})
