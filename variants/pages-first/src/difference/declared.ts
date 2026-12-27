// What was changed in the names of the foundation and in the rules of the
// styles, told as findings.
import type { Rule } from '../eyes/rules.ts'
import type { Worn } from '../eyes/worn.ts'
import type { Named } from '../remember.ts'
import type { Causes, NameChange, RuleChange } from './causes.ts'
import type { Finding, Kind } from './finding.ts'
import { PAGE, partKey, STYLES } from './keys.ts'
import type { Thing } from './laid.ts'
import { between, compared, listed, piece, plain, px } from './say.ts'

const MOST = 60
const cut = (value = '') => (value.length > MOST ? `${piece(value, 0, MOST)}…` : value)
function short(was: string, is: string): string {
  const [before, after] = compared(was, is, MOST)
  return `${before} → ${after}`
}

interface Measure { readonly n: number; readonly unit: string }
/** A number and its unit, as `remember.ts` keeps it. */
function measured(value: string | undefined): Measure | undefined {
  const [, n, unit = ''] = /^(-?[\d.]+)([a-z%]*)$/.exec(value ?? '') ?? []
  return n === undefined ? undefined : { n: Number(n), unit }
}
const rounded = ({ n, unit }: Measure) => (unit === 'px' ? px(n) : String(Math.round(n * 1000) / 1000))

/** What a name comes to, and came to. */
function valued({ was, is }: NameChange): string {
  if (!is) return ''
  const before = measured(was?.is), after = measured(is.is)
  if (was?.is === is.is) return `${after ? `${rounded(after)}${after.unit}` : plain(is.is)} as before`
  if (before && after && before.unit === after.unit) return `${rounded(before)} → ${rounded(after)}${after.unit}`
  return was ? short(plain(was.is), plain(is.is)) : plain(is.is)
}

/** Its line says no more than what it comes to, but for the quotes around the name of a font. */
const valueOnly = ({ text, is }: Named) => text.replace(/["']/g, '') === is

/** What was done to its line, where that says more than the values do. */
function lined({ was, is }: NameChange): string | undefined {
  if (!was) return 'is new'
  if (!is) return `is gone, was ${plain(was.is)}`
  return was.text === is.text || (valueOnly(was) && valueOnly(is)) ? undefined : short(was.text, is.text)
}

/** More names than these that only followed are told in one line. */
const FEW = 2
/** As many of them are listed. */
const LISTED = 5
const few = (all: readonly string[], more: string): string => (all.length > LISTED + 1 ? `${all.slice(0, LISTED).join(', ')} and ${all.length - LISTED} more${more}` : listed(all))

/** `told` are the names that were written anew or came to something else in one of the frames. */
export function names({ names: all }: Causes, told: ReadonlySet<string>): Finding[] {
  const found: Finding[] = [], made: NameChange[] = []
  for (const change of all) {
    const { name, was, is, needs } = change, written = was?.text !== is?.text
    if (!told.has(name) || (!written && was?.is === is?.is)) continue
    if (!written && measured(was?.is) && measured(is?.is)) { made.push(change); continue }
    const always = lined(change)
    found.push({ key: name, kind: written ? 'name' : 'made', who: name, root: written || !needs.length, hangs: needs, what: { text: valued(change), ...(always ? { always } : {}) } })
  }
  if (made.length <= FEW) return [...found, ...made.map((m): Finding => ({ key: m.name, kind: 'made', who: m.name, hangs: m.needs, what: { text: valued(m) } }))]

  // Names that are made of others grow with them, most of them by as much.
  const grown = made.map(({ was, is }) => { const before = measured(was?.is)?.n; return before ? Math.round(((measured(is?.is)?.n ?? 0) / before - 1) * 100) : 0 })
  const much = between(grown, '%'), text = grown.every(g => g > 0) ? `${much} larger` : grown.every(g => g < 0) ? `${much} smaller` : `other by ${much}`
  // The first one speaks for all of them.
  return [...found, ...made.map(({ name, needs }, i): Finding => (i ? { key: name, kind: 'made', untold: true, hangs: needs, what: { text: '' } }
    : { key: name, kind: 'made', who: `${few(made.map(m => m.name), ' names')}, made of it,`, hangs: made.flatMap(m => m.needs), speaks: made.slice(1).map(m => m.name), what: { text } }))]
}

const DRESS: readonly Kind[] = ['letters', 'colour', 'look']
/** Letters and colours that are other only because a name is. Its line says from what to what, and tells where that shows. */
export function worn(findings: readonly Finding[]): readonly Finding[] {
  const named = new Map(findings.map(({ key, kind }) => [key, kind === 'name' || kind === 'made']))
  return findings.map(f => {
    const shows = DRESS.includes(f.kind) ? [...f.hangs].filter(key => named.has(key)) : []
    return shows.length && shows.every(key => named.get(key)) ? { ...f, untold: true, shows } : f
  })
}

const asOne = ({ of, when, selector, sets }: Rule) => JSON.stringify([of, when, selector, sets])
/** The rules that match something, so that they are known on a page where they do not. */
export const matching = ({ rules }: Pick<Worn, 'rules'>): string[] => rules.filter(({ idle }) => idle !== 'ever').map(asOne)

const IDLE = 'that changes nothing in the picture'
/** Why nobody sees anything of a rule. One for all pages has not to match something on each. */
function unseen(rule: Rule, isIdle: boolean, met: ReadonlySet<string>): string {
  if (!rule.on) return 'it does not hold'
  if (rule.idle === 'now') return 'it waits for another state, such as hover'
  if (rule.idle === 'ever') return met.has(asOne(rule)) ? '' : 'it matches nothing'
  return isIdle ? IDLE : ''
}

function declared({ kind, sets, selected }: RuleChange): string {
  const said = ({ property, was, is }: RuleChange['sets'][number]) => `${property} ${cut(is ?? was)}`
  const fresh = sets.filter(s => s.was === undefined).map(said), gone = sets.filter(s => s.is === undefined).map(said)
  if (kind !== 'changed') return [...fresh, ...gone].join('; ')
  const other = sets.flatMap(({ property, was, is }) => (was === undefined || is === undefined ? [] : [`${property} ${short(was, is)}`]))
  return [
    ...(selected === undefined ? [] : [`its selector was ${selected}`]), ...other,
    ...(fresh.length ? [`with ${listed(fresh)}`] : []), ...(gone.length ? [`without ${listed(gone)}`] : []),
  ].join('; ')
}

const BEGINS: Readonly<Record<RuleChange['kind'], string>> = { changed: 'the rule', moved: 'the rule', new: 'a new rule', gone: 'gone is the rule' }

/**
 * `typed` when the sheet was typed anew, and its parts may have come with it.
 * Then no rule is told on its own. `isAsBefore` says of an element that the
 * pictures show it as it was. Where they do not, and nothing that is told hangs
 * on a rule either, nobody knows what came of it, and nothing is said of that.
 */
export function rules({ rules: all, shown, wearers }: Causes, typed: boolean, met: ReadonlySet<string>, isAsBefore: (thing: Thing) => boolean): Finding[] {
  const isIdle = (change: RuleChange) => !typed && !shown.has(change.rule) && wearers(change).every(isAsBefore)
  const named = ({ when, selector }: Rule) => `${when ? `${when} ` : ''}${selector}`
  const told = (of: string, who: string, always: string, text: string): Finding => {
    const sheet = of === 'sheet'
    return {
      key: sheet ? (typed ? PAGE : STYLES) : partKey(of), kind: 'rule', root: true, untold: typed, hangs: typed ? [PAGE] : [],
      who: `${who}${sheet ? '' : ` of ${of}`}:`, what: { always, text },
    }
  }
  const written = all.filter(c => c.kind !== 'moved'), moved = Map.groupBy(all.filter(c => c.kind === 'moved'), c => c.rule.of)
  return [
    ...written.map(c => told(c.rule.of, `${BEGINS[c.kind]} ${named(c.rule)}`, declared(c), unseen(c.rule, isIdle(c), met))),
    // Whoever writes the styles anew can put many of them elsewhere.
    ...[...moved].map(([of, some]) => {
      const one = some.length === 1, names = few(some.map(c => named(c.rule)), '')
      return told(of, `the rule${one ? '' : 's'} ${names}`, `stand${one ? 's' : ''} before or after others now`, some.every(isIdle) ? IDLE : '')
    }),
  ]
}
