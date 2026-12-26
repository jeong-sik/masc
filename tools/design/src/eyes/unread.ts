// What stands on a drawing and was not measured. Whoever hears that nothing is
// wrong with it has to know what that was not said of.
import type { Lettered } from './ink.ts'
import type { Inside } from './inside.ts'
import { meantIn } from './meant.ts'
import type { Facts } from './page.ts'
import { isInked } from './reading.ts'

const SAYS = [
  ['over', 'whether anything lies over words that run downwards or along a path, that never stop moving, or that a canvas sets in another way'],
  ['filled', 'the contrast of words that are filled with a gradient or a picture'],
  ['scrolled', 'what comes into view when something is scrolled or moved'],
  ['behind', 'what lies under a bar or a layer that stays on the screen'],
  ['written', 'words that a style writes'],
  ['typed', 'whether the words in a field fit into it, and whether anything lies over them'],
  ['framed', 'what a frame shows'],
  ['rest', 'the words after the first 6000 lines'],
  ['meant', 'what data-meant says without a kind of fault and a reason, as in data-meant="contrast: why"'],
] as const

/** Something that was passed over: a line, or an element. */
export interface Unread { readonly why: (typeof SAYS)[number][0]; readonly at: string }

/** What no reading of the page sees. Runs inside it. */
export function readUnread({ style, shown, hidden, placeOf }: Inside): Unread[] {
  const found: Unread[] = [], WORDS = /"[^"]*[\p{L}\p{N}][^"]*"|\b(counters?|attr)\(/u
  for (const e of document.body.querySelectorAll('*')) {
    if (style(e).display === 'none' || !shown(e) || hidden(e)) continue
    if (['::before', '::after'].some(part => WORDS.test(getComputedStyle(e, part).content))) found.push({ why: 'written', at: placeOf(e) })
    if (e.matches('iframe, object, embed')) found.push({ why: 'framed', at: placeOf(e) })
  }
  return found
}

const whyNot = (l: Lettered): Unread['why'] | undefined => {
  if (l.behind) return 'behind'
  if (!l.within) return l.lost ? undefined : 'scrolled'
  if (!l.shown) return undefined
  if (!isInked(l)) return l.filled ? 'filled' : undefined
  return l.covered === null ? 'over' : undefined
}
/** What a reading had to leave out. */
export const unreadOf = ({ figures, typed, marked, meant }: Pick<Facts, 'figures' | 'typed' | 'marked' | 'meant'>, lines: readonly Lettered[]): Unread[] => [
  ...figures.filter(f => !f.mute && (f.behind || !f.w || !f.h)).map(({ at, behind }): Unread => ({ why: behind ? 'behind' : 'scrolled', at })),
  ...typed.filter(t => !t.drawn).map(({ at, behind, within }): Unread => ({ why: behind ? 'behind' : within ? 'typed' : 'scrolled', at })),
  ...lines.filter(l => !l.drawn).flatMap((l): Unread[] => { const why = whyNot(l); return why ? [{ why, at: l.at }] : [] }),
  ...marked.filter(at => !meantIn(meant[at]?.[0] ?? '')).map((at): Unread => ({ why: 'meant', at })),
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
