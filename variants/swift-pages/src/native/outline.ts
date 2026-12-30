// Turns the words of a drawing into strokes. A drawing goes out as a file of its
// own, and what shows such a file on a phone has none of the fonts of a design.
import { type Font, glyphOf } from '../sfnt.ts'
import type { Type } from './screen.ts'

/** What a point becomes: `[a, b, c, d, x, y]` as SVG writes it. */
type Matrix = readonly [number, number, number, number, number, number]
const by = ([a, b, c, d, x, y]: Matrix, [e, f, g, h, i, j]: Matrix): Matrix => [a * e + c * f, b * e + d * f, a * g + c * h, b * g + d * h, a * i + c * j + x, b * i + d * j + y]
interface Point { readonly x: number; readonly y: number; readonly on: boolean }

const emOf = ({ bytes, tables }: Font): number => bytes.readUInt16BE(tables.get('head')! + 18)
/** The outlines of a TrueType glyph, each as its points, moved by `to`. */
function contoursOf(font: Font, glyph: number, to: Matrix, deep = 0): readonly (readonly Point[])[] {
  const { bytes, tables } = font, glyf = tables.get('glyf')!, loca = tables.get('loca')!, long = bytes.readInt16BE(tables.get('head')! + 50) === 1
  const [from, end] = [glyph, glyph + 1].map(n => glyf + (long ? bytes.readUInt32BE(loca + 4 * n) : bytes.readUInt16BE(loca + 2 * n) * 2)) as [number, number], many = from === end ? 0 : bytes.readInt16BE(from)
  let at = from + 10
  if (many < 0) {
    // Made of other glyphs, each with its place.
    const all: (readonly Point[])[] = []
    for (let more = deep < 6; more;) {
      const flags = bytes.readUInt16BE(at), other = bytes.readUInt16BE(at + 2), words = flags & 1, share = () => { const n = bytes.readInt16BE(at) / 16384; at += 2; return n }
      at += 4
      const [x, y] = !(flags & 2) ? [0, 0] : words ? [bytes.readInt16BE(at), bytes.readInt16BE(at + 2)] : [bytes.readInt8(at), bytes.readInt8(at + 1)]
      at += words ? 4 : 2
      let [a, b, c, d] = [1, 0, 0, 1]
      if (flags & 8) a = d = share(); else if (flags & 0x40) { a = share(); d = share() } else if (flags & 0x80) { a = share(); b = share(); c = share(); d = share() }
      all.push(...contoursOf(font, other, by(to, [a, b, c, d, x, y]), deep + 1))
      more = (flags & 0x20) !== 0
    }
    return all
  }
  if (!many) return []
  const ends = Array.from({ length: many }, (_, i) => bytes.readUInt16BE(at + 2 * i)), points = ends.at(-1)! + 1, flags: number[] = []
  at += 2 * many
  at += 2 + bytes.readUInt16BE(at)
  while (flags.length < points) { const flag = bytes[at++]!, times = flag & 8 ? bytes[at++]! : 0; for (let i = 0; i <= times; i++) flags.push(flag) }
  const along = (short: number, same: number): number[] => { let n = 0; return flags.map(flag => { if (flag & short) n += flag & same ? bytes[at++]! : -bytes[at++]!; else if (!(flag & same)) { n += bytes.readInt16BE(at); at += 2 } return n }) }
  const xs = along(2, 16), ys = along(4, 32), [a, b, c, d, x, y] = to
  return ends.map((last, i) => { const first = i ? ends[i - 1]! + 1 : 0; return Array.from({ length: last - first + 1 }, (_, k): Point => { const n = first + k; return { x: a * xs[n]! + c * ys[n]! + x, y: b * xs[n]! + d * ys[n]! + y, on: (flags[n]! & 1) === 1 } }) })
}

const n = (value: number) => String(Math.round(value * 100) / 100)
const said = ({ x, y }: { readonly x: number; readonly y: number }) => `${n(x)} ${n(y)}`
const between = (a: Point, b: Point): Point => ({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, on: true })
/** Between two points that bend a line there is one that lies on it. */
function strokeOf(points: readonly Point[]): string {
  const [first] = points, last = points.at(-1)
  if (!first || !last) return ''
  const start = first.on ? first : last.on ? last : between(first, last), rest = first.on ? points.slice(1) : last.on ? points.slice(0, -1) : points
  let path = `M${said(start)}`, bend: Point | undefined
  for (const point of [...rest, start]) {
    if (!point.on) { if (bend) path += `Q${said(bend)} ${said(between(bend, point))}`; bend = point; continue }
    path += bend ? `Q${said(bend)} ${said(point)}` : point === start ? '' : `L${said(point)}`
    bend = undefined
  }
  return `${path}Z`
}
/** A letter as a path, with its baseline at a point. None for a font that keeps its outlines in another way, and for a letter that it has not. */
export function pathOf(font: Font, letter: string, size: number, x: number, y: number): string | undefined {
  const glyph = glyphOf(font, letter), by = size / emOf(font)
  return !font.tables.has('glyf') || (!glyph && letter.trim()) ? undefined : glyph ? contoursOf(font, glyph, [by, 0, 0, -by, x, y]).map(strokeOf).join('') : ''
}

const WORDS = /<text([^>]*)>([^<]*)<\/text>/g, plain = (text: string) => text.replace(/&(lt|gt|quot|amp);/g, (_, name: string) => ({ lt: '<', gt: '>', quot: '"', amp: '&' })[name]!)
const readIn = (tag: string): ReadonlyMap<string, string> => new Map([...tag.matchAll(/([\w:-]+)="([^"]*)"/g)].map(m => [m[1]!, plain(m[2]!)]))
const typeIn = (all: ReadonlyMap<string, string>): Type => ({
  families: [...(all.get('font-family') ?? '').matchAll(/"([^"]*)"|([^",]+)/g)].map(m => (m[1] ?? m[2]!).trim()).filter(Boolean), size: Number(all.get('font-size') ?? 16), weight: Number(all.get('font-weight') ?? 400), italic: all.has('font-style'),
  stretch: parseFloat(all.get('font-stretch') ?? '100') / 100, lead: 0, tracking: 0, ink: '#000000', lined: undefined, even: false,
})
/** The words of a drawing, and how they are set. */
export const typesDrawn = (svg: string): readonly { readonly text: string; readonly type: Type }[] => [...svg.matchAll(WORDS)].map(([, tag = '', text = '']) => ({ text: plain(text), type: typeIn(readIn(tag)) }))
/** `drawnBy` is the font of a letter, and how many times its size it draws that. Words with a letter that no font has stay as they are. */
export const outlined = (svg: string, drawnBy: (type: Type, letter: string) => { readonly font: Font; readonly scale: number } | undefined): string => svg.replace(WORDS, (whole, tag: string, text: string) => {
  const all = readIn(tag), type = typeIn(all), [xs, ys] = ['x', 'y'].map(name => (all.get(name) ?? '').split(' ').map(Number)) as [number[], number[]]
  const paths = [...plain(text)].map((letter, i) => { const by = drawnBy(type, letter); return !letter.trim() ? '' : by && pathOf(by.font, letter, type.size * by.scale, xs[i] ?? 0, ys[i] ?? 0) })
  return paths.includes(undefined) ? whole : `<path${tag.replace(/ (x|y|font-[a-z]+)="[^"]*"/g, '')} d="${paths.join('')}"/>`
})
