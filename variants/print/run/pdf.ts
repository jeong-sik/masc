// Reads a PDF that Chromium wrote, as far as is needed to tell which of what it
// shows are pictures, where they lie, and how fine they are.
import { inflateSync } from 'node:zlib'

export type Value = number | boolean | null | string | Text | Ref | Value[] | Dict
export interface Dict { readonly entries: Map<string, Value> }
export interface Text { readonly bytes: string }
export interface Ref { readonly ref: number }
export interface Stream { readonly head: Dict; readonly body: () => string; readonly raw: Buffer }

const SPACE = /[\0\t\n\f\r ]/, ENDS = /[\0\t\n\f\r ()<>[\]{}/%]/
const isDict = (v: Value | undefined): v is Dict => typeof v === 'object' && v !== null && 'entries' in v
const isRef = (v: Value | undefined): v is Ref => typeof v === 'object' && v !== null && 'ref' in v

/** Words of the syntax that are no value: operators, and `obj` or `R`. */
interface Word { readonly word: string }
const isWord = (v: Value | Word | undefined): v is Word => typeof v === 'object' && v !== null && 'word' in v

export class Tokens {
  at: number
  readonly text: string
  constructor(text: string, at = 0) { this.text = text; this.at = at }
  private skip() {
    for (;;) {
      const c = this.text[this.at]
      if (c === undefined) return
      if (c === '%') { while (this.at < this.text.length && this.text[this.at] !== '\n' && this.text[this.at] !== '\r') this.at++ }
      else if (SPACE.test(c)) this.at++
      else return
    }
  }
  /** The next value or word; none at the end. */
  next(): Value | Word | undefined {
    this.skip()
    const { text } = this, c = text[this.at]
    if (c === undefined) return undefined
    if (c === '/') { const from = this.at++; while (this.at < text.length && !ENDS.test(text[this.at]!)) this.at++; return text.slice(from, this.at) }
    if (c === '(') return this.bracketed()
    if (c === '<' && text[this.at + 1] === '<') {
      this.at += 2
      const entries = new Map<string, Value>()
      for (;;) {
        this.skip()
        if (text.startsWith('>>', this.at)) { this.at += 2; return { entries } }
        const key = this.next(), value = this.value()
        if (typeof key !== 'string' || value === undefined) throw new Error(`a dictionary that is not one, at ${this.at}`)
        entries.set(key, value)
      }
    }
    if (c === '<') { const end = text.indexOf('>', this.at), hex = text.slice(this.at + 1, end).replace(/\s/g, ''); this.at = end + 1; return { bytes: Buffer.from(hex.length % 2 ? `${hex}0` : hex, 'hex').toString('latin1') } }
    if (c === '[') {
      this.at++
      const all: Value[] = []
      for (;;) {
        this.skip()
        if (text[this.at] === ']') { this.at++; return all }
        const value = this.value()
        if (value === undefined) throw new Error(`a list that does not end, at ${this.at}`)
        all.push(value)
      }
    }
    const from = this.at
    if (c === '{' || c === '}' || c === ')' || c === '>' || c === ']') { this.at++; return { word: c } }
    while (this.at < text.length && !ENDS.test(text[this.at]!)) this.at++
    const word = text.slice(from, this.at)
    if (/^[+-]?(\d+\.?\d*|\.\d+)$/.test(word)) return Number(word)
    return word === 'true' ? true : word === 'false' ? false : word === 'null' ? null : { word }
  }
  /** A value, and `12 0 R` as one. */
  value(): Value | undefined {
    const first = this.next()
    if (isWord(first) || first === undefined) return undefined
    if (typeof first === 'number' && Number.isInteger(first)) {
      const back = this.at, second = this.next(), third = typeof second === 'number' ? this.next() : undefined
      if (isWord(third) && third.word === 'R') return { ref: first }
      this.at = back
    }
    return first
  }
  private bracketed(): Text {
    let depth = 0, out = ''
    for (;; this.at++) {
      const c = this.text[this.at]
      if (c === undefined) throw new Error('a string that does not end')
      if (c === '\\') {
        const n = this.text[++this.at]!, octal = /^[0-7]{1,3}/.exec(this.text.slice(this.at, this.at + 3))?.[0]
        if (octal) { out += String.fromCharCode(parseInt(octal, 8)); this.at += octal.length - 1 }
        else out += ({ n: '\n', r: '\r', t: '\t', b: '\b', f: '\f' } as Record<string, string>)[n] ?? n
      } else if (c === '(') { if (depth++) out += c }
      else if (c === ')') { if (!--depth) { this.at++; return { bytes: out } } out += c }
      else out += c
    }
  }
}

export interface Pdf {
  readonly get: (value: Value | undefined) => Value | undefined
  readonly stream: (value: Value | undefined) => Stream | undefined
  readonly pages: readonly Dict[]
  readonly info: Dict | undefined
  readonly root: Dict
  readonly size: number
}

export function openPdf(file: Buffer): Pdf {
  const text = file.toString('latin1'), start = Number(/startxref\s+(\d+)\s+%%EOF\s*$/.exec(text)?.[1]), places = new Map<number, number>()
  const tokens = new Tokens(text, start)
  if (!(isWordOf(tokens.next(), 'xref'))) throw new Error('no table of objects where the file says')
  for (;;) {
    const back = tokens.at, first = tokens.next()
    if (typeof first !== 'number') { tokens.at = back; break }
    const count = tokens.next() as number
    for (let i = 0; i < count; i++) { const at = tokens.next() as number; tokens.next(); if (isWordOf(tokens.next(), 'n')) places.set(first + i, at) }
  }
  tokens.next()
  const trailer = tokens.value()
  if (!isDict(trailer)) throw new Error('no trailer')
  const read = new Map<number, { value: Value | undefined; stream: Stream | undefined }>()
  const object = (n: number) => {
    const known = read.get(n)
    if (known) return known
    const at = places.get(n)
    if (at === undefined) return { value: undefined, stream: undefined }
    const t = new Tokens(text, at)
    t.next(); t.next(); t.next()
    const value = t.value(), after = t.at, word = t.next()
    let stream: Stream | undefined
    if (isDict(value) && isWordOf(word, 'stream')) {
      const begins = text.indexOf('stream', after) + 6 + (text.startsWith('\r\n', text.indexOf('stream', after) + 6) ? 2 : 1)
      const length = get(value.entries.get('/Length')) as number, raw = file.subarray(begins, begins + length)
      stream = { head: value, raw, body: () => (value.entries.get('/Filter') === '/FlateDecode' ? inflateSync(raw) : raw).toString('latin1') }
    }
    const made = { value, stream }
    read.set(n, made)
    return made
  }
  const get = (value: Value | undefined): Value | undefined => (isRef(value) ? object(value.ref).value : value)
  const stream = (value: Value | undefined) => (isRef(value) ? object(value.ref).stream : undefined)
  const root = get(trailer.entries.get('/Root')), info = get(trailer.entries.get('/Info'))
  if (!isDict(root)) throw new Error('no root')
  const pages: Dict[] = []
  const collect = (node: Value | undefined) => {
    const it = get(node)
    if (!isDict(it)) return
    if (it.entries.get('/Type') === '/Page') pages.push(it)
    else for (const kid of (get(it.entries.get('/Kids')) as Value[] | undefined) ?? []) collect(kid)
  }
  collect(root.entries.get('/Pages'))
  return { get, stream, pages, info: isDict(info) ? info : undefined, root, size: places.size }
}
const isWordOf = (v: Value | Word | undefined, word: string) => isWord(v) && v.word === word

export type Matrix = readonly [number, number, number, number, number, number]
/** First `a`, then `b`. */
export const times = (a: Matrix, b: Matrix): Matrix => [a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3], a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]]
export interface Box { readonly x0: number; readonly y0: number; readonly x1: number; readonly y1: number }
const NOTHING: Box = { x0: Infinity, y0: Infinity, x1: -Infinity, y1: -Infinity }, ALL: Box = { x0: -Infinity, y0: -Infinity, x1: Infinity, y1: Infinity }
const over = (b: Box, x: number, y: number): Box => ({ x0: Math.min(b.x0, x), y0: Math.min(b.y0, y), x1: Math.max(b.x1, x), y1: Math.max(b.y1, y) })
const both = (a: Box, b: Box): Box => ({ x0: Math.max(a.x0, b.x0), y0: Math.max(a.y0, b.y0), x1: Math.min(a.x1, b.x1), y1: Math.min(a.y1, b.y1) })
const boxOf = (m: Matrix, x0: number, y0: number, x1: number, y1: number): Box => [[x0, y0], [x1, y0], [x0, y1], [x1, y1]].reduce((b, [x, y]) => over(b, x! * m[0] + y! * m[2] + m[4], x! * m[1] + y! * m[3] + m[5]), NOTHING)
export const empty = (b: Box) => !(b.x1 > b.x0 && b.y1 > b.y0)

/** A picture that a page shows. `box` is where it can be seen, in points from the lower left. */
export interface Shown {
  readonly kind: 'picture' | 'mask'
  /** Placed by itself, or as the ground of a shape. */
  readonly as: 'itself' | 'ground' | 'letter'
  readonly across: number; readonly down: number
  /** Dots to an inch, where it is coarsest. */
  readonly dots: number
  readonly box: Box
  readonly tag: string | undefined
}
export interface Told { readonly pictures: Shown[]; readonly shadings: { type: number; box: Box }[]; readonly blends: string[]; readonly fonts: Map<string, { kind: string; inside: boolean; shown: number }>; readonly letters: number }

interface State { ctm: Matrix; clip: Box; ground: Value | undefined; font: Value | undefined }

export function readPage(pdf: Pdf, page: Dict): Told {
  const pictures: Shown[] = [], shadings: Told['shadings'] = [], blends = new Set<string>(), fonts: Told['fonts'] = new Map(), counted = { letters: 0 }
  const ofDict = (d: Value | undefined, ...path: string[]): Value | undefined => path.reduce<Value | undefined>((v, key) => { const it = pdf.get(v); return isDict(it) ? it.entries.get(key) : undefined }, d)
  const numbers = (v: Value | undefined) => ((pdf.get(v) as Value[] | undefined) ?? []).map(n => pdf.get(n) as number)
  const matrixOf = (v: Value | undefined): Matrix => { const n = numbers(v); return n.length === 6 ? n as unknown as Matrix : [1, 0, 0, 1, 0, 0] }
  const walk = (body: string, resources: Value | undefined, base: Matrix, clip: Box, kind: Shown['kind'], as: Shown['as'], tag: string | undefined, depth: number): void => {
    if (depth > 12) throw new Error('forms inside forms without an end')
    const t = new Tokens(body), stack: Value[] = [], saved: State[] = [], tags: (string | undefined)[] = [tag]
    let now: State = { ctm: base, clip, ground: undefined, font: undefined }, path: Box = NOTHING, clips = false
    const point = (x: number, y: number) => { path = over(path, x * now.ctm[0] + y * now.ctm[2] + now.ctm[4], x * now.ctm[1] + y * now.ctm[3] + now.ctm[5]) }
    const painted = (box: Box) => {
      if (now.ground === undefined || empty(box)) return
      const head = pdf.get(now.ground)
      if (!isDict(head)) return
      const matrix = times(matrixOf(head.entries.get('/Matrix')), base)
      if (pdf.get(head.entries.get('/PatternType')) === 2) { shadings.push({ type: pdf.get(ofDict(head, '/Shading', '/ShadingType')) as number, box }); return }
      const stream = pdf.stream(now.ground)
      if (stream) walk(stream.body(), head.entries.get('/Resources'), matrix, box, kind, 'ground', tags.at(-1), depth + 1)
    }
    const ends = () => { if (clips) now = { ...now, clip: both(now.clip, path) }; clips = false; path = NOTHING }
    for (;;) {
      const token = t.next()
      if (token === undefined) return
      if (!isWord(token)) { stack.push(token); continue }
      const n = stack.filter((v): v is number => typeof v === 'number'), last = stack.at(-1)
      switch (token.word) {
        case 'q': saved.push(now); break
        case 'Q': now = saved.pop() ?? now; break
        case 'cm': now = { ...now, ctm: times(n as unknown as Matrix, now.ctm) }; break
        case 're': { const [x = 0, y = 0, w = 0, h = 0] = n; point(x, y); point(x + w, y); point(x, y + h); point(x + w, y + h); break }
        case 'm': case 'l': point(n[0]!, n[1]!); break
        case 'c': point(n[0]!, n[1]!); point(n[2]!, n[3]!); point(n[4]!, n[5]!); break
        case 'v': case 'y': point(n[0]!, n[1]!); point(n[2]!, n[3]!); break
        case 'W': case 'W*': clips = true; break
        case 'f': case 'F': case 'f*': case 'B': case 'B*': case 'b': case 'b*': painted(both(path, now.clip)); ends(); break
        case 'S': case 's': painted(both(path, now.clip)); ends(); break
        case 'n': ends(); break
        case 'cs': case 'rg': case 'g': case 'k': now = { ...now, ground: undefined }; break
        case 'scn': now = { ...now, ground: typeof last === 'string' ? ofDict(resources, '/Pattern', last) : undefined }; break
        case 'gs': {
          const state = pdf.get(ofDict(resources, '/ExtGState', String(last))), blend = ofDict(state, '/BM'), mask = pdf.get(ofDict(state, '/SMask'))
          if (typeof blend === 'string' && blend !== '/Normal') blends.add(blend)
          if (isDict(mask)) {
            const form = pdf.stream(mask.entries.get('/G'))
            if (form) walk(form.body(), form.head.entries.get('/Resources'), times(matrixOf(form.head.entries.get('/Matrix')), now.ctm), now.clip, 'mask', as, tags.at(-1), depth + 1)
          }
          break
        }
        case 'Do': {
          const ref = ofDict(resources, '/XObject', String(last)), it = pdf.stream(ref)
          if (!it) break
          if (it.head.entries.get('/Subtype') === '/Form') { walk(it.body(), it.head.entries.get('/Resources') ?? resources, times(matrixOf(it.head.entries.get('/Matrix')), now.ctm), now.clip, kind, as, tags.at(-1), depth + 1); break }
          const across = pdf.get(it.head.entries.get('/Width')) as number, down = pdf.get(it.head.entries.get('/Height')) as number, [a, b, c, d] = now.ctm
          const box = both(boxOf(now.ctm, 0, 0, 1, 1), now.clip)
          if (!empty(box)) pictures.push({ kind, as, across, down, dots: Math.min(across / (Math.hypot(a, b) / 72), down / (Math.hypot(c, d) / 72)), box, tag: tags.at(-1) })
          break
        }
        case 'BDC': case 'BMC': { const [name, props] = stack.slice(-2), id = isDict(props) ? props.entries.get('/MCID') : undefined; tags.push(typeof id === 'number' ? `${String(name)} ${id}` : tags.at(-1)); break }
        case 'EMC': tags.pop(); break
        case 'Tf': now = { ...now, font: ofDict(resources, '/Font', String(stack.at(-2))) }; break
        case 'Tj': case 'TJ': {
          const font = pdf.get(now.font), name = String(ofDict(font, '/BaseFont') ?? ofDict(font, '/FontDescriptor', '/FontName') ?? '?'), type = String(ofDict(font, '/Subtype'))
          const own = type === '/Type0' ? pdf.get((pdf.get(ofDict(font, '/DescendantFonts')) as Value[])[0]) : font
          const texts = token.word === 'Tj' ? [last] : (last as Value[] | undefined) ?? [], count = texts.reduce<number>((sum, s) => sum + (typeof s === 'object' && s !== null && 'bytes' in s ? s.bytes.length / (type === '/Type0' ? 2 : 1) : 0), 0)
          const known = fonts.get(name) ?? { kind: type, inside: type === '/Type3' || ['/FontFile', '/FontFile2', '/FontFile3'].some(f => ofDict(own, '/FontDescriptor', f) !== undefined), shown: 0 }
          known.shown += count; counted.letters += count; fonts.set(name, known)
          break
        }
      }
      stack.length = 0
    }
  }
  const contents = pdf.get(page.entries.get('/Contents')), parts = Array.isArray(contents) ? contents : [page.entries.get('/Contents')]
  walk(parts.map(p => pdf.stream(p)?.body() ?? '').join('\n'), page.entries.get('/Resources'), [1, 0, 0, 1, 0, 0], ALL, 'picture', 'itself', undefined, 0)
  return { pictures, shadings, blends: [...blends], fonts, letters: counted.letters }
}

/** The places of a page in px from its upper left, when its paper is as large as its frame. */
export const inPx = (box: Box, top: number): { x: number; y: number; w: number; h: number } => {
  const px = (points: number) => Math.round((points / 0.75) * 10) / 10
  return { x: px(box.x0), y: px(top - box.y1), w: px(box.x1 - box.x0), h: px(box.y1 - box.y0) }
}
