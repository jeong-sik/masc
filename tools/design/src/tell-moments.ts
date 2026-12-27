// Tells how a page comes to stand still after it has opened: when that is, what
// in it can harm, what moves, and how it stands at each instant.
import { cssValue } from './css.ts'
import { listed, marks, plain, px, quoted } from './difference/say.ts'
import type { Move, Stand } from './eyes/opening.ts'
import { fitting } from './fitting.ts'
import { FIELD, FLASHES, SMALL } from './flashes.ts'
import type { Lights, Still, Strip } from './moments.ts'
import { screenOf, type Settled, type Values } from './values.ts'

const FEW_WORDS = 20, FEW_VALUES = 4, FEW_DELAYS = 6, FEW_THINGS = 6

const count = (n: number): string => n.toLocaleString('en')
const time = (ms: number): string => `${count(ms < 10 ? Math.round(ms * 100) / 100 : Math.round(ms))}ms`
const times = (all: readonly number[]): string => `${listed(all.map(count))}ms`

/** A browser tells a transform as one matrix. Here it is told as somebody would have written it, unless it slants. */
function shaped(matrix: string): string {
  const [a = 1, b = 0, c = 0, d = 1, right = 0, down = 0] = matrix.split(',').map(Number), share = (n: number) => String(Math.round(n * 100) / 100)
  const wide = share(Math.hypot(a, b)), high = share(Math.hypot(c, d)), turn = Math.round((Math.atan2(b, a) * 180) / Math.PI)
  if (Math.abs(a * c + b * d) > 0.001 || a * d - b * c < 0) return `matrix(${matrix})`
  return [
    ...(right || down ? [`translate(${px(right)}px, ${px(down)}px)`] : []), ...(turn ? [`rotate(${turn}deg)`] : []),
    ...(wide !== '1' || high !== '1' ? [`scale(${wide === high ? wide : `${wide}, ${high}`})`] : []),
  ].join(' ') || 'none'
}
const short = (value: string): string =>
  plain(value).replace(/\bmatrix\(([^)]*)\)/g, (_, matrix: string) => shaped(matrix)).replace(/-?\d*\.?\d+e-\d+|-?\d*\.\d{3,}/g, n => String(Math.round(Number(n) * 100) / 100))
/** Properties and what they come to. What is the same on all four sides or corners is said once. */
function worded(all: readonly (readonly [property: string, value: string])[]): string[] {
  const whole = (property: string) => property.replace(/^border-(top|bottom)-(left|right)-radius$/, 'border-radius').replace(/^(border|margin|padding)-(top|right|bottom|left)\b/, '$1').replace(/^(top|right|bottom|left)$/, 'inset')
  return [...Map.groupBy(all, ([property, value]) => `${whole(property)} ${value}`)].flatMap(([once, some]) => (some.length === 4 ? [once] : some.map(pair => pair.join(' '))))
}

/** The name that a foundation has for a duration or a curve. */
function nameOf(value: string, values: Values): string {
  const isIt = ({ light }: Settled) => (light.kind === 'curve' || (light.kind === 'number' && light.unit === 'ms')) && cssValue(light, screenOf(values)) === value
  const name = values.entries().find(([, settled]) => isIt(settled))?.[0]
  return name === undefined ? '' : ` (${name})`
}

export function tellMoments(frame: string, at: string | undefined, { moves, ends, rest, stands, restless, lights, shown, region, picture, seen, values }: Strip): string[] {
  const nodes = new Map(seen.nodes.map(n => [n.mark, n])), order = new Map(seen.nodes.map((n, i) => [n.mark, i]))
  /** The elements that these are of, those of each kind of part by themselves. */
  const these = (all: readonly Pick<Move, 'at' | 'part'>[]): string =>
    [...Map.groupBy(all, m => m.part)].map(([part, some]) => `${marks([...new Set(some.map(m => m.at))], order)}${part}`).join(', ')
  const areMany = (all: readonly Move[]) => all.some(m => m.at !== all[0]!.at || m.part !== all[0]!.part)
  const called = (all: readonly Move[]): string => {
    const [one] = all, node = one && !one.part && all.every(m => m.at === one.at) ? nodes.get(one.at) : undefined
    return node ? `${node.mark} ${node.tag}${node.reads ? ` ${quoted(node.reads, FEW_WORDS)}` : ''}` : these(all)
  }

  const what = ({ changes, by }: Move): string => {
    // Of a custom property the browser does not say that it changes, but its rule does.
    const own = new Set(seen.worn.rules.filter(r => r.selector === `@keyframes ${by}`).flatMap(r => Object.values(r.sets).flatMap(set => set.match(/(?<![\w-])--[\w-]+(?=\s*:)/g) ?? [])))
    const told = [...worded(changes.map(({ property, values: all }) => [property, [...all.slice(0, FEW_VALUES).map(short), ...(all.length > FEW_VALUES ? ['…'] : [])].join(' → ')])), ...own]
    return [...told.slice(0, FEW_VALUES), ...(told.length > FEW_VALUES ? [`${told.length - FEW_VALUES} more`] : [])].join(', ') || 'nothing'
  }
  const how = (one: Move, delays: readonly number[]): string => {
    if (one.when === 'scroll') return `with the scroll, and shown as ${at === undefined ? 'at the top of the page' : 'at rest'}`
    const round = `${time(one.duration)}${nameOf(`${one.duration}ms`, values)}`, [least = 0] = delays, most = delays.at(-1) ?? 0
    const long = one.rounds === null ? `${round} a round, for ever` : one.rounds === 1 ? round : `${count(one.rounds)} rounds of ${round}`
    const after = delays.length > FEW_DELAYS ? ` after ${count(least)} to ${time(most)}` : delays.length > 1 ? ` after ${times(delays)}` : least > 0 ? ` after ${time(least)}` : least < 0 ? `, begun ${time(-least)} before` : ''
    return [`${long}${one.turns ? ', there and back' : ''}${after}`, `${one.curve}${nameOf(one.curve, values)}`, ...(one.when === 'view' ? ['once it comes into view, and shown as if it were there at 0ms'] : [])].filter(Boolean).join(', ')
  }
  const each = [...Map.groupBy(moves, ({ at: _, delay: __, jumps: ___, ...same }) => JSON.stringify(same)).values()].flatMap(all => {
    const [one] = all, waits = all.filter(m => m.jumps), delays = [...new Set(all.map(m => m.delay))].sort((a, b) => a - b)
    return one ? [`${called(all)}, ${one.by}: ${what(one)}; ${how(one, delays)}${waits.length ? `; until it begins ${these(waits)} ${areMany(waits) ? 'are as at rest, and then jump' : 'is as at rest, and then jumps'}` : ''}`] : []
  })

  /** All that is not as at rest, and whatever never rests. */
  const standing = (stand: Stand): string => {
    const things = new Map<string, { readonly at: string; readonly part: string; readonly worn: Map<string, string> }>()
    for (const [i, { at: mark, part, rounds, changes }] of moves.entries()) for (const [j, { property }] of changes.entries()) {
      const is = stand.values[i]?.[j]
      if (!is || (rounds !== null && is === rest.values[i]?.[j])) continue
      const thing = things.get(mark + part) ?? { at: mark, part, worn: new Map<string, string>() }
      thing.worn.set(property, short(is))
      things.set(mark + part, thing)
    }
    const told = [...Map.groupBy(things.values(), ({ worn }) => worded([...worn]).join(', '))].map(([worn, all]) => `${these(all)} ${worn}`)
    return [...told.slice(0, FEW_THINGS), ...(told.length > FEW_THINGS ? [`and ${told.length - FEW_THINGS} more`] : [])].join('; ') || 'all as at rest'
  }

  /** What flashes, what changes as often without flashing, and what nobody looked at. */
  const light = ({ often, flashes, unseen }: Lights): string[] => {
    const calm = often.filter(m => !unseen.includes(m) && !flashes.some(f => f.by.includes(m)))
    return [
      ...(often.length ? [] : [`nothing changes often enough to flash more than ${FLASHES} times a second (WCAG 2.3.1)`]),
      ...flashes.map(({ near, by, times: often, area, kind, window }) => {
        const what = kind === 'red' ? 'saturated red flashes' : kind === 'both' ? 'flashes of light and saturated red' : 'flashes of light'
        return `${!by.length ? `around ${these([near])} there are` : areMany(by) ? `${these(by)} make up to` : `${these(by)} makes`} ${often} ${what} in ${time(window.from_ms)}..${time(window.to_ms)}, on ${count(area)}px² within ${FIELD}` +
          `${area > SMALL ? `, which can bring on a seizure; more than ${FLASHES} are safe on up to ${count(SMALL)}px² only` : ', and that is little enough to be safe'} (WCAG 2.2 2.3.1)`
      }),
      ...(calm.length ? [`${these(calm)} ${areMany(calm) ? 'change often, and make' : 'changes often, and makes'} no more than ${FLASHES} flashes of light in a second (WCAG 2.3.1)`] : []),
      ...(unseen.length ? [`${these(unseen)} ${areMany(unseen) ? 'change' : 'changes'} often too, and whether that flashes was not looked at; look at one element alone`] : []),
    ]
  }

  const endless = moves.filter(m => m.rounds === null && m.when !== 'scroll'), others = moves.some(m => m.rounds !== null && m.when !== 'scroll')
  const first = [
    `moments at ${frame}${at === undefined ? '' : `, only what moves ${at}`}: ${times(stands.map(s => s.ms))} after the page has opened`,
    ...(endless.length ? [`${these(endless)} never ${areMany(endless) ? 'come' : 'comes'} to rest, and what moves for more than 5s beside other content needs a way to stop it (WCAG 2.2.2)`] : []),
    ...(others ? [`${endless.length ? 'all else' : 'all'} is at rest after ${time(ends)}`] : []),
    ...light(lights),
    restless.length ? `with prefers-reduced-motion: reduce, ${these(restless)} still ${areMany(restless) ? 'move' : 'moves'}, by ${listed([...new Set(restless.map(m => m.by))])}`
      : 'with prefers-reduced-motion: reduce, nothing changes its place, size or shape',
  ]
  const instants = [...Map.groupBy(stands, standing)].map(([how, all]) => `at ${times(all.map(s => s.ms))}: ${how}`)
  const below = at === undefined ? moves.filter(m => (nodes.get(m.at)?.y ?? 0) >= region.height) : [], [least, most] = picture.shown.map(share => Math.round(share * 100))
  const last = [
    ...(below.length ? [`not in the pictures, being further down: ${these(below)}`] : []),
    `the picture: ${shown === undefined ? 'the first screen' : shown === at ? shown : `${shown}, which holds ${at},`} at each of these, at ${least}${least === most ? '' : ` to ${most}`}% of its size`,
  ]
  const then = fitting(instants, [...first, ...last]), fit = fitting(each, [...first, ...then, ...last]), left = each.length - fit.length + instants.length - then.length
  return [...first, ...fit, ...(left ? [`there is no room here for ${left} more line${left > 1 ? 's' : ''}; look at one element alone`] : []), ...then, ...last]
}

/** Why there is nothing to show. */
export function tellStill(frame: string, at: string | undefined, { missing }: Still): string {
  if (missing) return `there is no ${at} in the drawing at ${frame}`
  return `nothing moves ${at === undefined ? 'on the page' : at} by itself after the page has opened; what a pointer or a key sets going is seen with a state`
}
