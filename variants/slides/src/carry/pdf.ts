// The objects of a PDF that Chromium wrote. Skia writes them plainly, one after
// the other with a table of their places at the end, and packs only what they
// draw: https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf, 7.5.
import { deflateSync, inflateSync } from 'node:zlib'

/**
 * A name keeps its slash, as in `/Page`. Any other string is a word of the
 * syntax, such as `obj`. What is written for people comes as an empty word.
 */
export type Value = number | string | Reference | Value[] | Dictionary
export interface Reference { readonly object: number }
export type Dictionary = ReadonlyMap<string, Value>

const TABLE = /startxref\s+(\d+)\s+%%EOF\s*$/
const TOKEN = /[\0\t\n\f\r ]*(<<|>>|[[\]]|\((?:[^()\\]+|\\[^])*\)|<[^<>]*>|\/?[^\0\t\n\f\r ()<>[\]{}/%]+)/y

/** Reads one value or word after the other. There is none at the end. */
export interface Reader { next(): Value | undefined; /** Behind the last one. */ readonly at: number }
export function readerOf(text: string, from = 0): Reader {
  const token = new RegExp(TOKEN)
  token.lastIndex = from
  /** Until the bracket that closes it. A reference is two numbers and an R. */
  const inside = (): Value[] => {
    const all: Value[] = []
    for (let value = next(); value !== undefined && value !== ']' && value !== '>>'; value = next()) all.push(value === 'R' ? { object: Number(all.splice(-2)[0]) } : value)
    return all
  }
  const next = (): Value | undefined => {
    const word = token.exec(text)?.[1]
    if (word === undefined) return undefined
    if (word === '[') return inside()
    if (word === '<<') { const all = inside(); return new Map(all.flatMap((key, i) => (i % 2 ? [] : [[String(key), all[i + 1] ?? 'null'] as const]))) }
    if (/^[(<]/.test(word)) return ''
    const number = Number(word)
    return Number.isNaN(number) ? word : number
  }
  return { next, get at() { return token.lastIndex } }
}

export const isDictionary = (value: Value | undefined): value is Dictionary => value instanceof Map
export const isReference = (value: Value | undefined): value is Reference => typeof value === 'object' && 'object' in value
const isName = (value: Value | undefined): value is string => typeof value === 'string' && value.startsWith('/')

export interface Pdf {
  readonly trailer: Value
  /** The first page. */
  readonly page: Reference
  /** The number of a new object. */
  readonly next: number
  /** What a reference stands for. Anything else stands for itself. */
  follow(value: Value | undefined): Value | undefined
  /** What stands under these names, each of them inside the one before it. */
  under(value: Value | undefined, ...names: readonly string[]): Value | undefined
  numbers(value: Value | undefined): readonly number[]
  /** An object as it is written, without its stream. */
  words(object: Reference): string
  /** What a stream holds, unpacked. */
  body(value: Value | undefined): string
}

/** Where every object is written, and where the table of that begins. */
function placesIn(text: string): { readonly places: ReadonlyMap<number, number>; readonly table: number; readonly trailer: Reader } {
  const at = Number(TABLE.exec(text)?.[1] ?? text.length), table = readerOf(text, at), places = new Map<number, number>()
  if (table.next() !== 'xref') throw new Error('a PDF of a kind that Chromium does not write')
  for (let first = table.next(); typeof first === 'number'; first = table.next()) {
    for (let object = first, end = first + Number(table.next()); object < end; object++) { const place = Number(table.next()); table.next(); if (table.next() === 'n') places.set(object, place) }
  }
  return { places, table: at, trailer: table }
}

export function readPdf(file: Buffer): Pdf {
  const text = file.toString('latin1'), { places, trailer: rest } = placesIn(text), trailer = rest.next() ?? 'null'
  const known = new Map<number, { readonly value: Value | undefined; readonly from: number; readonly to: number }>()
  const read = ({ object }: Reference) => {
    const had = known.get(object)
    if (had) return had
    const words = readerOf(text, places.get(object) ?? text.length)
    // Its number, the number of its version, and `obj`.
    for (let i = 0; i < 3; i++) words.next()
    const from = words.at, found = { value: words.next(), from, to: words.at }
    known.set(object, found)
    return found
  }
  const follow = (value: Value | undefined) => (isReference(value) ? read(value).value : value)
  const under = (value: Value | undefined, ...names: readonly string[]) => names.reduce<Value | undefined>((held, name) => { const it = follow(held); return isDictionary(it) ? it.get(name) : undefined }, value)

  let page = under(trailer, '/Root', '/Pages')
  for (let kids = follow(under(page, '/Kids')); Array.isArray(kids); kids = follow(under(page, '/Kids'))) page = kids[0]
  if (!isReference(page) || !isDictionary(follow(page))) throw new Error('a PDF without a page')
  return {
    trailer, page, next: Math.max(...places.keys()) + 1, follow, under,
    numbers(value) { const all = follow(value); return Array.isArray(all) ? all.map(n => Number(follow(n))) : [] },
    words(object) { const { from, to } = read(object); return text.slice(from, to) },
    body(value) {
      if (!isReference(value)) return ''
      // Its bytes begin on the line below the word `stream`.
      const { value: head, to } = read(value), words = readerOf(text, to)
      if (words.next() !== 'stream') return ''
      const from = words.at + (text[words.at] === '\r' ? 2 : 1), bytes = file.subarray(from, from + Number(follow(under(head, '/Length'))))
      return (under(head, '/Filter') === '/FlateDecode' ? inflateSync(bytes) : bytes).toString('latin1')
    },
  }
}

/** A dictionary as it is written, with this under a name in the place of what stood there. */
export function put(words: string, name: string, value: string): string {
  const open = words.indexOf('<<') + 2, reader = readerOf(words, open)
  for (let key = reader.next(); isName(key);) {
    const from = reader.at, found = key === name
    reader.next()
    let to = reader.at
    // A reference is three words, and a value can be a name itself.
    for (key = reader.next(); key !== undefined && key !== '>>' && !isName(key); key = reader.next()) to = reader.at
    if (found) return `${words.slice(0, from)} ${value}${words.slice(to)}`
  }
  return `${words.slice(0, open)}${name} ${value}\n${words.slice(open)}`
}

/** An object as it is to be written: its words, and what its stream holds if it has one. */
export interface Written { readonly words: string; readonly body?: string }
function bytesOf(object: number, { words, body }: Written): Buffer {
  if (body === undefined) return Buffer.from(`${object} 0 obj\n${words.trim()}\nendobj\n`, 'latin1')
  const packed = deflateSync(Buffer.from(body, 'latin1')), head = put(put(words.trim(), '/Filter', '/FlateDecode'), '/Length', String(packed.length))
  return Buffer.concat([Buffer.from(`${object} 0 obj\n${head} stream\n`, 'latin1'), packed, Buffer.from('\nendstream\nendobj\n')])
}

/** The same file with these objects in the place of its own, and the new ones behind them. */
export function rewrite(file: Buffer, now: ReadonlyMap<number, Written>): Buffer {
  const text = file.toString('latin1'), { places, table } = placesIn(text), order = [...places].sort((a, b) => a[1] - b[1]), size = Math.max(...places.keys(), ...now.keys()) + 1
  const pieces = [file.subarray(0, order[0]?.[1])], moved = new Map<number, number>()
  let length = pieces[0]!.length
  const add = (object: number, bytes: Buffer) => { moved.set(object, length); pieces.push(bytes); length += bytes.length }
  for (const [i, [object, at]] of order.entries()) { const other = now.get(object); add(object, other ? bytesOf(object, other) : file.subarray(at, order[i + 1]?.[1] ?? table)) }
  for (const [object, other] of now) if (!places.has(object)) add(object, bytesOf(object, other))
  const rows = Array.from({ length: size }, (_, object) => { const at = moved.get(object); return at === undefined ? '0000000000 65535 f \n' : `${String(at).padStart(10, '0')} 00000 n \n` })
  const trailer = put(text.slice(text.indexOf('<<', table), text.lastIndexOf('startxref')), '/Size', String(size))
  return Buffer.concat([...pieces, Buffer.from(`xref\n0 ${size}\n${rows.join('')}trailer\n${trailer}startxref\n${length}\n%%EOF\n`, 'latin1')])
}
