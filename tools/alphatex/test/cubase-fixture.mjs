// Synthetic Cubase project files for tests. They follow the layout the reader
// expects; none of them comes from a real project.
import { Buffer } from 'node:buffer'

export function uint(n, size = 4) {
  const b = Buffer.alloc(size)
  if (size === 8) b.writeBigUInt64BE(BigInt(n))
  else b.writeUIntBE(Number(n), 0, size)
  return b
}
export function float(v, size = 8) {
  const b = Buffer.alloc(size)
  if (size === 8) b.writeDoubleBE(v)
  else b.writeFloatBE(v)
  return b
}
export const string = s => { const b = Buffer.from(s + '\0'); return Buffer.concat([uint(b.length), b]) }

// Writes an archive front to back, as Cubase does, so a reference can only
// point at an object already written. A class is declared inline the first
// time and referenced after that.
function archive(width) {
  let bytes = Buffer.alloc(0)
  const classes = new Map(), open = []
  const highBit = 1n << BigInt(width * 8 - 1)
  const put = (...parts) => { bytes = Buffer.concat([bytes, ...parts]) }
  const word = n => uint(n, width)
  function object(type, fill, version = 0) {
    if (classes.has(type)) put(word(highBit | BigInt(classes.get(type))))
    else { classes.set(type, bytes.length); put(Buffer.alloc(width, 255), string(type), uint(version, 2)) }
    const at = bytes.length
    put(word(0))
    open.push(at)
    fill()
    open.pop()
    const length = BigInt(bytes.length - at - width)
    if (width === 8) bytes.writeBigUInt64BE(length, at)
    else bytes.writeUInt32BE(Number(length), at)
    return at
  }
  // `open` lists the objects being written, outermost first.
  return { put, object, ref: at => put(word(at)), none: () => put(word(0)), get open() { return [...open] }, get bytes() { return bytes } }
}

// Cubase's sixteen event colors, as ARGB.
export const defaultEventColors = [0xffe53636, 0xffe57636, 0xffe5ba3b, 0xffd5e84c, 0xff8de536, 0xff51d83c, 0xff35dd5f, 0xff33d697,
  0xff30cccc, 0xff40aae8, 0xff5d80ea, 0xff796aed, 0xffa056ea, 0xffcf44e5, 0xffe536b9, 0xffe53679]

// One arrangement. The first track's list node writes the tempo and signature
// tracks; later nodes point back at them, as in a saved project. `tracks`
// writes the track count and then each track through the writer it is given.
// After the track list the root holds the event colors, twice, unless
// `colors` is null; `alternateColors` writes a different second list, and
// `colorSet` another class in place of the color set.
export function cubaseProject(width, { tempo = [[120, 0, 0, 0]], signatures = [[0, 4, 4]], rehearsal = 120,
  colors = defaultEventColors, alternateColors = colors, colorSet = 'UColorSet', audioEventVersion = 6 } = {}, tracks) {
  const a = archive(width)
  // Cubase ends a part event, after its part, with attributes and the
  // event's layer, and a MIDI part event with four more bytes. Each part
  // event written here gets that tail with layer -1, unless the test writes
  // its own inside the event with w.partTail: `layer` sets the layer, and
  // `layer: null` writes no tail at all.
  const object = a.object, tailOf = { MAudioPartEvent: ['enaL', 'treV'], MMidiPartEvent: ['treV'] }
  let partEvent = null
  const partTail = ({ layer = -1 } = {}) => {
    const { type } = partEvent
    partEvent.tailed = true
    if (layer === null) return
    a.put(uint(tailOf[type].length), ...tailOf[type].map(tag => Buffer.concat([Buffer.from(tag), uint(1, 2), uint(0, 8)])), uint(layer >>> 0))
    if (type === 'MMidiPartEvent') a.put(uint(0))
  }
  a.object = (type, fill, version) => {
    if (!(type in tailOf)) return object(type, fill, version)
    const outer = partEvent
    partEvent = { type, tailed: false }
    try {
      return object(type, () => { fill(); if (!partEvent.tailed) partTail() }, version)
    } finally { partEvent = outer }
  }
  const conductor = { tempo: undefined, signatures: undefined }
  function domain() {
    a.put(uint(0))
    if (conductor.tempo === undefined) {
      conductor.tempo = a.object('MTempoTrackEvent', () => {
        a.put(uint(tempo.length))
        for (const [bpm, tick, seconds, ramp] of tempo) a.put(float(60 / bpm, 4), float(seconds), float(tick), uint(ramp, 2))
        a.put(float(rehearsal, 4), uint(0, 2), uint(0))
      })
    } else a.ref(conductor.tempo)
    if (conductor.signatures === undefined) {
      conductor.signatures = a.object('MSignatureTrackEvent', () => {
        a.put(uint(signatures.length))
        for (const [tick, numerator, denominator] of signatures) a.put(uint(tick), uint(numerator, 2), uint(denominator, 2), Buffer.alloc(8))
        a.put(uint(0))
      })
    } else a.ref(conductor.signatures)
  }
  const place = (start, length, offset = 0, flags = 0) => a.put(uint(flags, 2), float(start), float(length), float(offset))
  // A MIDI event's shared fields: start, channel, two data bytes, five flag
  // bytes and tagged attributes (tag, u16 type, 8 bytes).
  const midiFields = (start, channel, data1, data2, tags) => Buffer.concat([float(start), Buffer.from([channel, data1, data2]),
    Buffer.alloc(5), uint(tags.length, 1), ...tags.map(tag => Buffer.concat([Buffer.from(tag), uint(1, 2), Buffer.alloc(8)]))])
  const noteFields = (start, pitch, velocity, length, channel) => Buffer.concat([
    midiFields(start, channel, pitch, velocity, ['GLFX', 'Pler', 'TDRH', 'VffO', 'adcn']), float(length), Buffer.alloc(16), uint(64, 1)])
  let midiClassesDeclared = false
  // `next` writes the event a crossfade stores inside this one, and
  // `previous` gives the event that holds this one, which is named by a
  // reference back to it. A fade is a list of [x, y] points in samples from
  // its start. `odd` writes what Cubase would not: `fadeIn` and `fadeOut`
  // class names, the `curve` class, a fade `range` of [low, length, bottom,
  // top], or the `volumeCurve` class.
  function eventTail({ name = '', volume = 1, fadeIn = null, fadeOut = null, color, next, previous, layer = -1, odd = {} }) {
    const attributes = [
      ...(color === undefined ? [] : [() => a.put(Buffer.from('braF'), uint(1, 2), uint(color, 8))]),
      ...(next ? [() => { a.put(Buffer.from('tNFC'), uint(0x92, 2)); next() }] : []),
      ...(previous ? [() => { a.put(Buffer.from('vPFC'), uint(0x82, 2)); a.ref(previous()) }] : []),
    ]
    a.put(uint(attributes.length))
    for (const write of attributes) write()
    a.put(uint(layer >>> 0))
    for (const [type, points] of [[odd.fadeIn ?? 'MFadeIn', fadeIn], [odd.fadeOut ?? 'MFadeOut', fadeOut]]) {
      if (!points) { a.none(); continue }
      a.object(type, () => {
        a.object(odd.curve ?? 'MLinearInterpolator', () => {
          const range = odd.range ?? [0, points.at(-1)[0], 0, 1]
          a.put(uint(points.length), ...points.flat().map(v => float(v)), ...range.map(v => float(v)))
        })
        a.put(float(0.5))
      })
    }
    a.put(float(0), string(name), uint(0), float(volume, 4), uint(0), uint(0, 2))
    if (audioEventVersion === 6) a.object(odd.volumeCurve ?? 'VolumeCurveDataNode', () => a.put(Buffer.alloc(20)))
  }
  const w = {
    a, place, conductor, domain, partTail,
    // A MIDI part's events, as the reader expects them: the first part with
    // events declares the event classes, later parts declare none.
    midiPart: (name, events) => a.object('MMidiPart', () => {
      a.put(string(name))
      domain()
      a.put(uint(events.length))
      if (events.length) {
        const classes = midiClassesDeclared ? [] : ['MMidiNote', 'MMidiPolyPressure', 'MMidiAfterTouch', 'MMidiProgramChange', 'MMidiController', 'MMidiPitchBend', 'MMidiSysex']
        midiClassesDeclared = true
        a.put(uint(classes.length, 1))
        for (const type of classes) a.object(type, () => {})
      }
      for (const event of events) event()
    }),
    note: (start, pitch, velocity, length, channel = 0) => a.put(uint(0x90, 1), noteFields(start, pitch, velocity, length, channel)),
    // A note kept as an archive object, after a zero status byte.
    noteObject: (start, pitch, velocity, length, channel = 0) => {
      a.put(uint(0, 1))
      return a.object('MMidiNote', () => a.put(noteFields(start, pitch, velocity, length, channel)))
    },
    midi: (status, start, data1, data2, channel = 0) => a.put(uint(status, 1), midiFields(start, channel, data1, data2, ['GLFX'])),
    smf: () => { a.put(uint(0, 1)); return a.object('MSmfEvent', () => a.put(Buffer.alloc(45))) },
    // A track; after its node come its attributes, with its color if given.
    // `attributes` writes them instead, and null writes none at all.
    track: (type, name, events, node = 'MListNode', { color, attributes } = {}) => a.object(type, () => {
      a.put(Buffer.alloc(26))
      a.object(node, () => {
        a.put(string(name))
        domain()
        a.put(uint(events.length))
        for (const event of events) event()
      })
      if (attributes !== undefined) attributes?.()
      else if (color === undefined) a.put(uint(0))
      else a.put(uint(1), Buffer.from('braF'), uint(1, 2), uint(color, 8))
    }),
    // A clip of `file` in `folder`, counting frames at `rate`.
    clip: (name, file, { folder = '/Volumes/Song/Audio/', rate = 48000 } = {}) => a.object('PAudioClip', () => {
      a.put(string(name), uint(10), float(1 / rate), uint(1))
      a.object('MHitPointEvent', () => a.put(Buffer.alloc(26)))
      a.object('FNPath', () => a.put(string(file), Buffer.from('WAVE'), string('wav'), string('wav'),
        string('Wave File'), uint(2), uint(0, 2), string(folder)))
      a.put(float(0))
    }),
    // An audio event and what Cubase keeps after its clip; `tail` writes that
    // part in place of eventTail.
    audio: (start, length, offset, clip, { muted = false, tail, ...details } = {}) =>
      a.object('MAudioEvent', () => {
        place(start, length, offset, muted ? 2 : 0)
        clip()
        if (tail) tail()
        else eventTail(details)
      }, audioEventVersion),
    eventTail,
    marker: (type, name, id, start, length) => a.object(type, () => { a.put(string(name), uint(id)); place(start, length) }),
  }
  const colorList = list => { a.put(uint(list.length)); list.forEach((argb, i) => a.put(string('Color ' + (i + 1)), uint(argb))) }
  a.object('PArrangement', () => a.object('MRoot', () => {
    a.put(Buffer.alloc(26))
    a.object('MTrackList', () => {
      a.put(string(''), Buffer.alloc(14))
      tracks(w)
    })
    if (colors === null) return a.put(uint(0))
    // An integer attribute before the colors, as in a saved project.
    a.put(uint(2), Buffer.from('treV'), uint(1, 2), uint(1, 8), Buffer.from('oCvE'), uint(0x12, 2))
    a.object(colorSet, () => { a.put(string('Event Colors')); colorList(colors); colorList(alternateColors); a.put(uint(0, 2)) })
  }))
  const word = n => uint(n, width)
  const chunk = (tag, data) => Buffer.concat([Buffer.from(tag), word(data.length), data])
  const content = Buffer.concat([chunk('ROOT', Buffer.concat([string('Arrangement1'), string('PArrangement')])), chunk('ARCH', a.bytes)])
  const bytes = Buffer.concat([Buffer.from(width === 4 ? 'RIFF' : 'RIF2'), word(content.length), Buffer.from('NUND'), content])
  return bytes
}

// Uncompressed audio files.
export const chunk = (id, body, le = true) => {
  const head = Buffer.alloc(8)
  head.write(id, 0, 'latin1')
  le ? head.writeUInt32LE(body.length, 4) : head.writeUInt32BE(body.length, 4)
  return Buffer.concat([head, body, Buffer.alloc(body.length & 1)])
}

// Interleaved samples on a -1..1 scale, written in the given encoding.
export function pcm(samples, { bits, float = false, le = true, unsigned = false }) {
  const size = bits / 8, out = Buffer.alloc(samples.length * size)
  samples.forEach((v, i) => {
    const at = i * size
    if (float) bits === 32 ? (le ? out.writeFloatLE(v, at) : out.writeFloatBE(v, at)) : (le ? out.writeDoubleLE(v, at) : out.writeDoubleBE(v, at))
    else if (unsigned) out.writeUInt8(Math.round(v * 127) + 128, at)
    else {
      const n = Math.round(v * (2 ** (bits - 1) - 1))
      le ? out.writeIntLE(n, at, size) : out.writeIntBE(n, at, size)
    }
  })
  return out
}

export function wave(samples, { channels, rate = 48000, bits, float = false, extensible = false, rf64 = false, extra = [], name = 'take.wav' }) {
  const fmt = Buffer.alloc(extensible ? 40 : 16)
  fmt.writeUInt16LE(extensible ? 0xfffe : float ? 3 : 1, 0)
  fmt.writeUInt16LE(channels, 2)
  fmt.writeUInt32LE(rate, 4)
  fmt.writeUInt32LE(rate * channels * bits / 8, 8)
  fmt.writeUInt16LE(channels * bits / 8, 12)
  fmt.writeUInt16LE(bits, 14)
  if (extensible) { fmt.writeUInt16LE(22, 16); fmt.writeUInt16LE(float ? 3 : 1, 24) }
  const data = chunk('data', pcm(samples, { bits, float, unsigned: bits === 8 }))
  if (rf64) data.writeUInt32LE(0xffffffff, 4)
  const ds64 = Buffer.alloc(28)
  ds64.writeBigUInt64LE(BigInt(data.length - 8), 8)
  const body = Buffer.concat([Buffer.from('WAVE'), ...(rf64 ? [chunk('ds64', ds64)] : []), ...extra, chunk('fmt ', fmt), data])
  const head = Buffer.alloc(8)
  head.write(rf64 ? 'RF64' : 'RIFF', 0, 'latin1')
  head.writeUInt32LE(rf64 ? 0xffffffff : body.length, 4)
  return new File([Buffer.concat([head, body])], name)
}
