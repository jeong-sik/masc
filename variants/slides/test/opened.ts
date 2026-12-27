// Opens a presentation as strictly as PowerPoint does, which offers to repair
// a file with one wrong number or letter in it.
import assert from 'node:assert/strict'
import { crc32 } from 'node:zlib'

/** What another program finds in a zip. It begins at the end, with the list of the files, and each has to stand where the list says, as the list says. */
export function unzip(packed: Buffer): ReadonlyMap<string, Buffer> {
  const files = new Map<string, Buffer>(), LAST = 22, end = packed.length - LAST, count = packed.readUInt16LE(end + 10)
  assert.equal(packed.readUInt32LE(end), 0x06054b50)
  let at = packed.readUInt32LE(end + 16)
  assert.equal(at + packed.readUInt32LE(end + 12), end, 'the list does not end where the zip does')
  for (let i = 0; i < count; i++) {
    assert.equal(packed.readUInt32LE(at), 0x02014b50)
    const long = packed.readUInt16LE(at + 28), name = packed.toString('utf8', at + 46, at + 46 + long), from = packed.readUInt32LE(at + 42), size = packed.readUInt32LE(at + 24)
    assert.equal(packed.readUInt32LE(from), 0x04034b50, name)
    // Both heads say the same of it, from the version that it needs to how long its name is.
    assert.deepEqual(packed.subarray(from + 4, from + 30), packed.subarray(at + 6, at + 32), name)
    assert.equal(packed.toString('utf8', from + 30, from + 30 + long), name)
    const data = packed.subarray(from + 30 + long, from + 30 + long + size)
    assert.equal(crc32(data), packed.readUInt32LE(at + 16), name)
    assert.ok(!files.has(name), `${name} is there twice`)
    files.set(name, data)
    at += 46 + long
  }
  assert.equal(at, end)
  return files
}

export interface Element { readonly name: string; readonly says: Readonly<Record<string, string>>; readonly inside: readonly Element[]; readonly text: string }

const PIECE = /<\?[^?]*\?>\s*|<(\/)?([\w:]+)((?: [\w:]+="[^"<]*")*)(\/)?>|([^<]+)/y
const plain = (written: string): string => written.replace(/&(?:#(\d+);)?/g, (found, code?: string) => { assert.ok(code, `${found} stands for no letter in ${written}`); return String.fromCodePoint(Number(code)) })
/** The outermost element of a part. Whatever is not closed in its order, said twice or written with a bare sign is an error. */
export function readXml(part: Buffer): Element {
  interface Open { name: string; says: Record<string, string>; inside: Open[]; text: string }
  const source = part.toString('utf8'), top: Open = { name: '', says: {}, inside: [], text: '' }, open = [top]
  assert.doesNotMatch(source, /[^\t\n\r\u{20}-\u{d7ff}\u{e000}-\u{fffd}\u{10000}-\u{10ffff}]/u)
  PIECE.lastIndex = 0
  while (PIECE.lastIndex < source.length) {
    const from = PIECE.lastIndex, m = PIECE.exec(source), now = open.at(-1)!
    assert.ok(m, `this is no XML: ${source.slice(from, from + 80)}`)
    const [, closes, name, attributes = '', alone, words] = m
    if (words !== undefined) now.text += plain(words)
    else if (closes) { assert.equal(name, now.name); open.pop() }
    else if (name) {
      const all = [...attributes.matchAll(/ ([\w:]+)="([^"]*)"/g)].map(([, key = '', value = '']) => [key, plain(value)] as const), one: Open = { name, says: Object.fromEntries(all), inside: [], text: '' }
      assert.equal(Object.keys(one.says).length, all.length, `${name} says something twice`)
      now.inside.push(one)
      if (!alone) open.push(one)
    }
  }
  assert.ok(open.length === 1 && top.inside.length === 1 && !top.text.trim(), 'it is not one element')
  return top.inside[0]!
}

/** The element itself and all inside of it, in the order that they are written. */
export const within = (element: Element): Element[] => [element, ...element.inside.flatMap(within)]
export const named = (element: Element, name: string): Element[] => within(element).filter(e => e.name === name)

/** Where the relations of a part lead, by their names, and what each is. */
export function tiesOf(files: ReadonlyMap<string, Buffer>, part: string): ReadonlyMap<string, { readonly kind: string; readonly to: string; readonly outside: boolean }> {
  const cut = part.lastIndexOf('/') + 1, rels = files.get(`${part.slice(0, cut)}_rels/${part.slice(cut)}.rels`)
  return new Map((rels ? readXml(rels).inside : []).map(({ says: { Id = '', Type = '', Target = '', TargetMode } }) => {
    const outside = TargetMode === 'External'
    return [Id, { kind: Type.slice(Type.lastIndexOf('/') + 1), to: outside ? Target : new URL(Target, `zip:/${part}`).pathname.slice(1), outside }]
  }))
}
