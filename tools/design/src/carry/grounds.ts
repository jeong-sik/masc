// The grounds of a page that Chromium cannot put into a PDF as they are, and
// pictures in their place that are fine enough for paper. What repeats itself it
// draws once, with 72 dots to an inch, and repeats that (GeneratedImage::DrawPattern
// and Pattern::CreateShader), so the dots of a dotted ground come out as crosses.
// A gradient goes into a PDF as one through sRGB, however its colours meet on the
// screen. The functions run in the page.
import { called } from './paper.ts'

/** Something that is a picture on paper now, as a whole or what it is filled with, and how fine it is there. */
export interface Raised { readonly what: string; readonly whole: boolean; readonly dots: number }

/** The parts of a list in a style. No comma in brackets or in quotes ends one. */
export function listed(list: string): string[] {
  const all: string[] = []
  let depth = 0, from = 0, quote = ''
  for (let i = 0; i <= list.length; i++) {
    const c = list[i]
    if (c === undefined || (c === ',' && !depth && !quote)) { all.push(list.slice(from, i).trim()); from = i + 1 }
    else if (quote) { if (c === '\\') i++; else if (c === quote) quote = '' }
    else if (c === '"' || c === "'") quote = c
    else if (c === '(') depth++
    else if (c === ')') depth--
  }
  return all
}

function stopsOf(gradient: string): string[] { return listed(gradient.slice(gradient.indexOf('(') + 1, gradient.lastIndexOf(')'))) }
stopsOf.uses = [listed]

/** Two of its colours meet in one place, or as good as. */
function hasEdges(gradient: string): boolean {
  const SAME = 0.5, at = stopsOf(gradient).map(stop => /\)\s+(-?[\d.]+)(px|%|deg)$/.exec(stop))
  // A colour that is said to begin before the one ahead of it begins where that one ends.
  return at.some((one, i) => { const next = at[i + 1]; return one && next && (Number(next[1]) === 0 || (one[2] === next[2] && Number(next[1]) - Number(one[1]) <= SAME)) })
}
hasEdges.uses = [stopsOf]

/** Whether somebody would see that a PDF joins its colours through sRGB. */
function meetsElsewhere(gradient: string): boolean {
  const SEEN = 4, stops = stopsOf(gradient), colours = stops.flatMap(stop => /^[a-z-]+\([^()]*\)/.exec(stop) ?? [])
  // Two colours of the old kind meet in sRGB, and any other two in Oklab, unless the gradient says where (css-color-4, 12.1).
  const space = /\bin ([a-z\d-]+(?: \w+ hue)?)/.exec(stops[0] ?? '')?.[1] ?? (colours.every(c => c.startsWith('rgb')) ? 'srgb' : 'oklab')
  if (space === 'srgb') return false
  const swatch = document.head.appendChild(document.createElement('i')), pen = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const between = (one: string, other: string, way: string) => {
    swatch.style.color = `color-mix(in ${way}, ${one}, ${other})`
    pen.clearRect(0, 0, 1, 1); pen.fillStyle = getComputedStyle(swatch).color; pen.fillRect(0, 0, 1, 1)
    const [r = 0, g = 0, b = 0, a = 0] = pen.getImageData(0, 0, 1, 1).data
    return [...[r, g, b].map(n => (n * a) / 255), a]
  }
  const found = colours.slice(1).some((colour, i) => { const there = between(colours[i]!, colour, space), here = between(colours[i]!, colour, 'srgb'); return there.some((n, c) => Math.abs(n - here[c]!) > SEEN) })
  swatch.remove()
  return found
}
meetsElsewhere.uses = [stopsOf]

/** The size that a drawing gives itself, or only how wide it is for its height, or neither. */
interface Own { readonly width: number; readonly height: number; readonly sized: boolean }

/** None for one that cannot be read, or that measures itself in something else than px. */
function sizeIn(address: string): Own | undefined {
  try {
    const [, coded, body = ''] = /^data:[^,]*?(;base64)?,(.*)$/s.exec(address) ?? []
    const root = new DOMParser().parseFromString(coded ? atob(body) : decodeURIComponent(body), 'image/svg+xml').documentElement
    const [width, height] = ['width', 'height'].map(name => root.getAttribute(name)?.trim() ?? '100%'), [, , across = 0, down = 0] = (root.getAttribute('viewBox') ?? '').trim().split(/[\s,]+/).map(Number)
    if (width!.endsWith('%') && height!.endsWith('%')) return { width: across, height: down, sized: false }
    return [width!, height!].every(n => /^[\d.]+(px)?$/.test(n)) ? { width: parseFloat(width!), height: parseFloat(height!), sized: true } : undefined
  } catch { return undefined }
}

/** One tile of a layer in px, whether it is smaller than what it is measured by, and whether more than one of them is seen. */
interface Tile { readonly width: number; readonly height: number; readonly small: boolean; readonly repeated: boolean }

/** `own` is the size of the picture itself, which a gradient does not have. None where the size has to be reckoned from a formula. */
function tileOf(style: CSSStyleDeclaration, kind: string, layer: number, own: Own): Tile | undefined {
  const SAME = 0.5, START = ['left', 'top'], END = ['right', 'bottom']
  const of = (name: string) => { const all = listed(style.getPropertyValue(`${kind}-${name}`)); return all[layer % all.length] ?? '' }, px = (name: string) => parseFloat(style.getPropertyValue(name)) || 0
  /** How far in from the border of the box this area of it begins, or ends. */
  const inset = (area: string, sides: readonly string[]) => sides.map(side => (/^(padding|content)-box$/.test(area) ? px(`border-${side}-width`) : 0) + (area === 'content-box' ? px(`padding-${side}`) : 0))
  const around = [inset('content-box', START), inset('content-box', END)], whole = ['width', 'height'].map((name, i) => parseFloat(style.getPropertyValue(name)) + (style.boxSizing === 'border-box' ? 0 : around[0]![i]! + around[1]![i]!))
  // Nothing is painted under a border that hides it.
  const hidden = (sides: readonly string[]) => sides.map(side => (/^(solid|double|groove|ridge|inset|outset)$/.test(style.getPropertyValue(`border-${side}-style`)) && !/rgba\(|\//.test(style.getPropertyValue(`border-${side}-color`)) ? px(`border-${side}-width`) : 0))
  const [origin, clip, size] = [of('origin'), of('clip'), of('size')], fixed = of('attachment') === 'fixed', inner = /^(padding|content)-box$/.test(clip), from = inset(origin, START)
  const area = fixed ? [innerWidth, innerHeight] : whole.map((n, i) => n - from[i]! - inset(origin, END)[i]!), [wide = 0, high = 0] = area, ratio = own.width / own.height
  const first = (inner ? inset(clip, START) : hidden(START)).map((n, i) => (fixed ? 0 : n - from[i]!)), last = fixed ? area : (inner ? inset(clip, END) : hidden(END)).map((n, i) => whole[i]! - n - from[i]!)
  const fitted = (cover: boolean): readonly [number, number] => { if (!ratio) return [wide, high]; const n = cover === wide / high > ratio ? wide : high * ratio; return [n, n / ratio] }
  const length = (text: string, all: number) => (text === 'auto' ? undefined : parseFloat(text) * (text.endsWith('%') ? all / 100 : 1)), [across = 'auto', down = 'auto'] = size.split(' ')
  const w = length(across, wide), h = length(down, high)
  const [width, height]: readonly [number, number] = /cover|contain/.test(size) ? fitted(size === 'cover') : w === undefined && h === undefined ? (own.sized ? [own.width, own.height] : fitted(false)) : [w ?? ((ratio && h! * ratio) || wide), h ?? ((ratio && w! / ratio) || high)]
  if (size.includes('(') || !(width > 0 && height > 0)) return undefined
  const tile = [width, height], repeat = of('repeat'), [x, y = x] = repeat === 'repeat-x' ? ['repeat', 'no-repeat'] : repeat === 'repeat-y' ? ['no-repeat', 'repeat'] : repeat.split(' ')
  const ways = [x, y].flatMap((way, i) => (way === 'no-repeat' ? [] : [i])), places = of('position').split(/\s+(?![^(]*\))/)
  /** Where the first tile begins. A place in % is a share of the room that a tile leaves. */
  const begins = (i: number) => { const at = places[i] ?? '', share = /-?[\d.]+(?=%)/.exec(at)?.[0] ?? 0, [, sign = '', more = 0] = /([+-]?)\s*([\d.]+)px/.exec(at) ?? []; return ((area[i]! - tile[i]!) * Number(share)) / 100 + Number(`${sign}${more}`) }
  return { width, height, small: ways.some(i => tile[i]! < area[i]! - SAME), repeated: ways.some(i => begins(i) > first[i]! + SAME || begins(i) + tile[i]! < last[i]! - SAME) }
}
tileOf.uses = [listed]

/** One tile as a picture. A canvas that is read back is drawn by the processor, so it is the same each time. */
async function pictureOf(image: string, { width, height }: Tile, colour: string, edges: boolean): Promise<{ readonly address: string; readonly dots: number }> {
  // A screen has 96 dots to an inch, and this makes 384. A gradient without edges needs no more than 154.
  const FINE = 4, SMOOTH = 1.6, MOST = 16_000_000, INCH = 96, scale = Math.min(edges ? FINE : SMOOTH, Math.sqrt(MOST / (width * height)))
  const dotsIn = (n: number) => Math.max(1, Math.round(n * scale)), across = dotsIn(width), down = dotsIn(height)
  // A box ends at a whole px, so one that is not whole goes on into the next tile.
  const [wide, high] = [width, height].map(n => (Number.isInteger(n) ? n : Math.ceil(n) + 1))
  const style = `width:${wide}px;height:${high}px;color:${colour};background:${image} 0 0/${width}px ${height}px`.replace(/[&<"]/g, c => `&#${c.charCodeAt(0)};`)
  const drawing = `<svg xmlns="http://www.w3.org/2000/svg" width="${across}" height="${down}" viewBox="0 0 ${width} ${height}" preserveAspectRatio="none"><foreignObject width="100%" height="100%"><div xmlns="http://www.w3.org/1999/xhtml" style="${style}"></div></foreignObject></svg>`
  const drawn = Object.assign(new Image(), { src: `data:image/svg+xml,${encodeURIComponent(drawing)}` }), canvas = Object.assign(document.createElement('canvas'), { width: across, height: down })
  await drawn.decode()
  canvas.getContext('2d', { willReadFrequently: true })!.drawImage(drawn, 0, 0)
  return { address: canvas.toDataURL('image/png'), dots: Math.round(Math.min(across / width, down / height) * INCH) }
}

/**
 * Puts them there, and tells where. On a Mac a gradient that fades is one of
 * those pictures of 72 dots too, whether it repeats itself or not
 * (metafile_utils.cc). With `fading` those that have edges are looked for as well.
 */
export async function raise(fading: boolean): Promise<readonly Raised[]> {
  // A filter that changes nothing makes something a picture of 300 dots to an inch, as Skia makes everything under a filter.
  const NOTHING = 'drop-shadow(0 0 0 #0000)', FILTERED = 300
  // The letters of an emoji are pictures of 64 px in a PDF. From this size of letters on that shows.
  const EMOJI = /^\s*(?:\p{RGI_Emoji}\s*)+$/v, LARGE = 40
  const FADES = /rgba\(|\/\s*[\d.]+%?\s*\)/, found: Raised[] = [], rules: string[] = []
  for (const e of document.querySelectorAll<HTMLElement | SVGElement>('*')) {
    if (!e.checkVisibility({ visibilityProperty: true, opacityProperty: true })) continue
    const own = getComputedStyle(e), only = e.childNodes.length === 1 ? e.firstChild : null
    const patterned = e instanceof SVGGeometryElement && !e.closest('defs, mask, clipPath, pattern, marker, symbol') && [own.fill, own.stroke].some(paint => { const id = /^url\("?#([^")]+)"?\)/.exec(paint)?.[1]; return id !== undefined && document.getElementById(id) instanceof SVGPatternElement })
    if (own.filter === 'none' && (patterned || (only instanceof Text && parseFloat(own.fontSize) > LARGE && EMOJI.test(only.data)))) { e.style.setProperty('filter', NOTHING, 'important'); found.push({ what: called(e), whole: true, dots: FILTERED }) }
    if (e instanceof SVGElement && !(e instanceof SVGSVGElement)) continue
    for (const part of ['', '::before', '::after']) {
      const style = getComputedStyle(e, part || null)
      if (part && /^(none|normal)$/.test(style.content)) continue
      for (const kind of ['background', 'mask']) {
        const images = listed(style.getPropertyValue(`${kind}-image`)), given = listed(style.getPropertyValue(`${kind}-size`)), sizes = images.map((_, i) => given[i % given.length]!), before = found.length
        for (const [layer, image] of images.entries()) {
          const gradient = /^[a-z-]*gradient\(/.test(image), address = /^url\("(data:image\/svg.*)"\)$/s.exec(image)?.[1]?.replace(/\\(.)/gs, '$1')
          const size = gradient ? { width: 0, height: 0, sized: false } : address === undefined ? undefined : sizeIn(address), tile = size && tileOf(style, kind, layer, size)
          if (!tile) continue
          const edges = !gradient || tile.small || hasEdges(image)
          if (!tile.repeated && !(gradient && (meetsElsewhere(image) || (fading && edges && FADES.test(image))))) continue
          const picture = await pictureOf(image, tile, style.color, edges)
          images[layer] = `url("${picture.address}")`; sizes[layer] = `${tile.width}px ${tile.height}px`
          found.push({ what: `${called(e)}${part}`, whole: false, dots: picture.dots })
        }
        if (found.length === before) continue
        const now = [[`${kind}-image`, images.join(', ')], [`${kind}-size`, sizes.join(', ')]] as const, mark = `ground-${rules.length}`
        // What an element says of itself wins over every rule. What is drawn beside it has only rules.
        if (!part) for (const [name, value] of now) e.style.setProperty(name, value, 'important')
        else { e.setAttribute(`data-${mark}`, ''); rules.push(`[data-${mark}]${part}{${now.map(([name, value]) => `${name}:${value}!important`).join(';')}}`) }
      }
    }
  }
  document.head.appendChild(document.createElement('style')).textContent = rules.join('\n')
  return found
}
raise.uses = [called, listed, hasEdges, meetsElsewhere, sizeIn, tileOf, pictureOf]
