import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'
import { noteName, pitchRange } from '../studio-web/cubase-midi.mjs'
import { cubaseProject, string, uint } from './cubase-fixture.mjs'

const song = (width, tracks) => inspectCubaseProject(cubaseProject(width, {}, tracks), 'song.cpr')
const keys = (w, parts) => w.track('MInstrumentTrackEvent', 'Keys', parts.map(([start, part]) =>
  () => w.a.object('MMidiPartEvent', () => { w.place(start, 7680); part() })))

for (const width of [4, 8]) {
  const bits = ' (' + width * 8 + '-bit container)'

  test('reads the notes of MIDI parts past their other events' + bits, () => {
    const result = song(width, w => {
      w.a.put(uint(1))
      keys(w, [
        [1920, () => w.midiPart('Riff', [
          () => w.note(0, 60, 100, 480),
          () => w.midi(0xb0, 0, 7, 100),
          () => w.midi(0xc0, 0, 5, 0),
          () => w.smf(),
          () => w.noteObject(480, 64, 90, 240, 1),
          () => w.midi(0xe0, 960, 0, 64),
          // Written out of order, with no velocity and a recorded length.
          () => w.note(240, 62, 0, 120.5),
        ])],
        // A later part declares no event classes; an empty part counts none.
        [9600, () => w.midiPart('Kick', [() => w.note(0, 36, 80, 960, 9)])],
        [17280, () => w.midiPart('Empty', [])],
      ])
    })
    const [riff, kick, empty] = result.tracks[0].events
    assert.deepEqual(riff.notes, [
      { start: 0, length: 480, pitch: 60, velocity: 100, channel: 0 },
      { start: 240, length: 120.5, pitch: 62, velocity: 0, channel: 0 },
      { start: 480, length: 240, pitch: 64, velocity: 90, channel: 1 },
    ])
    assert.equal(riff.otherEvents, 4)
    assert.deepEqual(kick.notes, [{ start: 0, length: 960, pitch: 36, velocity: 80, channel: 9 }])
    assert.deepEqual([empty.notes, empty.otherEvents], [[], 0])
    assert.equal(result.timelineComplete, true)
  })

  test('places a MIDI part whose events cannot be read, without notes' + bits, () => {
    const broken = [
      ['an unknown status', w => [() => w.note(0, 60, 100, 480), () => w.a.put(uint(0x70, 1))]],
      ['more events counted than written', w => [() => w.note(0, 60, 100, 480)], 1],
      ['an unknown object', w => [() => { w.a.put(uint(0, 1)); w.a.object('MMidiMystery', () => {}) }]],
      ['a note listed twice', w => {
        let once
        return [() => { once = w.noteObject(0, 60, 100, 480) }, () => { w.a.put(uint(0, 1)); w.a.ref(once) }]
      }],
      ['a pitch past 127', w => [() => w.note(0, 128, 100, 480)]],
      ['an endless note', w => [() => w.note(0, 60, 100, Infinity)]],
    ]
    for (const [what, events, extra = 0] of broken) {
      const result = song(width, w => {
        w.a.put(uint(1))
        keys(w, [[0, () => w.a.object('MMidiPart', () => {
          // The name and list head of a MIDI part, as w.midiPart writes them.
          const list = events(w)
          w.a.put(string('Part'))
          w.domain()
          w.a.put(uint(list.length + extra), uint(0, 1))
          for (const event of list) event()
        })]])
      })
      const [part] = result.tracks[0].events
      assert.equal(part?.type, 'midi-part', what)
      assert.equal(part.notes, null, what)
      assert.equal(result.timelineComplete, false, what)
    }
  })
}

test('names pitches as Cubase does and finds their range', () => {
  assert.deepEqual([60, 0, 61, 127].map(noteName), ['C3', 'C-2', 'C#3', 'G8'])
  assert.deepEqual(pitchRange([{ pitch: 64 }, { pitch: 36 }, { pitch: 72 }]), { low: 36, high: 72 })
  assert.equal(pitchRange([]), null)
})
