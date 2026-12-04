// Cubase uses big-endian, unpadded chunks. ARCH references are relative to
// their own chunk, even when the input is a view into a larger ArrayBuffer.
const utf8 = new TextDecoder('utf-8', { fatal: true })
export class CubaseProjectError extends Error {
  constructor(code, message) {
    super(message)
    this.code = code
  }
}

class UnreadableLayout extends CubaseProjectError {
  constructor(message) { super('unreadable_layout', message) }
}

class Reader {
  constructor(bytes, start = 0, end = bytes.byteLength) {
    this.bytes = bytes
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
    this.pos = start
    this.end = end
  }
  take(size) {
    if (!Number.isSafeInteger(size) || size < 0 || size > this.end - this.pos) {
      throw new UnreadableLayout('Incomplete Cubase record')
    }
    const start = this.pos
    this.pos += size
    return start
  }
  number(size) {
    const offset = this.take(size)
    return size === 8 ? this.view.getBigUint64(offset)
      : BigInt(size === 4 ? this.view.getUint32(offset) : this.view.getUint16(offset))
  }
  u32() { return Number(this.number(4)) }
  block(size) {
    const start = this.take(size)
    return new Reader(this.bytes, start, this.pos)
  }
  text(size) {
    const start = this.take(size)
    let data = this.bytes.subarray(start, this.pos)
    // Some track names carry a NUL followed by a UTF-8 signature.
    if (data.length >= 4 && data.at(-4) === 0 && data.at(-3) === 0xef &&
        data.at(-2) === 0xbb && data.at(-1) === 0xbf) data = data.subarray(0, -3)
    if (data.at(-1) === 0) data = data.subarray(0, -1)
    let text
    try { text = utf8.decode(data) } catch { throw new UnreadableLayout('Unsupported Cubase text encoding') }
    if (/[\u0000-\u001f\u007f]/u.test(text)) throw new UnreadableLayout('Invalid Cubase text')
    return text
  }
  string() { return this.text(this.u32()) }
}

// Class names are ASCII identifiers. Reading one backwards stops at the first
// byte that cannot belong to such a name.
const classNameByte = byte => byte > 0x20 && byte < 0x7f

// An archive token is one of:
//   all ones minus one  declares a base class; the object's own token follows
//   all ones            declares the object's class inline
//   high bit set        names a class declared earlier, by offset from origin
//   high bit clear      points back at an object already written, by the
//                       offset of its length field from origin
// The reader enters each object once. A second way into an object it has
// already entered comes back as { repeated: true }, unread, so a reference
// can neither list a track twice nor make a folder hold itself.
function archiveReader(chunk, width) {
  const origin = chunk.pos
  const bytes = chunk.bytes
  const highBit = 1n << BigInt(width * 8 - 1)
  const inline = (highBit << 1n) - 1n
  const entered = new Set()
  function declaration(input) {
    const name = input.string()
    const version = Number(input.number(2))
    return { name, version }
  }
  function declared(at, end, markers) {
    const symbol = new Reader(bytes, at, end)
    if (!markers.includes(symbol.number(width))) throw new UnreadableLayout('Invalid Cubase class reference')
    return { type: declaration(symbol), end: symbol.pos }
  }
  function classAt(token, before) {
    const target = origin + Number(token ^ highBit)
    if (target < origin || target >= before) throw new UnreadableLayout('Unknown Cubase class reference')
    return declared(target, before, [inline, inline - 1n]).type
  }
  // The type of an earlier object sits right before its length field: either
  // a class reference or the tail of an inline declaration.
  function classBefore(length) {
    if (length - width >= origin) {
      const token = new Reader(bytes, length - width, length).number(width)
      if (token & highBit && token !== inline && token !== inline - 1n) return classAt(token, length - width)
    }
    // The declaration ends with the name's NUL and a two-byte version.
    const last = length - 3
    if (last < origin || bytes[last] !== 0) throw new UnreadableLayout('Unknown Cubase object reference')
    for (let name = last - 1; name - 4 - width >= origin && classNameByte(bytes[name]); name--) {
      const head = new Reader(bytes, name - 4 - width, name)
      if (head.number(width) === inline && head.u32() === last - name + 1) {
        return declared(name - 4 - width, length, [inline]).type
      }
    }
    throw new UnreadableLayout('Unknown Cubase object reference')
  }
  return function record(input) {
    const start = input.pos
    let token = input.number(width)
    while (token === inline - 1n) {
      declaration(input)
      token = input.number(width)
    }
    if (token === inline || token & highBit) {
      const type = token === inline ? declaration(input) : classAt(token, start)
      entered.add(input.pos)
      return { ...type, body: input.block(Number(input.number(width))) }
    }
    const length = origin + Number(token)
    if (length >= start) throw new UnreadableLayout('Unknown Cubase object reference')
    if (entered.has(length)) return { repeated: true }
    entered.add(length)
    const object = new Reader(bytes, length, start)
    return { ...classBefore(length), body: object.block(Number(object.number(width))) }
  }
}

const kinds = new Map([
  ['MFolderTrack', 'Folder'], ['MMidiTrackEvent', 'MIDI'], ['MAudioTrackEvent', 'Audio'],
  ['MInstrumentTrackEvent', 'Instrument'], ['MDrumTrackEvent', 'Drums'], ['MSamplerTrackEvent', 'Sampler'],
  ['MDeviceTrackEvent', 'Channel'], ['MGroupTrackEvent', 'Group'], ['MFxTrackEvent', 'FX'],
  ['MMarkerTrackEvent', 'Marker'], ['MChordTrackEvent', 'Chord'],
])

// Track nodes that begin with the track name.
const namedNodes = new Set(['MTrackList', 'MListNode', 'MChordTrackNode'])

function trackInventory(archive, width, tracks) {
  const record = archiveReader(archive, width)
  const arrangement = record(archive)
  if (arrangement.name !== 'PArrangement') return false
  const root = record(arrangement.body)
  if (root.name !== 'MRoot') return false
  // MEvent flags followed by three f64 values, then its node object.
  root.body.take(2 + 3 * 8)
  const list = record(root.body)
  if (list.name !== 'MTrackList') return false
  list.body.string()
  function children(body) {
    body.take(4 + 8 + 2) // list flags, scale, list mode
    return { body, remaining: body.u32() }
  }
  const stack = [children(list.body)]
  let complete = true
  while (stack.length) {
    const parent = stack.at(-1)
    if (parent.remaining === 0) {
      if (parent.body.pos !== parent.body.end) complete = false
      stack.pop()
      continue
    }
    parent.remaining--
    const track = record(parent.body)
    const depth = stack.length - 1
    if (track.repeated) { complete = false; continue }
    // These conductor tracks store their own event structures in place of
    // the name-bearing list node used by the musical and folder tracks.
    if (track.name === 'MTempoTrackEvent' || track.name === 'MSignatureTrackEvent') {
      tracks.push({ name: '', kind: track.name === 'MTempoTrackEvent' ? 'Tempo' : 'Time signature', depth })
      continue
    }
    try {
      track.body.take(2 + 3 * 8)
      const node = record(track.body)
      if (node.repeated || !namedNodes.has(node.name)) { complete = false; continue }
      const name = node.body.string()
      tracks.push({ name, kind: kinds.get(track.name) ?? track.name, depth })
      if (node.name === 'MTrackList') stack.push(children(node.body))
    } catch (error) {
      if (!(error instanceof UnreadableLayout)) throw error
      complete = false
    }
  }
  return complete
}

export function inspectCubaseProject(bytes, name) {
  if (!(bytes instanceof Uint8Array)) throw new TypeError('Expected Cubase project bytes')
  const input = new Reader(bytes)
  const signature = input.text(4)
  const width = signature === 'RIF2' ? 8 : 4
  if (signature !== 'RIFF' && signature !== 'RIF2') throw new CubaseProjectError('invalid_container', 'Not a Cubase CPR container')
  const size = Number(input.number(width))
  if (input.text(4) !== 'NUND') throw new CubaseProjectError('invalid_form', 'Not a Cubase project form')
  const chunks = input.block(size)
  if (input.pos !== input.end) throw new CubaseProjectError('unreadable_layout', 'Unexpected data after Cubase project container')
  let application = null, applicationVersion = null, pending, foundArrangement = false, complete = true
  const tracks = [], sections = []
  while (chunks.pos < chunks.end) {
    const id = chunks.text(4), data = chunks.block(Number(chunks.number(width)))
    if (id === 'ROOT') {
      const title = data.string(), type = data.string()
      sections.push(title)
      pending = type
    } else if (id === 'ARCH' && pending) {
      try {
        if (pending === 'PAppVersion') {
          const entry = archiveReader(data, width)(data)
          if (entry.name === 'PAppVersion') {
            application = entry.body.string()
            applicationVersion = entry.body.string()
          }
        } else if (pending === 'PArrangement') {
          foundArrangement = true
          if (!trackInventory(data, width, tracks)) complete = false
        }
      } catch (error) {
        if (!(error instanceof UnreadableLayout)) throw error
        if (pending === 'PArrangement') complete = false
      }
      pending = undefined
    } else pending = undefined
  }
  if (!foundArrangement) throw new CubaseProjectError('missing_arrangement', 'Missing Cubase arrangement archive')
  return { name, format: 'CPR', byteLength: bytes.byteLength, application, applicationVersion,
    sections, tracks, trackListComplete: complete }
}
