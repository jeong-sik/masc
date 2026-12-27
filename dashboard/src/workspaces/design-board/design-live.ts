/**
 * Makes a page in an iframe ready to be tried out: on the screen of its frame, from the row at which its picture was looked
 * at, and with nothing on it that leads away. The page runs no script, so all of this is done from outside, and once. Nobody
 * can listen to what is done there later: WebKit calls no listener in a page that may run no scripts, not even one of ours.
 */

import { answerMedia, chooseColours, rulesIn, type Screen } from './design-still'

/** What an iframe has for an address when its page was written into it (`srcdoc`). */
const HERE = 'about:srcdoc'
const DRAWING = 'http://www.w3.org/2000/svg'

/**
 * A selector for links by the places that they lead to, which `keepHere` writes anew. Tabs without a script mark the open
 * one so. What asks how the address ends finds them as before.
 */
export const findingPlaces = (selector: string): string => selector.replace(/(\[href[~|^]?=")#/g, `$1${HERE}#`)

/**
 * Every link and every form that leads away asks for a window of its own, and the sandbox opens none. A place on the page
 * gets the address of the page before it. Without that it would be a place of the dashboard: what is written into an iframe
 * takes its addresses from what is around it.
 */
export function keepHere(page: Document): void {
  // Said once for all of them. Written on each, it would be seen by a style that marks what opens in a new window.
  const base = page.createElement('base')
  base.setAttribute('target', '_blank')
  page.head.prepend(base)
  for (const link of page.querySelectorAll('a, area')) {
    const name = link.hasAttribute('href') ? 'href' : 'xlink:href'
    const to = link.getAttribute(name)?.trim()
    if (to?.startsWith('#')) {
      link.setAttribute(name, HERE + to)
      link.setAttribute('target', '_self')
    } else if (link.hasAttribute('target') || link.namespaceURI === DRAWING) link.setAttribute('target', '_blank')
  }
  // The policies hold a form back in any case. But where it asked for this window, Chrome shows that something was blocked,
  // and shows it in the place of the page.
  for (const form of page.querySelectorAll('form[target]')) form.setAttribute('target', '_blank')
  for (const key of page.querySelectorAll('[formtarget]')) key.setAttribute('formtarget', '_blank')
  for (const rule of rulesIn(page.styleSheets)) {
    if (rule.selectorText?.includes('[href')) rule.selectorText = findingPlaces(rule.selectorText)
  }
}

/** While the page is made ready nothing on it moves: neither what comes in with it nor what we change. */
const HELD = '*, ::before, ::after, ::backdrop { animation: none !important; transition: none !important }'

export async function bringToLife(view: Window, screen: Screen, from: number): Promise<void> {
  const page = view.document
  const held = new (view as Window & typeof globalThis).CSSStyleSheet()
  held.replaceSync(HELD)
  page.adoptedStyleSheets = [held]
  answerMedia(page, screen, true)
  chooseColours(view, screen.dark)
  keepHere(page)
  // A scroll bar that takes room would make the page narrower than its frame. A wheel, a key and a finger need none.
  const root = page.documentElement
  if (root.clientWidth < view.innerWidth) root.style.setProperty('scrollbar-width', 'none')
  // A font is fetched when words are laid out in it.
  page.body.getBoundingClientRect()
  await page.fonts.ready
  view.scrollTo({ top: from, behavior: 'instant' })
  // From here on it is seen, and begins.
  page.adoptedStyleSheets = []
  for (const drawing of page.querySelectorAll('svg')) drawing.setCurrentTime(0)
}
