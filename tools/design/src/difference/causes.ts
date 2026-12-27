// What was changed in the words of a draft, as far as its drawings carry them:
// the names of the foundation and the rules of the styles, and which of them a
// property of an element hangs on.
import { cssName } from '../css.ts'
import type { Rule } from '../eyes/rules.ts'
import { NUMBERS } from '../pages.ts'
import type { Named, Remembered } from '../remember.ts'
import { PAGE, partKey, STYLES } from './keys.ts'
import type { Laid, One, Thing } from './laid.ts'
import { moved } from './order.ts'
import type { Wrote } from './wrote.ts'

export interface NameChange {
  readonly name: string
  readonly was: Named | undefined
  readonly is: Named | undefined
  /** Names that it is made of and whose value changed too. */
  readonly needs: readonly string[]
}
export interface RuleChange {
  /** The rule as it is now, or as it was when it is gone. */
  readonly rule: Rule
  /** One that was moved is as it was, and stands before or after others now. */
  readonly kind: 'new' | 'gone' | 'changed' | 'moved'
  /** The selector that it had, when it has another one now. */
  readonly selected?: string
  readonly sets: readonly { readonly property: string; readonly was: string | undefined; readonly is: string | undefined }[]
}

/** The properties that are asked for. An answer is kept by the function itself, so the same question comes with the same one. */
export type Such = (property: string) => boolean
export interface Causes {
  /** All names, also those that are as they were. */
  readonly names: readonly NameChange[]
  /** Those of them that are colours or shadows. Another one moves and stretches nothing. */
  readonly still: ReadonlySet<string>
  readonly rules: readonly RuleChange[]
  /** Those of them that something in the drawing hangs on. It fills while causes are asked for. */
  readonly shown: ReadonlySet<Rule>
  /** All that a changed rule applies to, or applied to. */
  wearers(change: RuleChange): readonly Thing[]
  /** What was changed of the declarations on an element that are such ones: names, `<style>`, parts, elements by their marks, and what their values are measured by. */
  of(thing: Thing, such: Such): ReadonlySet<string>
  /** The same for what an element has from what holds it: of the nearest where something was changed. */
  handed(thing: Thing, such: Such): ReadonlySet<string>
}

/** The rules that reach an element in this frame. */
export const applied = (one: One | undefined, all: readonly Rule[]): Rule[] => (one?.dress.rules ?? []).flatMap(i => { const r = all[i]; return r?.on ? [r] : [] })

/** The rules that are in both, as they were and as they are. One that only got another selector is still that rule. */
function sameRules(before: readonly Rule[], after: readonly Rule[]): Map<Rule, Rule> {
  const now = new Map<Rule, Rule>(), taken = new Set<Rule>()
  const said = (r: Rule) => JSON.stringify(r.sets), place = (r: Rule) => `${r.of}|${r.when}|${r.selector}`
  for (const key of [(r: Rule) => place(r) + said(r), place, (r: Rule) => `${r.of}|${r.when}|${said(r)}`]) {
    const open = Map.groupBy(after.filter(r => !taken.has(r)), key)
    for (const b of before) {
      const a = now.has(b) ? undefined : open.get(key(b))?.shift()
      if (!a) continue
      now.set(b, a)
      taken.add(a)
    }
  }
  return now
}

const differing = (one: Readonly<Record<string, string>>, other: Readonly<Record<string, string>>): RuleChange['sets'] =>
  [...new Set([...Object.keys(one), ...Object.keys(other)])].flatMap(property => (one[property] === other[property] ? [] : [{ property, was: one[property], is: other[property] }]))

/** The declarations of a style attribute, as far as one ends where a semicolon stands. */
function inline(one: One | undefined): Record<string, string> {
  const sets: Record<string, string> = {}
  for (const declared of (one?.look.attributes['style'] ?? '').split(';')) {
    const colon = declared.indexOf(':')
    if (colon > 0) sets[declared.slice(0, colon).trim()] = declared.slice(colon + 1).trim()
  }
  return sets
}

const SIDES = ['top', 'right', 'bottom', 'left']
/** What stands for several is taken apart, so that each side can be asked for alone. */
function apart(property: string, value: string): readonly (readonly [property: string, value: string])[] {
  if (!/^(padding|margin|inset|gap)$/.test(property)) return [[property, value]]
  const [a = '', b = a, c = a, d = b] = value.match(/(?:[^\s(]|\((?:[^()]|\([^()]*\))*\))+/g) ?? []
  if (property === 'gap') return [['row-gap', a], ['column-gap', b]]
  return [a, b, c, d].map((v, i) => [property === 'inset' ? SIDES[i]! : `${property}-${SIDES[i]!}`, v])
}
export const whole = (sets: Readonly<Record<string, string>>): Record<string, string> => Object.fromEntries(Object.entries(sets).flatMap(([p, v]) => apart(p, v)))
/** Whether one of two properties sets the other, too, as `font` does with `font-size`. */
const meet = (one: string, other: string) => one === other || one.startsWith(`${other}-`) || other.startsWith(`${one}-`)

const custom = (property: string) => property.startsWith('--')
/** Custom properties and animations that a value names. */
const named = (value: string) => value.match(/--[\w\u0080-\uffff-]+/g) ?? []
const FRAMES = '@keyframes ', BY_CONTAINER = /@container/, IN_CONTAINER = /\d(cqw|cqh|cqi|cqb|cqmin|cqmax)\b/
/** Declarations that decide how much room there is in an element of some size. */
const inner: Such = property => /^(padding|border|container|zoom)/.test(property)

/** A page is drawn at rest, so nothing in its drawing comes of a time or of a curve. */
const timed = ({ kind, is }: Named) => kind === 'curve' || (kind === 'number' && is.endsWith('ms'))
const painted = ({ kind }: Named) => kind === 'colour' || kind === 'shadow'

/** What a changed custom property or animation leads back to: the keys of what was written, and the rules among it. */
interface Root { readonly keys: ReadonlySet<string>; readonly rules: ReadonlySet<Rule> }

/** What a page is told of its place among the others. */
const numbered = ({ frame: { page = '' }, among }: Remembered) => ({ [NUMBERS.number]: `${among.indexOf(page)}`, [NUMBERS.count]: `${among.length}` })

/** `typed` when the sheet was typed anew: then its rules are the page's. `turned` are the keys of what was done to its pages, which gives others another number. */
export function causesOf({ before, after, things, page, text: { holder } }: Laid, typed: boolean, { key: own, around, moving }: Wrote, turned: readonly string[]): Causes {
  const known = Object.keys({ ...after.names, ...before.names }), names = known.filter(name => before.names[name]?.is !== after.names[name]?.is)
  /** The names whose value is such a one, before and after. */
  const only = (such: (name: Named) => boolean): ReadonlySet<string> => new Set(known.filter(name => [before.names[name], after.names[name]].every(n => !n || such(n))))
  const times = only(timed)

  const old = before.worn.rules, now = after.worn.rules, both = sameRules(old, now), then = new Map([...both].map(([b, a]) => [a, b]))
  // Of two rules that set the same the last one counts.
  const kept = now.filter(r => then.has(r)), passed = new Set([...moved(kept.map(r => old.indexOf(then.get(r)!)), kept.map(() => 1))].flatMap(i => [kept[i]!, then.get(kept[i]!)!]))
  const rules: RuleChange[] = [
    ...now.flatMap((rule): RuleChange[] => {
      const was = then.get(rule), sets = differing(was?.sets ?? {}, rule.sets)
      if (!was) return [{ rule, kind: 'new', sets }]
      if (was.selector !== rule.selector) return [{ rule, kind: 'changed', sets, selected: was.selector }]
      return sets.length ? [{ rule, kind: 'changed', sets }] : passed.has(rule) ? [{ rule, kind: 'moved', sets }] : []
    }),
    ...old.filter(r => !both.has(r)).map((rule): RuleChange => ({ rule, kind: 'gone', sets: differing(rule.sets, {}) })),
  ].filter(r => r.rule.of !== 'foundation')
  const homeOf = ({ of }: Rule) => (of !== 'sheet' ? partKey(of) : typed ? PAGE : STYLES)
  const changes = new Map(rules.map(r => [r.rule, r]))
  for (const [b, a] of both) { const change = changes.get(a); if (change) changes.set(b, change) }

  // The names of the foundation arrive as custom properties. One that is made
  // of a changed one is changed itself, and hangs on the same.
  const roots = new Map<string, Root>(names.filter(n => !times.has(n)).map(n => [cssName(n), { keys: new Set([n]), rules: new Set() }]))
  for (const { property } of differing(numbered(before), numbered(after))) roots.set(property, { keys: new Set(turned), rules: new Set() })
  /** Whether that told something new. */
  const add = (name: string, more: readonly Root[]): boolean => {
    const root = roots.get(name), all = root ? [root, ...more] : more
    const keys = new Set(all.flatMap(r => [...r.keys])), by = new Set(all.flatMap(r => [...r.rules]))
    if (keys.size === (root?.keys.size ?? 0) && by.size === (root?.rules.size ?? 0)) return false
    roots.set(name, { keys, rules: by })
    return true
  }
  const uses = (value: string): Root[] => named(value).flatMap(p => roots.get(p) ?? [])
  const written = [...things, ...page], played = (r: Rule) => r.selector.startsWith(FRAMES)
  for (const { rule, kind, sets } of rules) {
    const root: Root = { keys: new Set([homeOf(rule)]), rules: new Set([rule]) }
    if (played(rule)) { if (kind !== 'moved') add(rule.selector, [root]) }
    else for (const { property } of sets) if (custom(property)) add(property, [root])
  }
  for (const t of written) {
    const key = own(t)
    if (key === undefined || !t.was || !t.is) continue
    for (const { property } of differing(inline(t.was), inline(t.is))) if (custom(property)) add(property, [{ keys: new Set([key]), rules: new Set() }])
  }
  const every = [...old, ...now].filter(r => r.of !== 'foundation')
  const declared = [...every.filter(r => !played(r)).map(r => r.sets), ...written.flatMap(t => [inline(t.was), inline(t.is)])]
  const made = [
    ...declared.flatMap(sets => Object.entries(sets).filter(([p]) => custom(p))),
    ...every.filter(played).map(r => [r.selector, Object.values(r.sets).join(';')] as const),
  ]
  for (let more = true; more;) more = made.map(([name, value]) => add(name, uses(value))).some(Boolean)
  const plays = [...roots.keys()].filter(name => name.startsWith(FRAMES))

  const taken = new Map<RuleChange, ReadonlySet<string>>()
  /** The properties that a changed rule sets otherwise, side by side. */
  const sides = (change: RuleChange): ReadonlySet<string> => {
    const sets = (which: 'was' | 'is') => whole(Object.fromEntries(change.sets.flatMap(s => (s[which] === undefined ? [] : [[s.property, s[which]]]))))
    const known = taken.get(change) ?? new Set(differing(sets('was'), sets('is')).map(s => s.property))
    taken.set(change, known)
    return known
  }

  /** What holds it, and the page what nothing else does. In one of the drawings, when that is asked for. */
  const over = (thing: Thing, side?: 'was' | 'is'): Thing | undefined => {
    const at = page.indexOf(thing)
    return at < 0 ? holder(thing, side) ?? page.at(-1) : page[at - 1]
  }
  /** All that hold it, the nearest first and the page last. */
  const above = (thing: Thing): Thing[] => {
    const all: Thing[] = []
    for (let h = over(thing); h; h = over(h)) all.push(h)
    return all
  }

  // The names of the foundation stand on the page, and are the same everywhere
  // unless the styles set them again. An element has a custom property from the
  // nearest that sets it. So it is another one also where nobody wrote a value
  // otherwise: something else sets it now, or holds the element.
  const local = new Set(made.map(([name]) => name)), setting = new Map<One, ReadonlySet<string>>(), saying = new Map<string, Such>()
  const setsOf = (one: One, all: readonly Rule[]): ReadonlySet<string> => {
    const known = setting.get(one) ?? new Set([...one.dress.rules.flatMap(i => { const r = all[i]; return r?.on ? Object.keys(r.sets) : [] }), ...Object.keys(inline(one))].filter(custom))
    setting.set(one, known)
    return known
  }
  const givers = { was: new Map<string, Map<Thing, Thing | undefined>>(), is: new Map<string, Map<Thing, Thing | undefined>>() }
  /** From whom an element has a custom property: from itself, or from one that holds it. */
  const giver = (thing: Thing, side: 'was' | 'is', name: string): Thing | undefined => {
    const known = givers[side].get(name) ?? new Map<Thing, Thing | undefined>(), way: Thing[] = []
    givers[side].set(name, known)
    let at: Thing | undefined = thing
    for (; at && !known.has(at); at = over(at, side)) {
      const one = at[side]
      if (one && setsOf(one, side === 'was' ? old : now).has(name)) { known.set(at, at); break }
      way.push(at)
    }
    const found = at && known.get(at)
    for (const t of way) known.set(t, found)
    return found
  }
  const handing = new Map<string, Map<Thing, ReadonlySet<string>>>()
  /** What it comes of that a custom property of an element is another one. */
  const given = (thing: Thing, name: string): ReadonlySet<string> => {
    const answers = handing.get(name) ?? new Map<Thing, ReadonlySet<string>>(), known = answers.get(thing)
    if (known) return known
    handing.set(name, answers)
    const such = saying.get(name) ?? (property => property === name), [was, is] = [giver(thing, 'was', name), giver(thing, 'is', name)]
    saying.set(name, such)
    const found = new Set([was, is].flatMap(t => (t ? [...of(t, such)] : [])))
    if (was !== is) for (const [end, side] of [[was, 'was'], [is, 'is']] as const) {
      // Who holds whom is another matter only where something is new, gone or put into something else.
      for (let t = end && thing; t; t = t === end ? undefined : over(t, side)) {
        const key = !t.was || !t.is || (moving(t) && over(t, 'was') !== over(t, 'is')) ? own(t) : undefined
        if (key !== undefined) found.add(key)
      }
    }
    answers.set(thing, found)
    return found
  }

  const shown = new Set<Rule>()
  const search = (thing: Thing, such: Such): Set<string> => {
    const { was, is } = thing, found = new Set<string>()
    /** An animation can hold any property, and `all` sets each of them. */
    const counts: Such = property => /^(all$|animation)/.test(property) || such(property)
    const take = (all: readonly Root[]) => {
      for (const { keys, rules: by } of all) {
        for (const k of keys) found.add(k)
        for (const r of by) shown.add(r)
      }
    }
    // Something of it is read from the markup, or by the room in one of those that hold it.
    let turned = false, anywhere = false, measured = false
    const value = (property: string, text: string) => {
      take(uses(text))
      for (const name of named(text)) if (local.has(name)) for (const k of given(thing, name)) found.add(k)
      if (property.startsWith('animation')) take(plays.filter(p => text.split(/[\s,]+/).includes(p.slice(FRAMES.length))).flatMap(p => roots.get(p) ?? []))
      measured ||= IN_CONTAINER.test(text)
      turned ||= /\battr\(/.test(text)
    }

    const had = applied(was, old), has = applied(is, now)
    for (const r of [...had, ...has]) {
      const change = changes.get(r), other = change && sides(change), pair = both.get(r) ?? then.get(r)
      // The rule is in both styles, and applies to this element on one side only.
      const alone = !!was && !!is && !!pair && !had.includes(pair) && !has.includes(pair), reselected = pair?.selector !== r.selector
      for (const [property, text] of Object.entries(whole(r.sets))) {
        if (!counts(property)) continue
        value(property, text)
        measured ||= BY_CONTAINER.test(r.when)
        const beaten = passed.has(r) && [...had, ...has].some(o => o !== r && o !== pair && Object.keys(whole(o.sets)).some(p => meet(p, property)))
        if (change && (other?.has(property) || (alone && reselected) || beaten)) take([{ keys: new Set([homeOf(r)]), rules: new Set([change.rule]) }])
        else if (alone) { turned = true; anywhere ||= r.selector.includes(':has(') }
      }
    }

    const key = own(thing), wore = whole(inline(was)), wears = whole(inline(is))
    if (key !== undefined && was && is && differing(wore, wears).some(s => counts(s.property))) found.add(key)
    for (const [property, text] of [...Object.entries(wore), ...Object.entries(wears)]) if (counts(property)) value(property, text)
    if (turned) for (const k of around(thing, anywhere)) found.add(k)
    // Strokes without a mark name their colours themselves.
    if (such('fill')) value('fill', [...(was?.look.uses ?? []), ...(is?.look.uses ?? [])].join(' '))
    if (measured) for (const h of above(thing)) for (const k of [`${h.mark} w`, `${h.mark} h`, ...of(h, inner)]) found.add(k)
    return found
  }
  const asked = new Map<Such, Map<Thing, ReadonlySet<string>>>()
  /** Many elements ask for what holds them all. */
  const of = (thing: Thing, such: Such): ReadonlySet<string> => {
    const answers = asked.get(such) ?? new Map<Thing, ReadonlySet<string>>(), known = answers.get(thing)
    if (known) return known
    asked.set(such, answers)
    // A custom property that is made of itself has no value, and asks for itself here.
    answers.set(thing, new Set())
    const found = search(thing, such)
    answers.set(thing, found)
    return found
  }
  return {
    names: known.map(name => ({ name, was: before.names[name], is: after.names[name], needs: (after.names[name]?.needs ?? []).filter(n => names.includes(n)) })),
    still: only(painted), rules, shown, of,
    wearers: change => written.filter(({ was, is }) => [...applied(was, old), ...applied(is, now)].some(r => changes.get(r) === change)),
    handed(thing, such) {
      for (const t of [thing, ...above(thing)]) {
        const found = of(t, such)
        if (found.size) return found
      }
      return new Set()
    },
  }
}
