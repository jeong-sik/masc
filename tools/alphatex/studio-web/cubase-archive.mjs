// Cubase uses big-endian, unpadded chunks. ARCH references are relative to
// their own chunk, even when the input is a view into a larger ArrayBuffer.
const utf8 = new TextDecoder('utf-8', { fatal: true })

export class CubaseProjectError extends Error {
  constructor(code, message) {
    super(message)
    this.code = code
  }
}

export class UnreadableLayout extends CubaseProjectError {
  constructor(message) { super('unreadable_layout', message) }
}

// Bytes of one chunk that a reader has taken for itself. Claiming a range
// that holds any byte already taken refuses it, after taking the range's bytes
// up to that byte, so however ranges overlap each byte is looked at once.
export function byteClaims(origin, size, refusal) {
  let claimed = null
  return (start, end) => {
    claimed ??= new Uint8Array(size)
    const from = start - origin, to = end - origin
    const overlap = claimed.subarray(from, to).indexOf(1)
    claimed.fill(1, from, overlap === -1 ? to : from + overlap)
    if (overlap !== -1) throw new UnreadableLayout(refusal)
  }
}

export class Reader {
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
  u8() { return this.bytes[this.take(1)] }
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
// Cubase's longest class name is under 50 bytes and its classes declare at
// most a few bases. Bounding both bounds the work of reading an object's
// header, which callers that claim bytes read before claiming them.
const maxClassName = 255
const maxBases = 8

// An archive token is one of:
//   all ones minus one  declares a base class; the object's own token follows
//   all ones            declares the object's class inline
//   high bit set        names a class declared earlier, by offset from origin
//   high bit clear      points back at an object already written, by the
//                       offset of its length field from origin
// An object is known by the offset of its length field, given back as `at`.
// A reference must point at an object that ends before the reference; one
// that would enclose it is refused, so references cannot loop. They can still
// name one object many times, so callers that walk structures keep their own
// record of the objects they have used. The reader remembers each class it
// has found, so naming an object again costs no more than reading its body.
export function archiveReader(chunk, width) {
  const origin = chunk.pos
  const bytes = chunk.bytes
  const highBit = 1n << BigInt(width * 8 - 1)
  const inline = (highBit << 1n) - 1n
  const declarations = new Map(), classes = new Map()
  // A lookup that failed fails again the same way without redoing its work.
  function once(cache, key, find) {
    if (!cache.has(key)) {
      try { cache.set(key, { value: find() }) } catch (error) {
        if (!(error instanceof UnreadableLayout)) throw error
        cache.set(key, { error })
      }
    }
    const known = cache.get(key)
    if (known.error) throw known.error
    return known.value
  }
  function declaration(input) {
    const size = input.u32()
    if (size > maxClassName) throw new UnreadableLayout('Invalid Cubase class name')
    const name = input.text(size)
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
    const found = once(declarations, target, () => declared(target, bytes.length, [inline, inline - 1n]))
    if (found.end > before) throw new UnreadableLayout('Invalid Cubase class reference')
    return found.type
  }
  // The type of an earlier object sits right before its length field: either
  // a class reference or the tail of an inline declaration.
  function classBefore(length) {
    return once(classes, length, () => findClassBefore(length))
  }
  function findClassBefore(length) {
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
  return function next(input) {
    const start = input.pos
    let token = input.number(width)
    let bases = 0
    for (; token === inline - 1n; bases++) {
      if (bases === maxBases) throw new UnreadableLayout('Invalid Cubase class declaration')
      declaration(input)
      token = input.number(width)
    }
    if (token === inline || token & highBit) {
      const type = token === inline ? declaration(input) : classAt(token, start)
      const at = input.pos
      classes.set(at, { value: type })
      return { ...type, at, body: input.block(Number(input.number(width))) }
    }
    // Base classes are declared only in front of a new object.
    if (bases) throw new UnreadableLayout('Invalid Cubase class declaration')
    const at = origin + Number(token)
    if (at >= start) throw new UnreadableLayout('Unknown Cubase object reference')
    const object = new Reader(bytes, at, start)
    return { ...classBefore(at), at, body: object.block(Number(object.number(width))) }
  }
}
