// node run/designmd.ts OUT PACKAGES FOLDER: reads a foundation off each DESIGN.md
// in FOLDER. Where it has YAML at its top, every value there, as another reader
// of YAML has it, is held against the line of the foundation. Where it has none,
// each colour of the foundation has to stand in the file, and each colour that
// a list or a table gives a name under a heading on colours has to be in the
// foundation. What is not there has to be told of. The other reader is the
// package `yaml` in PACKAGES.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { toHex } from '../src/colour.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { Refusal, type Value } from '../src/expression.ts'
import { findBrowser } from '../src/find-browser.ts'
import { dashed } from '../src/foundation.ts'
import { lift } from '../src/lift/lift.ts'
import { decided } from '../test/decided.ts'
import { account, ended } from './held.ts'

const [out, packages, folder] = process.argv.slice(2) as [string, string, string]
type Yaml = null | string | Yaml[] | { [name: string]: Yaml }
const { parse } = await import(pathToFileURL(join(packages, 'yaml/dist/index.js')).href) as { parse(text: string, options: object): Yaml }

// -- YAML. --

const PART: Readonly<Record<string, string>> = { fontFamily: 'face', fontSize: 'size', fontWeight: 'weight', lineHeight: 'lead', letterSpacing: 'track' }
/** The line that a value goes into, by its path in the file. */
function lineOf(path: readonly string[]): string | undefined {
  const [group, ...all] = path, own = all.filter(word => word !== 'DEFAULT'), last = own.at(-1) ?? ''
  const plain = (words: readonly string[]) => words.join('.').replace(/([a-z\d])([A-Z])/g, '$1-$2').toLowerCase().replace(/[^a-z\d.-]+/g, '-')
  switch (group) {
    case 'colors': return plain(own)
    case 'rounded': return plain(['radius', ...own])
    case 'spacing': return plain(['space', ...own])
    case 'typography': return PART[last] && `${plain(own.slice(0, -1))}.${PART[last]}`
    default: return undefined
  }
}
const leaves = (yaml: Yaml, path: readonly string[] = []): (readonly [path: readonly string[], text: string])[] =>
  typeof yaml === 'string' ? [[path, yaml.trim()]] : yaml && !Array.isArray(yaml) ? Object.entries(yaml).flatMap(([name, one]) => leaves(one, [...path, name])) : []

type Rgba = readonly [number, number, number, number]
/** A colour in one of the two ways that nearly all of these files write it. */
function rgbaOf(text: string): Rgba | undefined {
  const hex = /^#([\da-f]{3,8})$/i.exec(text)?.[1], long = hex && hex.length <= 4 ? [...hex].map(c => c + c).join('') : hex, rgb = /^rgba?\(([^()]+)\)$/i.exec(text)?.[1]?.split(/[\s,/]+/).filter(Boolean)
  const [r = NaN, g = NaN, b = NaN, a = 1] = long ? [0, 2, 4, 6].map(i => parseInt(long.slice(i, i + 2) || 'ff', 16) / (i === 6 ? 255 : 1)) : (rgb ?? []).map(n => Number(n.replace('%', '')) / (n.endsWith('%') ? 100 : 1))
  return Number.isNaN(b) ? undefined : [r, g, b, a]
}
const shownOf = (value: Value): Rgba | undefined => (value.kind === 'colour' ? [...([1, 3, 5].map(i => parseInt(toHex(value.colour).slice(i, i + 2), 16)) as [number, number, number]), value.colour.a] : undefined)
const isSame = (a: Rgba, b: Rgba) => [0, 1, 2].every(i => Math.abs(a[i]! - b[i]!) <= 1) && Math.abs(a[3] - b[3]) < 0.005

const WORDS: Readonly<Record<string, string>> = { normal: '400', bold: '700' }
const plainly = (faces: readonly string[]) => faces.map(face => face.replace(/["']/g, '').trim().toLowerCase()).join(',')
/** Whether both say the same, or undefined where this small reader has no word for it. */
function alike(value: Value, text: string): boolean | undefined {
  switch (value.kind) {
    case 'colour': { const was = rgbaOf(text); return was && isSame(shownOf(value)!, was) }
    case 'number': {
      const [, digits, unit = ''] = /^(-?[\d.]+)(px|rem|em|%)?$/.exec(WORDS[text] ?? text) ?? []
      if (digits === undefined) return undefined
      return Math.abs(value.wide - Number(digits) * (unit === 'rem' ? 16 : 1)) < 0.01 && (value.unit === (unit === 'rem' ? 'px' : unit) || Number(digits) === 0)
    }
    case 'face': return plainly(value.families) === plainly(text.split(','))
    default: return undefined
  }
}

// -- Lists and tables. --

const COLOUR = /^(?:#[\da-f]{3}|rgb)/i, COLOURS = /#(?:[\da-f]{8}|[\da-f]{6}|[\da-f]{3,4})(?![\da-z])|rgba?\([^()]*\)/gi, OTHER_WAYS = /\b(?:hsla?|hwb|lab|lch|oklab|oklch|color)\(/i
/** The first colour of each row and of each item that begins with a name, in sections on colours, and that name. */
function namedIn(text: string): { readonly name: string; readonly colour: string }[] {
  let on = false
  return text.replace(/^(```|~~~)[^]*?^\1/gm, '').split('\n').flatMap(line => {
    if (/^##\s/.test(line)) on = /colou?r|palette|カラー|配色/i.test(line)
    const [colour] = on ? line.match(COLOURS) ?? [] : [], name = /^\s*(?:[-*]\s+(?:\*\*([^*`]+)\*\*|`([^`]+)`)\s*(?=[(（:：|—–→])|\|([^|]*)\|)/.exec(line)?.slice(1).find(Boolean)?.replace(/[*`]/g, '').replace(/\s*[(（:：].*$/, '').trim()
    // What comes after half a sentence is only named there, and what begins with a colour is a sentence about that.
    return colour && name && !COLOUR.test(name) && line.indexOf(colour) - name.length < 40 ? [{ name, colour }] : []
  })
}

// -- Both. --

const browser = await startBrowser((await findBrowser(undefined))!)
const failed = new Set<string>()
let values = 0, unread = 0, colours = 0, refused = 0
const files = (await readdir(folder, { recursive: true })).filter(f => f.endsWith('DESIGN.md')).toSorted(), started = performance.now(), sizes: number[] = []
await mkdir(join(out, 'designmd'), { recursive: true })
for (const file of files) {
  const text = (await readFile(join(folder, file), 'utf8')).replaceAll('\r\n', '\n'), front = /^---[ \t]*\n([^]*?\n)---[ \t]*(?:\n|$)/.exec(text)?.[1], name = file.replace(/\/?DESIGN\.md$/, '').replace(/[^\w-]+/g, '_'), wrong: string[] = []
  let tree: Yaml = null
  // Some are no YAML at all to the other reader.
  if (front !== undefined) try { tree = parse(front, { schema: 'failsafe' }) } catch { console.log(`${file}: the other reader refuses its YAML`) }
  const written = leaves(tree).flatMap(([path, was]) => { const line = lineOf(path); return line === undefined || was.startsWith('{') ? [] : [{ path, line, was }] }), named = front === undefined ? namedIn(text) : []
  try {
    const { foundation = '', say, lost } = await lift('design.md', Buffer.from(text), 'clay', 'en', browser), lines = new Map([...decided(foundation).values].map(([name, { light, dark }]) => [dashed(name), { light, dark }])), told = lost.map(l => l.what).join(', ')
    await writeFile(join(out, 'designmd', `${name}.txt`), `${foundation}\n${lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n')}\n`)
    sizes.push(parseInt(await account(join(out, 'designmd', `${name}.told.txt`), say)))
    for (const { path, line, was } of written) {
      const value = lines.get(dashed(line))?.light
      values++
      if (value) { const same = alike(value, was); if (same === undefined) unread++; else if (!same) wrong.push(`${path.join('.')}: ${was} is ${JSON.stringify(value)}`) }
      else if (![path, path.slice(0, -1)].some(p => told.includes(p.join('.'))) && !/^(?:0(?:px)?|normal|none)$/.test(was)) wrong.push(`${path.join('.')}: ${was} is not there, and nothing says so`)
    }
    if (front === undefined) {
      const own = [...lines].flatMap(([line, { light, dark }]) => [light, dark].flatMap(value => { const shown = value && shownOf(value); return shown ? [{ line, shown }] : [] })), known = told.toLowerCase()
      const there = (text.match(COLOURS) ?? []).map(rgbaOf).filter(c => c !== undefined)
      // This small reader has no word for the other ways to write a colour.
      if (!OTHER_WAYS.test(text)) for (const { line, shown } of own) if (!there.some(c => isSame(c, shown))) wrong.push(`${line}: rgba(${shown.join(', ')}) stands nowhere in the file`)
      for (const { name, colour } of named) { const rgba = rgbaOf(colour); colours++; if (rgba && !own.some(({ shown }) => isSame(shown, rgba)) && ![name, colour].some(one => known.includes(one.toLowerCase())) && ![...lines.keys()].some(line => line.endsWith(name.toLowerCase().replace(/[^a-z\d]+/g, '-')))) wrong.push(`${name}, ${colour}, is not there, and nothing says so`) }
    }
    if (wrong.length) { failed.add(file); console.log(`FAILED ${file}\n${wrong.slice(0, 20).map(w => `  ${w}`).join('\n')}`) }
  } catch (problem) {
    // A file without any value is refused with a word on what to do. These small readers have to find none in it either.
    if (problem instanceof Refusal && !written.length && !named.length) { refused++; console.log(`${file}: refused, since ${problem.message}`) } else { failed.add(file); console.log(`FAILED ${file}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
}
await browser.close()
sizes.sort((a, b) => a - b)
ended(failed.size, files.length, `design files failed, ${refused} were refused; ${values} values of YAML held, of which ${unread} are in words that this small reader does not know; ${colours} colours of lists and tables held; the accounts have ${sizes[0]} to ${sizes.at(-1)} bytes, half of them less than ${sizes[sizes.length >> 1]}; ${Math.round((performance.now() - started) / 1000)} s`)
