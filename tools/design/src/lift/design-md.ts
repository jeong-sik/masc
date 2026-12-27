// A foundation read off a DESIGN.md, https://github.com/google-labs-code/design.md:
// values in YAML, and words that say why. Many such files have no YAML, or miss
// a group in it, so what lists and tables say is read where YAML does not.
import { OPENING } from '../carry/guide.ts'
import { cut } from '../difference/say.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Lifted } from './account.ts'
import type { Stays } from './choices.ts'
import { plainName, worded } from './decisions.ts'
import { type Branch, isBranch, isList, type Json, pointed, type Token, under, wordsUnder } from './dtcg.ts'
import { fromGuide } from './guide.ts'
import { nameFrom, type Naming } from './lines-of-tokens.ts'
import { type Leave, type Part, pathOf } from './parts.ts'
import { NOTHING, type Prose, proseOf } from './prose.ts'
import { besides, type Group, GROUPS, isLookedAt, saidOf, stated } from './stated.ts'
import { leftOut, tell, tellAll, type Told } from './told.ts'
import { fromTree } from './tree.ts'
import { type Odd, yamlOf } from './yaml.ts'

const NO_VALUES = 'this file has no value that can be read: neither YAML with colors, typography, rounded, spacing or motion in it, nor a list or a table of values under a heading that names one of them. Where a style sheet or a file of tokens stands beside it, import that'
/** What the names in each group are here. */
const RULES: Readonly<Record<Group, string>> = {
  colors: 'colors.x is x', typography: 'typography.x is x.face, x.size, x.weight, x.lead and x.track', rounded: 'rounded.x is radius.x', spacing: 'spacing.x is space.x', shadows: 'shadows.x is shadow.x', motion: 'motion.x is x.time and x.curve',
}
const RENAMED = 'They have other names than that. A name of a foundation has small letters, digits, hyphens and full stops, begins with a letter, and belongs to one line.'
const isGroup = (name: string): name is Group => Object.hasOwn(GROUPS, name)
const groups = Object.keys(GROUPS).filter(isGroup)

// -- YAML. --

/** All YAML of a file as one tree. The format has a file refused that says the same name twice at the top. */
function treeOf(blocks: readonly { readonly line: number; readonly text: string }[]): { readonly tree: Branch; readonly odd: readonly Odd[] } {
  const all = new Map<string, Json>(), from = new Map<string, number>(), odd: Odd[] = []
  for (const { line, text } of blocks) {
    const { tree, odd: more } = yamlOf(text, line)
    odd.push(...more)
    if (!isBranch(tree)) { odd.push({ line, outcome: 'dropped', why: 'This YAML is a list, and the format has names at the top.' }); continue }
    for (const [name, json] of Object.entries(tree)) {
      if (from.has(name)) return refuse(`${name} stands in the YAML that begins at line ${from.get(name)} and in that at line ${line}, and nothing tells which one holds. Put them together`)
      from.set(name, line)
      all.set(name, json)
    }
  }
  return { tree: Object.fromEntries(all), odd }
}

const NUMBER = /^[-+]?(?:\d+\.?\d*|\.\d+)$/, TIME = /^[\d.]+m?s$/i
/** The tokens of a group. A map is a token where it holds texts and the group is one of several values, and a group within it else. */
function tokensUnder(group: Group, json: Json, leave: Leave): Token[] {
  const several = group === 'typography' || group === 'motion', all: Token[] = [], left: { readonly path: readonly string[]; readonly json: Json }[] = [{ path: [group], json }]
  const add = (path: readonly string[], type: string, value: Json) => { all.push({ path, type, around: undefined, value, note: undefined, deprecated: false, beside: {} }) }
  for (const { path, json } of left) {
    const what = path.join('.')
    if (isList(json)) leave(what, 'they stand in a list, and a token needs a name')
    else if (isBranch(json)) {
      const entries = Object.entries(json), texts = several && path.length > 1 ? entries.filter(([, one]) => !isBranch(one)) : []
      if (texts.length) add(path, GROUPS[group], Object.fromEntries(texts.filter(([, one]) => typeof one === 'string' && !NOTHING.test(one))))
      left.push(...entries.filter(entry => !texts.includes(entry)).map(([name, one]) => ({ path: [...path, name], json: one })))
    } else if (typeof json !== 'string') leave(what, 'nothing stands after their names')
    else if (group === 'typography') leave(what, 'a token on type is a map with fontFamily, fontSize and the like in it')
    // A space can be a plain number there, such as one of columns.
    else add(path, group === 'motion' ? (TIME.test(json) ? 'duration' : 'cubicBezier') : group === 'spacing' && NUMBER.test(json) && Number(json) !== 0 ? 'number' : GROUPS[group], json)
  }
  return all
}

// -- References and themes. --

type Known = ReadonlyMap<string, Token>
const mapped = (json: Json, change: (text: Json) => Json): Json => (isBranch(json) ? Object.fromEntries(Object.entries(json).map(([name, one]) => [name, change(one)])) : change(json))
/** `{typography.body.fontSize}` leads into a token. The Design Tokens Format has another reference for that. */
const leading = (all: Known) => (json: Json): Json => {
  const path = pointed(json) ?? [], end = path.length - 1
  return path.length > 2 && !all.has(path.join('.')) && all.has(path.slice(0, end).join('.')) ? { $ref: `#/${[...path.slice(0, end), '$value', ...path.slice(end)].join('/')}` } : json
}

type Theme = 'light' | 'dark'
const themeOf = ([, name = '', ...rest]: readonly string[]): Theme | undefined => (rest.length ? (['light', 'dark'] as const).find(theme => theme === name.toLowerCase()) : undefined)
const common = ([group = '', , ...rest]: readonly string[]) => [group, ...rest]
/** The same tokens in the light and in the dark, where a group called dark has the names of others once more. */
function themed(all: Known): { readonly day: Known; readonly night: Known | undefined } {
  const tokens = [...all.values()], plain = new Set(tokens.flatMap(({ path }) => (themeOf(path) === 'dark' ? [] : [(themeOf(path) ? common(path) : path).join('.')])))
  if (!tokens.some(({ path }) => themeOf(path) === 'dark' && plain.has(common(path).join('.')))) return { day: all, night: undefined }
  const seen = (theme: Theme): Known => {
    // What a token says of the other theme is that value in both.
    const change = (json: Json): Json => { const path = pointed(json) ?? [], of = themeOf(path); return of === undefined ? json : of === theme ? `{${common(path).join('.')}}` : all.get(path.join('.'))?.value ?? json }
    const own = (which: Theme | undefined) => tokens.filter(({ path }) => themeOf(path) === which).map(token => { const path = which ? common(token.path) : token.path; return [path.join('.'), { ...token, path, value: mapped(token.value, change) }] as const })
    return new Map([...own(undefined), ...own('light'), ...(theme === 'dark' ? own('dark') : [])])
  }
  return { day: seen('light'), night: seen('dark') }
}

// -- Names. --

/** What a name begins with in groups whose names say no more than how much, and the words that would say it twice. */
const STEMS: Readonly<Partial<Record<Group, readonly [string, RegExp]>>> = { rounded: ['radius', /^(?:rounded|radius|corners?)(?:[-.]|$)/], spacing: ['space', /^(?:spacing|space)(?:[-.]|$)/], shadows: ['shadow', /^(?:shadows?|elevation)(?:[-.]|$)/] }
function wordsOf({ token: { path: [group = '', ...rest] }, end }: Part): string[] {
  const [stem, twice] = (isGroup(group) ? STEMS[group] : undefined) ?? [], words = rest.filter(name => name !== 'DEFAULT')
  // The parts of one style stay together also where its name begins with a digit.
  const type = group === 'typography' && /^\d/.test(words[0] ?? '') ? ['type'] : []
  return stem && twice ? [stem, worded(words.join('.')).replace(twice, '')] : [...type, ...words, ...(end === undefined ? [] : [end])]
}
/** What has no name in the letters of a foundation goes by its look. */
const naming = (nameless: ReadonlySet<string>): Naming => (part, come) => (nameless.has(pathOf(part.token)) ? plainName(come.sort, come.light) : nameFrom(wordsOf(part), come))

// -- What does not come along. --

/** What is read elsewhere, and the version of the format itself. */
const HEAD: ReadonlySet<string> = new Set(['version', 'name', 'description', 'components', 'omitted'])
const SHORT = 80, FIRST = /^.*?[.。](?=\s|$)/s
const saysOf = (json: Json): string => (isList(json) ? json.map(saysOf).join(', ') : isBranch(json) ? Object.entries(json).map(([name, one]) => `${name}: ${saysOf(one)}`).join(', ') : String(json ?? ''))
function rest(tree: Branch, odd: readonly Odd[], source: string, { sections, entries }: Prose): Told[] {
  const components = under(tree, 'components'), omitted = under(tree, 'omitted')
  // An entry can stand under the title, or before it.
  const { read = [], other = [] } = Object.groupBy([...sections, ...entries.map(entry => entry.section)], section => (isLookedAt(section, entries) ? 'read' : 'other'))
  return [
    ...odd.map(({ line, outcome, why }) => tell(`line ${line}`, outcome, why)),
    ...tellAll(isBranch(components) ? Object.keys(components).map(part => `components.${part}`) : [], 'dropped', 'They say which part wears which value. That belongs into a style sheet, so it stays in the file.'),
    ...tellAll(omitted === undefined ? [] : [`omitted: ${cut(saysOf(omitted), SHORT)}`], 'dropped', 'Its author left these out on purpose.'),
    ...tellAll(Object.entries(tree).filter(([name]) => !isGroup(name) && !HEAD.has(name)).map(([name, json]) => `${name}: ${cut(saysOf(json), SHORT)}`), 'dropped', 'A foundation has no place for them.'),
    // The format writes them so. Rules of CSS begin with the same sign, and have no ending.
    ...tellAll([...source.matchAll(/`@([^`\s]*\.\w+(?:#[^`\s]*)?)`/g)].map(([, file = '']) => file), 'dropped', 'The file names these others, and none of them was read.'),
    ...tellAll(read, 'dropped', 'Of these sections the values came along that stand by themselves in a list or a table, and what is said of each. What their sentences say stands in the file, so read it before you draw.'),
    ...tellAll(other.map(section => section || 'before the first heading'), 'dropped', 'Nothing of these sections was read, since no word in their headings says that they decide colours, type, corners, spaces, shadows or motion. How parts look and what not to do stands there, so read them before you draw, and write a value that one of them decides into the foundation yourself.'),
  ]
}

const YAML_FIRST = /^---[ \t]*\n(?:([^]*?)\n)??---[ \t]*(?:\n|$)/
const isIn = (group: Group) => ({ path }: Token) => path[0] === group
/** The name of the design and the first sentence about it, else the title of the file. */
function headOf(tree: Branch, title: string | undefined): { readonly about: string | undefined; readonly isCut: boolean } {
  const all = wordsUnder(tree, 'description')?.trim(), first = FIRST.exec(all ?? '')?.[0] ?? all
  return { about: [wordsUnder(tree, 'name'), first].filter(Boolean).join(': ') || title, isCut: first !== all }
}

export async function fromDesignMd(source: string, name: string, browser: Browser): Promise<Lifted> {
  if (source.includes(OPENING)) return fromGuide(source, name)
  const stay: Stays[] = [], leave: Leave = (what, why) => { stay.push({ what, sort: undefined, why }) }
  const text = source.replace(/\r\n?/g, '\n'), [front = '', yaml] = YAML_FIRST.exec(text) ?? []
  const prose = proseOf(text.slice(front.length), front.split('\n').length), { title, blocks, entries } = prose
  const { tree, odd } = treeOf([...(yaml === undefined ? [] : [{ line: 2, text: yaml }]), ...blocks])

  const written = new Map<string, Token>()
  for (const token of groups.flatMap(group => tokensUnder(group, under(tree, group) ?? {}, leave))) {
    const key = pathOf(token)
    if (written.has(key)) leave(key, 'their names stand there twice, and the first one holds'); else written.set(key, token)
  }
  // What YAML says of a group is what its author decided. Lists and tables can say why.
  const wanted = new Set(groups.filter(group => ![...written.values()].some(isIn(group)))), { tokens, night: other, nameless, left } = stated(entries, text, wanted)
  for (const [what, why] of left) leave(what, why)
  const notes = saidOf(entries, written), known = [...written].map(([key, token]) => [key, { ...token, value: mapped(token.value, leading(written)), note: notes.get(key) }] as const)
  const all = new Map([...known, ...tokens.map(token => [pathOf(token), token] as const)])
  if (!all.size) return refuse(stay.length ? `none of its values can be a token, since ${[...new Set(stay.map(s => s.why))].join('; ')}` : NO_VALUES)

  const { day, night } = themed(all), after = night ?? (other.length ? day : undefined), of = (tokens: Known) => ({ all: tokens, strays: [], described: [] })
  const { about, isCut } = headOf(tree, title), { read, told, taken } = await fromTree({
    day: of(day), night: after && of(new Map([...after, ...other.map(token => [pathOf(token), token] as const)])), ours: undefined, about, renamed: RENAMED,
    nameOf: naming(nameless), ruled: part => (nameless.has(pathOf(part.token)) ? undefined : worded(wordsOf(part).join('.'))),
  }, name, browser), there = groups.filter(group => taken.some(isIn(group)))
  return {
    from: 'design.md', read, sheet: undefined,
    told: [
      ...tellAll(there.filter(group => wanted.has(group)), 'approximated', 'No YAML says them, so they were read from the lists and tables under their headings. Look them over.'),
      tell('names', 'approximated', `A foundation has no groups. Here ${there.map(group => RULES[group]).join('; ')}.`),
      ...told,
      ...tellAll(besides(entries, written, wanted), 'dropped', 'The words name these, and the YAML has no such value. What the YAML says holds.'),
      ...tellAll(isCut ? ['description'] : [], 'dropped', 'Its first sentence stands at the head of the foundation, and the rest in the file.'),
      ...leftOut(stay, 'dropped', 'They are not in the foundation', 'values'),
      ...rest(tree, odd, text, prose),
    ],
  }
}
