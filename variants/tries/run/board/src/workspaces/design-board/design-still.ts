/**
 * Brings a page in an iframe to where the engine drew it (tools/design/src/eyes): at rest, on the screen of its frame, and
 * unscrolled. The page runs no script, so all of this is done from outside. What cannot be brought there is told, and then
 * its picture stays alone.
 */

import { err, ok, type Result } from '../../lib/result'
import type { Shot } from './design-answers'

/** What a page is laid out on. */
export interface Screen {
  readonly width: number
  /** What it shows at once, which is what 100vh is. */
  readonly height: number
  /** A poster or a card ends where its frame ends. */
  readonly fixed: boolean
  readonly dark: boolean
  /** Fingers touch it, and nothing hovers over it. */
  readonly touched: boolean
}

// As tools/design/src/frames.ts has them. design-still.test.mjs holds the two against each other.
const PHONE = 700
const PHONE_HEIGHT = 844
const DESK_HEIGHT = 900

export function screenOf({ frame, width }: Pick<Shot, 'frame' | 'width'>): Screen {
  const written = /^\d+x(\d+)/.exec(frame)
  const phone = written === null && width < PHONE
  return {
    width, height: written !== null ? Number(written[1]) : phone ? PHONE_HEIGHT : DESK_HEIGHT,
    fixed: written !== null, dark: frame.endsWith(' dark'), touched: phone,
  }
}

/** The engine draws no more rows of a page (tools/design/src/eyes/look.ts). */
const TALLEST = 16_000

/** Marks what is tied to the screen, in a window that shows a lower part of the page. */
const AWAY = 'data-db-away'

/** What the engine tells its browser for every page (`drawAll` in rest.ts and the flags in browser.ts), and what `showFrom` needs. */
const AT_REST = `
  *:not([hidden]) { content-visibility: visible !important }
  *, ::before, ::after, ::backdrop { animation-trigger: none !important; scrollbar-width: none !important }
  :root {
    image-animation: stopped !important; -webkit-text-size-adjust: 100% !important;
    scroll-behavior: auto !important; scroll-snap-type: none !important;
  }
  [${AWAY}] { opacity: 0 !important; transition: none !important }`

const OF_THE_DEVICE = /\(\s*(?:any-)?(hover|pointer|prefers-color-scheme|prefers-reduced-motion)\s*(?::\s*([a-z-]+)\s*)?\)/gi
const ALWAYS = '(min-width: 0px)'
const NEVER = '(max-width: 0px)'

/** A media query with what it asks about the hand, light and dark, and moving things answered as the engine's browser answers, whatever the person holds and has set. */
export function answered(media: string, { dark, touched }: Pick<Screen, 'dark' | 'touched'>, isTried = false): string {
  const has: Readonly<Record<string, string | undefined>> = {
    hover: touched ? 'none' : 'hover', pointer: touched ? 'coarse' : 'fine',
    'prefers-color-scheme': dark ? 'dark' : 'light',
    // Whoever tries a page out sees things move, and has told the browser whether they may.
    'prefers-reduced-motion': isTried ? undefined : 'no-preference',
  }
  return media.replace(OF_THE_DEVICE, (whole: string, asked: string, value?: string) => {
    const is = has[asked.toLowerCase()]
    if (is === undefined) return whole
    return (value === undefined ? is !== 'none' && is !== 'no-preference' : value.toLowerCase() === is) ? ALWAYS : NEVER
  })
}

type Rule = Partial<Pick<CSSMediaRule, 'media' | 'cssRules'> & Pick<CSSStyleRule, 'selectorText'>>

/** Sheets, and all the rules in them, one inside the other. */
export function* rulesIn(all: Iterable<unknown>): Generator<Rule> {
  for (const one of all) {
    const rule = one as Rule
    yield rule
    if (rule.cssRules !== undefined) yield* rulesIn(rule.cssRules)
  }
}

/** Answers all the media queries of a page as `answered` does. */
export function answerMedia(page: Document, screen: Screen, isTried = false): void {
  for (const { media } of rulesIn(page.styleSheets)) {
    if (media === undefined) continue
    const text = answered(media.mediaText, screen, isTried)
    if (text !== media.mediaText) media.mediaText = text
  }
  // A picture can have one file for a light page and one for a dark one.
  for (const source of page.querySelectorAll('source')) {
    const text = answered(source.media, screen, isTried)
    if (text !== source.media) source.media = text
  }
}

function fix(element: HTMLElement, styles: Readonly<Record<string, string>>): void {
  for (const [name, value] of Object.entries(styles)) element.style.setProperty(name, value, 'important')
}

/** What says that it comes both light and dark comes as its frame is. Chrome would ask the person's system, and not the iframe. */
export function chooseColours(view: Window, dark: boolean): void {
  const colours = dark ? 'dark' : 'light'
  const hasBoth = (said: string) => /\blight\b/.test(said) && /\bdark\b/.test(said)
  for (const meta of view.document.querySelectorAll<HTMLMetaElement>('meta[name="color-scheme" i]')) {
    if (hasBoth(meta.content)) meta.content = colours
  }
  for (const element of view.document.querySelectorAll<HTMLElement>('*')) {
    if (hasBoth(view.getComputedStyle(element).colorScheme)) fix(element, { 'color-scheme': colours })
  }
}

/** What never ends is drawn in the first quarter of its round in which it shows most. */
function stopAtBest(view: Window, moving: Animation): void {
  const effect = moving.effect as KeyframeEffect | null
  const { delay = 0, duration } = effect?.getTiming() ?? {}
  const quarter = typeof duration === 'number' ? duration / 4 : 0
  const go = (to: number) => { moving.currentTime = delay + quarter * to }
  moving.pause()
  const shown = [0, 1, 2, 3].map(to => {
    go(to)
    return effect?.target ? Number(view.getComputedStyle(effect.target, effect.pseudoElement).opacity) : 1
  })
  go(shown.indexOf(Math.max(...shown)))
}

/** What changes with the end of one thing can begin to move then, and so on down. */
const DEEPEST = 20
/** In seconds. So late in a drawing all has ended that ends. */
const LATE = 600

/** Entrances are drawn as they end. Tells what moves by something else than the time. */
function settle(view: Window): string | null {
  const page = view.document
  for (let round = 0; round < DEEPEST; round++) {
    for (const moving of page.getAnimations()) {
      // Its author stopped it, or it was stopped here.
      if (moving.playState === 'paused' || moving.timeline === null) continue
      if (moving.timeline !== page.timeline) return 'something on it moves with the scroll'
      try { moving.finish() } catch { stopAtBest(view, moving) }
    }
    if (!page.getAnimations().some(({ playState }) => playState === 'running')) break
  }
  for (const drawing of page.querySelectorAll('svg')) {
    if (drawing.querySelector('[repeatCount="indefinite"], [repeatDur="indefinite"]') !== null) return 'a drawing on it moves without an end'
    drawing.pauseAnimations()
    drawing.setCurrentTime(LATE)
  }
  return null
}

/** What sticks to the window would stick to each of the many windows. It is laid where it is while nobody has scrolled. */
function unstick(sticky: readonly HTMLElement[]): string | null {
  const stood = sticky.map(element => element.getBoundingClientRect())
  for (const element of sticky) fix(element, { position: 'relative', inset: 'auto', isolation: 'isolate' })
  for (const [index, element] of sticky.entries()) {
    const { left, top } = stood[index]!
    const now = element.getBoundingClientRect()
    fix(element, { left: `${left - now.left}px`, top: `${top - now.top}px` })
    const then = element.getBoundingClientRect()
    if (Math.abs(then.left - left) > 1 || Math.abs(then.top - top) > 1) return 'something on it sticks where it cannot be laid'
  }
  return null
}

/** A page at rest in its window. */
export interface Still {
  readonly view: Window
  /** What stays where it is on the screen while the page is scrolled. The engine drew it once, at the top. */
  readonly tied: readonly Element[]
}

/** Shows the page from this row on. False where the page does not go there. */
export function showFrom({ view, tied }: Still, top: number): boolean {
  view.scrollTo({ top, behavior: 'instant' })
  for (const element of tied) element.toggleAttribute(AWAY, top > 0)
  return Math.abs(view.scrollY - top) < 1
}

/** The page in this window as the engine drew it, or why it is another one here. */
export async function bringToRest(view: Window, shot: Pick<Shot, 'frame' | 'width' | 'height'>): Promise<Result<Still, string>> {
  const page = view.document
  const screen = screenOf(shot)
  const sheet = new (view as Window & typeof globalThis).CSSStyleSheet()
  sheet.replaceSync(AT_REST)
  page.adoptedStyleSheets = [sheet]
  answerMedia(page, screen)
  chooseColours(view, screen.dark)

  const moves = settle(view)
  if (moves !== null) return err(moves)
  // A font is fetched when words are laid out in it.
  page.body.getBoundingClientRect()
  await page.fonts.ready

  if (view.innerWidth !== screen.width || view.innerHeight !== screen.height) {
    return err(`its window is ${view.innerWidth}x${view.innerHeight} and not ${screen.width}x${screen.height}`)
  }
  const height = Math.min(TALLEST, screen.fixed ? screen.height : Math.max(screen.height, page.documentElement.scrollHeight))
  if (height !== shot.height) return err(`it is ${height}px high here and ${shot.height}px on its picture`)

  const fixed: HTMLElement[] = []
  const sticky: HTMLElement[] = []
  for (const element of page.querySelectorAll<HTMLElement>('*')) {
    for (const part of ['', '::before', '::after']) {
      const { position, backgroundAttachment, backgroundImage, content } = view.getComputedStyle(element, part)
      if (part !== '' && content === 'none') continue
      if (backgroundImage !== 'none' && backgroundAttachment.includes('fixed')) return err('a background on it stays while it is scrolled')
      if (position !== 'fixed' && position !== 'sticky') continue
      if (part !== '') return err('something that only its styles put there stays while it is scrolled')
      ;(position === 'fixed' ? fixed : sticky).push(element)
    }
  }
  const stuck = unstick(sticky)
  if (stuck !== null) return err(stuck)
  // What is fixed inside something with a transform goes with the page all the same.
  const stood = fixed.map(element => element.getBoundingClientRect().top)
  view.scrollTo({ top: 1, behavior: 'instant' })
  const tied = fixed.filter((element, index) => element.getBoundingClientRect().top === stood[index])
  return ok({ view, tied })
}
