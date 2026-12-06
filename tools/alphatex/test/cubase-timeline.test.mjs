import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'
import { secondsAtTick, tickAtSeconds } from '../studio-web/cubase-timeline.mjs'
import { Reader } from '../studio-web/cubase-archive.mjs'
import { cubaseProject, float, string, uint } from './cubase-fixture.mjs'

// `files`, if given, collects the bytes written.
function song(width, conductor, tracks, files) {
  const bytes = cubaseProject(width, conductor, tracks)
  files?.push(bytes)
  return inspectCubaseProject(bytes, 'song.cpr')
}

const second = 48000

for (const width of [4, 8]) {
  const bits = ' (' + width * 8 + '-bit container)'

  test('reads audio events with their clip file, sharing a clip between events' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      let clip
      w.track('MAudioTrackEvent', 'Vocal', [
        () => w.audio(1920, 2 * second, 0, () => { clip = w.clip('Take 1', 'Vocal_01.wav') }),
        () => w.audio(7680, 1.5 * second, 0.25 * second, () => w.a.ref(clip)),
      ])
    })
    const take = { name: 'Take 1', file: 'Vocal_01.wav', folder: '/Volumes/Song/Audio/', secondsPerSample: 1 / 48000 }
    const plain = { muted: false, name: '', volume: 1, fadeIn: null, fadeOut: null, layer: -1 }
    assert.deepEqual(result.tracks, [{ name: 'Vocal', kind: 'Audio', depth: 0, events: [
      { type: 'audio', start: 1920, length: 2 * second, offset: 0, clip: take, ...plain },
      { type: 'audio', start: 7680, length: 1.5 * second, offset: 0.25 * second, clip: take, ...plain },
    ], eventsComplete: true }])
    assert.equal(result.timelineComplete, true)
  })

  test('reads an event first written inside its neighbour' + bits, () => {
    // A crossfade stores the next event inside the previous one; the list then
    // points back at it.
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      let inner
      w.track('MAudioTrackEvent', 'Bass', [
        () => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), {
          next: () => { inner = w.audio(960, second, 0, () => w.clip('B', 'b.wav')) },
        }),
        () => w.a.ref(inner),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => [e.start, e.clip.file]), [[0, 'a.wav'], [960, 'b.wav']])
    assert.equal(result.timelineComplete, true)
  })

  test('stops a list at a member another list already holds' + bits, () => {
    // An event named twice: the list stops there, before the event after it.
    const events = song(width, {}, w => {
      w.a.put(uint(1))
      let once
      w.track('MAudioTrackEvent', 'Twice', [
        () => { once = w.audio(0, second, 0, () => w.clip('C', 'c.wav')) },
        () => w.a.ref(once),
        () => w.audio(960, second, 0, () => w.clip('D', 'd.wav')),
      ])
    })
    assert.deepEqual(events.tracks[0].events.map(e => e.clip.file), ['c.wav'])
    assert.equal(events.tracks[0].eventsComplete, false)
    assert.equal(events.trackListComplete, true)
    // A list in a time domain other than ticks is not read at all.
    const domain = song(width, {}, w => {
      w.a.put(uint(1))
      w.a.object('MAudioTrackEvent', () => {
        w.a.put(Buffer.alloc(26))
        w.a.object('MListNode', () => w.a.put(string('Seconds'), uint(1)))
        w.a.put(uint(0))
      })
    })
    assert.deepEqual(domain.tracks, [{ name: 'Seconds', kind: 'Audio', depth: 0, events: [], eventsComplete: false }])
    assert.equal(domain.timelineComplete, false)
    // Bytes after the last event the list counts are not read.
    const tail = song(width, {}, w => {
      w.a.put(uint(1))
      w.a.object('MAudioTrackEvent', () => {
        w.a.put(Buffer.alloc(26))
        w.a.object('MListNode', () => { w.a.put(string('Tail')); w.domain(); w.a.put(uint(0), uint(7)) })
        w.a.put(uint(0))
      })
    })
    assert.deepEqual([tail.tracks[0].events, tail.tracks[0].eventsComplete, tail.timelineComplete], [[], false, false])
    assert.equal(events.timelineComplete, false)
    // A track named twice in the track list: the tracks after it are not listed.
    const tracks = song(width, {}, w => {
      w.a.put(uint(3))
      const first = w.track('MAudioTrackEvent', 'First', [])
      w.a.ref(first)
      w.track('MAudioTrackEvent', 'Last', [])
    })
    assert.deepEqual(tracks.tracks.map(t => t.name), ['First'])
    assert.equal(tracks.trackListComplete, false)
    // A clip whose hit points name one of another clip's cannot be read.
    const hits = song(width, {}, w => {
      w.a.put(uint(1))
      let hit
      w.track('MAudioTrackEvent', 'Hits', [
        () => w.audio(0, second, 0, () => w.a.object('PAudioClip', () => {
          w.a.put(string('A'), uint(10), float(1 / 48000), uint(1))
          hit = w.a.object('MHitPointEvent', () => w.a.put(Buffer.alloc(26)))
          w.a.object('FNPath', () => w.a.put(string('a.wav'), Buffer.from('WAVE'), string('wav'), string('wav'),
            string('Wave File'), uint(2), uint(0, 2), string('/Audio/')))
        })),
        () => w.audio(960, second, 0, () => w.a.object('PAudioClip', () => {
          w.a.put(string('B'), uint(10), float(1 / 48000), uint(1))
          w.a.ref(hit)
          w.a.object('FNPath', () => w.a.put(string('b.wav'), Buffer.from('WAVE'), string('wav'), string('wav'),
            string('Wave File'), uint(2), uint(0, 2), string('/Audio/')))
        })),
      ])
    })
    assert.deepEqual(hits.tracks[0].events.map(e => e.clip.file), ['a.wav'])
    assert.equal(hits.timelineComplete, false)
  })

  test('reads markers, ranges, shared MIDI parts and audio parts' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(3))
      w.track('MMarkerTrackEvent', 'Markers', [
        () => w.marker('MMarkerEvent', 'Verse', 2, 3840, 0),
        () => w.marker('MRangeMarkerEvent', 'Chorus', 3, 7680, 3840),
      ])
      let shared
      w.track('MInstrumentTrackEvent', 'Keys', [
        () => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); shared = w.midiPart('Riff', []) }),
        () => w.a.object('MMidiPartEvent', () => { w.place(7680, 7680); w.a.ref(shared) }),
      ])
      w.track('MAudioTrackEvent', 'Drums', [
        () => w.a.object('MAudioPartEvent', () => {
          w.place(15360, 3840)
          w.a.object('MAudioPart', () => {
            w.a.put(string('Fill'), uint(0))
            w.a.ref(w.conductor.tempo)
            w.a.ref(w.conductor.signatures)
            w.a.put(uint(1))
            w.audio(480, second / 2, 0, () => w.clip('Snare', 'snare.wav'))
          })
        }),
      ])
    })
    assert.deepEqual(result.tracks[0].events, [
      { type: 'marker', id: 2, name: 'Verse', start: 3840, length: 0, offset: 0 },
      { type: 'range', id: 3, name: 'Chorus', start: 7680, length: 3840, offset: 0 },
    ])
    assert.deepEqual(result.tracks[1].events, [
      { type: 'midi-part', name: 'Riff', start: 0, length: 7680, offset: 0, muted: false, notes: [], otherEvents: 0, layer: -1 },
      { type: 'midi-part', name: 'Riff', start: 7680, length: 7680, offset: 0, muted: false, notes: [], otherEvents: 0, layer: -1 },
    ])
    const [fill] = result.tracks[2].events
    assert.equal(fill.type, 'audio-part')
    assert.equal(fill.name, 'Fill')
    assert.deepEqual(fill.events.map(e => [e.start, e.length, e.clip.file]), [[480, second / 2, 'snare.wav']])
    assert.equal(result.timelineComplete, true)
  })

  test('reports an event class it does not read as a partial timeline' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      w.track('MAudioTrackEvent', 'Future', [
        () => w.a.object('MVideoEvent', () => w.place(0, 100)),
        () => w.audio(0, second, 0, () => w.clip('A', 'a.wav')),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => e.clip.file), ['a.wav'])
    assert.equal(result.tracks[0].eventsComplete, false)
    assert.equal(result.timelineComplete, false)
  })

  test('reads an empty chord track as complete and one with chords as partial' + bits, () => {
    const chords = events => song(width, {}, w => {
      w.a.put(uint(2))
      w.track('MChordTrackEvent', 'Chords', events(w), 'MChordTrackNode')
      w.track('MMarkerTrackEvent', 'Markers', [() => w.marker('MMarkerEvent', 'Verse', 1, 0, 0)])
    })
    const empty = chords(() => [])
    assert.deepEqual(empty.tracks.map(t => [t.kind, t.events.length]), [['Chord', 0], ['Marker', 1]])
    assert.equal(empty.timelineComplete, true)
    const filled = chords(w => [() => w.a.object('MChordEvent', () => w.place(0, 1920))])
    assert.deepEqual(filled.tracks.map(t => [t.kind, t.events.length]), [['Chord', 0], ['Marker', 1]])
    assert.equal(filled.timelineComplete, false)
  })

  test('reads tempo jumps and ramps and converts ticks and seconds both ways' + bits, () => {
    // 60 BPM ramps to 120 BPM over four beats, then jumps to 90 BPM.
    const rampEnd = 4 * Math.log(2)
    const tempo = [[60, 0, 0, 0], [120, 1920, rampEnd, 1], [90, 3840, rampEnd + 2, 0]]
    const result = song(width, { tempo, signatures: [[0, 4, 4], [71040, 5, 4], [167040, 4, 4]] }, w => {
      w.a.put(uint(1))
      w.track('MAudioTrackEvent', 'Click', [])
    })
    // Cubase stores seconds per quarter as f32, so 90 BPM reads back as 89.9999973.
    assert.deepEqual(result.tempo.points.map(p => [p.tick, Number(p.bpm.toFixed(3)), p.ramp]), [[0, 60, false], [1920, 120, true], [3840, 90, false]])
    assert.deepEqual(result.signatures, [
      { tick: 0, numerator: 4, denominator: 4 }, { tick: 71040, numerator: 5, denominator: 4 }, { tick: 167040, numerator: 4, denominator: 4 },
    ])
    // Halfway up the ramp the tempo is 90 BPM.
    assert.ok(Math.abs(secondsAtTick(result.tempo, 960) - 4 * Math.log(1.5)) < 1e-9)
    assert.ok(Math.abs(secondsAtTick(result.tempo, 3840 + 960) - (rampEnd + 2 + 2 * 60 / 90)) < 1e-6)
    // Before the first point its tempo holds.
    assert.equal(secondsAtTick(result.tempo, -480), -1)
    for (const tick of [-480, 0, 300, 960, 1920, 2500, 3840, 10000]) {
      assert.ok(Math.abs(tickAtSeconds(result.tempo, secondsAtTick(result.tempo, tick)) - tick) < 1e-6, String(tick))
    }
    assert.equal(result.timelineComplete, true)
  })

  test('refuses a tempo map or signature list that contradicts itself' + bits, () => {
    const empty = w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Click', []) }
    const wrongTime = song(width, { tempo: [[120, 0, 0, 0], [60, 3840, 5, 0]] }, empty)
    assert.equal(wrongTime.tempo, null)
    assert.equal(wrongTime.timelineComplete, false)
    const offBar = song(width, { signatures: [[0, 4, 4], [1000, 3, 4]] }, empty)
    assert.equal(offBar.signatures, null)
    assert.equal(offBar.timelineComplete, false)
    assert.equal(offBar.trackListComplete, true)
  })

  test('shares one audio part between copies and refuses a part event of the other kind' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(2))
      let fill
      w.track('MAudioTrackEvent', 'Drums', [
        () => w.a.object('MAudioPartEvent', () => {
          w.place(0, 3840)
          fill = w.a.object('MAudioPart', () => {
            w.a.put(string('Fill'), uint(0))
            w.a.ref(w.conductor.tempo)
            w.a.ref(w.conductor.signatures)
            w.a.put(uint(1))
            w.audio(480, second / 2, 0, () => w.clip('Snare', 'snare.wav'))
          })
        }),
        () => w.a.object('MAudioPartEvent', () => { w.place(3840, 3840); w.a.ref(fill) }),
      ])
      w.track('MInstrumentTrackEvent', 'Keys', [
        () => w.a.object('MMidiPartEvent', () => { w.place(0, 3840); w.a.ref(fill) }),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => [e.type, e.start, e.events.length]), [['audio-part', 0, 1], ['audio-part', 3840, 1]])
    assert.deepEqual(result.tracks[1].events, [])
    assert.equal(result.timelineComplete, false)
  })

  test('reads a shared object or list member once, even when it cannot be read' + bits, () => {
    // Every reference to one object must cost about as much as reading the
    // reference, however large the object or its class name. Count the
    // archive numbers the reader decodes rather than time it.
    let reads = 0
    const number = Reader.prototype.number
    Reader.prototype.number = function (size) { reads++; return number.call(this, size) }
    try {
      const copies = 300
      const bytes = []
      const longName = song(width, {}, w => {
        w.a.put(uint(1 + copies))
        const track = w.a.object('M' + 'Z'.repeat(20000), () => {
          w.a.put(Buffer.alloc(26))
          w.a.object('MListNode', () => { w.a.put(string('Long')); w.domain(); w.a.put(uint(0)) })
        })
        for (let i = 0; i < copies; i++) w.a.ref(track)
      }, bytes)
      assert.equal(longName.trackListComplete, false)
      const brokenClip = song(width, {}, w => {
        w.a.put(uint(1))
        let clip
        w.track('MAudioTrackEvent', 'Broken', [
          () => w.audio(0, second, 0, () => {
            clip = w.a.object('PAudioClip', () => {
              w.a.put(string('Bad'), uint(10), float(1 / 48000), uint(2000))
              for (let i = 0; i < 2000; i++) w.a.object('MHitPointEvent', () => w.a.put(Buffer.alloc(26)))
              w.a.object('XPath', () => {})
            })
          }),
          ...Array.from({ length: copies }, (_, i) => () => w.audio(i, second, 0, () => w.a.ref(clip))),
        ])
      }, bytes)
      assert.deepEqual(brokenClip.tracks[0].events, [])
      assert.equal(brokenClip.timelineComplete, false)
      // Track nodes whose list bodies overlap: each of `lists` names its own
      // node, and every node's events run on into one shared tail.
      const readsBefore = reads, own = []
      const lists = 200, tail = 200, overlapping = song(width, {}, w => {
        const a = w.a, word = n => uint(n, width), highBit = 1n << BigInt(width * 8 - 1)
        const nodes = []
        w.a.put(uint(1 + lists))
        w.track('MAudioTrackEvent', 'Holder', [() => a.object('MBlob', () => {
          const declared = name => BigInt(a.bytes.indexOf(Buffer.concat([Buffer.alloc(width, 255), string(name), uint(0, 2)])))
          const node = word(highBit | declared('MListNode')), blob = word(highBit | declared('MBlob'))
          const frame = 6 * width + 14, base = a.bytes.length, shared = base + lists * frame, end = shared + tail * 2 * width
          for (let j = 0; j < lists; j++) {
            const at = base + j * frame
            nodes.push(at + width)
            a.put(node, word(end - at - 2 * width), string('F'), uint(0), word(w.conductor.tempo), word(w.conductor.signatures),
              uint(1 + tail), blob, word(shared - at - frame))
          }
          for (let i = 0; i < tail; i++) a.put(blob, word(0))
        })])
        for (const at of nodes) a.object('MAudioTrackEvent', () => { a.put(Buffer.alloc(26)); a.ref(at) })
      }, own)
      assert.equal(overlapping.tracks.length, 1 + lists)
      assert.equal(overlapping.timelineComplete, false)
      assert.ok(reads - readsBefore < own[0].length, `${reads - readsBefore} numbers decoded from ${own[0].length} bytes of overlapping lists`)
      const size = bytes.reduce((sum, b) => sum + b.length, 0)
      assert.ok(reads < size, `${reads} numbers decoded from ${size} bytes`)
    } finally { Reader.prototype.number = number }
  })

  test('refuses tempo maps with an endless tempo, a ramp on one tick or no rehearsal tempo' + bits, () => {
    const empty = w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Click', []) }
    for (const conductor of [
      { tempo: [[0, 0, 0, 0]] },
      { tempo: [[60, 0, 0, 0], [120, 0, 999, 1]] },
      { rehearsal: NaN },
    ]) {
      const result = song(width, conductor, empty)
      assert.equal(result.tempo, null, JSON.stringify(conductor))
      assert.equal(result.timelineComplete, false)
    }
    // A jump may share the tick of the point before.
    assert.notEqual(song(width, { tempo: [[60, 0, 0, 0], [120, 0, 0, 0]] }, empty).tempo, null)
  })

  test('refuses an event of endless length' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      w.track('MAudioTrackEvent', 'Endless', [() => w.audio(0, Infinity, 0, () => w.clip('A', 'a.wav'))])
    })
    assert.deepEqual(result.tracks[0].events, [])
    assert.equal(result.timelineComplete, false)
  })
}
