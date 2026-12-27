// What lies behind a whole page, such as a gradient on its body. On a screen a
// browser lays it from where the root begins, and on paper from the corner of
// the sheet, wherever the root lies and whatever its style says of that
// (BoxBackgroundPaintContext). In a box of its own it lies where it lay. The
// functions run in the page.
import type { Region } from '../eyes/look.ts'

/** Whether the page takes from its body what its root does not say, such as its ground and what it hides: https://www.w3.org/TR/css-contain-2/#contain-property. */
export function lends(): boolean {
  return [document.documentElement, document.body].map(e => getComputedStyle(e)).every(s => s.contain === 'none' && s.containerType === 'normal' && s.contentVisibility === 'visible')
}

/** Where such a box has to lie, in px from the corner of the sheet, and what of it is outside of the place that its pictures are measured by, clockwise from above. */
export interface Ground { readonly at: Region; readonly border: readonly number[]; readonly padding: readonly number[] }

/** Read while the page is as it was drawn. There is none for a page with nothing behind it but a colour, and under some it has to stay where it is. */
export function groundOf(width: number, height: number): Ground | 'stays' | undefined {
  const root = document.documentElement, own = getComputedStyle(root), bare = own.backgroundImage === 'none' && own.backgroundColor === 'rgba(0, 0, 0, 0)', says = bare && lends() ? getComputedStyle(document.body) : own, SIDES = ['top', 'right', 'bottom', 'left'], px = (name: string) => parseFloat(own.getPropertyValue(name)) || 0
  if (says.backgroundImage === 'none') return undefined
  // It would cover the border and the shadow of the root, and a root that is turned or made larger takes its ground along.
  if (SIDES.some(side => px(`border-${side}-width`)) || own.boxShadow !== 'none' || root.currentCSSZoom !== 1 || [own.transform, own.rotate, own.scale].some(way => way !== 'none')) return 'stays'
  // Whoever says it, it is measured by the root, or by the window where it is held to that.
  const held = says.backgroundAttachment.split(', ').every(to => to === 'fixed'), box = held ? new DOMRect(0, 0, width, height) : root.getBoundingClientRect()
  // It goes on to the edges of the sheet, under a border that is not seen. A border has whole px, so a part of one can lie outside.
  const border = [box.top, width - box.right, height - box.bottom, box.left].map(n => Math.max(0, Math.ceil(n))), [above = 0, right = 0, below = 0, left = 0] = border
  return { at: { x: box.left - left, y: box.top - above, width: left + box.width + right, height: above + box.height + below }, border, padding: SIDES.map(side => (held ? 0 : px(`padding-${side}`))) }
}
groundOf.uses = [lends]

/** Lays it there. Its colour stays with the page, since that is the same everywhere. */
export function layGround({ at, border, padding }: Ground, width: number, height: number): void {
  const LOOKS = ['background-image', 'background-size', 'background-position', 'background-repeat', 'background-blend-mode', 'image-rendering', 'color', 'color-scheme']
  const root = document.documentElement, from = [root, document.body].find(e => getComputedStyle(e).backgroundImage !== 'none')
  if (!from) return
  const px = (n: number) => `${n}px`, box = (into: Element, place: Region, more: readonly (readonly [name: string, value: string])[]) => {
    const e = into.appendChild(document.createElement('page-ground'))
    for (const [name, value] of [['all', 'initial'], ['position', 'absolute'], ['left', px(place.x)], ['top', px(place.y)], ['width', px(place.width)], ['height', px(place.height)], ['box-sizing', 'border-box'], ...more] as const) e.style.setProperty(name, value, 'important')
    return e
  }
  // Below all that a page can put below itself. What stood out of the sheet would make the whole page smaller.
  const sheet = box(root, { x: 0, y: 0, width, height }, [['z-index', '-2147483648'], ['overflow', 'clip']]), off = sheet.getBoundingClientRect(), style = getComputedStyle(from)
  // The root places it, or the window.
  sheet.style.setProperty('left', px(-off.left), 'important')
  sheet.style.setProperty('top', px(-off.top), 'important')
  box(sheet, at, [
    ...LOOKS.map(name => [name, style.getPropertyValue(name)] as const), ['background-origin', style.backgroundOrigin.replaceAll('border-box', 'padding-box')],
    // Its pictures mix with the colour below them only where both are of one element.
    ...(style.backgroundBlendMode.split(', ').some(way => way !== 'normal') ? [['background-color', style.backgroundColor] as const] : []),
    ['border', 'solid transparent'], ['border-width', border.map(px).join(' ')], ['padding', padding.map(px).join(' ')],
  ])
  from.style.setProperty('background-image', 'none', 'important')
}
