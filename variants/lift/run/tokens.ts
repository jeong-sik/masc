// node run/tokens.ts OUT FOLDER: reads foundations off the tokens of real design
// systems, and asks the browser whether each value is the one that a shorter
// reader finds in the same files. That one is written here for this alone.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { spelled } from '../src/lift/decisions.ts'
import { lift } from '../src/lift/lift.ts'
import { account, ended, heldAgainst } from './held.ts'

const [out, folder] = process.argv.slice(2) as [string, string]
type Json = null | boolean | number | string | Json[] | Branch
interface Branch { [name: string]: Json }
type Contexts = Readonly<Record<string, string>>
/** Which context of each modifier holds in the light, and which in the dark, said by hand. */
const SYSTEMS: readonly (readonly [name: string, light: Contexts, dark?: Contexts])[] = [
  ['adobe-spectrum', { theme: 'light', size: 'desktop' }, { theme: 'dark', size: 'desktop' }], ['apple-hig', { theme: 'light', size: 'medium' }, { theme: 'dark', size: 'medium' }],
  ['figma-sds', { theme: 'light' }, { theme: 'dark' }], ['github-primer', { theme: 'light', size: 'default' }, { theme: 'dark', size: 'default' }],
  ['ibm-carbon', { breakpoint: 'md' }], ['microsoft-fluent', { theme: 'default' }], ['shopify-polaris', {}],
]
const isBranch = (json: Json | undefined): json is Branch => typeof json === 'object' && json !== null && !Array.isArray(json)
const parsed = async (path: string) => JSON.parse(await readFile(path, 'utf8')) as Branch
/** The document with every file that it names in its place. */
async function whole(json: Json, at: string): Promise<Json> {
  if (Array.isArray(json)) return Promise.all(json.map(one => whole(one, at)))
  if (!isBranch(json)) return json
  const to = json['$ref']
  if (typeof to === 'string' && !to.startsWith('#')) return parsed(join(at, to))
  return Object.fromEntries(await Promise.all(Object.entries(json).map(async ([name, one]) => [name, await whole(one, at)] as const)))
}
function merged(one: Branch, other: Branch): Branch {
  const all = { ...one }
  for (const [name, json] of Object.entries(other)) { const was = all[name]; all[name] = isBranch(was) && isBranch(json) && !('$value' in was) && !('$value' in json) ? merged(was, json) : json }
  return all
}
const at = (doc: Json, path: readonly string[]) => path.reduce<Json | undefined>((one, name) => (Array.isArray(one) ? one[Number(name)] : isBranch(one) ? one[name] : undefined), doc)
/** All tokens that hold in these contexts, as one tree. */
function treeOf(doc: Branch, contexts: Contexts): Branch {
  let tree: Branch = {}
  for (const step of doc['resolutionOrder'] as Branch[]) {
    const [, kind = '', name = ''] = String(step['$ref']).split('/'), one = at(doc, [kind, name]) as Branch
    for (const source of (kind === 'sets' ? one['sources'] : at(one, ['contexts', contexts[name] ?? ''])) as Branch[]) tree = merged(tree, source)
  }
  return tree
}
/** The values that CSS can write in one word, by the paths of their tokens. */
function wordsOf(tree: Branch): Map<string, string> {
  const pointer = (json: Json): string[] | undefined => (typeof json === 'string' ? /^\{([^{}]+)\}$/.exec(json)?.[1]?.split('.') : isBranch(json) && typeof json['$ref'] === 'string' ? json['$ref'].slice(2).split('/').map(n => n.replaceAll('~1', '/').replaceAll('~0', '~')) : undefined)
  const solved = (json: Json, deep = 0): Json | undefined => {
    const path = pointer(json)
    if (deep > 30) return undefined
    if (path) { const to = at(tree, path); return to === undefined ? undefined : solved(isBranch(to) && '$value' in to ? to['$value']! : to, deep + 1) }
    return json
  }
  const found = new Map<string, { readonly type: string | undefined; readonly value: Json }>()
  const walk = (json: Branch, path: readonly string[], around: string | undefined) => {
    const type = typeof json['$type'] === 'string' ? json['$type'] : around
    if ('$value' in json) { found.set(path.join('.'), { type: typeof json['$type'] === 'string' ? json['$type'] : undefined, value: json['$value']! }); around = type; if (!json['$type'] && !pointer(json['$value']!)) found.set(path.join('.'), { type, value: json['$value']! }); return }
    for (const [name, one] of Object.entries(json)) if (!name.startsWith('$') && isBranch(one)) walk(one, [...path, name], type)
  }
  walk(tree, [], undefined)
  const typeOf = (path: string, deep = 0): string | undefined => { const one = found.get(path); return one && (one.type ?? (deep < 30 ? typeOf(pointer(one.value)?.join('.') ?? '', deep + 1) : undefined)) }
  const css = (type: string | undefined, value: Json | undefined): string | undefined => {
    if (value === undefined || value === null) return undefined
    switch (type) {
      case 'color': {
        if (typeof value === 'string') return value
        const { colorSpace, components, alpha = 1 } = value as Branch, [a, b, c] = components as (number | string)[]
        return colorSpace === 'hsl' || colorSpace === 'hwb' ? `${colorSpace}(${a} ${b}% ${c}% / ${alpha})` : /^(?:ok)?l(?:ab|ch)$/.test(String(colorSpace)) ? `${colorSpace}(${a} ${b} ${c} / ${alpha})` : `color(${colorSpace} ${a} ${b} ${c} / ${alpha})`
      }
      case 'dimension': case 'duration': return typeof value === 'string' ? value : isBranch(value) ? `${value['value']}${value['unit']}` : undefined
      case 'number': case 'fontWeight': return typeof value === 'number' ? String(value) : undefined
      case 'cubicBezier': return Array.isArray(value) ? `cubic-bezier(${value.join(', ')})` : undefined
      default: return undefined
    }
  }
  return new Map([...found].flatMap(([path, { value }]) => { const said = css(typeOf(path), solved(value)); return said === undefined ? [] : [[path, said] as const] }))
}

const browser = await startBrowser((await findBrowser(undefined))!)
const failed = new Set<string>()
await mkdir(join(out, 'tokens'), { recursive: true })
for (const [name, light, dark] of SYSTEMS) {
  try {
    const file = join(folder, 'dtcg-examples', `${name}.resolver.json`), doc = await whole(await parsed(file), dirname(file)) as Branch, began = performance.now()
    const { foundation = '', say, lost } = await lift('tokens', Buffer.from(JSON.stringify(doc)), name, 'en', browser), took = performance.now() - began
    await writeFile(join(out, 'tokens', `${name}.txt`), `${foundation}\n${lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n')}\n`)
    const size = await account(join(out, 'tokens', `${name}.told.txt`), say)
    const day = wordsOf(treeOf(doc, light)), night = dark && wordsOf(treeOf(doc, dark)), paths = [...day.keys()], own = (i: number) => `--t${i}`
    const sheet = (words: ReadonlyMap<string, string>) => `:root{${paths.map((path, i) => (words.has(path) ? `${own(i)}:${words.get(path)};` : '')).join('')}}`
    const names = new Map(paths.flatMap((path, i) => { const called = spelled(path); return called ? [[called, own(i)] as const] : [] }))
    const screens = [{ frame: '1440', css: sheet(day), wears: '' }, ...(night ? [{ frame: '1440 dark', css: sheet(night), wears: '' }] : [])], result = await heldAgainst(browser, foundation, names, screens)
    const where = new Map([...names].map(([called, p]) => [p, called]))
    if (result.wrong.length || !result.held) failed.add(name)
    console.log(`${result.wrong.length || !result.held ? 'FAILED ' : ''}${name}: ${Math.round(took)} ms, ${size}, ${result.names} names, ${result.held} of ${day.size} plain tokens held against the files on ${screens.length} screens, ${result.wrong.length} other than there`)
    for (const line of result.wrong.slice(0, 25)) console.log(`  ${line}`)
    const { values } = await import('../test/decided.ts').then(m => m.decided(foundation)), none = [...where.values()].filter(called => !values.has(called))
    if (none.length) console.log(`  plain tokens that have no line under their name: ${none.length}, such as ${none.slice(0, 8).join(', ')}`)
    for (const l of lost) console.log(`  - ${l.outcome}: ${l.what.slice(0, 260)}. ${l.say}`)
  } catch (problem) { failed.add(name); console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
ended(failed.size, SYSTEMS.length, 'systems of tokens failed')
