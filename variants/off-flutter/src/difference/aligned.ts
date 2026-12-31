// Lines that went with the declaration that kept them. What sets its things in
// rows and columns decides which of them stand beside each other, and each of
// them sits there by one of its edges. When it is this that was changed, a line
// that it kept is gone because somebody asked for that. Everything else that
// can have broken it is ruled out first: then it would be broken all the same.
import { end, SAME, start, X, Y } from './axes.ts'
import type { Causes, Such } from './causes.ts'
import { ALIGNED, type Along, type Broken, type Chains, edgesOf } from './edges.ts'
import type { Laid, Thing } from './laid.ts'

type When = 'was' | 'is'
const WHENS: readonly When[] = ['was', 'is'], AXES = { x: X, y: Y }, ACROSS = { x: Y, y: X }

const arranging: Such = d => /^(display|grid|grid-(template|auto)(-.*)?|flex-(direction|wrap|flow))$/.test(d)
const seating: Such = d => /^((justify|align|place)-(items|self)|vertical-align)$/.test(d)
/** What moves one of them away from where it would sit. */
const MOVING: Readonly<Record<Along, Such>> = {
  x: d => /^(margin-(left|right|inline.*)|left|right|inset.*|position|translate|transform)$/.test(d), y: d => /^(margin-(top|bottom|block.*)|top|bottom|inset.*|position|translate|transform)$/.test(d),
}

type Edge = 'start' | 'middle' | 'end' | 'baseline'
/** The edges that are in line with those of all others that sit in the same way. */
function edgesBy(sits = ''): readonly Edge[] {
  switch (sits.replace(/^(safe |unsafe |first |flex-|self-)/, '')) {
    case 'normal': case 'stretch': return ['start', 'end', 'middle']
    case 'start': case 'left': case 'top': return ['start']
    case 'center': case 'middle': return ['middle']
    case 'end': case 'right': case 'bottom': return ['end']
    case 'baseline': return ['baseline']
    default: return []
  }
}

const NONE: ReadonlySet<string> = new Set()

/** What a line that broke went with, and nothing where that is not all that broke it. */
export function aligned({ boxes: { holder, inside } }: Laid, causes: Causes, { apart }: Chains): (one: Broken, along: Along) => ReadonlySet<string> {
  /** Where the first line in an element stands. */
  const baseline = (t: Thing, when: When): number | undefined => {
    const own = t[when]?.look.line?.[2]
    if (own !== undefined) return own
    for (const c of inside(t)) { const found = holder(c, when) === t ? baseline(c, when) : undefined; if (found !== undefined) return found }
    return undefined
  }
  /** One of its edges, and of a cell of a table that of what is in it: a cell is always as high as its row. */
  const edgeOf = (t: Thing, when: When, along: Along, edge: Edge): number => {
    if (edge === 'baseline') return baseline(t, when) ?? NaN
    const axis = AXES[along], words = t[when]?.look.line?.[2], isCell = t[when]?.dress.style['display'] === 'table-cell'
    // How high words are that stand in a cell nobody measured. They are as high as they were when they have as many lines.
    if (isCell && edge !== 'start' && t.was?.lined?.chars.length !== t.is?.lined?.chars.length) return NaN
    const held = isCell ? inside(t).filter(c => c[when]?.node && holder(c, when) === t) : [t], lines = isCell && words !== undefined ? [words] : []
    const first = Math.min(...held.map(c => start(c, when, axis)), ...lines), last = Math.max(...held.map(c => end(c, when, axis)), ...lines)
    return edge === 'start' ? first : edge === 'end' ? last : (first + last) / 2
  }

  return ({ side, a, b }, along) => {
    const [mine, other] = apart(a, b), one = mine.at(-1), two = other.at(-1), above = one && holder(one)
    if (!one || !two || !above || WHENS.some(when => holder(one, when) !== above || holder(two, when) !== above)) return NONE
    const ends = (o: Thing, p: Thing, when: When, axis: typeof X) => end(o, when, axis) <= start(p, when, axis) + ALIGNED
    /** Whether they stand in one row, or in one column. */
    const together = (when: When) => !ends(one, two, when, AXES[along]) && !ends(two, one, when, AXES[along])
    if (above.was?.look.lays !== above.is?.look.lays && together('was') && !together('is')) return causes.of(above, arranging)

    // They still stand beside each other, in the same order, and sit otherwise.
    const order = (when: When) => Number(ends(one, two, when, ACROSS[along])) - Number(ends(two, one, when, ACROSS[along]))
    const pair = [[one, a], [two, b]] as const, sat = (t: Thing) => t.was?.look.sits?.[along], turned = [one, two].filter(t => sat(t) !== t.is?.look.sits?.[along])
    if (!turned.length || !order('was') || order('was') !== order('is') || pair.some(([t]) => causes.of(t, MOVING[along]).size > 0)) return NONE
    /** By this edge both would still be in line, had nothing else been changed. */
    const kept = (edge: Edge): boolean => Math.abs(edgeOf(one, 'was', along, edge) - edgeOf(two, 'was', along, edge)) <= ALIGNED && pair.every(([t, o]) => {
      const [before, now] = WHENS.map(when => { const at = o[when]; return ((at && edgesOf(at, along)?.sides[side]) ?? NaN) - edgeOf(t, when, along, edge) })
      return Math.abs(now! - before!) < SAME
    })
    return edgesBy(sat(one)).some(edge => edgesBy(sat(two)).includes(edge) && kept(edge)) ? new Set(turned.flatMap(t => [...causes.handed(t, seating)])) : NONE
  }
}
