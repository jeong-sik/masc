// The grounds of a page that Chromium cannot put into a PDF as they are, and
// pictures in their place that are fine enough for paper. What repeats itself it
// draws once, with 72 dots to an inch, and repeats that (GeneratedImage::DrawPattern
// and Pattern::CreateShader), so the dots of a dotted ground come out as crosses.
// A gradient goes into a PDF as one through sRGB, however its colours meet on the
// screen, and where two of them meet in an edge, each program has it somewhere
// else. Of a soft shadow inside a box only a part arrives, and masks are always
// put on top of each other. The functions run in the page.
import { blursOf, type Shown, shown } from './paper.ts'

/** Something that is a picture on paper now, the whole of it or only this, and how fine it is there. */
export interface Raised { readonly what: string; readonly as: 'whole' | 'ground' | 'mask' | 'shadow'; readonly dots: number }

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

/** Says this of an element, or of what is drawn beside it. What an element says of itself wins over every rule, and what is beside it has only rules. */
function change(e: HTMLElement | SVGElement, part: string, now: readonly (readonly [name: string, value: string])[]): void {
  if (!part) { for (const [name, value] of now) e.style.setProperty(name, value, 'important'); return }
  const mark = `data-ground-${document.styleSheets.length}`
  e.setAttribute(mark, '')
  document.head.appendChild(document.createElement('style')).append(`[${mark}]${part}{${now.map(([name, value]) => `${name}:${value}!important`).join(';')}}`)
}

/** Writes the lengths of gradients in px. A browser keeps them as they were written, and 2em are more or less in a box with other letters, such as one that a ground is moved to, or a picture of it. */
export function inPx(): void {
  const LENGTH = '--ground-length', WRITTEN = /(?<![\w.#-])-?(?:\d*\.)?\d+(?:r?(?:em|ex|ch|cap|ic|lh)|[sld]?v(?:[whib]|min|max)|cq(?:[whib]|min|max)|cm|mm|q|in|pt|pc)\b/gi
  CSS.registerProperty({ name: LENGTH, syntax: '<length>', inherits: false, initialValue: '0px' })
  for (const e of document.querySelectorAll<HTMLElement | SVGElement>('*')) for (const part of ['', '::before', '::after']) for (const name of ['background-image', 'mask-image']) {
    const style = getComputedStyle(e, part || null), images = listed(style.getPropertyValue(name))
    const now = images.map(image => (/^[a-z-]*gradient\(/.test(image) ? image.replace(WRITTEN, length => { change(e, part, [[LENGTH, length]]); return style.getPropertyValue(LENGTH) }) : image))
    if (now.some((image, i) => image !== images[i])) change(e, part, [[name, now.join(', ')]])
  }
}
inPx.uses = [listed, change]

function stopsOf(gradient: string): string[] { return listed(gradient.slice(gradient.indexOf('(') + 1, gradient.lastIndexOf(')'))) }
stopsOf.uses = [listed]

/** Whether it repeats itself, or goes round a point. */
function comesBack(gradient: string): boolean { return /^[a-z-]*(repeating|conic)-/.test(gradient) }

type Way = 'across' | 'down'
/** Which way its colours change, if they change only across or only down. */
function wayOf(gradient: string): Way | undefined {
  // Without a direction it goes down. A browser says how its colours meet behind that, or alone.
  const first = stopsOf(gradient)[0] ?? '', [, side = '', degrees] = /^(?:to (\w+)|(-?[\d.]+)deg)(?= in |$)/.exec(first) ?? [], turned = Math.abs(Number(degrees)) % 180
  if (!/^(repeating-)?linear-/.test(gradient)) return undefined
  return /^(left|right)$/.test(side) || turned === 90 ? 'across' : /^(top|bottom)$/.test(side) || turned === 0 || /^(in [a-z\d-]+( \w+ hue)?$|(?!calc)[a-z-]+\()/.test(first) ? 'down' : undefined
}
wayOf.uses = [stopsOf]

/** Whether two of its colours meet in one place, or as good as. Its line is so many px long. */
function hasEdges(gradient: string, along: number): boolean {
  // Less than this is no more than how far an edge is put from its place (see `raise`).
  const STEEP = 1 / 64, OF: Readonly<Record<string, number>> = { '%': 1 / 100, px: 1 / along, deg: 1 / 360, grad: 1 / 400, rad: 1 / (2 * Math.PI), turn: 1 }
  const share = (place: string) => [...place.matchAll(/([+-]?)\s*([\d.]+)(%|[a-z]+)/g)].reduce((sum, [, sign = '', n, unit = '']) => sum + Number(`${sign}${n}`) * (OF[unit] ?? NaN), 0)
  const stops = stopsOf(gradient).flatMap(stop => { const [, colour, place] = /^([a-z-]+\([^()]*\))\s*(.*)$/.exec(stop) ?? []; return colour ? [{ colour, place }] : [] }), last = stops.length - 1
  const at = stops.map(({ place }, i) => (place ? share(place) : i === 0 ? 0 : i === last ? 1 : NaN))
  // A colour that is said to begin before the one ahead of it begins where that one ends.
  return stops.some(({ colour }, i) => i > 0 && colour !== stops[i - 1]!.colour && at[i]! - at[i - 1]! <= STEEP) || (comesBack(gradient) && stops[0]?.colour !== stops[last]?.colour)
}
hasEdges.uses = [stopsOf, comesBack]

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

/** The size of a box with its border, and how far in from there an area of it begins, at the left and above, and how far it ends, at the right and below. */
function boxOf(style: CSSStyleDeclaration) {
  const px = (name: string) => parseFloat(style.getPropertyValue(name)) || 0
  const inset = (area: string, sides: readonly string[]) => sides.map(side => (/^(padding|content)-box$/.test(area) ? px(`border-${side}-width`) : 0) + (area === 'content-box' ? px(`padding-${side}`) : 0))
  const begins = (area: string) => inset(area, ['left', 'top']), ends = (area: string) => inset(area, ['right', 'bottom']), around = [begins('content-box'), ends('content-box')]
  return { whole: ['width', 'height'].map((name, i) => parseFloat(style.getPropertyValue(name)) + (style.boxSizing === 'border-box' ? 0 : around[0]![i]! + around[1]![i]!)), begins, ends }
}

/** One tile of a layer in px, whether it is smaller than what it is measured by, and whether more than one of them is seen. */
interface Tile { readonly width: number; readonly height: number; readonly small: boolean; readonly repeated: boolean }

/**
 * `own` is the size of the picture itself, which a gradient does not have, and `at` the place of the element on the page.
 * None where the size has to be reckoned from a formula.
 */
function tileOf(style: CSSStyleDeclaration, kind: string, layer: number, own: Own, at: DOMRect | undefined): Tile | undefined {
  const SAME = 0.5, { whole, begins, ends } = boxOf(style)
  const of = (name: string) => { const all = listed(style.getPropertyValue(`${kind}-${name}`)); return all[layer % all.length] ?? '' }, px = (name: string) => parseFloat(style.getPropertyValue(name)) || 0
  // Nothing is painted under a border that hides it.
  const hidden = (sides: readonly string[]) => sides.map(side => (/^(solid|double|groove|ridge|inset|outset)$/.test(style.getPropertyValue(`border-${side}-style`)) && !/rgba\(|\//.test(style.getPropertyValue(`border-${side}-color`)) ? px(`border-${side}-width`) : 0))
  const [origin, clip, size] = [of('origin'), of('clip'), of('size')], fixed = of('attachment') === 'fixed', inner = /^(padding|content)-box$/.test(clip), from = begins(origin)
  const area = fixed ? [innerWidth, innerHeight] : whole.map((n, i) => n - from[i]! - ends(origin)[i]!), ratio = own.width / own.height
  // What has no size of its own is measured in whole px: from the one nearest to where the area begins to the one nearest to its end (AdjustPositioningArea). An element that is turned begins at one.
  const upright = at && Math.abs(at.width - whole[0]!) < SAME && Math.abs(at.height - whole[1]!) < SAME, begun = [upright ? at.left : 0, upright ? at.top : 0].map((n, i) => n + from[i]!)
  const full = area.map((n, i) => Math.round(begun[i]! + n) - Math.round(begun[i]!)), [wide = 0, high = 0] = own.sized ? area : full
  const first = (inner ? begins(clip) : hidden(['left', 'top'])).map((n, i) => (fixed ? 0 : n - from[i]!)), last = fixed ? area : (inner ? ends(clip) : hidden(['right', 'bottom'])).map((n, i) => whole[i]! - n - from[i]!)
  const fitted = (cover: boolean, [w = 0, h = 0]: readonly number[]): readonly [number, number] => (!ratio ? [w, h] : cover === w / h > ratio ? [w, w / ratio] : [h * ratio, h])
  const filled = (cover: boolean) => { const all = fitted(cover, full); return cover ? all : all.map(n => Math.max(1, Math.round(n))) }
  const length = (text: string, all: number) => (text === 'auto' ? undefined : parseFloat(text) * (text.endsWith('%') ? all / 100 : 1)), [across = 'auto', down = 'auto'] = size.split(' ')
  const w = length(across, wide), h = length(down, high)
  const [width = 0, height = 0] = /cover|contain/.test(size) ? filled(size === 'cover') : w === undefined && h === undefined ? (own.sized ? [own.width, own.height] : fitted(false, full)) : [w ?? ((ratio && h! * ratio) || wide), h ?? ((ratio && w! / ratio) || high)]
  if (size.includes('(') || !(width > 0 && height > 0)) return undefined
  const tile = [width, height], repeat = of('repeat'), [x, y = x] = repeat === 'repeat-x' ? ['repeat', 'no-repeat'] : repeat === 'repeat-y' ? ['no-repeat', 'repeat'] : repeat.split(' ')
  const ways = [x, y].flatMap((way, i) => (way === 'no-repeat' ? [] : [i])), places = of('position').split(/\s+(?![^(]*\))/)
  /** Where the first tile begins. A place in % is a share of the room that a tile leaves. */
  const starts = (i: number) => { const place = places[i] ?? '', share = /-?[\d.]+(?=%)/.exec(place)?.[0] ?? 0, [, sign = '', more = 0] = /([+-]?)\s*([\d.]+)px/.exec(place) ?? []; return ((area[i]! - tile[i]!) * Number(share)) / 100 + Number(`${sign}${more}`) }
  return { width, height, small: ways.some(i => tile[i]! < area[i]! - SAME), repeated: ways.some(i => starts(i) > first[i]! + SAME || starts(i) + tile[i]! < last[i]! - SAME) }
}
tileOf.uses = [listed, boxOf]

/** What a picture of a box is to show: edges, a shadow with this blur, or colours that change only one way. */
interface Shows { readonly edges?: boolean; readonly blur?: number; readonly way?: Way | undefined }

/** Of the frame around a box that casts a shadow into it, Skia takes along what is not farther away than so many dots (compute_mask_bounds in SkDraw.cpp). The frame is as wide as the blur (AreaCastingShadowInHole in box_painter_base.cc). */
function dotsBeside(): number { return 128 }

/** So much of a box with this style as a picture. A canvas that is read back is drawn by the processor, so it is the same each time. */
async function pictureOf(look: string, { width, height }: { readonly width: number; readonly height: number }, { edges = true, blur = 0, way }: Shows): Promise<{ readonly address: string; readonly dots: number }> {
  // A screen has 96 dots to an inch, and this makes 384. What has no edges needs no more than 154, and what is the same in each row needs only one of them.
  const FINE = 4, SMOOTH = 1.6, MOST = 16_000_000, LONGEST = 16_384, INCH = 96, long = way === 'down' ? height : width
  const scale = way ? Math.min(FINE, LONGEST / long) : Math.min(edges ? FINE : SMOOTH, Math.sqrt(MOST / (width * height)))
  const dotsIn = (n: number) => Math.max(1, Math.round(n * scale)), across = way === 'down' ? 1 : dotsIn(width), down = way === 'across' ? 1 : dotsIn(height)
  // A box ends at a whole px, so one that is not whole goes on into the next tile.
  const [wide, high] = [width, height].map(n => (Number.isInteger(n) ? n : Math.ceil(n) + 1))
  const style = `width:${wide}px;height:${high}px;${look}`.replace(/[&<"]/g, c => `&#${c.charCodeAt(0)};`)
  const drawing = `<svg xmlns="http://www.w3.org/2000/svg" width="${across}" height="${down}" viewBox="0 0 ${width} ${height}" preserveAspectRatio="none"><foreignObject width="100%" height="100%"><div xmlns="http://www.w3.org/1999/xhtml" style="${style}"></div></foreignObject></svg>`
  const drawn = Object.assign(new Image(), { src: `data:image/svg+xml,${encodeURIComponent(drawing)}` })
  await drawn.decode()
  const canvasOf = (picture: CanvasImageSource, share: number) => {
    const canvas = Object.assign(document.createElement('canvas'), { width: Math.ceil(across * share), height: Math.ceil(down * share) })
    canvas.getContext('2d', { willReadFrequently: true })!.drawImage(picture, 0, 0, canvas.width, canvas.height)
    return canvas
  }
  // A shadow is drawn with no more dots than take its whole frame along, and never with fewer than on a screen, where a px is one.
  const share = Math.max(1, dotsBeside() / blur) / scale, canvas = canvasOf(share < 1 ? canvasOf(drawn, share) : drawn, 1)
  return { address: canvas.toDataURL('image/png'), dots: Math.round(INCH * (way ? Math.max(across, down) / long : Math.min(across / width, down / height))) }
}
pictureOf.uses = [dotsBeside]

/**
 * Puts the soft shadows inside a box there as pictures, on top of its grounds,
 * which is where a browser paints them. What casts such a shadow lies all around
 * the box, and in a PDF it ends right beside it, so a third of the shadow is
 * missing at the edge, and more of a large one (SkPDFDevice::internalDrawPathWithFilter
 * reckons how far a blur reaches before it makes everything larger).
 */
async function sinkIn({ e, part, style, what }: Shown): Promise<readonly Raised[]> {
  // A blur of less than this is as good as an edge. The box in the picture is larger by so many px on each side, so round corners are cut only once, by the box itself.
  const SOFT = 2, MORE = 2, blurs = blursOf(style.boxShadow), shadows = listed(style.boxShadow).map((shadow, i) => ({ shadow, ...blurs[i]! })), inner = shadows.filter(s => s.inner)
  const { whole: [across = 0, down = 0], begins, ends } = boxOf(style), [left = 0, top = 0] = begins('padding-box'), [right = 0, low = 0] = ends('padding-box'), width = across - left - right, height = down - top - low
  if (!inner.some(s => s.blur > 0) || !(width > 0 && height > 0)) return []
  const round = style.borderRadius.replace(/[\d.]+(?:px|%)/g, size => (parseFloat(size) ? `calc(${size} + ${MORE}px)` : size)), box = `box-sizing:border-box;width:${across + 2 * MORE}px;height:${down + 2 * MORE}px;margin:${-top - MORE}px 0 0 ${-left - MORE}px;border:solid #0000;border-width:${top}px ${right}px ${low}px ${left}px;border-radius:${round}`
  // The last of its lengths is by how much it grows inwards.
  const pictures = await Promise.all(inner.map(({ shadow, blur }) => pictureOf(`${box};box-shadow:${shadow.replace(/(-?[\d.]+)px inset$/, (_, grown: string) => `${Number(grown) + MORE}px inset`)}`, { width, height }, { edges: blur < SOFT, blur })))
  const LAYER = { size: '100% 100%', position: '0 0', repeat: 'no-repeat', origin: 'padding-box', clip: 'padding-box', attachment: 'scroll', 'blend-mode': 'normal' }, layers = listed(style.backgroundImage)
  const ground = (name: string, first: readonly string[]) => { const given = listed(style.getPropertyValue(`background-${name}`)); return [`background-${name}`, [...first, ...layers.map((_, i) => given[i % given.length])].join(', ')] as const }
  const grounds = [ground('image', pictures.map(p => `url("${p.address}")`)), ...Object.entries(LAYER).map(([name, value]) => ground(name, pictures.map(() => value)))]
  change(e, part, [...grounds, ['box-shadow', shadows.flatMap(s => (s.inner ? [] : [s.shadow])).join(', ') || 'none']])
  return pictures.map(({ dots }) => ({ what, as: 'shadow', dots }))
}
sinkIn.uses = [listed, blursOf, boxOf, pictureOf, change]

/** Does so where a picture with so many dots to a px has less of such a shadow than a screen. The root and the body stay as they are, since what lies behind the whole page can be theirs. */
export async function sink(scale: number): Promise<readonly Raised[]> {
  const found: Raised[] = [], light = shown().filter(({ e, part, style }) => (part || !e.contains(document.body)) && blursOf(style.boxShadow).some(s => s.inner && s.blur * scale > dotsBeside()))
  for (const one of light) found.push(...await sinkIn(one))
  return found
}
sink.uses = [shown, blursOf, dotsBeside, sinkIn]

/**
 * A mask that is made of several, as one picture. In a PDF Skia puts each of them
 * on top of the next, so where one takes something away from another, as for a
 * border with the colours of a gradient, all of the box was seen.
 */
async function maskOf(style: CSSStyleDeclaration): Promise<{ readonly address: string; readonly dots: number } | undefined> {
  const PARTS = ['image', 'size', 'position', 'repeat', 'origin', 'mode'], images = listed(style.maskImage), joined = style.maskComposite, ways = listed(joined)
  // A box is painted from one whole px to another.
  const [width = 0, height = 0] = boxOf(style).whole.map(Math.round)
  // One that stands in the page itself cannot be taken along.
  if (images.slice(1).every((_, i) => ways[i % ways.length] === 'add') || images.some(image => image.startsWith('url("#')) || !(width > 0 && height > 0)) return undefined
  // Its round corners are for what is cut out inside. The box itself cuts them outside, so there the picture has none: a border image goes on into the corners, as does a mask that is not clipped.
  const box = `box-sizing:border-box;border:solid #0000;border-width:${style.borderWidth};border-radius:${style.borderRadius};padding:${style.padding};background:#000;border-image:linear-gradient(#000 0 0) 0 fill/0`
  // Each way of joining is read only under the name that it was written with, and an older page says xor where others say exclude.
  return pictureOf(`${box};${PARTS.map(name => `mask-${name}:${style.getPropertyValue(`mask-${name}`)}`).join(';')};mask-clip:${style.maskClip.replaceAll('border-box', 'no-clip')};mask-composite:${joined};-webkit-mask-composite:${joined}`, { width, height }, {})
}
maskOf.uses = [listed, boxOf, pictureOf]

/**
 * Puts them there, and tells where. PDFium, which is in Chrome, draws a gradient
 * in 256 steps and an edge in it up to 1/128 of its length too far on, and cairo
 * and pdf.js draw one that comes back to its first colour in cells of up to 10 px.
 * On a Mac one that fades is a picture of 72 dots (metafile_utils.cc). So none
 * with an edge stays a gradient, and none that comes back.
 */
export async function raise(): Promise<readonly Raised[]> {
  // A filter that changes nothing makes something a picture of 300 dots to an inch, as Skia makes everything under a filter.
  const NOTHING = 'drop-shadow(0 0 0 #0000)', FILTERED = 300
  const found: Raised[] = []
  for (const one of shown()) {
    const { e, part, style, what } = one
    const patterned = e instanceof SVGGeometryElement && !e.closest('mask, clipPath, pattern, marker, symbol') && [style.fill, style.stroke].some(paint => { const id = /^url\("?#([^")]+)"?\)/.exec(paint)?.[1]; return id !== undefined && document.getElementById(id) instanceof SVGPatternElement })
    if (style.filter === 'none' && patterned) { e.style.setProperty('filter', NOTHING, 'important'); found.push({ what, as: 'whole', dots: FILTERED }) }
    if (e instanceof SVGElement && !(e instanceof SVGSVGElement)) continue
    found.push(...await sinkIn(one))
    const mask = await maskOf(style)
    if (mask) { change(e, part, [['mask', `url("${mask.address}") 0 0/100% 100% no-repeat border-box`]]); found.push({ what, as: 'mask', dots: mask.dots }) }
    for (const kind of ['ground', 'mask'] as const) {
      const from = kind === 'mask' ? kind : 'background', images = listed(style.getPropertyValue(`${from}-image`)), given = listed(style.getPropertyValue(`${from}-size`)), sizes = images.map((_, i) => given[i % given.length]!), before = found.length
      for (const [layer, image] of images.entries()) {
        const gradient = /^[a-z-]*gradient\(/.test(image), address = /^url\("(data:image\/svg.*)"\)$/s.exec(image)?.[1]?.replace(/\\(.)/gs, '$1')
        const size = gradient ? { width: 0, height: 0, sized: false } : address === undefined ? undefined : sizeIn(address), tile = size && tileOf(style, from, layer, size, part ? undefined : e.getBoundingClientRect())
        if (!tile) continue
        const edges = !gradient || tile.small || hasEdges(image, Math.hypot(tile.width, tile.height))
        if (!tile.repeated && !(gradient && (edges || comesBack(image) || meetsElsewhere(image)))) continue
        // Firefox takes the larger scale of a tile for the one across (_getCombinedScales of pdf.js), so of a row that is drawn out downwards and repeated it shows only the first few dots.
        const way = gradient ? wayOf(image) : undefined, picture = await pictureOf(`color:${style.color};background:${image} 0 0/${tile.width}px ${tile.height}px`, tile, { edges, way: way === 'across' && tile.repeated ? undefined : way })
        images[layer] = `url("${picture.address}")`; sizes[layer] = `${tile.width}px ${tile.height}px`
        found.push({ what, as: kind, dots: picture.dots })
      }
      if (found.length > before) change(e, part, [[`${from}-image`, images.join(', ')], [`${from}-size`, sizes.join(', ')]])
    }
  }
  return found
}
raise.uses = [shown, listed, change, comesBack, wayOf, hasEdges, meetsElsewhere, sizeIn, tileOf, pictureOf, sinkIn, maskOf]
