// PowerTab 1.7 uses the MFC archive wire format. Class and instance IDs
// share one sequence across both scores, including nested object lists.
const newClass = 0xffff, wideTag = 0x7fff
const classBit = 0x8000, wideClassBit = 0x80000000
const objectSchema = 1
const extendedByte = 0xff, extendedWord = 0xffff, unicodeText = 0xfffe
const textChunk = 4096

export class PowerTabStream {
  #view
  #cursor = 0
  #next = 1
  #classes = new Map()
  #names = new Set()
  warnings = new Set()

  constructor(bytes) {
    if (!(bytes instanceof Uint8Array)) throw new Error('PowerTab 파일을 바이트로 읽어 주세요.')
    this.#view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  }

  fail(reason) {
    throw new Error('PowerTab ' + this.#cursor + '바이트 위치에서 ' + reason)
  }

  range(n, low, high, field) {
    if (n < low || n > high) this.fail(field + ' 값이 ' + low + '~' + high + ' 범위를 벗어납니다.')
    return n
  }

  skip(size) {
    const start = this.#cursor
    if (size > this.#view.byteLength - start) this.fail('데이터가 잘렸거나 길이가 잘못되었습니다.')
    this.#cursor += size
    return start
  }

  byte() { return this.#view.getUint8(this.skip(1)) }
  word() { return this.#view.getUint16(this.skip(2), true) }
  long() { return this.#view.getUint32(this.skip(4), true) }

  text() {
    let size = this.byte()
    if (size === extendedByte) {
      size = this.word()
      if (size === unicodeText) this.fail('지원하지 않는 유니코드 문자열 표식이 있습니다.')
      if (size === extendedWord) size = this.long()
    }
    const start = this.skip(size)
    const data = new Uint8Array(this.#view.buffer, this.#view.byteOffset + start, size)
    let value = ''
    // PTB has no code page field. Preserve each byte as Latin-1 like
    // Power Tab Editor 2. Web TextDecoder maps the Latin-1 label to CP1252.
    if (data.some(c => c >= 128))
      this.warnings.add('문자 인코딩 정보가 없어 Latin-1로 읽었습니다. 한글 등 일부 문자가 다를 수 있습니다.')
    if (data.some(c => c < 32 && c !== 9 && c !== 10 && c !== 13))
      this.fail('악보 글자에 사용할 수 없는 제어 문자가 있습니다.')
    for (let i = 0; i < size; i += textChunk)
      value += String.fromCharCode(...data.subarray(i, i + textChunk))
    return value
  }

  #instance(type) {
    const tag = this.word()
    if (tag === newClass) {
      if (this.word() !== objectSchema) this.fail(type + '의 레코드 버전을 지원하지 않습니다.')
      if (this.word() !== type.length || this.#names.has(type)) this.fail(type + '의 클래스 선언이 잘못되었습니다.')
      for (let i = 0; i < type.length; i++)
        if (this.byte() !== type.charCodeAt(i)) this.fail(type + ' 대신 다른 클래스가 있습니다.')
      this.#classes.set(this.#next++, type)
      this.#names.add(type)
    } else {
      const wide = tag === wideTag
      const raw = wide ? this.long() : tag
      const flag = wide ? wideClassBit : classBit
      if (raw < flag) {
        if (!raw || raw >= this.#next || this.#classes.has(raw)) this.fail(type + '의 객체 참조 번호가 잘못되었습니다.')
        this.fail('다른 위치의 객체를 공유하는 ' + type + ' 레코드는 지원하지 않습니다.')
      }
      if (this.#classes.get(raw - flag) !== type) this.fail(type + '의 클래스 참조 번호가 잘못되었습니다.')
    }
    this.#next++
  }

  count() {
    const size = this.word()
    return size === extendedWord ? this.long() : size
  }

  list(type, read, limit = Infinity) {
    const size = this.count()
    // Every entry has at least a 16-bit tag. Never allocate an array from
    // an untrusted count or follow an object pointer recursively.
    if (size > limit || size > (this.#view.byteLength - this.#cursor) / 2)
      this.fail(type + ' 목록 길이가 잘못되었습니다.')
    const rows = []
    for (let i = 0; i < size; i++) {
      this.#instance(type)
      rows.push(read(this))
    }
    return rows
  }

  finish() {
    if (this.#cursor !== this.#view.byteLength) this.fail('글꼴 뒤에 알 수 없는 데이터가 남아 있습니다.')
  }
}
