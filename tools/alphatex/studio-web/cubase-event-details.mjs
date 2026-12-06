// What Cubase keeps on an audio event after its clip, and the colors a project
// gives its events.
//
// Both begin with a list of tagged attributes: a u32 count, then for each a
// four-byte tag, a u16 type and a value. The low four bits of the type say how
// the value is kept: 1 a 64-bit integer, 4 a 64-bit float, 2 or 8 an archive
// object or a reference back to one, which is not followed here.
// Tags are four-character codes written byte-reversed: 'braF' is Farb.
//
// Every reader here takes `claim(from, to)`, which refuses bytes another event
// or track has already read. Objects only keep their own place apart, so two
// events could otherwise share one long tail and read it once each. Bytes are
// claimed before they are read, except an object's class name, which the
// archive keeps short. An attribute object's own body is not claimed here: a
// crossfade stores the next event in one, and that event claims its bytes
// when its list reaches it.
import { Reader, UnreadableLayout } from './cubase-archive.mjs'

const unreadable = message => { throw new UnreadableLayout(message) }
const f64 = body => body.view.getFloat64(body.take(8))

const colorTag = 'braF'
// On the later of two events joined by a crossfade: a reference to the
// earlier one.
const crossfadeFromTag = 'vPFC'
const eventColorsTag = 'oCvE'
// Bit 1 of the flag word in front of an event's place marks it muted.
export const mutedFlag = 0x2

// Reads the next object slot: width zero bytes stand for no object.
function empty(body, width) {
  if (!body.bytes.subarray(body.pos, body.pos + width).every(b => b === 0)) return false
  body.take(width)
  return true
}

// Whether the next token writes a new object, rather than pointing back at
// one already written.
function writesObject(body, width) {
  const highBit = 1n << BigInt(width * 8 - 1), inline = (highBit << 1n) - 1n
  const token = new Reader(body.bytes, body.pos, body.end).number(width)
  return token === inline || token === inline - 1n || (token & highBit) !== 0n
}

// Cubase writes every fade and fade curve as its own object. One named by a
// reference would be read again for every event that names it, so it is
// refused.
function own(body, next, width) {
  if (!writesObject(body, width)) unreadable('Shared Cubase fade')
  return next(body)
}

function attributes(body, next, width, claim) {
  const found = new Map()
  // A claim stops at the end of the body; reading past it fails anyway.
  const claimNext = size => { claim(body.pos, Math.min(body.end, body.pos + size)); return body.pos }
  claimNext(4)
  for (let count = body.u32(); count; count--) {
    claimNext(4 + 2)
    const tag = String.fromCharCode(...body.bytes.subarray(body.pos, body.pos + 4))
    body.take(4)
    const type = Number(body.number(2))
    let value = null
    const kind = type & 0xf
    if (kind === 1) {
      claimNext(8)
      value = body.view.getBigInt64(body.take(8))
    } else if (kind === 4) {
      claimNext(8)
      value = f64(body)
    } else if (kind !== 2 && kind !== 8) unreadable('Unknown Cubase attribute')
    else {
      const token = claimNext(width)
      if (empty(body, width)) value = null
      else if (writesObject(body, width)) {
        value = next(body)
        claim(token + width, value.body.pos)
      } else value = { reference: Number(body.number(width)) }
    }
    found.set(tag, value)
  }
  return found
}

// A fade is a linear curve through points from (0, 0) up to (length, 1) for a
// fade-in, or from (0, 1) down to (length, 0) for a fade-out, in samples from
// where the fade starts. A fade with no curve has no length. The f64 after the
// curve is 0.5 in every project read so far; what it changes is not known.
// Cubase writes the last point at the length, give or take rounding, which
// with points in order of x also keeps every point finite.
const rounding = 1e-9
const fadeEnds = { MFadeIn: [0, 1], MFadeOut: [1, 0] }
function fade(object, next, width, type) {
  if (object.name !== type) unreadable('Unknown Cubase fade')
  const body = object.body
  let shape = null
  if (!empty(body, width)) {
    const curve = own(body, next, width)
    if (curve.name !== 'MLinearInterpolator') unreadable('Unknown Cubase fade curve')
    const c = curve.body, points = []
    for (let n = c.u32(); n; n--) points.push([f64(c), f64(c)])
    const [low, length, bottom, top] = [f64(c), f64(c), f64(c), f64(c)]
    const [first, last] = fadeEnds[type]
    if (c.pos !== c.end || points.length < 2 || low !== 0 || bottom !== 0 || top !== 1
        || !(length > 0) || points[0][0] !== 0
        || points[0][1] !== first || points.at(-1)[1] !== last
        || !(Math.abs(points.at(-1)[0] - length) <= length * rounding)
        || points.some(([x, y], i) => !(x >= (i ? points[i - 1][0] : 0)) || !(y >= 0 && y <= 1))) {
      unreadable('Invalid Cubase fade curve')
    }
    shape = { length, points }
  }
  f64(body)
  if (body.pos !== body.end) unreadable('Invalid Cubase fade')
  return shape
}

// After the clip: attributes, a u32, the fade-in and fade-out slots, an f64
// snap point, the event's name, a u32, the f32 volume as a linear gain, six
// more bytes, and from class version 6 on a volume curve node.
export function audioEventDetails(object, next, width, claim) {
  const body = object.body
  const found = attributes(body, next, width, claim)
  claim(body.pos, body.end)
  // Where the event lies among those it overlaps: the higher one lies on top
  // and alone sounds. Cubase's Move to Front sets one above the highest,
  // Move to Back one below the lowest; events made by editing hold -1.
  const layer = body.view.getInt32(body.take(4))
  const fadeIn = empty(body, width) ? null : fade(own(body, next, width), next, width, 'MFadeIn')
  const fadeOut = empty(body, width) ? null : fade(own(body, next, width), next, width, 'MFadeOut')
  f64(body)
  const name = body.string()
  body.take(4)
  const volume = body.view.getFloat32(body.take(4))
  body.take(4 + 2)
  if (object.version === 6) {
    if (next(body).name !== 'VolumeCurveDataNode') unreadable('Unknown Cubase volume curve')
  } else if (object.version !== 5) unreadable('Unknown Cubase audio event version')
  if (body.pos !== body.end || !(volume >= 0) || !Number.isFinite(volume)) unreadable('Invalid Cubase audio event')
  const color = found.get(colorTag)
  if (color !== undefined && (typeof color !== 'bigint' || color < 0n || color > 0xffffn)) unreadable('Invalid Cubase event color')
  const from = found.get(crossfadeFromTag)
  if (from !== undefined && typeof from?.reference !== 'number') unreadable('Invalid Cubase crossfade')
  return { details: { name, volume, fadeIn, fadeOut, layer, ...(color === undefined ? {} : { colorIndex: Number(color) }) },
    crossfadeFrom: from?.reference }
}

// A track's color: an attribute after the track's name-bearing node, as an
// index into the project's event colors. A track without one is uncolored.
export function trackColorIndex(body, next, width, claim) {
  const color = attributes(body, next, width, claim).get(colorTag)
  if (color === undefined) return undefined
  if (typeof color !== 'bigint' || color < 0n || color > 0xffffn) unreadable('Invalid Cubase track color')
  return Number(color)
}

// The project's event colors: an attribute of the arrangement's root, after
// its track list. It holds a name, two lists of named ARGB colors and a u16.
// Cubase draws with the first list. The second is the same in most projects;
// in older ones it holds a newer default set.
export function eventColors(body, next, width, claim) {
  const set = attributes(body, next, width, claim).get(eventColorsTag)
  if (set?.name !== 'UColorSet') unreadable('Missing Cubase event colors')
  const list = set.body
  list.string()
  const colors = () => {
    const out = []
    for (let n = list.u32(); n; n--) {
      list.string()
      out.push('#' + (list.u32() & 0xffffff).toString(16).padStart(6, '0'))
    }
    return out
  }
  const used = colors()
  colors()
  list.take(2)
  if (list.pos !== list.end) unreadable('Invalid Cubase event colors')
  return used
}

// How loud an event plays a sample `at` samples after its start, from its
// volume and fades, as a linear gain.
export function eventGain(event, at) {
  let gain = event.volume ?? 1
  if (event.fadeIn && at < event.fadeIn.length) gain *= curveAt(event.fadeIn.points, at)
  const fadeOutStart = event.fadeOut ? event.length - event.fadeOut.length : Infinity
  if (at > fadeOutStart) gain *= curveAt(event.fadeOut.points, at - fadeOutStart)
  return gain
}

// The curve's height at x, between the points around it. Points are in order
// of x; the first point at or past x is found by halving.
export function curveAt(points, x) {
  if (x <= points[0][0]) return points[0][1]
  if (x > points.at(-1)[0]) return points.at(-1)[1]
  let low = 1, high = points.length - 1
  while (low < high) {
    const middle = (low + high) >> 1
    if (points[middle][0] < x) low = middle + 1
    else high = middle
  }
  const [x0, y0] = points[low - 1], [x1, y1] = points[low]
  return x1 === x0 ? y1 : y0 + (y1 - y0) * (x - x0) / (x1 - x0)
}

// After a part event's part: attributes, the event's layer as an audio
// event keeps it, and for a MIDI part four more bytes.
export function partEventLayer(body, midi, next, width, claim) {
  attributes(body, next, width, claim)
  claim(body.pos, body.end)
  const layer = body.view.getInt32(body.take(4))
  if (midi) body.take(4)
  if (body.pos !== body.end) unreadable('Invalid Cubase part event')
  return layer
}

// The order events lie in, bottom first: by layer, then by their place in
// the list, a later one higher. An event whose layer could not be read
// (null) is taken as on top, above any layer Cubase stores, so nothing it
// may hide is taken as sounding. A muted audio part covers nothing, and
// Cubase draws it under the events it overlaps: it lies below any layer.
// Markers hold no layer and keep their order.
const unknownLayer = 2 ** 31, mutedPartLayer = -(2 ** 31) - 1
export const stackLayer = event => event.type === 'audio-part' && event.muted ? mutedPartLayer : event.layer ?? unknownLayer
export function stacked(items, eventOf = item => item) {
  return items.map((item, index) => ({ item, index, layer: stackLayer(eventOf(item)) }))
    .sort((a, b) => a.layer - b.layer || a.index - b.index).map(({ item }) => item)
}
