// What a browser knows of a control and shows nobody: what is in it now, what else
// a list offers, the name that a label gives it, which others go off when it goes
// on, whether anybody can use it, how high a line in it is, the colour of the words
// in an empty field, and the parts of a progress bar. Runs inside the laid-out page,
// so it holds everything it uses.
import type { Area, LayoutBox, Style } from './layout.ts'

/** What is in a control now, where its attributes say what it began with, and what an element is called by others: by those that it names, or by the label around it or for it. `MARK` is the attribute that holds the mark of an element. */
export function stateOf(e: Element, MARK: string): Style {
  const words = (all: Iterable<Element | null>) => [...all].flatMap(one => {
    const copy = one?.cloneNode(true) as Element | undefined
    for (const own of copy?.querySelectorAll('input, select, textarea, button, style, script') ?? []) own.remove()
    return copy?.textContent ?? []
  }).join(' ').replace(/\s+/g, ' ').trim()
  // A button is called by its words before its title, and a field has none of its own.
  const isFilled = e.matches('select, textarea, input:not([type=submit], [type=button], [type=reset], [type=image])')
  const named = words((e.getAttribute('aria-labelledby') ?? '').split(/\s+/).filter(Boolean).map(id => document.getElementById(id))), label = named || e.getAttribute('aria-label') || words((e as Partial<HTMLInputElement>).labels ?? []) || (isFilled && e.getAttribute('title'))
  // Of all radios with one name a browser lets one be on in every form, and one outside of them.
  const radio = e instanceof HTMLInputElement && e.type === 'radio' ? e : undefined, forms = radio?.name ? [...new Set([...document.querySelectorAll<HTMLInputElement>('input[type="radio" i]')].filter(one => one.name === radio.name).map(one => one.form))] : []
  const isShut = e.matches(':disabled'), around: Element[] = []
  if (isShut || e.closest('[aria-disabled="true"]')) for (let one: Element | null = e; one; one = one.parentElement) around.push(one)
  // What takes a control away from people: itself, a fieldset around it for a browser, but for what is in the first legend of that, and any element for those who do not see the page.
  const by = around.find((one, i) => one.getAttribute('aria-disabled') === 'true' || (isShut && one.hasAttribute('disabled') && (one === e || (one.localName === 'fieldset' && one.querySelector(':scope > legend') !== around[i - 1]))))
  return {
    // It can be written in capitals.
    ...(e instanceof HTMLInputElement && e.hasAttribute('type') ? { type: e.type } : {}),
    // A browser draws nothing of one that has no look, and leaves all of it to the styles of the page.
    ...((e instanceof HTMLInputElement || e instanceof HTMLSelectElement) && getComputedStyle(e).appearance === 'none' ? { appearance: 'none' } : {}),
    // A radio whose page gives it no value has the same one as all of these.
    ...(radio && !radio.hasAttribute('value') ? { value: '' } : e instanceof HTMLInputElement || e instanceof HTMLTextAreaElement ? { value: e.value } : e instanceof HTMLSelectElement ? { value: e.selectedOptions[0]?.label.trim() ?? '' } : {}),
    // What a list offers can stand there under names.
    ...(e instanceof HTMLSelectElement && e.querySelector('optgroup') ? { grouped: '' } : {}),
    // Where several radios of one group say that they are on, only the last one is.
    ...(e instanceof HTMLInputElement && e.checked ? { checked: '' } : {}), ...(radio && forms.length ? { among: `${forms.indexOf(radio.form)} ${radio.name}` } : {}), ...(label ? { 'aria-label': label } : {}),
    // By the mark of the nearest that does it.
    ...(by ? { disabled: by.getAttribute(MARK) ?? '' } : {}),
  }
}

/** What somebody can choose in a list that opens where they touch it. None for one that lies open. */
export function offersOf(e: Element): readonly string[] | undefined {
  if (!(e instanceof HTMLSelectElement) || e.multiple || e.size > 1) return undefined
  return [...e.options].filter(one => !one.matches(':disabled') && !one.hidden).map(one => one.label.trim())
}

/** What of these styles is seen. A box to tick and a slider that a browser draws have neither a ground nor an edge, whatever the styles say. */
export function seenOf(e: Element, style: Style): Style {
  if (!(e instanceof HTMLInputElement) || !/^(checkbox|radio|range)$/.test(e.type) || getComputedStyle(e).appearance === 'none') return style
  return Object.fromEntries(Object.entries(style).filter(([property]) => !/^(background|border)-/.test(property)))
}

type Sets = Readonly<Record<string, string>>
/** Nobody can ask what a part of a control wears, so the control itself wears that for as long as it is read. */
export function asWorn<T>(e: HTMLElement, css: string, sets: readonly Sets[], read: () => T): T {
  const before = e.getAttribute('style')
  e.style.cssText = css
  // One that goes over to its colour would be read before it has that.
  for (const one of sets) for (const [property, value] of Object.entries(one)) if (!property.startsWith('transition')) e.style.setProperty(property, value.replace(/\s*!\s*important$/i, ''), 'important')
  const is = read()
  if (before === null) e.removeAttribute('style'); else e.setAttribute('style', before)
  return is
}

/** How high a line of the words in a control is, where no style says it. That hangs on the fonts that draw them, and nobody can ask for it. So the control is as high as it makes itself for as long as it is read, with nothing around its words. */
export function lineOf(e: Element): number | undefined {
  const isList = e instanceof HTMLSelectElement && !e.multiple && e.size <= 1, isWritten = e instanceof HTMLTextAreaElement || (e instanceof HTMLInputElement && !/^(checkbox|radio|range|color|file|image|hidden)$/.test(e.type))
  if (!(isList || isWritten) || getComputedStyle(e).lineHeight !== 'normal') return undefined
  // A list that a browser draws keeps 1 px free above its words and below them, whatever the styles say.
  const rows = e instanceof HTMLTextAreaElement ? e.rows : 1, room = isList && getComputedStyle(e).appearance !== 'none' ? 2 : 0
  const high = asWorn(e, `${e.getAttribute('style') ?? ''}; height: max-content !important; min-height: 0 !important; max-height: none !important; flex: none !important; field-sizing: fixed !important; padding: 0 !important; border: 0 !important`, [], () => (e.getBoundingClientRect().height - room) / rows)
  return high > 0 ? high : undefined
}
lineOf.uses = [asWorn]

/** The colour of the words that show in an empty field. `sets` is what the page has for them. */
export function hintOf(e: HTMLElement, sets: readonly Sets[], hex: (css: string) => string): string {
  return asWorn(e, 'color: #757575 !important', sets, () => {
    const { color, opacity } = getComputedStyle(e)
    e.style.setProperty('color', `color-mix(in srgb, ${color} ${Number(opacity) * 100}%, transparent)`, 'important')
    return hex(getComputedStyle(e).color)
  })
}
hintOf.uses = [asWorn]

/** The parts of a progress bar: the one behind, and in it the one that shows how far it is. `at` is where the bar lies, `own` is what the page sets for it, and `parts` for these. */
export function barIn(e: HTMLProgressElement, at: Area, own: readonly { readonly sets: Sets }[], parts: readonly { readonly side: string; readonly sets: Sets }[], read: () => Pick<LayoutBox, 'style' | 'asked'>): readonly LayoutBox[] {
  const s = getComputedStyle(e), usual = `all: initial !important; box-sizing: border-box !important; color-scheme: ${s.colorScheme} !important; color: ${s.color} !important; font-size: ${s.fontSize} !important`
  const [top = 0, right = 0, bottom = 0, left = 0] = ['top', 'right', 'bottom', 'left'].map(side => parseFloat(s.getPropertyValue(`padding-${side}`)) + parseFloat(s.getPropertyValue(`border-${side}-width`)))
  // A browser draws it in its own way, and asks no rule for its parts, until somebody asks for another look, ground or edge.
  const isPlain = s.appearance === 'none' || [...own.flatMap(({ sets }) => Object.keys(sets)), ...e.style].some(p => /^(background|border(?!.*radius))/.test(p)), room = { x: at.x + left, y: at.y + top, w: at.w - left - right, h: at.h - top - bottom }
  const part = (side: string, css: string, its: Area, asks: Style, kids: LayoutBox['kids']): LayoutBox => {
    const { style: { display: _, ...style }, asked } = asWorn(e, `${usual}; ${css}`, isPlain ? parts.filter(one => one.side === side).map(({ sets }) => sets) : [], read)
    return { tag: side, at: its, style, asked: { ...asked, ...asks }, attributes: {}, kids }
  }
  // Without a value nobody knows how far it is, and only the part behind is seen. One that has not begun has a part of no width.
  const share = e.position, valued = (ground: string, its: Area) => (share >= 0 ? [part('::-webkit-progress-value', `background: ${ground} !important`, { ...its, w: its.w * share }, { width: `${share * 100}%`, height: '100%' }, [])] : [])
  if (isPlain) return [part('::-webkit-progress-bar', 'background: gray !important', room, { width: '100%', height: '100%' }, valued('green', room))]
  // Its own way is half as high as the bar, with round ends and a fine edge over all of it: ui/native_theme/native_theme_base.cc.
  const half = room.h / 2, lies = { ...room, y: room.y + half / 2, h: half }, edge = part('::edge', 'position: absolute !important; inset: 0 !important; border: 1px solid light-dark(#76767680, #858585) !important; border-radius: 40px !important', lies, {}, [])
  return [part('::-webkit-progress-bar', `position: relative !important; margin: ${half / 2}px 0 !important; border-radius: 40px !important; overflow: hidden !important; background: light-dark(#efefef, #3b3b3b) !important`, lies, { width: '100%', height: `${half}px` }, [...valued(s.accentColor === 'auto' ? 'light-dark(#0075ff, #99c8ff)' : s.accentColor, lies), edge])]
}
barIn.uses = [asWorn]
