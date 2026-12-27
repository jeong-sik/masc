// What of a page can be in a state, such as under a pointer or with a wrong
// value. Of elements that no rule of the styles tells apart one stands for all.
import type { State } from '../protocol.ts'
import type { Region } from './look.ts'
import type { Rule } from './rules.ts'

export interface Able {
  readonly mark: string
  readonly tag: string
  /** Those of its label or its own, or what a picture in it says it shows. */
  readonly words: string
  /** It is written so. The page at rest shows the state then, and is held against the same without it. */
  readonly was: boolean
  /** The mark of what is seen of it, and where that lies. A field that is hidden shows in its label. */
  readonly seat: string
  readonly box: Region
  /** Somebody types into it, so that a blinking line shows the focus. */
  readonly typed: boolean
  /** The pointer becomes a hand over it. */
  readonly hand: boolean
  /** The browser itself says what is wrong with its value, in a bubble, when its form is sent. */
  readonly bubble: boolean
  /** The mark of the nearest one that was found and holds it. */
  readonly around: string | undefined
  /** The marks of those that it stands for. */
  readonly alike: readonly string[]
}

export interface Found {
  /** In the order of the page. */
  readonly able: readonly Able[]
  /** The marks of what can be so and is not drawn at rest, such as a button in a closed dialog, or what lies below the end of a poster. */
  readonly unseen: readonly string[]
}

/** Under this name the page keeps the elements that were found, in their order. */
export const HELD = 'designHeld'

const WAITS: Readonly<Partial<Record<State, RegExp>>> = { hover: /:hover(?![\w-])/g, pressed: /:active(?![\w-])/g }

/** Back from a place in a selector to where this one of several begins, or to the bracket that it stands in. */
function before(selector: string, end: number): string {
  let from = end
  for (let depth = 0; from > 0; from--) {
    const c = selector[from - 1]!
    if (c === ')' || c === ']') depth++
    else if (depth) { if (c === '(' || c === '[') depth-- }
    else if (c === '(' || c === '[' || c === ',') break
  }
  return selector.slice(from, end).trim()
}
/** What the rules wait for a pointer on: `.card:hover b, a:hover` waits on `.card` and on `a`. */
export function waitedOn(rules: readonly Pick<Rule, 'on' | 'selector'>[], state: State): string[] {
  const waits = WAITS[state]
  if (!waits) return []
  const all = rules.filter(r => r.on).flatMap(({ selector }) => [...selector.matchAll(waits)].map(found => before(selector, found.index).replace(waits, '')))
  return [...new Set(all)].filter(Boolean)
}

/** What holds this one and those that it takes the choice from, such as a row of tabs. None for what can be chosen beside all others. Runs inside the page. */
export function choiceAround(e: Element): Element | null {
  const holds = new Map([['tab', '[role="tablist"]'], ['radio', '[role="radiogroup"]'], ['option', '[role="listbox"]'], ['menuitemradio', ':is([role="group"], [role="menu"])']]).get(e.getAttribute('role') ?? '')
  return holds === undefined ? null : e.closest(`${holds}:not([aria-multiselectable="true"])`)
}

/**
 * Finds what can be in the state: the element that is named, or else its field,
 * all that is in it, or what is around it. Without a name, all of the page.
 * `null` when no element has the name. `waited` is what `waitedOn` gives,
 * `styles` the selectors of all rules, and `end` down to where those are
 * wanted. `every` gives all and not one of each kind. Of those that take the
 * choice from each other it still gives one that is chosen and one that is not.
 * Runs inside the page.
 */
export function readAble(state: State, at: string | null, waited: readonly string[], styles: string, end: number, every: boolean, MARK: string, HELD: string): Found | null {
  const PRESSED = 'a[href], button, summary, input:is([type="submit"], [type="button"], [type="reset"], [type="image"]), [role="button"]'
  const CHOSEN = ['checkbox', 'radio', 'switch', 'tab', 'option', 'menuitemcheckbox', 'menuitemradio'].map(role => `[role="${role}"]`).join(', ')
  const NOT_TYPED = ['checkbox', 'radio', 'range', 'color', 'file', 'submit', 'button', 'reset', 'image', 'hidden'].map(type => `[type="${type}"]`).join(', ')
  const ABLE: Readonly<Record<State, string>> = {
    hover: PRESSED, pressed: PRESSED, focus: '*',
    // The list of a select is drawn by the system, and is on no picture.
    open: 'details, dialog, [popover], [popovertarget], [commandfor], [aria-expanded], a[href^="#"]',
    checked: `input:is([type="checkbox"], [type="radio"]), [aria-pressed], ${CHOSEN}`,
    disabled: `button, input:not([type="hidden"]), select, textarea, [role="button"], ${CHOSEN}`,
    wrong: `input:not(${NOT_TYPED}), input:is([type="checkbox"], [type="file"]), select, textarea, [role="textbox"], [role="combobox"], [role="spinbutton"], [role="radiogroup"]`,
  }
  const find = (selector: string): HTMLElement[] => { try { return [...document.querySelectorAll<HTMLElement>(selector)] } catch { return [] } }
  const named = at === null ? undefined : find(`[${MARK}="${at}"]`)[0]
  if (at !== null && !named) return null

  const boxOf = (e: Element): Region => { const r = e.getBoundingClientRect(); return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height } }
  // What is for screen readers alone sits in a box of a pixel, or lies above or left of the page.
  const SPECK = 2
  const isSeen = (e: Element): boolean => {
    const { x, y, width, height } = boxOf(e)
    return width > SPECK && height > SPECK && x + width > 0 && y + height > 0 && e.checkVisibility({ visibilityProperty: true, opacityProperty: true })
  }
  const isTrue = (e: Element, ...names: readonly string[]) => names.some(name => e.getAttribute(name) === 'true')
  /** What opens with it, where that is something else. */
  const goalOf = (e: Element) => document.getElementById(['popovertarget', 'commandfor', 'aria-controls'].map(name => e.getAttribute(name)).find(id => id) ?? e.getAttribute('href')?.slice(1) ?? '')
  const asked = new Set([...find(ABLE[state]), ...waited.flatMap(find)])
  /** Whether something opens there that no button of the page opens. */
  const opens = (e: HTMLElement): boolean => {
    if (/^(close|request-close|hide-popover)$/.test(e.getAttribute('command') ?? '')) return false
    if (e.matches('a[href^="#"]:not([aria-expanded])')) {
      const goal = goalOf(e)
      return !!goal && !isSeen(goal) && !goal.matches('dialog, [popover]')
    }
    const id = CSS.escape(e.getAttribute('id') ?? '')
    return !e.matches('dialog, [popover]') || !id || !find(`[popovertarget="${id}"], [commandfor="${id}"]`).length
  }
  const can = (e: HTMLElement): boolean => {
    switch (state) {
      case 'hover': case 'pressed': return e === named || (asked.has(e) && !e.matches(':disabled') && getComputedStyle(e).pointerEvents !== 'none')
      // A link that leads nowhere says that it can have it, and a frame has it for what is in it.
      case 'focus': return e.tabIndex >= 0 && !e.matches(':disabled, a:not([href], [tabindex]), iframe, object, embed, [inert], [inert] *')
      case 'open': return asked.has(e) && (e === named || opens(e))
      // What is disabled by the fieldset around it is so whatever is written on it.
      case 'disabled': return asked.has(e) && (!e.matches(':disabled') || e.hasAttribute('disabled'))
      case 'checked': case 'wrong': return asked.has(e) && !e.matches(':disabled')
    }
  }
  const isSo = (e: HTMLElement): boolean => {
    switch (state) {
      case 'hover': case 'focus': case 'pressed': return false
      case 'open': return e.matches('details[open], dialog[open]') || isTrue(e, 'aria-expanded')
      case 'checked': return (e instanceof HTMLInputElement && e.checked) || isTrue(e, 'aria-checked', 'aria-selected', 'aria-pressed')
      case 'disabled': return e.hasAttribute('disabled') || isTrue(e, 'aria-disabled')
      case 'wrong': return isTrue(e, 'aria-invalid')
    }
  }
  const chosen = (): readonly HTMLElement[] => {
    const inside = (e: HTMLElement) => [...e.querySelectorAll<HTMLElement>('*')].filter(can)
    if (!named) return inside(document.body)
    if (can(named)) return [named]
    const field = named.closest('label')?.control
    if (field && can(field)) return [field]
    const held = inside(named)
    if (held.length) return held
    for (let e = named.parentElement; e; e = e.parentElement) if (can(e)) return [e]
    return []
  }

  const seatOf = (e: HTMLElement): HTMLElement => {
    if (!(e instanceof HTMLInputElement) || isSeen(e)) return e
    const beside = e.labels?.[0] ?? e.nextElementSibling
    return beside instanceof HTMLElement ? beside : e
  }
  /** What is written in it. A style sheet that stands there is no words. */
  const textOf = (e: Element): string => {
    const texts = document.createTreeWalker(e, NodeFilter.SHOW_TEXT)
    let said = ''
    for (let t = texts.nextNode(); t; t = texts.nextNode()) if (!t.parentElement?.matches('style, script')) said += t.nodeValue ?? ''
    return said
  }
  const wordsOf = (e: HTMLElement): string => {
    const label = e instanceof HTMLInputElement || e instanceof HTMLSelectElement || e instanceof HTMLTextAreaElement ? e.labels?.[0] : undefined
    const said = [e.getAttribute('aria-label'), textOf(label ?? e), e.getAttribute('placeholder'), e.querySelector('[alt]')?.getAttribute('alt')]
    return said.map(t => (t ?? '').replace(/\s+/g, ' ').trim()).find(Boolean) ?? ''
  }
  const keys = new Map<Element, string>()
  /** The same for two that no rule tells apart, but for their places among others: by what the styles ask for, of them and of all that hold them. */
  const keyOf = (e: Element | null): string => {
    if (!e) return ''
    let key = keys.get(e)
    if (key === undefined) {
      const id = e.getAttribute('id') ?? '', classes = (e.getAttribute('class') ?? '').split(/\s+/).filter(name => styles.includes(`.${CSS.escape(name)}`)).sort()
      const own = e.getAttributeNames().filter(name => name === 'type' || name === 'style' || styles.includes(`[${name}`)).map(name => `${name}=${e.getAttribute(name)!}`)
      key = `${keyOf(e.parentElement)} > ${JSON.stringify([e.localName, styles.includes(`#${CSS.escape(id)}`) ? id : '', classes, own])}`
      keys.set(e, key)
    }
    return key
  }

  const choices: (Element | null)[] = []
  /** The same for all of which one can be chosen at a time: radios of one name in one form, or what one element holds. */
  const choiceOf = (e: HTMLElement): string | undefined => {
    const isRadio = e instanceof HTMLInputElement && e.type === 'radio' && e.name !== '', around = isRadio ? e.form : choiceAround(e)
    if (!isRadio && !around) return undefined
    if (!choices.includes(around)) choices.push(around)
    return `${choices.indexOf(around)} ${isRadio ? e.name : ''}`
  }
  const able: Able[] = [], held: HTMLElement[] = [], unseen: string[] = [], kinds = new Map<string, string[]>()
  for (const e of chosen()) {
    const mark = e.getAttribute(MARK), seat = seatOf(e)
    if (mark === null) continue
    // The focus can bring something into view, such as a link that leads past the menu.
    const seen = state === 'focus' ? e.checkVisibility({ visibilityProperty: true }) : isSeen(seat) || (state === 'open' && e.matches('dialog, [popover]'))
    if (!seen) { unseen.push(mark); continue }
    // Two buttons that look the same can open a menu and a dialog.
    const was = isSo(e), choice = state === 'checked' ? choiceOf(e) : undefined
    const key = !every ? `${keyOf(e)} ${was} ${state === 'open' ? keyOf(goalOf(e)) : ''}` : choice === undefined ? mark : `${choice} ${was}`, known = kinds.get(key)
    if (known) { known.push(mark); continue }
    const box = boxOf(seat), alike: string[] = []
    if (box.y >= end) { unseen.push(mark); continue }
    kinds.set(key, alike)
    able.push({
      mark, tag: e.localName, words: wordsOf(e), was, alike, seat: seat.closest(`[${MARK}]`)?.getAttribute(MARK) ?? mark, box,
      around: held.findLast(h => h.contains(e))?.getAttribute(MARK) ?? undefined, hand: getComputedStyle(e).cursor === 'pointer',
      typed: e.matches(`textarea, [contenteditable], input:not(${NOT_TYPED})`),
      bubble: e.matches('form:not([novalidate]) :is([required], [pattern], [type="email"], [type="url"], [type="number"])'),
    })
    held.push(e)
  }
  Reflect.set(globalThis, HELD, held)
  return { able, unseen }
}
readAble.uses = [choiceAround]
