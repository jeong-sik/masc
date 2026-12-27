// Who wrote what came out otherwise: the sheet, or one of the parts. Every element
// is written in one text. That of a part is drawn at every place that asks for
// the part, with what is given to it there, and a part can ask for others and
// hand on to them what it was given itself. A mark names the places from the
// outside in, so the first text that is another one on that way says who it was.
import type { Built } from '../built.ts'
import type { Remembered } from '../remember.ts'
import { elementKey, PAGE, partKey } from './keys.ts'
import type { Laid, Paired, Thing } from './laid.ts'

/** Whose work it is, and who else it can have been. */
export interface Author { readonly by: string; readonly or: readonly string[] }

/** Each answers with keys: that of a part, the mark of an element of the sheet, or that of the page when it was typed anew. */
export interface Writer {
  /** Who drew what is new, or draws it no more. */
  brought(thing: Thing): string
  /** Who put it past these, or into something else. In the sheet the others can have been moved instead. */
  moved(thing: Thing, passed: readonly Thing[]): Author
  /** Who gave it to another place, or that place to another one. Nobody where one was only put around it, or taken from around it. */
  regave(thing: Thing): string | undefined
  /** Who asks for another part, or for one or none, with this element or with the place that it is given to. Another text says then how things lie in it. */
  relaid(thing: Thing): string | undefined
  /** Who asks for another part, or gives something else to a part. */
  gives(thing: Thing): string
  /** Who wrote what stands in one that was there and still is. In one of the sheet parts can write words without an element around them. */
  stands(thing: Thing): Author
}

type Side = 'was' | 'is'
const SIDES = ['is', 'was'] as const, ACROSS = { is: 'was', was: 'is' } as const

/** A place that asks for the same part in both texts, by its marks in them. */
interface Site extends Readonly<Record<Side, string>> {
  readonly part: string
  /** The text of the part is another one. */
  readonly changed: boolean
}

/** The place whose part writes an element of this mark, and its mark there. None for the sheet. */
const above = (mark: string): string | undefined => (mark.includes('/') ? mark.slice(0, mark.lastIndexOf('/')) : undefined)
const last = (mark: string): string => mark.slice(mark.lastIndexOf('/') + 1)
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
const first = <T, R>(all: Iterable<T>, ask: (one: T) => R | undefined): R | undefined => { for (const one of all) { const answer = ask(one); if (answer !== undefined) return answer } return undefined }
/** In the drawing itself, or as an outermost element of a part. */
const marksIn = ({ worn: { looks }, built }: Remembered): ReadonlySet<string> => new Set([...Object.keys(looks), ...Object.values(built.places).flatMap(p => p.draws)])

export function writerOf({ before, after, things, text: { holder } }: Laid, { to, typed }: Paired): Writer {
  const built: Readonly<Record<Side, Built>> = { was: before.built, is: after.built }, went = { was: to, is: new Map([...to].map(([b, a]) => [a, b])) }, seen = { was: marksIn(before), is: marksIn(after) }
  const placeAt = (mark: string | undefined, side: Side) => (mark === undefined ? undefined : built[side].places[mark])
  /** The other text has this place too, or the one that it is in, and nothing shows it there. That says nothing of its own part. */
  const isHidden = (mark: string | undefined, side: Side): boolean => {
    if (mark === undefined) return false
    const other = went[side].get(mark)
    return other === undefined ? isHidden(above(mark), side) : !placeAt(other, ACROSS[side]) && !seen[ACROSS[side]].has(other)
  }
  const tagsOn = (side: Side) => new Map(things.flatMap(t => { const one = t[side]; return one ? [[one.mark, one.tag] as const] : [] })), tags = { was: tagsOn('was'), is: tagsOn('is') }
  /** Both texts have it and both drawings show it, and one of them asks for a part with it that the other one does not ask for. */
  const isOther = (mark: string, side: Side): boolean => {
    const other = went[side].get(mark), [here, there] = [placeAt(mark, side), placeAt(other, ACROSS[side])]
    if (other === undefined || !(here ?? there) || isHidden(mark, side)) return false
    // One whose part is not there is drawn as it is written, and its tag is the name of that part.
    return (here?.part ?? tags[side].get(mark)) !== (there?.part ?? tags[ACROSS[side]].get(other))
  }
  const siteAt = (mark: string | undefined, side: Side): Site | undefined => {
    const other = went[side].get(mark ?? ''), here = placeAt(mark, side), there = placeAt(other, ACROSS[side]), part = (here ?? there)?.part
    // Elements of a page that was typed anew are taken for each other by what they show. These can be of two parts.
    if (mark === undefined || other === undefined || part === undefined || isOther(mark, side) || (typed && here?.part !== there?.part)) return undefined
    const [was, is] = side === 'was' ? [mark, other] : [other, mark]
    // Where only one of them is a place, the other drawing has the element itself, for want of its part, or has it hidden.
    return { was, is, part, changed: here && there ? !same(built.was.parts[part], built.is.parts[part]) : !isHidden(here ? mark : other, here ? side : ACROSS[side]) }
  }
  /** The key of an element of the sheet, or of the one in the sheet that has it drawn. Where parts stand by themselves, that is what the page writes there, or the use that stands for its kind. */
  const inSheet = (mark: string, side: Side): string => {
    const [outermost = ''] = mark.split('/'), now = side === 'is' ? outermost : to.get(outermost)
    if (typed) return PAGE
    return (side === 'is' ? after : before).spots?.[outermost]?.at ?? elementKey(now ?? `was ${outermost}`)
  }
  /** The key of the text that it is written in. */
  const textOf = (mark: string, side: Side): string => { const site = siteAt(above(mark), side); return site && (site.changed || !typed) ? partKey(site.part) : inSheet(mark, side) }
  /** Who asks for another part with it than the other text does. */
  const reasks = (mark: string | undefined, side: Side): string | undefined => (mark !== undefined && isOther(mark, side) ? textOf(mark, side) : undefined)
  /** Who wrote it, when the other text has it no more, or not yet. A place that is new, or asks for another part now, brings all that is in it. */
  const alone = (mark: string, side: Side): string | undefined => { const at = above(mark); return (at === undefined ? undefined : alone(at, side)) ?? (went[side].has(mark) || isHidden(at, side) ? undefined : reasks(at, side) ?? textOf(mark, side)) }

  /** The place that it is given to last, as parts hand on what they were given. */
  const givenTo = { was: new Map<string, string>(), is: new Map<string, string>() }
  for (const side of SIDES) for (const [at, { fills }] of Object.entries(built[side].places)) for (const marks of Object.values(fills)) for (const mark of marks ?? []) givenTo[side].set(mark, at)
  /** By the mark of an element, the places that stand in it, an outer one before those in it. */
  const standing = { was: new Map<string, string[]>(), is: new Map<string, string[]>() }
  for (const side of SIDES) for (const [at, { within = '' }] of Object.entries(built[side].places)) { const all = standing[side].get(within); if (all) all.push(at); else standing[side].set(within, [at]) }
  /** All places that it stands in, the outermost first. */
  const path = (mark: string, side: Side): readonly string[] => {
    const all: string[] = [], next = (at: string) => givenTo[side].get(at) ?? above(at)
    for (let at = next(mark); at !== undefined; at = next(at)) all.push(at)
    return all.reverse()
  }
  /** The innermost of these places whose part has another text now. */
  const changed = (all: readonly string[], side: Side): string | undefined => first(all.toReversed(), at => { const site = siteAt(at, side); return site?.changed ? partKey(site.part) : undefined })

  /** Who gives something for a slot on this side that shows what stands in it itself on the other. */
  const gave = (site: Site, side: Side, slot: string): string | undefined => {
    const marks = placeAt(site[side], side)?.fills[slot]
    if (!marks || placeAt(site[ACROSS[side]], ACROSS[side])?.fills[slot] !== null) return undefined
    const [mark] = marks
    // Words alone are of the place itself.
    return mark === undefined ? rewrote(site.is) : alone(mark, side) ?? handed(mark, side, site)
  }
  /** Who gives an element of both texts to this place on one side alone: the text that both stand in, or the one around, by handing it on. */
  const handed = (mark: string, side: Side, site: Site): string => (above(mark) === above(site[side]) ? undefined : rewrote(site.is)) ?? textOf(mark, side)
  /**
   * Who wrote an element of both texts otherwise, or gives something else that it
   * shows. That is asked for an element of the part of a place, or for what stands
   * beside them all, and also for a tag alone, without its words.
   */
  const otherwise = (site: Site, was: string, is: string, worded = true): string | undefined => {
    const [had, has] = [placeAt(site.was, 'was'), placeAt(site.is, 'is')], [old, now] = [built.was.parts[site.part]?.[was], built.is.parts[site.part]?.[is]]
    if (!had || !has || !old || !now || (worded ? old.said !== now.said : old.tag !== now.tag)) return partKey(site.part)
    for (const name of Object.keys(now.holes)) {
      if (had.given[name] !== has.given[name]) return rewrote(site.is, false)
      if (has.given[name] === undefined && old.holes[name] !== now.holes[name]) return partKey(site.part)
    }
    const slots = worded ? Object.entries(now.slots) : []
    if (slots.length && had.given[''] !== has.given['']) return rewrote(site.is)
    return first(slots, ([slot, says]) => (says ? gave(site, 'is', slot) ?? gave(site, 'was', slot) : undefined))
  }
  const rewrote = (is: string, worded = true): string | undefined => { const site = siteAt(above(is), 'is'); return site ? otherwise(site, last(went.is.get(is) ?? ''), last(is), worded) : inSheet(is, 'is') }

  /** Who asks for another part, or for none, where it stands in either drawing. A part shows what it is given where it likes, or not at all. */
  const remade = (mark: string, side: Side): string | undefined => first([...path(mark, side), mark], at => reasks(at, side)) ?? first(path(went[side].get(mark) ?? '', ACROSS[side]), at => reasks(at, ACROSS[side]))
  /** Who has it drawn on this side alone. `holders` are the marks of all that it stands in there, the nearest first. */
  const brings = (mark: string, side: Side, holders: readonly string[] = []): string => {
    const all = [...path(mark, side), mark], other = ACROSS[side]
    return alone(mark, side) ?? first(all, one => alone(one, side) ?? first(built[side].parts[placeAt(above(one), side)?.part ?? '']?.[last(one)]?.within ?? [], slot => {
      // A slot shows it while nothing is given for that.
      const site = siteAt(above(one), side)
      return site && gave(site, other, slot)
    })) ?? remade(mark, side) ?? first(all.entries(), ([i, at]) => {
      const site = siteAt(at, side), there = placeAt(site?.[other], other)?.fills
      return site && there && first(Object.entries(placeAt(at, side)?.fills ?? {}), ([slot, marks]) => {
        const one = all.slice(i + 1).find(m => marks?.includes(m))
        return one === undefined || there[slot]?.includes(went[side].get(one) ?? '') ? undefined : slot in there ? handed(one, side, site) : partKey(site.part)
      })
      // A slot was put around it, that is given something else. Or no slot of the part took it, and a plain element in the place of that part shows it.
    }) ?? changed(all, side) ?? first(holders, at => reasks(at, side)) ?? inSheet(mark, side)
  }

  /** All places that an element of both texts stands in. What was only put around it can be what is given to one of them. */
  const placesOf = (t: Thing, side: Side): readonly string[] => {
    const all: string[] = []
    for (let o: Thing | undefined = t; o && (o === t || !o.was || !o.is); o = holder(o, side)) all.unshift(...path(o[side]!.mark, side))
    return [...new Set(all)]
  }
  /** Who put it into another place, or its place into another one. The text that asks for that says so. */
  const turned = (is: string, old: readonly string[], now: readonly string[]): string | undefined => {
    const before = old.map(at => to.get(at))
    let i = 0
    while (i < now.length && i < before.length && before[i] === now[i]) i++
    return i === now.length && i === before.length ? undefined : reasks(now[i], 'is') ?? reasks(old[i], 'was') ?? reasks(now[i - 1], 'is') ?? changed(now.slice(0, i), 'is') ?? inSheet(now.slice(i).find(at => before.includes(at)) ?? is, 'is')
  }
  /** Of these places those that both drawings have, by their marks after the change. */
  const kept = (all: readonly string[], side: Side): string[] => all.flatMap(at => { const other = went[side].get(at); return other !== undefined && placeAt(other, ACROSS[side]) ? [side === 'is' ? at : other] : [] })
  /** Who says in which order two of them stand: a part, or the sheet with one of these two. */
  const ordered = (one: string, two: string) => {
    const [here, there] = [path(one, 'is'), path(two, 'is')]
    let i = 0
    while (i < here.length && here[i] === there[i]) i++
    const [mine, other] = [here[i] ?? one, there[i] ?? two]
    // One of them is what a place draws, and the other what is given to it.
    if (mine === other) return { mine, other, part: changed((here.length > there.length ? here : there).slice(i), 'is') }
    // What is given to one slot stands there in the order in which that was written.
    let at = here[i - 1]
    while (at !== undefined && Object.values(placeAt(at, 'is')?.fills ?? {}).some(marks => marks?.includes(mine) && marks.includes(other))) at = above(at)
    return { mine, other, part: at === undefined ? undefined : changed([at], 'is') }
  }

  /** The outermost elements of a place, or the element itself. */
  const drawn = (t: Thing, side: Side): readonly string[] => { const mark = t[side]!.mark; return placeAt(mark, side)?.draws ?? [mark] }
  /** Who writes other words in it without an element around them. The innermost place knows best. */
  const bare = (t: Thing): string[] => [...new Set(SIDES.flatMap(side => (standing[side].get(t[side]!.mark) ?? []).toReversed().flatMap(at => {
    const site = siteAt(at, side)
    return placeAt(at, side)?.bare === placeAt(site?.[ACROSS[side]], ACROSS[side])?.bare ? [] : (isHidden(at, side) ? brings(at, side) : site ? otherwise(site, '', '') : alone(at, side) ?? reasks(at, side)) ?? []
  })))]

  return {
    brought(t) {
      const side = t.is ? 'is' : 'was', { mark } = t[side]!, holders: string[] = []
      for (let h = holder(t, side); h; h = holder(h, side)) holders.push(h[side]!.mark)
      return alone(mark, side) ?? brings(drawn(t, side)[0] ?? mark, side, holders)
    },
    moved(t, passed) {
      // What went past others was given nowhere else, or went there together with all of them.
      const { mark: is } = t.is!, by = passed.length ? remade(is, 'is') : turned(is, placesOf(t, 'was'), placesOf(t, 'is'))
      if (by !== undefined) return { by, or: [] }
      const all = passed.map(o => ordered(is, o.is!.mark)), part = first(all, o => o.part)
      if (all[0]) return part === undefined ? { by: inSheet(all[0].mine, 'is'), or: typed ? [] : [...new Set(all.map(o => inSheet(o.other, 'is')))] } : { by: part, or: [] }
      // It stands in something else, or the place that it is given to does. When that is an element of a part, the part put it there.
      const around = path(is, 'is'), ofPart = SIDES.some(side => { const mark = holder(t, side)?.[side]?.mark; return mark !== undefined && (above(mark) ?? placeAt(mark, side)) !== undefined })
      return { by: (ofPart ? changed(around, 'is') : undefined) ?? inSheet(around[0] ?? is, 'is'), or: [] }
    },
    // The places of a page that was typed anew are only taken for each other by what they show.
    regave(t) { const [old, now] = [placesOf(t, 'was'), placesOf(t, 'is')]; return typed || same(kept(old, 'was'), kept(now, 'is')) ? undefined : turned(t.is!.mark, old, now) },
    relaid(t) { return first(SIDES, side => { const mark = t[side]?.mark; return mark === undefined ? undefined : reasks(mark, side) ?? reasks(givenTo[side].get(mark), side) }) },
    gives(t) {
      const { mark } = t.is!, [had, has] = [placeAt(t.was!.mark, 'was')?.given, placeAt(mark, 'is')?.given]
      return rewrote(mark, had?.[''] !== has?.['']) ?? inSheet(mark, 'is')
    },
    stands(t) {
      const { mark } = t.is!, [is, was] = [drawn(t, 'is'), drawn(t, 'was')]
      // Of the sheet nobody knows here what was written in it.
      if (is[0] === mark && above(mark) === undefined) return { by: inSheet(mark, 'is'), or: typed ? [] : bare(t) }
      const there = was.map(m => to.get(m)), stay = is.filter(m => there.includes(m))
      // One of several outermost elements of a part can be new or gone, or stand in another one now.
      const by = first(is.filter(m => !stay.includes(m)), m => { const old = went.is.get(m); return old !== undefined && seen.was.has(old) ? turned(m, path(old, 'was'), path(m, 'is')) : brings(m, 'is') })
        ?? first(was.filter(m => !stay.includes(to.get(m) ?? '')), m => { const now = to.get(m); return now !== undefined && seen.is.has(now) ? turned(now, path(m, 'was'), path(now, 'is')) : brings(m, 'was') })
        ?? first(stay, m => rewrote(m)) ?? bare(t)[0]
      return { by: by ?? changed(is.flatMap(m => path(m, 'is')), 'is') ?? textOf(is[0] ?? mark, 'is'), or: [] }
    },
  }
}
