// Edges that stood in one line and do not any more. Nobody asks for that, so
// each hangs only on what was done to the two elements themselves, as far as
// they lie elsewhere now: they were moved or written otherwise, or a name that
// they use has another value. What pushed them is left out: nearly every push
// begins at an edit, and then its author would read the broken line as a part of
// what they wanted. So are the rules of the styles and the parts, since one of
// them reaches many places. Only one that kept the line itself counts, and one
// that goes by a class which this element was given. And where one element of
// the sheet asks for another part now, what is given to that lies as the other
// part has it, and no longer as in the places that ask for the first one still.
import { aligned } from './aligned.ts'
import { end, movable, start, X } from './axes.ts'
import { beyond } from './beyond.ts'
import type { Causes } from './causes.ts'
import { dubbed } from './classes.ts'
import { ALIGNED, type Along, bounded, type Broken, type Chains, chains, edgesOf, type Kept, kept, SEEN, type Side } from './edges.ts'
import type { Finding } from './finding.ts'
import { elementKey } from './keys.ts'
import type { Laid, Thing } from './laid.ts'
import { called, px } from './say.ts'
import type { Wrote } from './wrote.ts'

/** In the order in which they are told, when two elements lost more than one. */
const SIDES: Readonly<Record<Along, readonly Side[]>> = { x: ['left', 'right', 'centre'], y: ['top', 'baseline', 'bottom', 'middle'] }
/** Two that grow around the same middle still belong together. */
const AROUND: Readonly<Partial<Record<Side, Side>>> = { left: 'centre', right: 'centre', top: 'middle', bottom: 'middle' }
const SAID: Readonly<Record<Side, readonly [edge: string, on: string, back: string]>> = {
  left: ['the left edge', 'to the right of it', 'to the left of it'],
  right: ['the right edge', 'beyond it', 'short of it'],
  centre: ['the centre', 'to the right of it', 'to the left of it'],
  top: ['the top', 'lower', 'higher'],
  bottom: ['the bottom', 'lower', 'higher'],
  middle: ['the middle', 'lower', 'higher'],
  baseline: ['the words', 'lower', 'higher'],
}
const axisOf = (side: Side): Along => (SIDES.x.includes(side) ? 'x' : 'y')

/** Whether two edges were in line because somebody wanted it. In a long page many are by chance. */
function intent(laid: Laid, along: Along, all: readonly Kept[], { apart }: Chains): (side: Side, a: Kept, b: Kept) => boolean {
  // Where the first thing that is seen in an element ends, and where the last one begins.
  const ends = new Map<Thing, number>(), begins = new Map<Thing, number>(), seen = new Map(all.map(k => [k.thing, k.was])), { holder, inside } = laid.boxes
  // An element stands in the list before what it holds, so what it holds comes first here.
  for (const t of laid.things.toReversed()) {
    const own = seen.get(t), above = holder(t)
    const end = Math.min(own?.end ?? Infinity, ends.get(t) ?? Infinity), begin = Math.max(own?.begin ?? -Infinity, begins.get(t) ?? -Infinity)
    ends.set(t, end)
    begins.set(t, begin)
    if (!above) continue
    ends.set(above, Math.min(end, ends.get(above) ?? Infinity))
    begins.set(above, Math.max(begin, begins.get(above) ?? -Infinity))
  }
  const first = ({ was }: Kept, block: Thing) => ends.get(block)! > was.begin + ALIGNED, last = ({ was }: Kept, block: Thing) => begins.get(block)! < was.end - ALIGNED
  const outer = (side: Side, k: Kept, block: Thing): boolean => {
    switch (side) {
      case 'left': case 'top': case 'baseline': return first(k, block)
      case 'right': case 'bottom': return last(k, block)
      case 'centre': case 'middle': return first(k, block) && last(k, block)
    }
  }
  const nth = (t: Thing) => inside(holder(t)).indexOf(t), tag = (t: Thing) => (t.is ?? t.was)!.tag
  return (side, a, b) => {
    const [mine, other] = apart(a.thing, b.thing)
    // One holds the other.
    if (!mine.length || !other.length) return false
    // They stand beside each other, or in the same place of two alike.
    if (mine.length === other.length && (along === 'x' ? tag(a.thing) === tag(b.thing) : mine.slice(0, -1).every((t, i) => nth(t) === nth(other[i]!)))) return true
    // Or each of them begins or ends what it stands in.
    return outer(side, a, mine.at(-1)!) && outer(side, b, other.at(-1)!)
  }
}

function broken(laid: Laid, along: Along, chain: Chains): Broken[] {
  const all = kept(laid.things, along), meant = intent(laid, along, all, chain), found = new Map<string, { readonly one: Broken; readonly deep: number }>()
  SIDES[along].forEach((side, rank) => {
    const at = (k: Kept, when: 'was' | 'is', which = side) => k[when].sides[which] ?? NaN, is = (k: Kept) => at(k, 'is'), around = AROUND[side]
    const still = (a: Kept, b: Kept) => !!around && (['was', 'is'] as const).every(when => Math.abs(at(a, when, around) - at(b, when, around)) <= ALIGNED)
    const sided = all.filter(k => !Number.isNaN(at(k, 'was')) && !Number.isNaN(is(k))).sort((a, b) => at(a, 'was') - at(b, 'was'))
    for (let i = 0; i < sided.length;) {
      const start = at(sided[i]!, 'was'), groups: Kept[][] = []
      let end = i + 1
      while (end < sided.length && at(sided[end]!, 'was') - start <= ALIGNED) end++
      // Those that are still in line with each other moved as one. Most stay.
      for (const k of sided.slice(i, end).sort((a, b) => is(a) - is(b))) {
        const last = groups.at(-1)
        if (last && is(k) - is(last[0]!) <= ALIGNED) last.push(k); else groups.push([k])
      }
      i = end
      groups.sort((a, b) => b.length - a.length || Math.abs(is(a[0]!) - start) - Math.abs(is(b[0]!) - start))
      groups.slice(1).forEach((movers, n) => {
        // Of those that lie one above the other, or side by side, the two that are nearest.
        let best: { readonly a: Kept; readonly b: Kept; readonly gap: number } | undefined
        for (const a of movers) for (const b of groups.slice(0, n + 1).flat()) {
          const gap = Math.max(b.was.from - a.was.to, a.was.from - b.was.to)
          if (gap >= -ALIGNED && Math.abs(is(a) - is(b)) >= SEEN && (!best || gap < best.gap) && !still(a, b) && meant(side, a, b)) best = { a, b, gap }
        }
        if (!best) return
        const { a, b } = best, [mine, other] = chain.apart(a.thing, b.thing), blocks = [mine, other].map(c => c.at(-1)!.mark).sort().join(' ')
        const deep = (mine.length + other.length) * SIDES[along].length + rank, known = found.get(blocks)
        if (!known || deep < known.deep) found.set(blocks, { one: { side, a: a.thing, b: b.thing, both: Math.abs(is(b) - at(b, 'was')) > ALIGNED, far: is(a) - is(b), more: movers.length - 1 }, deep })
      })
    }
  })
  return [...found.values()].map(f => f.one)
}

export function lost(laid: Laid, causes: Causes, wrote: Wrote): Finding[] {
  const chain = chains(laid), order = new Map(laid.things.map((t, i) => [t, i])), out = beyond(laid, chain), told: Broken[] = []
  // What stands in an element that left goes with it, and is as far from the others.
  for (const one of [...broken(laid, 'x', chain), ...broken(laid, 'y', chain)].sort((p, q) => chain.of(p.a).length - chain.of(q.a).length)) {
    const known = told.some(o => axisOf(o.side) === axisOf(one.side) && Math.abs(o.far - one.far) <= ALIGNED && chain.of(one.a).includes(o.a))
    if (!known && !(one.side === 'right' && out.some(o => o.a === one.a))) told.push(one)
  }

  const names = new Set(causes.names.flatMap(({ name }) => (causes.still.has(name) ? [] : [name])))
  /** What was done to an element itself that can have moved its edges. */
  const itself = (t: Thing, along: Along): string[] => [
    ...[...causes.of(t, movable[along]), wrote.room(t) ?? ''].filter(key => key === elementKey(t.mark) || names.has(key)), ...(dubbed(laid, t, movable[along]) ? [elementKey(t.mark)] : []),
  ]
  /** An element, and all in its words that stand at that edge of them. Whatever is done to one of these moves the edge. */
  const edging = (t: Thing, side: Side): readonly Thing[] => {
    if (side !== 'left' && side !== 'right') return [t]
    const all = [t]
    for (const o of all) all.push(...laid.boxes.inside(o).filter(c => (c.is ?? c.was)!.dress.style['display']?.startsWith('inline')))
    return all.filter(o => o === t || (['was', 'is'] as const).some(when => {
      const one = t[when], at = one && !bounded(one) ? edgesOf(one, 'x')?.sides[side] : undefined
      return at !== undefined && Math.abs((side === 'left' ? start : end)(o, when, X) - at) <= ALIGNED
    }))
  }

  /** Who asks for another part that lays out one of the two, or what that stands in. One further out holds both, and moves them as one. */
  const relaid = ({ a, b, both }: Broken): string[] => { const [mine, other] = chain.apart(a, b); return [...mine, ...(both ? other : [])].flatMap(t => wrote.relaid(t) ?? []) }

  const kept = aligned(laid, causes, chain)

  // A part that is used several times lost the same in each place.
  const inner = (t: Thing) => t.mark.replace(/^[^/]*/, ''), place = (t: Thing) => t.mark.replace(/\/.*$/, '')
  const alike = Map.groupBy([...out, ...told], one => (inner(one.a) && place(one.a) === place(one.b) ? `${one.side} ${inner(one.a)} ${inner(one.b)} ${Math.round(one.far)}` : one))
  return [...alike.values()].map((all): Finding => {
    const [one, ...others] = all, two = all.flatMap(({ a, b, both, side }) => (both ? [a, b] : [a]).flatMap(t => edging(t, side)).map(thing => ({ thing, along: axisOf(side) })))
    const { side, a, b, far, more, beyond } = one!, [edge, on, back] = SAID[side], pair = [a, b].sort((x, y) => order.get(x)! - order.get(y)!).map(t => t.mark)
    const many = more ? `and ${more} more are` : 'is', also = others.length ? `, and so in ${others.length} more place${others.length > 1 ? 's' : ''}` : ''
    const went = beyond ? [] : all.map(o => kept(o, axisOf(o.side)))
    return {
      key: `${pair.join(' ')} ${side}`, kind: 'lost', thing: a,
      hangs: [...two.flatMap(({ thing, along }) => itself(thing, along)), ...all.flatMap(relaid), ...(went.every(keys => keys.size) ? went.flatMap(keys => [...keys]) : [])], or: two.flatMap(({ thing }) => (wrote.swapped(thing) ? [elementKey(thing.mark)] : [])),
      what: beyond ? { always: `now ends beyond ${called(b)} and all else above and below it`, text: `by ${px(far)}px${also}` }
        : { always: `${many} no longer in line with ${edge} of ${called(b)}`, text: `${px(Math.abs(far))}px ${far > 0 ? on : back}${also}` },
    }
  })
}
