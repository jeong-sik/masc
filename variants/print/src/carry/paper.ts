// What a page needs so that a browser prints it as it shows it. A browser takes
// paper for something else than a screen: always light, divided into sheets, and
// wide enough for whatever stands out at the side. The functions run in the page.
import type { Region } from '../eyes/look.ts'
import { lends } from './behind.ts'

/**
 * Puts the page into one box of its own, and tells whether it is printed as it
 * is seen. Without that box Chromium prints a page smaller when something stands
 * out at its right side (CalculateOverflowShrinkForPrinting in
 * pagination_utils.cc), and moves a line or a picture that crosses its lower edge
 * to a second sheet. A box that does not ask what is in it for its size is never
 * divided: https://www.w3.org/TR/css-contain-2/#containment-size.
 */
export function keepWhole(width: number, height: number): boolean {
  const NEAR = 0.5, SIDES = ['left', 'top', 'right', 'bottom'] as const
  const root = document.documentElement, { body } = document, own = getComputedStyle(root), inner = getComputedStyle(body), box = root.getBoundingClientRect()
  const px = (name: string) => parseFloat(own.getPropertyValue(name)) || 0, fits = root.scrollWidth <= width && root.scrollHeight <= height
  const places = () => [...body.querySelectorAll('*')].flatMap(e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height] })
  const before = places(), was = [root, body].map(e => e.getAttribute('style'))
  // A page takes its ground from the body when the root has none, and so it does with the way that it is written and with what it hides.
  // A root in such a box takes nothing over (css-contain-2, 2), so it is given all of that itself.
  const GROUND = ['background-color', 'background-image', 'background-size', 'background-position', 'background-repeat', 'background-origin', 'background-attachment', 'background-blend-mode', 'image-rendering']
  const takes = lends(), bare = takes && own.backgroundImage === 'none' && own.backgroundColor === 'rgba(0, 0, 0, 0)', free = takes && own.overflowX === 'visible' && own.overflowY === 'visible'
  const ground = bare ? GROUND.map(name => [name, inner.getPropertyValue(name).replace(/currentcolor/gi, inner.color)]) : []
  // What the root leaves free of the sheet becomes a part of it.
  const room = [box.left, box.top, width - box.right, height - box.bottom], wider = SIDES.flatMap((side, i) => (room[i]! > NEAR ? [[`padding-${side}`, `${room[i]! + px(`padding-${side}`)}px`]] : []))
  if (wider.length && SIDES.some(side => px(`border-${side}-width`))) return fits
  const size = [['margin', '0'], ['box-sizing', 'border-box'], ['min-width', `${width}px`], ['max-width', `${width}px`], ['min-height', `${height}px`], ['max-height', `${height}px`], ['contain', 'size layout paint']]
  for (const [name = '', value = ''] of [...ground, ...(takes ? [['direction', inner.direction], ['writing-mode', inner.writingMode]] : []), ...wider, ...size]) root.style.setProperty(name, value, 'important')
  if (bare) body.style.setProperty('background', 'none', 'important')
  if (free) body.style.setProperty('overflow', 'visible', 'important')
  const now = root.getBoundingClientRect(), same = (a: number, b: number) => Math.abs(a - b) < NEAR
  if (same(now.x, 0) && same(now.y, 0) && same(now.width, width) && same(now.height, height) && places().every((n, i) => same(n, before[i]!))) return true
  for (const [i, e] of [root, body].entries()) e.setAttribute('style', was[i] ?? '')
  return fits
}
keepWhole.uses = [lends]

/** Paper as large as the sheet and what is cut off around it, whatever the page itself says of paper. All that is changed for it after this changes at once. */
export function onSheet(width: number, height: number, around: number): void {
  const paper = `{ size: ${width + 2 * around}px ${height + 2 * around}px !important; margin: ${around}px !important }`
  // A rule for the first page wins over one for every page.
  document.head.appendChild(document.createElement('style')).textContent = `@page ${paper} @page :first ${paper} *, ::before, ::after { transition: none !important }`
}

/** Paper is light for every browser (StyleEngine::UpdateColorScheme), so what a page keeps for a dark screen is said without asking for one. */
export function keepDark(): void {
  const ALWAYS = '(min-width: 0px)', NEVER = '(max-width: 0px)'
  const said = (media: string) => media.replace(/\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)/gi, (_, scheme: string) => (scheme.toLowerCase() === 'dark' ? ALWAYS : NEVER))
  const sheets = [...document.styleSheets], lists = sheets.map(sheet => sheet.cssRules)
  for (const { media } of sheets) media.mediaText = said(media.mediaText)
  // The list grows while it is read, by the rules that stand inside others.
  for (const rules of lists) for (const rule of rules) {
    if (rule instanceof CSSMediaRule) rule.media.mediaText = said(rule.media.mediaText)
    if ('cssRules' in rule) lists.push((rule as CSSGroupingRule).cssRules)
  }
  for (const source of document.querySelectorAll('source[media]')) source.setAttribute('media', said(source.getAttribute('media') ?? ''))
  const asks = [...document.querySelectorAll<HTMLElement>('*')].filter(e => /\bdark\b/.test(getComputedStyle(e).colorScheme)), meta = document.querySelector('meta[name="color-scheme" i]')?.getAttribute('content') ?? ''
  for (const e of /\bdark\b/i.test(meta) ? [document.documentElement, ...asks] : asks) e.style.setProperty('color-scheme', 'dark', 'important')
  // A dark page without a ground of its own stands on that of the browser, and paper is white.
  const bare = (e: Element) => { const { backgroundColor, backgroundImage } = getComputedStyle(e); return backgroundColor === 'rgba(0, 0, 0, 0)' && backgroundImage === 'none' }
  if (bare(document.documentElement) && bare(document.body)) document.documentElement.style.setProperty('background-color', 'Canvas', 'important')
}

/** A page beside this one is not there for a sheet of paper. Such links go on looking like links, and are told. */
export function endLinks(): readonly string[] {
  return [...document.links].flatMap(link => {
    const to = link.getAttribute('href') ?? ''
    if (link.origin !== location.origin || to.startsWith('#')) return []
    link.setAttribute('href', '#')
    return [to]
  })
}

/** What an element is called where it has no mark. The ground of a page can be written for its body, and lies beside that. */
export function called(e: Element): string { return !document.body.contains(e) ? 'the page' : `${e.localName}${e.id && `#${e.id}`}${[...e.classList].slice(0, 2).map(name => `.${name}`).join('')}` }

/** Something that is seen: an element, or what is drawn beside it. The shadow of letters comes down to every element inside, so it counts only where some are. */
export interface Shown { readonly e: HTMLElement | SVGElement; readonly part: string; readonly style: CSSStyleDeclaration; readonly what: string; readonly letters: boolean }
export function shown(): readonly Shown[] {
  return [...document.querySelectorAll<HTMLElement | SVGElement>('*')].flatMap(e => (e.checkVisibility({ visibilityProperty: true, opacityProperty: true }) && !e.closest('defs') ? ['', '::before', '::after'] : []).flatMap(part => {
    const style = getComputedStyle(e, part || null), letters = part !== '' || [...e.childNodes].some(n => n instanceof Text && n.data.trim())
    return part && /^(none|normal)$/.test(style.content) ? [] : [{ e, part, style, what: `${called(e)}${part}`, letters }]
  }))
}
shown.uses = [called]

/** How far each shadow of a list is blurred, and whether it is inside. Their lengths are two steps, the blur, and by how much they grow. */
export function blursOf(shadows: string): readonly { readonly blur: number; readonly inner: boolean }[] {
  return shadows.replace(/[a-z-]+\([^()]*\)/g, '').split(',').map(shadow => ({ blur: Number(shadow.match(/-?[\d.]+(?=px)/g)?.[2] ?? 0), inner: shadow.endsWith('inset') }))
}

/** What has a shadow with a blur of more px than this. */
export function softerThan(most: number): readonly string[] {
  return shown().flatMap(({ style, what, letters }) => ([...blursOf(style.boxShadow), ...(letters ? blursOf(style.textShadow) : [])].some(({ blur }) => blur > most) ? [what] : []))
}
softerThan.uses = [shown, blursOf]

/** What has a filter that blurs it by more px than this. */
export function hazierThan(most: number): readonly string[] {
  return shown().flatMap(({ style, what }) => ([...style.filter.matchAll(/\bblur\(([\d.]+)px\)/g)].some(([, px]) => Number(px) > most) ? [what] : []))
}
hazierThan.uses = [shown]

/**
 * What is seen in depth and is coarser in a picture that is so many times as
 * large, with the times that it is drawn larger itself. A browser enlarges the
 * layers that it put a page together from, and of one in perspective it draws no
 * more than five tiles of 256 dots each way (LayerImpl::GetIdealContentsScale in
 * cc), however large the picture is.
 */
export function coarserThan(scale: number): readonly { readonly what: string; readonly times: number }[] {
  const MOST = 5 * (256 - 2)
  const turned = ({ transform, rotate, translate }: CSSStyleDeclaration) => transform.startsWith('matrix3d') || rotate.split(' ').length > 1 || translate.split(' ').length > 2
  /** Seen from near, by its own transform or by that of what holds it. */
  const near = (e: Element): boolean => {
    const { m14, m24, m44 } = new DOMMatrix(getComputedStyle(e).transform), around = e.parentElement
    if (m14 !== 0 || m24 !== 0 || m44 !== 1) return true
    if (!around) return false
    const { perspective, transformStyle } = getComputedStyle(around)
    return perspective !== 'none' || (transformStyle === 'preserve-3d' && near(around))
  }
  return shown().flatMap(({ e, part, style, what }) => {
    const times = Math.max(1, Math.round(MOST / Math.max(e.scrollWidth, e.scrollHeight)))
    return !part && times < scale && turned(style) && near(e) ? [{ what, times }] : []
  })
}
coarserThan.uses = [shown]

/** An element that paper shows in another way, for something in its style. `words`: a filter over words. `emoji`: a filter over one, or its soft shadow, which a browser on a Mac puts too high. */
export interface Odd { readonly what: string; readonly why: 'filter' | 'words' | 'shadow' | 'behind' | 'lighter' | 'emoji' }

export function oddOnPaper(mac: boolean): readonly Odd[] {
  /** One inside a box is told by whoever makes a picture of it. */
  const soft = (shadows: string) => blursOf(shadows).some(({ blur, inner }) => blur > 0 && !inner)
  return shown().flatMap(({ e, part, style, what, letters }): Odd[] => {
    const filtered = style.filter !== 'none', shaded = letters && soft(style.textShadow)
    return [
      ...(filtered ? [{ what, why: !part && e.textContent?.trim() ? 'words' : 'filter' } as const] : []),
      ...(soft(style.boxShadow) || shaded ? [{ what, why: 'shadow' } as const] : []),
      ...(mac && (filtered || shaded) && /\p{RGI_Emoji}/v.test(part ? style.content : e.textContent ?? '') ? [{ what, why: 'emoji' } as const] : []),
      ...(style.backdropFilter && style.backdropFilter !== 'none' ? [{ what, why: 'behind' } as const] : []),
      ...(style.mixBlendMode === 'plus-lighter' ? [{ what, why: 'lighter' } as const] : []),
    ]
  })
}
oddOnPaper.uses = [shown, blursOf]

/** What the smallest element around each of these places is called. */
export function namesAt(places: readonly Region[]): readonly string[] {
  const NEAR = 1.5
  const all = [...document.body.querySelectorAll('*')].flatMap(e => (e.checkVisibility() ? [{ e, box: e.getBoundingClientRect() }] : []))
  return places.map(({ x, y, width, height }) => {
    const around = all.filter(({ box }) => box.left - NEAR <= x && box.top - NEAR <= y && box.right + NEAR >= x + width && box.bottom + NEAR >= y + height)
    const area = ({ box }: (typeof all)[number]) => box.width * box.height
    // Of two that are as large as each other the later one is inside.
    return called(around.length ? around.reduce((least, one) => (area(one) <= area(least) ? one : least)).e : document.documentElement)
  })
}
namesAt.uses = [called]
