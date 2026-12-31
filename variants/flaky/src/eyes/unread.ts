// What stands on a drawing and was not measured. Whoever hears that nothing is
// wrong with it has to know what that was not said of.
import type { Lettered } from './ink.ts'
import type { Inside } from './inside.ts'
import { meantIn } from './meant.ts'
import type { Facts } from './page.ts'
import { isCovered, isInked } from './reading.ts'
import { isHalted, paceOf } from './rest.ts'
import type { Rule } from './rules.ts'
import type { Worn } from './worn.ts'

const SAYS = [
  ['absent', 'words that do not show in the picture, as when no font here has their letters'],
  ['unset', 'whether some of the words lie on others, under something or too close to the next line'],
  ['rolls', 'whether anything lies over words that never stop moving'],
  ['over', 'whether anything lies over some of the words'],
  ['filled', 'the contrast of words that are filled with a gradient or a picture'],
  ['clear', 'words whose colour is clear'],
  ['drawn', 'the size, the contrast and the place of the words in what is marked as aria-hidden or role="img"'],
  ['scrolled', 'what comes into view when something is scrolled or moved'],
  ['behind', 'what lies under a bar or a layer that stays on the screen'],
  ['written', 'words that a style writes'],
  ['typed', 'whether the words in a field fit into it, and whether anything lies over them'],
  ['framed', 'what a frame shows'],
  ['endless', 'other instants of what never comes to rest, such as a spinner'],
  ['passes', 'how what changes on its way over the screen looks anywhere but in the middle'],
  ['follows', 'how what changes with the scroll looks once somebody has scrolled'],
  ['rest', 'the words after the first 6000 lines'],
  ['meant', 'what data-meant says without a kind of fault and a reason, as in data-meant="contrast: why"'],
] as const

/** Something that was passed over: a line, or an element. */
export interface Unread { readonly why: (typeof SAYS)[number][0]; readonly at: string }

/** What no reading of the page sees. Runs inside it. */
export function readUnread({ style, shown, hidden, placeOf }: Inside): Unread[] {
  const found: Unread[] = [], WORDS = /"[^"]*[\p{L}\p{N}][^"]*"|\b(counters?|attr)\(/u, isSeen = (e: Element) => style(e).display !== 'none' && shown(e) && !hidden(e)
  for (const e of document.body.querySelectorAll('*')) {
    if (!isSeen(e)) continue
    if (['::before', '::after'].some(part => WORDS.test(getComputedStyle(e, part).content))) found.push({ why: 'written', at: placeOf(e) })
    if (e.matches('iframe, object, embed')) found.push({ why: 'framed', at: placeOf(e) })
  }
  const moving: Unread[] = [], add = (why: Unread['why'], who: Element) => { moving.push({ why, at: placeOf(who) }) }
  for (const a of document.getAnimations()) {
    const { timeline: line, effect } = a, who = effect instanceof KeyframeEffect ? effect.target : null
    if (!effect || !who || isHalted(a)) continue
    // All has ended that ends. What goes with the scroll of something that cannot be scrolled has no time. In the picture it can be clear, and is told all the same.
    if (line === document.timeline) { if (effect.getComputedTiming().endTime === Infinity && isSeen(who)) add('endless', who) }
    else if (line instanceof ScrollTimeline && line.currentTime !== null) add(line instanceof ViewTimeline && line.source === document.scrollingElement ? 'passes' : 'follows', who)
  }
  for (const a of document.querySelectorAll<SVGAnimationElement>('animate, animateTransform, animateMotion, set')) if (paceOf(a)?.duration && a.targetElement && isSeen(a.targetElement)) add('endless', a.targetElement)
  // One thing can move in several ways.
  return [...found, ...new Map(moving.map((one): [string, Unread] => [`${one.why} ${one.at}`, one])).values()]
}
readUnread.uses = [isHalted, paceOf]

const WORD = /[\p{L}\p{N}]/u
const whyNot = (l: Lettered): Unread['why'] | undefined => {
  if (l.drawn) return WORD.test(l.text) ? 'drawn' : undefined
  if (l.behind) return 'behind'
  if (!l.within) return l.lost ? undefined : 'scrolled'
  // Of a page that is longer than its picture, tell.ts says how much was drawn.
  if (!l.shown) return undefined
  if (l.absent) return isCovered(l) ? undefined : 'absent'
  if (!isInked(l)) return l.filled ? 'filled' : 'clear'
  if (l.covered !== null || !WORD.test(l.text)) return undefined
  // A canvas sets no words that run downwards, along a path or in some kinds of capitals, so nothing tells where their letters are.
  return l.rolls ? 'rolls' : l.area ? 'over' : 'unset'
}
/** Only the styles tell what waits for somebody to scroll: a bar that hides then is drawn as before it, and what comes in is drawn as after it. */
const waitsFor = (rule: Rule | undefined): Unread['why'] | undefined => {
  if (!rule?.on) return undefined
  if (rule.when.includes('scroll-state(')) return 'follows'
  // A trigger goes by a name that begins so.
  return rule.sets['animation-trigger']?.includes('--') ? 'passes' : undefined
}
function waiting({ looks, dresses, rules }: Worn, known: readonly Unread[]): Unread[] {
  return Object.entries(looks).flatMap(([at, { dress }]) => [...new Set(dresses[dress]?.rules.flatMap(r => waitsFor(rules[r]) ?? []))].map((why): Unread => ({ why, at })))
    .filter(one => !known.some(k => k.why === one.why && k.at === one.at))
}
/** What a reading had to leave out. */
export const unreadOf = ({ unread, figures, typed, marked }: Pick<Facts, 'unread' | 'figures' | 'typed' | 'marked'>, lines: readonly Lettered[], worn: Worn): Unread[] => [
  ...unread, ...waiting(worn, unread),
  ...figures.filter(f => !f.mute && (f.behind || !f.w || !f.h)).map(({ at, behind }): Unread => ({ why: behind ? 'behind' : 'scrolled', at })),
  ...typed.filter(t => !t.drawn).map(({ at, behind, within }): Unread => ({ why: behind ? 'behind' : within ? 'typed' : 'scrolled', at })),
  ...lines.flatMap((l): Unread[] => { const why = whyNot(l); return why ? [{ why, at: l.at }] : [] }),
  // The elements that stand for one part all have what is written at its place.
  ...[...new Set(marked.filter(({ say }) => !meantIn(say)).map(({ at }) => at))].map((at): Unread => ({ why: 'meant', at })),
]

const MOST = 3
/** All of it in one line, for one page at several sizes of screen. */
export function sayUnread(drawings: readonly (readonly Unread[])[]): string[] {
  const said = SAYS.flatMap(([why, what]) => {
    const here = drawings.map(all => all.filter(u => u.why === why)), places = [...new Set(here.flat().map(u => u.at))], lines = Math.max(0, ...here.map(h => h.length))
    if (!places.length) return []
    const some = `${places.slice(0, MOST).join(', ')}${places.length > MOST ? ` and ${places.length - MOST} more places` : ''}`
    return [`${what} (${lines > places.length ? `${lines} lines at ` : ''}${some})`]
  })
  return said.length ? [`not looked at here: ${said.join('; ')}`] : []
}
