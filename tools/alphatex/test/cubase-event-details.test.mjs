import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'
import { curveAt, eventGain, partEventLayer, stacked } from '../studio-web/cubase-event-details.mjs'
import { arrangeView, cubaseTrackColor, eventName, layoutRows } from '../studio-web/cubase-arrange.mjs'
import { Reader, UnreadableLayout, archiveReader, byteClaims } from '../studio-web/cubase-archive.mjs'
import { cubaseProject, defaultEventColors, float, string, uint } from './cubase-fixture.mjs'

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
      fadeIn: { length: 4800, points: fadeIn }, fadeOut: { length: 2400, points: fadeOut }, colorIndex: 2, layer: -1,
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
    assert.deepEqual(result.tracks[0].events.map(e => [e.start, e.name, e.crossfadeFrom]), [[0, 'First', undefined], [960, 'Second', 0]])
    assert.equal(result.timelineComplete, true)
    // A crossfade slot that names nothing leaves the event's details
    // unread.
    const empty = song(width, {}, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { previous: () => 0 })]))
    assert.deepEqual([empty.tracks[0].events[0].layer, empty.timelineComplete], [null, false])
    // A crossfade that names no earlier event of its list is not followed,
    // and the list is read in part.
    const self = song(width, {}, audioTrack(w => [
      () => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { previous: () => w.a.open.at(-1) }),
    ]))
    assert.deepEqual([self.tracks[0].events.map(e => e.crossfadeFrom), self.tracks[0].eventsComplete, self.timelineComplete], [[undefined], false, false])
  })

  test('places an audio event whose details cannot be read, and reports the timeline partial' + bits, () => {
    const broken = {
      'unknown fade curve': w => {
        w.a.put(uint(0), uint(0xffffffff))
        w.a.object('MFadeIn', () => { w.a.object('MSplineInterpolator', () => w.a.put(uint(0))); w.a.put(float(0.5)) })
      },
      'fade above full gain': w => w.eventTail({ fadeIn: [[0, 0], [50, 2], [100, 1]] }),
      'fade going back in time': w => w.eventTail({ fadeOut: [[0, 1], [100, 0.5], [50, 0]] }),
      'fade point at no time': w => w.eventTail({ fadeIn: [[0, 0], [Infinity, 1]], odd: { range: [0, 100, 0, 1] } }),
      'fade ending away from its length': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { range: [0, 200, 0, 1] } }),
      'fade ending a millionth off its length': w => w.eventTail({ fadeIn: [[0, 0], [100.0001, 1]], odd: { range: [0, 100, 0, 1] } }),
      'negative color': w => w.eventTail({ color: 2n ** 64n - 1n }),
      'fade of no length': w => w.eventTail({ fadeIn: [[0, 0], [0, 1]] }),
      'fade of endless length': w => w.eventTail({ fadeIn: [[0, 0], [Infinity, 1]] }),
      'fade range not from zero': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { range: [1, 100, 0, 1] } }),
      'fade range below silence': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { range: [0, 100, -1, 1] } }),
      'fade range above full gain': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { range: [0, 100, 0, 2] } }),
      'fade starting after its start': w => w.eventTail({ fadeIn: [[10, 0], [100, 1]] }),
      'fade-in that ends below full gain': w => w.eventTail({ fadeIn: [[0, 0], [100, 0.5]] }),
      'fade-out that starts below full gain': w => w.eventTail({ fadeOut: [[0, 0.5], [100, 0]] }),
      'fade-out in the fade-in slot': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { fadeIn: 'MFadeOut' } }),
      'unknown fade curve class': w => w.eventTail({ fadeIn: [[0, 0], [100, 1]], odd: { curve: 'MSplineInterpolator' } }),
      'unknown volume curve class': w => w.eventTail({ odd: { volumeCurve: 'MOther' } }),
      'volume that is not a number': w => w.eventTail({ volume: NaN }),
      'volume below silence': w => w.eventTail({ volume: -1 }),
      'bytes after the event': w => { w.eventTail({}); w.a.put(uint(0, 1)) },
      'unknown attribute value kind': w => { w.a.put(uint(1), Buffer.from('xxxx'), uint(3, 2)); w.eventTail({}) },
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

  test('reads mute on MIDI parts from its own flag bit' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      w.track('MInstrumentTrackEvent', 'Keys', [
        () => w.a.object('MMidiPartEvent', () => { w.place(0, 1920, 0, 2); w.midiPart('Muted', []) }),
        () => w.a.object('MMidiPartEvent', () => { w.place(1920, 1920); w.midiPart('Playing', []) }),
        // Another flag bit, which is not read.
        () => w.a.object('MMidiPartEvent', () => { w.place(3840, 1920, 0, 1); w.midiPart('Other flag', []) }),
      ])
    })
    assert.deepEqual(result.tracks[0].events.map(e => [e.name, e.muted]), [['Muted', true], ['Playing', false], ['Other flag', false]])
  })

  test('refuses a fade one event names by reference to another event\'s fade' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(1))
      let clip, fade
      const after = () => { w.a.none(); w.a.put(float(0), string('x'), uint(0), float(1, 4), uint(0), uint(0, 2)); w.a.object('VolumeCurveDataNode', () => w.a.put(Buffer.alloc(20))) }
      w.track('MAudioTrackEvent', 'Take', [
        () => w.audio(0, second, 0, () => { clip = w.clip('A', 'a.wav') }, { tail: () => {
          w.a.put(uint(0), uint(0xffffffff))
          fade = w.a.object('MFadeIn', () => { w.a.object('MLinearInterpolator', () => w.a.put(uint(2), float(0), float(0), float(100), float(1), float(0), float(100), float(0), float(1))); w.a.put(float(0.5)) })
          after()
        } }),
        () => w.audio(960, second, 0, () => w.a.ref(clip), { tail: () => { w.a.put(uint(0), uint(0xffffffff)); w.a.ref(fade); after() } }),
      ])
    })
    const [first, second_] = result.tracks[0].events
    assert.deepEqual([first.fadeIn?.length, 'fadeIn' in second_, result.timelineComplete], [100, false, false])
  })

  test('reads bytes after an event\'s clip once, however many events overlap them' + bits, () => {
    // Each later event's header hides inside an attribute object of the first
    // event, and its body runs on to the first event's end. Every one of them
    // would otherwise read the first event's fade.
    const count = 50, points = 200
    const result = song(width, {}, w => {
      const highBit = 1n << BigInt(width * 8 - 1)
      w.a.put(uint(1))
      let declaration, clip
      const lengths = []
      const events = [() => {
        declaration = w.a.bytes.length
        w.audio(0, second, 0, () => { clip = w.clip('A', 'a.wav') }, { tail: () => {
          w.a.put(uint(count - 1))
          for (let k = 1; k < count; k++) {
            w.a.put(Buffer.from('xxxx'), uint(2, 2))
            w.a.object('XHolder', () => {
              w.a.put(uint(highBit | BigInt(declaration), width))
              lengths.push(w.a.bytes.length)
              w.a.put(uint(0, width), uint(0, 2), float(k * 10), float(second), float(0), uint(clip, width), uint(count - 1 - k))
            })
          }
          w.a.put(uint(0xffffffff))
          w.a.object('MFadeIn', () => {
            w.a.object('MLinearInterpolator', () => w.a.put(uint(points), ...Array.from({ length: points }, (_, i) => [float(i), float(i / (points - 1))]).flat(),
              float(0), float(points - 1), float(0), float(1)))
            w.a.put(float(0.5))
          })
          w.a.none()
          w.a.put(float(0), string('x'), uint(0), float(1, 4), uint(0), uint(0, 2))
          w.a.object('VolumeCurveDataNode', () => w.a.put(Buffer.alloc(20)))
        } })
        const bytes = w.a.bytes
        for (const at of lengths) {
          if (width === 8) bytes.writeBigUInt64BE(BigInt(bytes.length - at - width), at)
          else bytes.writeUInt32BE(bytes.length - at - width, at)
        }
      }]
      for (let k = 0; k < count - 1; k++) events.push(() => w.a.ref(lengths[k]))
      w.track('MAudioTrackEvent', 'Take', events)
    })
    const events = result.tracks[0].events
    assert.equal(events.length, count)
    assert.equal(events.reduce((sum, e) => sum + (e.fadeIn?.points.length ?? 0), 0), points)
    assert.equal(result.timelineComplete, false)
  })

  test('keeps a track\'s color unknown where its attributes cannot be read' + bits, () => {
    for (const [name, attributes] of Object.entries({
      'color past two bytes': [uint(1), Buffer.from('braF'), uint(1, 2), uint(0x10000, 8)],
      'color kept as a float': [uint(1), Buffer.from('braF'), uint(4, 2), float(3)],
      'unknown attribute kind': [uint(1), Buffer.from('xxxx'), uint(3, 2), uint(0, 8)],
    })) {
      const result = song(width, {}, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Odd', [], 'MListNode', { attributes: () => w.a.put(...attributes) }) })
      assert.deepEqual([result.tracks[0].colorIndex, result.timelineComplete], [null, false], name)
      assert.equal(cubaseTrackColor(result, result.tracks[0], 'studio'), 'studio', name)
    }
  })

  test('reads the project\'s colors after a last track that ends at its node' + bits, () => {
    const result = song(width, {}, w => {
      w.a.put(uint(2))
      w.track('MAudioTrackEvent', 'Colored', [], 'MListNode', { color: 3 })
      w.track('MAudioTrackEvent', 'Bare', [], 'MListNode', { attributes: null })
    })
    assert.deepEqual([result.eventColors?.length, result.tracks[0].colorIndex, result.tracks[1].colorIndex], [16, 3, null])
  })

  test('reads attributes once, however many tracks run into one list' + bits, () => {
    // Every later track's attribute list holds one object entry, whose body
    // runs on into the first track's list, which names a color.
    const count = 30
    const result = song(width, {}, w => {
      const highBit = 1n << BigInt(width * 8 - 1), word = n => uint(n, width)
      w.a.put(uint(count))
      const trackClass = w.a.bytes.length
      const nodes = [], tracks = []
      w.track('MAudioTrackEvent', 'First', [], 'MListNode', { attributes: () => {
        w.a.put(uint(1), Buffer.from('hold'), uint(2, 2))
        const holderClass = w.a.bytes.length
        w.a.object('XHolder', () => {
          for (let k = 1; k < count; k++) nodes.push(w.a.object('MListNode', () => { w.a.put(string('Track ' + k)); w.domain(); w.a.put(uint(0)) }))
          // Track headers, each with one entry skipping on to the shared list.
          const parts = [], lengths = []
          let at = w.a.bytes.length
          const add = bytes => { parts.push(bytes); at += bytes.length }
          for (const node of nodes) {
            add(word(highBit | BigInt(trackClass)))
            tracks.push(at); lengths.push(['track', parts.length, at]); add(word(0))
            add(Buffer.alloc(26)); add(word(node)); add(uint(2)); add(Buffer.from('skip')); add(uint(2, 2)); add(word(highBit | BigInt(holderClass)))
            lengths.push(['skip', parts.length, at]); add(word(0))
          }
          const shared = at
          add(Buffer.from('braF')); add(uint(1, 2)); add(uint(5, 8))
          for (const [kind, i, from] of lengths) parts[i] = word((kind === 'track' ? at : shared) - from - width)
          w.a.put(Buffer.concat(parts))
        })
      } })
      for (const at of tracks) w.a.ref(at)
    })
    assert.equal(result.tracks.length, count)
    assert.equal(result.tracks.filter(t => t.colorIndex === 5).length, 1)
    assert.equal(result.timelineComplete, false)
  })

  test('reports a color past the project\'s colors as partial' + bits, () => {
    const event = song(width, {}, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { color: 16 })]))
    assert.deepEqual([event.tracks[0].events[0].colorIndex, event.timelineComplete], [16, false])
    const track = song(width, {}, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Odd', [], 'MListNode', { color: 99 }) })
    assert.deepEqual([track.tracks[0].colorIndex, track.timelineComplete], [99, false])
    const inside = song(width, {}, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { color: 15 })]))
    assert.equal(inside.timelineComplete, true)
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
    const other = song(width, { colorSet: 'UOtherSet' }, audioTrack(w => [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'))]))
    assert.deepEqual([other.eventColors, other.timelineComplete], [null, false])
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

test('reads an object header only as long as Cubase writes one', () => {
  // A long class name or a long run of base classes would be read again by
  // every event whose bytes overlap it, before its claim refuses it.
  const object = (bases, name) => {
    const declare = (marker, text) => Buffer.concat([uint(marker), string(text), uint(0, 2)])
    const bytes = Buffer.concat([...Array.from({ length: bases }, (_, i) => declare(0xfffffffe, 'MBase' + i)), declare(0xffffffff, name), uint(0)])
    const view = new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength), chunk = new Reader(view)
    return () => archiveReader(chunk, 4)(chunk)
  }
  assert.equal(object(8, 'M' + 'x'.repeat(253))().name, 'M' + 'x'.repeat(253))
  assert.throws(object(0, 'M' + 'x'.repeat(254)), UnreadableLayout)
  assert.throws(object(9, 'MEvent'), UnreadableLayout)
  // Base classes are declared only in front of a new object, not of a
  // reference back to one already written.
  const first = Buffer.concat([uint(0xffffffff), string('MEvent'), uint(0, 2), uint(0)])
  const bytes = Buffer.concat([first, uint(0xfffffffe), string('MBase'), uint(0, 2), uint(first.length - 4)])
  const chunk = new Reader(new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength)), next = archiveReader(chunk, 4)
  next(chunk)
  assert.throws(() => next(chunk), UnreadableLayout)
})

// Paints a project once on a canvas that only records calls. Gives the path
// call counts, the path points drawn in `ink`, each box outline, and the
// view's elements, to move the pointer over.
const ink = '#777'
function paintCalls(doc, width = 1000) {
  const counts = { lineTo: 0, moveTo: 0 }, path = [], boxes = []
  const ctx = new Proxy({}, {
    get: (own, key) => key in own ? own[key]
      : key in counts ? (x, y) => { counts[key]++; if (own.strokeStyle === ink) path.push([key, x, y]) }
      : key === 'strokeRect' ? (...rect) => boxes.push(rect) : () => {},
    set: (own, key, value) => { own[key] = value; return true },
  })
  ctx.canvas = { width }
  const element = () => ({
    dataset: {}, style: { setProperty() {} }, hidden: false, textContent: '', clientWidth: width, clientHeight: 600,
    scrollLeft: 0, scrollTop: 0, scrollTo() {}, addEventListener() {}, replaceChildren() {}, append() {},
    getContext: () => ctx, getBoundingClientRect: () => ({ left: 0, top: 0 }),
  })
  const saved = Object.fromEntries(['requestAnimationFrame', 'devicePixelRatio', 'ResizeObserver', 'document', 'window'].map(k => [k, globalThis[k]]))
  let frame, host
  Object.assign(globalThis, {
    requestAnimationFrame: run => { frame = run; return 1 }, devicePixelRatio: 1,
    ResizeObserver: class { observe() {} disconnect() {} }, document: { createElement: element }, window: {},
  })
  try {
    host = {
      hidden: false,
      set innerHTML(html) { this.found = [...html.matchAll(/data-a="(\w+)"/g)].map(m => Object.assign(element(), { dataset: { a: m[1] } })) },
      querySelectorAll() { return this.found },
    }
    const colors = () => ({ surface: '#111', bar: '#222', grid: '#333', secondary: '#444', accent: '#555', page: '#666', ink, tracks: ['#888'] })
    arrangeView(host, colors).show(doc)
    frame()
  } finally { Object.assign(globalThis, saved) }
  const el = Object.fromEntries(host.found.map(n => [n.dataset.a, n]))
  // A browser keeps scrollLeft at 0 or more; the fake element does not.
  el.lanes.scrollLeft = Math.max(0, el.lanes.scrollLeft)
  return { ...counts, path, boxes, el }
}

// The drawn fade lines, each a list of [x, y] from a moveTo to the next.
const lines = path => path.reduce((out, [op, x, y]) => {
  if (op === 'moveTo') out.push([])
  out.at(-1).push([x, y])
  return out
}, [])

test('draws a fade once per column, however many copies of its part are stacked', () => {
  const copies = 300, points = 2000
  const doc = song(4, {}, w => {
    w.a.put(uint(1))
    let part
    const fadeIn = Array.from({ length: points }, (_, i) => [i * second / (points - 1), i / (points - 1)])
    const events = [() => w.a.object('MAudioPartEvent', () => {
      w.place(0, 3840)
      part = w.a.object('MAudioPart', () => {
        w.a.put(string('Fill'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(1))
        w.audio(0, 2 * second, 0, () => w.clip('A', 'a.wav'), { fadeIn })
      })
    })]
    // Each copy starts a little after the last, so each shows a column or two.
    for (let k = 1; k < copies; k++) events.push(() => w.a.object('MAudioPartEvent', () => { w.place(k * 8, 3840); w.a.ref(part) }))
    w.track('MAudioTrackEvent', 'Take', events)
  })
  assert.equal(doc.tracks[0].events.length, copies)
  const counts = paintCalls(doc)
  assert.ok(counts.lineTo + counts.moveTo > 0 && counts.lineTo + counts.moveTo <= 1000, JSON.stringify(counts))
})

test('draws a fade where it plays, through the middle of each column', () => {
  // 120 BPM: a second is 960 ticks. The event lasts 4 s with a 1 s fade-in and
  // a 0.5 s fade-out; a later event covers its last 0.25 s.
  const doc = song(4, {}, audioTrack(w => [
    () => w.audio(0, 4 * second, 0, () => w.clip('A', 'a.wav'), { fadeIn: [[0, 0], [second, 1]], fadeOut: [[0, 1], [second / 2, 0]] }),
    () => w.audio(3600, second, 0, () => w.clip('B', 'b.wav')),
  ]))
  const { path, boxes } = paintCalls(doc)
  const [fadeIn, fadeOut] = lines(path)
  // A box outline is drawn from its rounded start plus half a pixel, one pixel
  // narrower than the event. The event starts at column 0.
  const eventWidth = boxes[0][2] + 1, laterStart = boxes[1][0] - 0.5
  const near = (x, expected) => Math.abs(x - expected) <= 1.5
  // The wave area runs from 16 px below the row top to 4 px above its foot.
  const bottom = boxes[0][1] - 2.5 + 46 - 4, top = bottom - 26
  // The line through the fade-in's points meets the foot at the event's start,
  // which it does only when each point is the curve at its column's middle.
  const slope = (fadeIn[1][1] - fadeIn[0][1]) / (fadeIn[1][0] - fadeIn[0][0])
  assert.ok(Math.abs(fadeIn[0][0] + (bottom - fadeIn[0][1]) / slope) < 0.01, JSON.stringify(fadeIn.slice(0, 2)))
  assert.ok(fadeIn.every(([x]) => x % 1 === 0.5))
  assert.ok(near(fadeIn.at(-1)[0], eventWidth / 4) && fadeIn.at(-1)[1] - top < 1, JSON.stringify(fadeIn.at(-1)))
  // The fade-out starts at 3.5 s near full height and stops where the later event covers it.
  assert.ok(near(fadeOut[0][0], eventWidth * 7 / 8) && fadeOut[0][1] - top < 1, JSON.stringify(fadeOut[0]))
  assert.ok(near(fadeOut.at(-1)[0], laterStart), JSON.stringify([fadeOut.at(-1), laterStart]))
})

test('draws no part of a fade under a later event, nor a fade under two pixels', () => {
  // The later event runs from 0.5 s to 1.25 s, over the start of the fade-in at 1 s.
  const covered = song(4, {}, audioTrack(w => [
    () => w.audio(960, 4 * second, 0, () => w.clip('A', 'a.wav'), { fadeIn: [[0, 0], [second, 1]] }),
    () => w.audio(480, 0.75 * second, 0, () => w.clip('B', 'b.wav')),
  ]))
  const { path, boxes } = paintCalls(covered)
  const [fadeIn] = lines(path), laterEnd = boxes[1][0] - 0.5 + boxes[1][2] + 1
  assert.ok(Math.abs(fadeIn[0][0] - laterEnd) <= 1.5, JSON.stringify([fadeIn[0], laterEnd]))
  const tiny = song(4, {}, audioTrack(w => [() => w.audio(0, 4 * second, 0, () => w.clip('A', 'a.wav'), { fadeIn: [[0, 0], [1, 1]] })]))
  assert.equal(paintCalls(tiny).path.length, 0)
})

test('an event keeps its layer, and the one on the higher layer is drawn over the other', () => {
  // The first event lies on a higher layer, as after Cubase's Move to Front,
  // so it is drawn last though the second comes later in the list.
  const fronted = song(4, {}, audioTrack(w => [
    () => w.audio(0, 2 * second, 0, () => w.clip('A', 'a.wav'), { layer: 0 }),
    () => w.audio(480, second, 0, () => w.clip('B', 'b.wav')),
  ]))
  assert.deepEqual(fronted.tracks[0].events.map(e => e.layer), [0, -1])
  const { boxes, el } = paintCalls(fronted)
  assert.ok(boxes[0][0] > boxes[1][0], JSON.stringify(boxes))
  // The pointer over the overlap describes the event drawn on top.
  const scale = (boxes[1][2] + 1) / 1920
  el.lanes.onpointermove({ clientX: 700 * scale, clientY: 20 })
  assert.match(el.readout.textContent, /a\.wav/)
  // On one layer the later event lies over the earlier.
  const listed = song(4, {}, audioTrack(w => [
    () => w.audio(0, 2 * second, 0, () => w.clip('A', 'a.wav')),
    () => w.audio(480, second, 0, () => w.clip('B', 'b.wav')),
  ]))
  const { boxes: order, el: listedView } = paintCalls(listed)
  assert.ok(order[0][0] < order[1][0], JSON.stringify(order))
  listedView.lanes.onpointermove({ clientX: 700 * scale, clientY: 20 })
  assert.match(listedView.readout.textContent, /b\.wav/)
  // A muted part lies under the event it overlaps, as Cubase draws it, even
  // on a higher layer.
  const mutedOver = song(4, {}, audioTrack(w => [
    () => w.audio(0, 2 * second, 0, () => w.clip('A', 'a.wav')),
    () => w.a.object('MAudioPartEvent', () => {
      w.place(480, 960, 0, 2)
      w.a.object('MAudioPart', () => { w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(0)) })
      w.partTail({ layer: 1 })
    }),
  ]))
  const under = paintCalls(mutedOver).boxes
  assert.ok(under[0][0] > under[1][0], JSON.stringify(under))
  // A layer that could not be read is taken as on top.
  assert.deepEqual(stacked([{ layer: 2 }, { layer: null }, { layer: -1 }, { layer: 2 }]).map(e => e.layer), [-1, 2, 2, null])
})

test('a part event keeps its own layer after its part, and the events inside it are stacked by theirs', () => {
  const doc = song(4, {}, audioTrack(w => [
    () => w.a.object('MAudioPartEvent', () => {
      w.place(0, 1920)
      w.a.object('MAudioPart', () => {
        w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(2))
        w.audio(0, second, 0, () => w.clip('A', 'a.wav'), { layer: 3 })
        w.audio(0, second, 0, () => w.clip('B', 'b.wav'), { layer: 1 })
      })
      w.partTail({ layer: 4 })
    }),
    () => w.a.object('MMidiPartEvent', () => { w.place(1920, 1920); w.midiPart('Riff', []); w.partTail({ layer: 7 }) }),
  ]))
  assert.deepEqual([doc.tracks[0].events.map(e => e.layer), doc.timelineComplete], [[4, 7], true])
  const [row] = layoutRows(doc.tracks, doc.tempo).rows
  assert.deepEqual(row.stack[0].inner.map(e => e.clip.name), ['B', 'A'])
  // The tail is claimed to its end, so no other node reads its bytes again.
  for (const midi of [false, true]) {
    const tail = Buffer.concat([uint(0), uint(5), ...(midi ? [uint(0)] : [])])
    const body = new Reader(new Uint8Array(tail.buffer, tail.byteOffset, tail.byteLength)), claimed = []
    assert.equal(partEventLayer(body, midi, () => assert.fail('no attribute holds a node'), 4, (a, b) => claimed.push([a, b])), 5)
    assert.equal(Math.max(...claimed.map(([, b]) => b)), tail.length)
  }
  // A part event that ends without its tail, or with more after it, has no
  // layer, and the project is read only in part.
  for (const tail of [() => {}, () => uint(9)]) {
    const cut = song(4, {}, audioTrack(w => [() => w.a.object('MMidiPartEvent', () => {
      w.place(0, 1920)
      w.midiPart('Riff', [])
      const extra = tail()
      if (extra) { w.partTail({ layer: 2 }); w.a.put(extra) } else w.partTail({ layer: null })
    })]))
    assert.deepEqual([cut.tracks[0].events[0].layer, cut.timelineComplete], [null, false])
  }
})

test('refuses a claim on any byte already taken, not only its first', () => {
  const claim = byteClaims(100, 50, 'taken')
  claim(110, 120)
  assert.throws(() => claim(105, 115), UnreadableLayout)
  assert.throws(() => claim(108, 125), UnreadableLayout)
  claim(120, 130)
  assert.throws(() => claim(100, 112), UnreadableLayout)
  // The refused ranges' bytes before the overlap are taken too.
  assert.throws(() => claim(100, 101), UnreadableLayout)
})
