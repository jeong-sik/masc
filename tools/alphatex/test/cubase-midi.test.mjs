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
      ['more events counted than written', w => [() => w.note(0, 60, 100, 480)], { extra: 1 }],
      ['an unknown object', w => [() => { w.a.put(uint(0, 1)); w.a.object('MMidiMystery', () => {}) }]],
      ['a note listed twice', w => {
        let once
        return [() => { once = w.noteObject(0, 60, 100, 480) }, () => { w.a.put(uint(0, 1)); w.a.ref(once) }]
      }],
      ['a pitch past 127', w => [() => w.note(0, 128, 100, 480)]],
      ['a velocity past 127', w => [() => w.note(0, 60, 128, 480)]],
      ['an endless note', w => [() => w.note(0, 60, 100, Infinity)]],
      ['a length that is not a number', w => [() => w.note(0, 60, 100, NaN)]],
      ['a negative length', w => [() => w.note(0, 60, 100, -1)]],
      ['a start that is not a number', w => [() => w.note(NaN, 60, 100, 480)]],
      ['a channel past 16', w => [() => w.midi(0xb0, 0, 7, 100, 16)]],
      ['bytes after the last event', w => [() => w.note(0, 60, 100, 480), () => w.a.put(uint(0x90, 1))], { extra: -1 }],
      ['an event class that holds data', w => [() => w.note(0, 60, 100, 480)], {
        classes: w => { w.a.put(uint(1, 1)); w.a.object('MMidiNote', () => w.a.put(uint(1, 1))) },
      }],
      ['an unknown time domain', w => [() => w.note(0, 60, 100, 480)], {
        domain: w => { w.a.put(uint(1)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures) },
      }],
    ]
    const head = { extra: 0, classes: w => w.a.put(uint(0, 1)), domain: w => w.domain() }
    for (const [what, events, options] of broken) {
      const { extra, classes, domain } = { ...head, ...options }
      const result = song(width, w => {
        w.a.put(uint(1))
        keys(w, [[0, () => w.a.object('MMidiPart', () => {
          // The name and list head of a MIDI part, as w.midiPart writes them.
          const list = events(w)
          w.a.put(string('Part'))
          domain(w)
          w.a.put(uint(list.length + extra))
          classes(w)
          for (const event of list) event()
        })]])
      })
      const [part] = result.tracks[0].events
      assert.equal(part?.type, 'midi-part', what)
      assert.equal(part.notes, null, what)
      assert.equal(result.timelineComplete, false, what)
    }
  })

  test('shares a part between its copies and refuses a part inside another' + bits, () => {
    let riff, inner, broken
    const result = song(width, w => {
      w.a.put(uint(1))
      keys(w, [
        [0, () => {
          riff = w.midiPart('Riff', [
            () => w.note(0, 60, 100, 480),
            // A MIDI file event whose bytes hold what looks like another part.
            () => { w.a.put(uint(0, 1)); w.a.object('MSmfEvent', () => { inner = w.midiPart('Inner', [() => w.note(0, 72, 100, 480)]) }) },
          ])
        }],
        // A copy names the same part node, which is read once.
        [7680, () => w.a.ref(riff)],
        // A part node inside the first part's bytes would read them again.
        [15360, () => w.a.ref(inner)],
        [23040, () => { broken = w.midiPart('Broken', [() => w.a.put(uint(0x70, 1))]) }],
        [30720, () => w.a.ref(broken)],
      ])
    })
    const [first, copy, ...rest] = result.tracks[0].events
    assert.deepEqual([first.start, copy.start], [0, 7680])
    assert.equal(copy.notes, first.notes)
    assert.deepEqual([first.notes.map(n => n.pitch), first.otherEvents], [[60], 1])
    // Both copies of a part that cannot be read are placed without notes.
    assert.deepEqual(rest.map(e => [e.start, e.notes]), [[23040, null], [30720, null]])
    assert.equal(result.timelineComplete, false)
  })

  test('refuses a part inside the bytes of a refused part' + bits, () => {
    // Bytes the reader skips hold a part `wide` that holds a part `narrow`
    // and an audio part. After `first` is read, `wide` is made to run on into
    // it, so it is refused, and what it held may not be read on its own.
    let wide, narrow, audio, first
    const result = song(width, w => {
      w.a.put(uint(1))
      w.track('MInstrumentTrackEvent', 'Keys', [
        () => w.a.object('MBlob', () => {
          wide = w.a.object('MMidiPart', () => {
            narrow = w.midiPart('Narrow', [() => w.note(0, 72, 90, 240)])
            audio = w.a.object('MAudioPart', () => { w.a.put(string('Inside')); w.domain(); w.a.put(uint(0)) })
          })
        }),
        () => w.a.object('MMidiPartEvent', () => {
          w.place(0, 7680)
          first = w.midiPart('First', [() => w.note(0, 60, 100, 480)])
          const into = BigInt(first + width + 4 - (wide + width))
          if (width === 8) w.a.bytes.writeBigUInt64BE(into, wide)
          else w.a.bytes.writeUInt32BE(Number(into), wide)
        }),
        () => w.a.object('MMidiPartEvent', () => { w.place(7680, 7680); w.a.ref(wide) }),
        () => w.a.object('MMidiPartEvent', () => { w.place(15360, 7680); w.a.ref(narrow) }),
        () => w.a.object('MAudioPartEvent', () => { w.place(23040, 7680); w.a.ref(audio) }),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => [e.start, e.notes?.map(n => n.pitch)]), [[0, [60]]])
    assert.equal(result.timelineComplete, false)
  })
}

test('names pitches as Cubase does and finds their range', () => {
  assert.deepEqual([60, 0, 61, 127].map(noteName), ['C3', 'C-2', 'C#3', 'G8'])
  assert.deepEqual(pitchRange([{ pitch: 64 }, { pitch: 36 }, { pitch: 72 }]), { low: 36, high: 72 })
  assert.equal(pitchRange([]), null)
})
