// What a browser knows of a control and shows nobody: what is in it now, the
// name that a label gives it, and the parts of a progress bar. Runs inside the
// laid-out page, so it holds everything it uses.
import type { Area, LayoutBox, Style } from './layout.ts'

/** What is in a control now, where its attributes say what it began with, and what an element is called by others: by those that it names, or by the label around it or for it. */
export function stateOf(e: Element): Style {
  const words = (all: Iterable<Element | null>) => [...all].flatMap(one => {
    const copy = one?.cloneNode(true) as Element | undefined
    for (const own of copy?.querySelectorAll('input, select, textarea, button, style, script') ?? []) own.remove()
    return copy?.textContent ?? []
  }).join(' ').replace(/\s+/g, ' ').trim()
  const named = words((e.getAttribute('aria-labelledby') ?? '').split(/\s+/).filter(Boolean).map(id => document.getElementById(id))), label = named || e.getAttribute('aria-label') || words((e as Partial<HTMLInputElement>).labels ?? [])
  return {
    ...(e instanceof HTMLInputElement || e instanceof HTMLTextAreaElement ? { value: e.value } : e instanceof HTMLSelectElement ? { value: e.selectedOptions[0]?.textContent?.trim() ?? '' } : {}),
    ...(e instanceof HTMLInputElement && e.checked ? { checked: '' } : {}), ...(label ? { 'aria-label': label } : {}),
  }
}

type Sets = Readonly<Record<string, string>>
/** The parts of a progress bar: the one behind, and in it the one that shows how far it is. `at` is where the bar lies, `own` is what the page sets for it, and `parts` for these. */
export function barIn(e: HTMLProgressElement, at: Area, own: readonly { readonly sets: Sets }[], parts: readonly { readonly side: string; readonly sets: Sets }[], read: () => Pick<LayoutBox, 'style' | 'asked'>): readonly LayoutBox[] {
  const s = getComputedStyle(e), before = e.getAttribute('style'), usual = `color: ${s.color} !important; font-size: ${s.fontSize} !important`, accent = s.accentColor === 'auto' ? '#0075ff' : s.accentColor
  const [top = 0, right = 0, bottom = 0, left = 0] = ['top', 'right', 'bottom', 'left'].map(side => parseFloat(s.getPropertyValue(`padding-${side}`)) + parseFloat(s.getPropertyValue(`border-${side}-width`)))
  // A browser draws it in its own way, and asks no rule for its parts, until somebody asks for another look, ground or edge.
  const isPlain = s.appearance === 'none' || [...own.flatMap(({ sets }) => Object.keys(sets)), ...e.style].some(p => /^(background|border(?!.*radius))/.test(p)), room = { x: at.x + left, y: at.y + top, w: at.w - left - right, h: at.h - top - bottom }
  /** Nobody can ask what a part wears, so the bar itself wears that for as long as it is read. */
  const part = (side: string, ground: string, share: number, kids: LayoutBox['kids']): LayoutBox => {
    e.style.cssText = `all: initial !important; box-sizing: border-box !important; ${usual}; background: ${ground} !important; border-radius: ${isPlain ? 0 : 99}px !important`
    if (isPlain) for (const { side: its, sets } of parts) if (its === side) for (const [property, value] of Object.entries(sets)) e.style.setProperty(property, value.replace(/\s*!\s*important$/i, ''), 'important')
    const { style: { display: _, ...style }, asked } = read()
    return { tag: side, at: { ...room, w: room.w * share }, style, asked: { ...asked, width: `${share * 100}%`, height: '100%' }, attributes: isPlain ? {} : { appearance: 'auto' }, kids }
  }
  // Without a value nobody knows how far it is, and only the part behind is seen.
  const share = Math.max(0, e.position), all = [part('::-webkit-progress-bar', isPlain ? 'gray' : '#efefef', 1, share ? [part('::-webkit-progress-value', isPlain ? 'green' : accent, share, [])] : [])]
  if (before === null) e.removeAttribute('style'); else e.setAttribute('style', before)
  return all
}
