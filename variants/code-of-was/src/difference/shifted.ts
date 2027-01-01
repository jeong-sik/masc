// Where elements came to lie otherwise, how large they came to be and where
// their lines break, each with what came before it as a page is laid out:
// widths from what holds an element, heights from what is in it, and places
// from what stands before it.
import type { Placed } from '../eyes/nodes.ts'
import type { Line } from '../eyes/worn.ts'
import type { Lined } from '../remember.ts'
import { type Axis, by, end, lettered, lowest, SAME, type Side, SIDES, start, STILL, times, X, Y } from './axes.ts'
import type { Causes, Such } from './causes.ts'
import { type Anchor, anchorOf, bounded, SEEN } from './edges.ts'
import type { Finding, Step } from './finding.ts'
import type { Laid, One, Thing } from './laid.ts'
import { cellsOf, inText, tableOf, wrapped } from './room.ts'
import { further, step } from './say.ts'
import type { Wrote } from './wrote.ts'

const shows: Such = d => /^(display|visibility|opacity|content|position|all)$/.test(d)

/** What of the lines of an element stays where it is when its words grow, if that is as it was. */
function anchored(was: One, is: One): Anchor | undefined {
  const anchor = is.lined && anchorOf(is.lined)
  return was.lined && anchorOf(was.lined) === anchor ? anchor : undefined
}
const standing = (anchor: Anchor, left: number, right: number): number => (anchor === 'centre' ? (left + right) / 2 : anchor === 'right' ? right : left)

/** How far the first line of the words of an element went in its box. What only goes with another size of the box is told with that. */
function slid(was: One, is: One, wordy: boolean): readonly [right: number, down: number] {
  const a = was.node, b = is.node, from = was.look.line, to = is.look.line, anchor = anchored(was, is)
  if (!a || !b || !from || !to) return [0, 0]
  // An element in a line is as large as its words, and other letters or words begin elsewhere by themselves.
  if (is.dress.style['display'] === 'inline' || Math.abs(to[1] - to[0] - from[1] + from[0]) >= STILL) return [0, 0]
  const seen = (far: number) => (Math.abs(far) < STILL ? 0 : far)
  const inIt = (at: Anchor, { x, w }: Placed, [left, right]: Line) => standing(at, left, right) - standing(at, x, x + w)
  return [
    anchor && (wordy || Math.abs(b.w - a.w) < STILL) ? seen(inIt(anchor, b, to) - inIt(anchor, a, from)) : 0,
    Math.abs(b.h - a.h) < STILL && was.dress.style['line-height'] === is.dress.style['line-height'] ? seen(to[2] - b.y - from[2] + a.y) : 0,
  ]
}

/** Nobody sees that something lies or ends so little elsewhere. It can still push other things. */
const slight = (far: number): boolean => Math.abs(far) < SEEN

type Ways = Pick<Finding, 'hangs' | 'parts' | 'far'>

export function shifted(laid: Laid, causes: Causes, { room, moving }: Wrote): Finding[] {
  const { before, after, page, things, boxes: { holder, inside } } = laid, findings: Finding[] = []
  /** What nothing else holds is held by the page. */
  const laying = (t: Thing | undefined, axis: Axis): string[] => (t ? wrapped(laid, t) : page).flatMap(o => [...causes.of(o, axis.laying)]).filter(key => !causes.still.has(key))
  const own = (t: Thing): string[] => wrapped(laid, t).flatMap(o => room(o) ?? [])
  const words = (t: Thing) => [...own(t), `${t.mark} words`, `${t.mark} letters`, `${t.mark} lines`]
  const ends = (t: Thing, axis: Axis) => [`${t.mark} ${axis.size}`, `${t.mark} ${axis.at} in it`]

  const reaching = new Map<Thing, ReadonlySet<string>>()
  /** Margins of what stands at the upper or lower end of an element reach out of it, and so on down. */
  const margins = (t: Thing): ReadonlySet<string> => {
    const known = reaching.get(t)
    if (known) return known
    const found = new Set<string>()
    // Kept before what it holds is asked, since that can have held it before.
    reaching.set(t, found)
    const touches = (c: Thing) => SIDES.some(side => Math.abs(start(c, side, Y) - start(t, side, Y)) < 1 || Math.abs(end(c, side, Y) - end(t, side, Y)) < 1)
    for (const c of inside(t).filter(touches)) for (const k of [...own(c), ...laying(c, Y), ...margins(c)]) found.add(k)
    return found
  }
  /** What is taken out of the flow is laid by one of those that hold it, and not always by the nearest. */
  const anchors = (t: Thing, axis: Axis): string[] => {
    const found: string[] = []
    if (!SIDES.some(side => /absolute|fixed/.test(t[side]?.dress.style['position'] ?? ''))) return found
    for (let h = holder(t); h; h = holder(h)) found.push(`${h.mark} ${axis.size}`, ...laying(h, axis))
    return found
  }

  /** What is new in an element, gone from it or was moved in it, and takes room of its own: nothing that stays lies beside all of it. */
  const strange = new Map<string, readonly Thing[]>()
  const strangers = (t: Thing | undefined, axis: Axis): readonly Thing[] => {
    const name = `${t?.mark ?? ''} ${axis.at}`, stays = (c: Thing) => c.was?.node && c.is?.node && !wrapped(laid, c).some(moving)
    const covers = (s: Thing, c: Thing, side: Side) => start(s, side, axis) <= start(c, side, axis) + 1 && end(s, side, axis) >= end(c, side, axis) - 1
    const free = (c: Thing, side: Side) => !!c[side]?.node && !inside(t).some(s => stays(s) && covers(s, c, side))
    const all = strange.get(name) ?? inside(t).filter(c => !stays(c) && SIDES.some(side => free(c, side)))
    strange.set(name, all)
    return all
  }

  /** Stands for all that share their room with it, so that not each of them has to name all others. */
  const amid = new Map<string, Finding>()
  const beside = (t: Thing, axis: Axis, what: 'sizes' | 'places'): string => {
    const table = axis === X ? tableOf(laid, t) : undefined, above = table ?? holder(t), key = `${above?.mark ?? ''} ${what} in it ${axis.at}`
    if (amid.has(key)) return key
    const places = what === 'places', all = table ? cellsOf(laid, table) : inside(above)
    amid.set(key, {
      key, kind: 'place', untold: true, what: { text: '' },
      hangs: all.flatMap(s => [
        ...own(s), ...laying(s, axis), `${s.mark} ${axis.size}`, `${s.mark} shown`,
        ...(places ? [`${s.mark} ${axis.at} in it`] : []), ...(axis === Y ? margins(s) : []),
      ]),
      // Those that find no room beside each other go on below.
      far: places && axis === Y ? [beside(t, X, 'places'), `${above?.mark ?? ''} w`] : [],
    })
    return key
  }

  const wide = (t: Thing): Ways => {
    const above = holder(t), more = by(t, 'w'), given = by(above, 'w'), itself = [...laying(t, X), ...words(t), `${t.mark} dress`]
    const held = inside(t).flatMap(c => [...laying(c, X), ...words(c), ...ends(c, X), `${c.mark} shown`])
    const along = Math.abs(more - given) < SAME || Math.abs(times(t, 'w') - times(above, 'w')) < 0.005
    // It has the width of what holds it. Or that is only as wide as it needs to be, such as a table, and has the width of this.
    if (above && Math.abs(given) >= STILL && along) return { hangs: [`${above.mark} w`], far: [...itself, ...held] }
    return {
      hangs: itself,
      far: [
        `${above?.mark ?? ''} w`, ...laying(above, X), ...(above ? own(above) : []), ...causes.handed(t, lettered), `${t.mark} h`, beside(t, X, 'sizes'), ...anchors(t, X), ...held,
      ],
    }
  }
  /** An element is as high as what reaches lowest in it. */
  const high = (t: Thing): Ways => {
    const above = holder(t), pictured = Math.abs(times(t, 'w') - times(t, 'h')) < 0.01
    return {
      hangs: [
        ...laying(t, Y), ...words(t), `${t.mark} dress`, ...(pictured ? [`${t.mark} w`] : []),
        ...lowest(inside(t)).flatMap(c => [...(c.was?.node && c.is?.node ? ends(c, Y) : own(c)), ...laying(c, Y), `${c.mark} shown`]),
      ],
      far: [
        `${above?.mark ?? ''} h`, ...laying(above, Y), ...(above ? own(above) : []), ...causes.handed(t, lettered), `${t.mark} w`, beside(t, Y, 'sizes'), ...anchors(t, Y),
        ...inside(t).flatMap(c => [...laying(c, Y), ...words(c), ...ends(c, Y), `${c.mark} shown`, ...margins(c)]),
      ],
    }
  }
  /** How it came to lie otherwise in what holds it, whatever moved that. */
  const moved = (t: Thing, axis: Axis): Ways => {
    const above = holder(t), far = by(t, axis.at), earlier = (s: Thing, side: Side) => end(s, side, axis) <= start(t, side, axis) + 1
    // Something before it that ends as much further on as it begins has pushed it.
    const first = inside(above).filter(s => s !== t && SIDES.every(side => earlier(s, side)))
    const pushing = first.filter(s => Math.abs(by(s, axis.at) + by(s, axis.size) - far) < SAME)
    // Each of them was pushed by those before it, so the furthest speaks for all.
    const furthest = pushing.reduce((most, s) => Math.max(most, end(s, 'is', axis)), -Infinity)
    if (pushing.length) return { hangs: [], parts: pushing.filter(s => end(s, 'is', axis) > furthest - 1).flatMap(s => ends(s, axis)) }
    // Or it is as far as the last thing before it went, and what is new or gone between the two.
    const came = strangers(above, axis).filter(s => earlier(s, 'was') !== earlier(s, 'is'))
    const last = first.reduce<Thing | undefined>((most, s) => (!most || end(s, 'is', axis) > end(most, 'is', axis) ? s : most), undefined)
    return {
      ...(came.length && last ? { parts: ends(last, axis) } : {}),
      hangs: [
        ...own(t), ...laying(t, axis), ...laying(above, axis), ...came.flatMap(own), ...(last ? [...ends(last, axis), ...laying(last, axis)] : []), `${t.mark} dress`,
        ...(above ? [`${above.mark} dress`] : []), ...(above && inText(laid, t) ? words(above) : []),
      ],
      far: [
        `${t.mark} ${axis.size}`, ...(above ? [...words(above), `${above.mark} ${axis.size}`] : []), ...causes.handed(t, lettered), beside(t, axis, 'places'),
        ...anchors(t, axis), ...(axis === Y ? margins(t) : []),
      ],
    }
  }

  const appeared = (t: Thing): Finding => {
    const above = holder(t), hidden = !t.is?.node
    return {
      key: `${t.mark} shown`, kind: 'shown', thing: t, untold: !!above && !above[hidden ? 'is' : 'was']?.node, what: { text: hidden ? 'is no longer drawn' : 'is drawn now' },
      hangs: [...own(t), ...causes.of(t, shows), ...(above ? [`${above.mark} shown`] : []), ...inside(t).flatMap(c => [...own(c), `${c.mark} shown`])],
      far: [...laying(t, X), ...laying(t, Y), ...(above ? [`${above.mark} w`, `${above.mark} h`] : [])],
    }
  }
  const floats = things.filter(t => SIDES.some(side => t[side]?.dress.style['float'] !== undefined))
  /** Words run around what floats beside them, also when that was written in another element. */
  const around = (t: Thing): string[] => {
    const near = floats.filter(f => f !== t && SIDES.some(side => start(f, side, Y) < end(t, side, Y) && end(f, side, Y) > start(t, side, Y)))
    const all = near.flatMap(f => [...own(f), ...laying(f, X), ...laying(f, Y), ...['w', 'h', 'x', 'y', 'shown'].map(what => `${f.mark} ${what}`)])
    return near.length ? [`${t.mark} y`, ...all] : []
  }

  /** How its words are set: in how many lines, or else where in its box. The labels of a drawing are its strokes, and stand in no lines. */
  const lined = (t: Thing, was: One, is: One, wordy: boolean): Finding[] => {
    if (!was.lined || !is.lined || is.tag === 'svg') return []
    const had = was.lined.chars, has = is.lined.chars, said = (was.look.words ?? was.node?.words) === (is.look.words ?? is.node?.words)
    // Other words are told where they were written. Only that they need more room is new. The last line ends with the words, wherever that is.
    const elsewhere = said && JSON.stringify(had.slice(0, -1)) !== JSON.stringify(has.slice(0, -1))
    const broken = had.length !== has.length ? `in ${has.length} line${has.length > 1 ? 's' : ''}, was ${had.length}` : elsewhere ? 'with other line breaks' : ''
    const [right, down] = broken ? [0, 0] : slid(was, is, wordy)
    if (!broken && !right && !down) return []
    return [{
      key: `${t.mark} lines`, kind: 'lines', thing: t, untold: !broken && slight(right) && slight(down),
      what: { text: broken || `words ${further(slight(right) ? 0 : right, slight(down) ? 0 : down)} in the box` },
      hangs: [
        ...own(t), `${t.mark} words`, `${t.mark} letters`, `${t.mark} w`, `${t.mark} dress`, ...laying(t, X), ...(down ? laying(t, Y) : []),
        ...inside(t).flatMap(c => [...words(c), ...laying(c, X), `${c.mark} shown`]),
      ],
      far: [
        ...causes.handed(t, lettered), `${holder(t)?.mark ?? ''} w`, beside(t, X, 'sizes'), beside(t, X, 'places'), ...around(t),
        ...inside(t).flatMap(c => [`${c.mark} w`, `${c.mark} h`]),
      ],
    }]
  }

  for (const t of things) {
    const { was, is } = t
    if (!was || !is) continue
    if (!was.node || !is.node) { if (was.node || is.node) findings.push(appeared(t)); continue }
    // Words without a box are seen as far as they reach, and by their anchor, however wide what they stand in is.
    const text = inText(laid, t), wordy = !!was.lined && !!is.lined && !was.lined.vertical && !bounded(was) && !bounded(is)
    const anchor = wordy ? anchored(was, is) ?? 'left' : 'left'
    findings.push(...lined(t, was, is, wordy))
    if (anchor !== 'left') {
      const right = standing(anchor, is.node.x, is.node.x + is.node.w) - standing(anchor, was.node.x, was.node.x + was.node.w)
      if (Math.abs(right) >= STILL) findings.push({ key: `${t.mark} aside`, kind: 'place', thing: t, untold: text || slight(right), what: { right, down: 0 }, hangs: [], parts: [`${t.mark} x`, `${t.mark} w`] })
    }
    if (was.lined && is.lined && wordy) {
      const reach = ({ x, right }: Lined) => right - x, longer: Step = [reach(was.lined), reach(is.lined)]
      if (Math.abs(longer[1] - longer[0]) >= STILL) findings.push({
        key: `${t.mark} reach`, kind: 'size', thing: t, untold: text || slight(longer[1] - longer[0]), what: { wide: longer },
        hangs: [...words(t), ...laying(t, X), `${t.mark} w`, ...inside(t).flatMap(c => [...words(c), ...laying(c, X), `${c.mark} shown`])],
        far: [...causes.handed(t, lettered), `${holder(t)?.mark ?? ''} w`, beside(t, X, 'sizes'), ...around(t)],
      })
    }
    for (const axis of [X, Y]) {
      const longer: Step = [was.node[axis.size], is.node[axis.size]], far = by(t, axis.at), above = holder(t)
      if (Math.abs(longer[1] - longer[0]) >= STILL) findings.push({
        key: `${t.mark} ${axis.size}`, kind: 'size', thing: t, untold: text || (wordy && axis === X) || slight(longer[1] - longer[0]),
        ...(axis === X ? { what: { wide: longer }, ...wide(t) } : { what: { high: longer }, ...high(t) }),
      })
      const within = `${t.mark} ${axis.at} in it`, alone = Math.abs(far - by(above, axis.at)) >= STILL
      if (Math.abs(far) >= STILL) findings.push({
        key: `${t.mark} ${axis.at}`, kind: 'place', thing: t, untold: text || (axis === X && anchor !== 'left') || slight(far), what: axis === X ? { right: far, down: 0 } : { right: 0, down: far },
        hangs: [], parts: [`${above?.mark ?? ''} ${axis.at}`, ...(alone ? [within] : [])],
      })
      if (alone) findings.push({ key: within, kind: 'place', untold: true, what: { text: '' }, ...moved(t, axis) })
    }
  }
  if (before.long !== after.long) findings.push({
    key: 'page height', kind: 'height', who: 'the page', untold: slight(after.long - before.long), what: { text: `${step(before.long, after.long)} high` },
    hangs: [...laying(undefined, Y), ...lowest(things).flatMap(c => [...own(c), ...laying(c, Y), `${c.mark} shown`, `${c.mark} y`, `${c.mark} h`])],
    far: inside(undefined).flatMap(c => [...own(c), `${c.mark} y`, `${c.mark} h`]),
  })
  return [...findings, ...amid.values()]
}
