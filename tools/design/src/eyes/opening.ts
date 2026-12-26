// What moves by itself once a page has opened, and how it stands at an instant
// after that. No time goes by: an instant is set and never waited for, so it
// looks the same each time. The functions run inside the page.
import { markIn, placeAround } from './content.ts'
import { paceOf, settleScrolled } from './rest.ts'

/** A property, and what it is at each stop. */
export interface Change { readonly property: string; readonly values: readonly string[] }

/** What goes from one look to another without anybody doing something to it. */
export interface Move {
  /** Its mark, or that of what holds it. */
  readonly at: string
  /** What of that it is, where it is not all: `::before`, or ` > path` for something without a mark. */
  readonly part: string
  /** The name of the animation, or else `transition`, or the element of a drawing that does it, such as `animate`. */
  readonly by: string
  /** It begins when the page opens or when it comes into view, or goes with the scroll and has no time. */
  readonly when: 'opening' | 'view' | 'scroll'
  /** None where only custom properties change, of which the browser does not tell. */
  readonly changes: readonly Change[]
  /** In ms. Less than none where it had begun before. */
  readonly delay: number
  /** Of a round, in ms. */
  readonly duration: number
  /** Null where it never ends. */
  readonly rounds: number | null
  /** Every second round goes backwards. */
  readonly turns: boolean
  readonly curve: string
  /** When in a round, from 0 to 1. */
  readonly stops: readonly number[]
  /** Until it begins it stands as at rest, and then jumps to where it begins. */
  readonly jumps: boolean
}

/** How things stand at an instant. */
export interface Stand {
  /** So long after the page has opened. */
  readonly ms: number
  /** What the properties of each of them come to. */
  readonly values: readonly (readonly string[])[]
  /** The place of the element that was asked for. */
  readonly around: ReturnType<typeof placeAround> | null
}

export interface Opening {
  readonly moves: readonly Move[]
  /** When all has ended that ends, in ms, and how things stand from then on. */
  readonly ends: number
  readonly rest: Stand
  readonly stands: readonly Stand[]
}

/** Its author stopped it. What waits to come into view stands still too, and its styles say that it runs. */
function isHalted(a: Animation): boolean {
  if (!(a instanceof CSSAnimation) || !(a.effect instanceof KeyframeEffect) || !a.effect.target) return false
  const { animationName, animationPlayState } = getComputedStyle(a.effect.target, a.effect.pseudoElement), states = animationPlayState.split(', ')
  return states[animationName.split(', ').lastIndexOf(a.animationName) % states.length] === 'paused'
}

/**
 * Lets the page open again, and stops it so many ms after that. What goes with
 * the scroll stays where the top of the page has it. `below` that, where nobody
 * is yet, it is drawn as at rest.
 */
async function openedAt(ms: number, below: boolean): Promise<{ readonly a: Animation; readonly when: Move['when'] }[]> {
  const root = document.documentElement, was = root.getAttribute('style')
  root.style.setProperty('display', 'none', 'important')
  // Asked for them, the browser takes the styles in. What is not laid out has no animation, and gets a new one when it is.
  document.getAnimations()
  if (was === null) root.removeAttribute('style'); else root.setAttribute('style', was)
  const all = document.getAnimations().filter(a => a.timeline && !isHalted(a)).map((a): { a: Animation; when: Move['when'] } =>
    ({ a, when: a.timeline !== document.timeline ? 'scroll' : a.playState === 'paused' ? 'view' : 'opening' }))
  const timed = new Set(all.filter(one => one.when !== 'scroll').map(one => one.a))
  for (const a of timed) { a.pause(); a.currentTime = ms }
  for (const svg of document.querySelectorAll<SVGSVGElement>('svg:not(svg svg)')) { svg.pauseAnimations(); svg.setCurrentTime(ms / 1000) }
  if (below) await settleScrolled()
  // What has the time of the page and was not there before began only because something else was set just now.
  for (const a of document.getAnimations()) if (!timed.has(a) && !isHalted(a) && a.timeline === document.timeline) try { a.finish() } catch { a.pause() }
  return all
}

/** Draws the page as it is so many ms after it has opened: its first screen, or also what lies `below` that. */
export async function stopAt(ms: number, below: boolean): Promise<void> { await openedAt(ms, below) }
stopAt.uses = [isHalted, openedAt, settleScrolled]

/** Reads all that moves, or what moves the element `at`, and how it stands at these instants. Null where there is no such element. */
export async function readOpening(mark: string, at: string | null, moments: readonly number[]): Promise<Opening | null> {
  const places = at === null ? null : [...document.querySelectorAll(`[${mark}="${at}"]`)]
  if (places && !places.length) return null
  const found: { readonly who: Element; readonly pseudo: string | null; readonly pace: string; move: Move }[] = []
  const add = (who: Element, pseudo: string | null, changes: readonly Change[], how: Omit<Move, 'at' | 'part' | 'changes'>) => {
    if (places && !places.some(p => p.contains(who) || who.contains(p))) return
    const pace = JSON.stringify(how), one = found.find(f => f.who === who && f.pseudo === pseudo && f.pace === pace)
    // The browser has a transition for each property. Those that go together are one. What waits to come into view it has twice.
    if (one) { const { changes: had } = one.move; one.move = { ...one.move, changes: [...had, ...changes.filter(c => !had.some(h => h.property === c.property))] }; return }
    const within = who.matches(`html, body, [${mark}]`) ? '' : ` > ${who.localName}`
    found.push({ who, pseudo, pace, move: { at: markIn(who, mark), part: `${within}${pseudo ?? ''}`, changes, ...how } })
  }

  for (const { a, when } of await openedAt(0, at !== null)) {
    const { effect } = a
    if (!(effect instanceof KeyframeEffect) || !effect.target) continue
    const { delay = 0, duration, iterations = 1, direction = 'normal', easing = 'linear', fill = 'none' } = effect.getTiming(), back = direction.endsWith('reverse')
    const frames = back ? effect.getKeyframes().toReversed() : effect.getKeyframes(), goes = new Map<string, string[]>()
    for (const frame of frames) for (const [key, value] of Object.entries(frame)) {
      if (/^(offset|computedOffset|easing|composite)$/.test(key)) continue
      const property = key === 'cssOffset' ? 'offset' : key.replace(/^webkit/, 'Webkit').replace(/[A-Z]/g, letter => `-${letter.toLowerCase()}`)
      goes.set(property, [...(goes.get(property) ?? []), String(value)])
    }
    add(effect.target, effect.pseudoElement, [...goes].flatMap(([property, values]) => (new Set(values).size > 1 ? [{ property, values }] : [])), {
      by: a instanceof CSSAnimation ? a.animationName : 'transition', when, delay, duration: typeof duration === 'number' ? duration : 0,
      rounds: Number.isFinite(iterations) ? iterations : null, turns: direction.startsWith('alternate'),
      // An animation has a curve from each stop to the next, and a transition has one in all.
      curve: easing === 'linear' ? `${[...new Set((back ? frames.slice(1) : frames.slice(0, -1)).map(f => f.easing))].join(', then ')}${back ? ' backwards' : ''}` : easing,
      stops: frames.map(f => (back ? 1 - f.computedOffset : f.computedOffset)), jumps: delay > 0 && /^(none|forwards)$/.test(fill),
    })
  }
  for (const a of document.querySelectorAll<SVGAnimationElement>('animate, animateTransform, animateMotion, set')) {
    const who = a.targetElement, given = (name: string) => a.getAttribute(name), pace = paceOf(a)
    if (!who || !pace) continue
    const shown = (value: string) => (a.localName === 'animateTransform' ? `${given('type') ?? 'translate'}(${value.trim()})` : value.trim()), [from, to] = [given('from'), given('to')]
    const values = a.localName === 'animateMotion' ? ['0%', '100%'] : given('values')?.split(';').filter(v => v.trim()).map(shown) ?? [from === null ? 'as it is' : shown(from), to === null ? `by ${given('by') ?? 0}` : shown(to)]
    add(who, null, [{ property: a.localName === 'animateMotion' ? 'place on its path' : given('attributeName') ?? '', values }], {
      by: a.localName, when: 'opening', ...pace, turns: false,
      curve: given('calcMode') === 'discrete' ? 'in steps' : given('calcMode') === 'spline' ? 'on curves of its own' : 'linear',
      stops: given('keyTimes')?.split(';').map(Number) ?? values.map((_, i) => i / Math.max(1, values.length - 1)), jumps: pace.delay > 0,
    })
  }

  const standAt = async (ms: number): Promise<Stand> => {
    await openedAt(ms, at !== null)
    return {
      ms,
      values: found.map(({ who, pseudo, move }) => { const s = getComputedStyle(who, pseudo); return move.changes.map(c => s.getPropertyValue(c.property)) }),
      around: at === null ? null : placeAround(mark, at),
    }
  }
  const ends = Math.max(0, ...found.map(({ move: { delay, duration, rounds } }) => (rounds === null ? 0 : delay + duration * rounds)))
  const rest = await standAt(ends + 1), stands: Stand[] = []
  for (const ms of moments) stands.push(await standAt(ms))
  return { moves: found.map(f => f.move), ends, rest, stands }
}
readOpening.uses = [isHalted, openedAt, markIn, placeAround, paceOf, settleScrolled]
