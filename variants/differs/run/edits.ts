// Edits that nobody chose, over invented pages. The same seed gives the same ones.
import { edit, elements } from '../src/nodes.ts'
import type { SheetEdit } from '../src/protocol.ts'

export interface State { readonly html: string; readonly text: string | undefined }
/** `line` is a name of the foundation with what is written there now. */
export interface Change { readonly say: string; readonly edits: readonly SheetEdit[]; readonly line?: readonly [name: string, value: string] }
export type Marks = readonly (readonly [string, string])[]
export interface Applied { readonly state: State; readonly marks: Marks; readonly edited: readonly string[] }
export type Roll = () => number

/** mulberry32 */
export const dice = (seed: number): Roll => () => {
  seed = seed + 0x6d2b79f5 | 0
  let t = Math.imul(seed ^ seed >>> 15, 1 | seed)
  t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t
  return ((t ^ t >>> 14) >>> 0) / 4294967296
}

export function apply({ html, text }: State, changes: readonly Change[]): Applied | undefined {
  const done = edit(html, [], changes.flatMap(c => c.edits))
  if (!done.ok) return undefined
  const { sheet, marks, edited } = done.value, lines = changes.flatMap(c => (c.line ? [c.line] : []))
  let decided = text
  for (const [name, value] of lines) decided = decided?.replace(new RegExp(`^(\\s*${name.replaceAll('.', '\\.')}) = .*$`, 'm'), `$1 = ${value}`)
  return { state: { html: sheet, text: decided }, marks, edited: [...lines.map(([name]) => name), ...edited] }
}

const COLOURS = ['#b3261e', '#1b5e20', '#0b57d0', '#6b4eff', '#8a5a00']
/** Another value for a declaration, or none for one that this does not know. */
function other(name: string, value: string, roll: Roll): string | undefined {
  const colour = () => COLOURS[Math.floor(roll() * COLOURS.length)]!
  if (/^(justify-content|align-items|place-items)$/.test(name)) return value === 'center' ? 'flex-start' : 'center'
  if (name === 'text-align') return value === 'center' ? 'left' : 'center'
  if (name === 'font-weight') return Number(value) >= 600 ? '400' : '700'
  if (name === 'line-height') return /^[\d.]+$/.test(value) ? String(Math.round((Number(value) + 0.2) * 100) / 100) : undefined
  if (name === 'opacity') return '.8'
  if (/#[\da-f]{3,8}\b/i.test(value)) return value.replace(/#[\da-f]{3,8}\b/i, colour)
  const by = roll() < 0.5 ? 1.35 : 0.7
  return value.replace(/(\d*\.?\d+)(px|em|vw|%)/, (_, n: string, unit: string) => `${Math.round(Number(n) * by * 100) / 100}${unit}`)
}

export function aChange({ html, text }: State, roll: Roll): Change | undefined {
  const pick = <T,>(all: readonly T[]): T | undefined => all[Math.floor(roll() * all.length)]
  const style = /<style>([^]*?)<\/style>/.exec(html)?.[1] ?? '', styled = html.indexOf(style), body = styled + style.length
  /** With as much around a place as makes it the only one. */
  const only = (from: number, to: number, by: string): SheetEdit | undefined => {
    for (let a = from, b = to; b - a < 500; a = Math.max(0, a - 6), b = Math.min(html.length, b + 6)) {
      const old = html.slice(a, b)
      if (html.indexOf(old) === html.lastIndexOf(old)) return { old, new: html.slice(a, from) + by + html.slice(to, b) }
    }
    return undefined
  }
  const written = (say: string, one: SheetEdit | undefined): Change | undefined => one && { say, edits: [one] }

  const declaration = () => {
    const m = pick([...style.matchAll(/(?<=[{;])([a-z-]+):([^;{}]+)(?=[;}])/g)])
    if (!m) return undefined
    const [, name = '', value = ''] = m, by = other(name, value, roll), at = styled + m.index + name.length + 1
    return by === undefined || by === value ? undefined : written(`${name}: ${value} to ${by}`, only(at, at + value.length, by))
  }
  const rule = () => {
    const all = style.split('\n').filter(l => /^[^@}][^{]*\{.*\}$/.test(l)), [one, after] = [pick(all), pick(all)]
    if (!one || !after || one === after || html.includes(`${after}\n${one}`)) return undefined
    return { say: `the rule ${one.slice(0, 30)} after ${after.slice(0, 30)}`, edits: [{ old: `\n${one}`, new: '' }, { old: `\n${after}`, new: `\n${after}\n${one}` }] }
  }
  const words = () => {
    const m = pick([...html.matchAll(/>([^<>\n]{3,160})</g)].filter(m => m.index > body))
    if (!m) return undefined
    const [, said = ''] = m, by = roll() < 0.5 ? `${said.trimEnd()} and a little more than that` : said.slice(0, Math.ceil(said.length / 2)).trimEnd()
    return by === said ? undefined : written(`"${said.slice(0, 24)}" to "${by.slice(0, 40)}"`, only(m.index + 1, m.index + 1 + said.length, by))
  }
  const all = elements(html).filter(e => !/^(main|form|article|br)$/.test(e.tag)), inside = (e: (typeof all)[number]) => all.filter(o => o !== e && o.from >= e.from && o.to <= e.to).length
  const gone = () => { const e = pick(all.filter(e => inside(e) <= 12)); return e && written(`${e.mark} ${e.tag} gone`, { remove: e.mark }) }
  const put = () => { const e = pick(all.filter(e => !/^(td|th|tr|li|option|legend|b|i|small|time)$/.test(e.tag))); return e && written(`a line before ${e.mark} ${e.tag}`, { put: '<p>One more line, put here.</p>', where: 'before', of: e.mark }) }
  const move = () => {
    const e = pick(all.filter(e => inside(e) <= 20)), beside = e ? elements(html).filter(o => o.holder === e.holder) : [], next = beside[beside.findIndex(o => o.mark === e?.mark) + 1]
    // Before the one that it stands before already is no move.
    const of = e && pick(all.filter(o => o.holder === e.holder && o !== e && o.mark !== next?.mark))
    return e && of && written(`${e.mark} ${e.tag} before ${of.mark} ${of.tag}`, { move: e.mark, where: 'before', of: of.mark })
  }
  const dress = () => {
    const e = pick(all.filter(e => /^<[^>]* class="/.test(html.slice(e.from, e.to)))), [tag = '', first = ''] = e ? /^<[^>]* class="([^"]*)"/.exec(html.slice(e.from, e.to)) ?? [] : [], more = roll() < 0.5 ? 'quiet' : 'wide'
    return e && first && !first.includes(more) ? written(`${e.mark} ${e.tag} is ${more}`, { in: e.mark, old: tag, new: tag.replace(/"$/, ` ${more}"`) }) : undefined
  }
  const name = (): Change | undefined => {
    const m = pick([...(text ?? '').matchAll(/^\s+([\w.]+) = (.+)$/gm)])
    if (!m) return declaration()
    const [, one = '', value = ''] = m, by = value.startsWith('#') ? pick(COLOURS)! : value.replace(/\d+/g, n => String(Math.round(Number(n) * 1.4)))
    return { say: `${one}: ${value} to ${by}`, edits: [], line: [one, by] }
  }
  const kind = roll()
  return (kind < 0.34 ? declaration : kind < 0.42 ? rule : kind < 0.56 ? words : kind < 0.66 ? gone : kind < 0.74 ? put : kind < 0.82 ? move : kind < 0.9 ? dress : name)()
}

export interface Pair { readonly a: Change; readonly b: Change; readonly alone: readonly [Applied, Applied]; readonly both: Applied }
/** Two edits that can be made alone and together, and are not called the same. */
export function pairs(from: State, many: number, roll: Roll): Pair[] {
  const found: Pair[] = []
  for (let tries = 0; found.length < many && tries < many * 40; tries++) {
    const a = aChange(from, roll), b = aChange(from, roll)
    if (!a || !b) continue
    const one = apply(from, [a]), two = apply(from, [b]), both = apply(from, [a, b])
    if (!one || !two || !both || one.edited.some(key => two.edited.includes(key)) || both.edited.length !== one.edited.length + two.edited.length) continue
    found.push({ a, b, alone: [one, two], both })
  }
  return found
}
