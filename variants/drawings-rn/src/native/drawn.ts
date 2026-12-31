// A drawing as the plain shapes that every toolkit has: paths in a colour or a
// gradient, all of them in the units of the drawing itself.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { fromHex, type Hex, toHex } from '../colour.ts'
import { colourIn } from './css-colours.ts'
import { attributeOf, isElement, nodesOf, partOf } from '../tree.ts'
import type { Stop } from './screen.ts'
import { by, dashedSteps, growsBy, lengthOf, type Matrix, movedBy, movedSteps, type Point, roomOf, STAYS, type Step, stepsOf, writtenPath } from './strokes.ts'

export type Shine =
  | { readonly is: 'colour'; readonly colour: Hex }
  | { readonly is: 'linear'; readonly from: Point; readonly to: Point; readonly stops: readonly Stop[] }
  | { readonly is: 'radial'; readonly about: Point; readonly far: number; readonly stops: readonly Stop[] }
export interface Line { readonly shine: Shine; readonly width: number; readonly cap: 'butt' | 'round' | 'square'; readonly join: 'miter' | 'round' | 'bevel'; readonly miter: number }
export interface Shape { readonly path: string; readonly evenOdd: boolean; readonly fill?: Shine; readonly stroke?: Line; /** It is seen only where it lies in all of these. */ readonly clips: readonly string[] }
/** `width` and `height` are how large it is by itself, and `across` and `down` how many of its units that is. They begin at 0. `isLeftOut` is one that is too much to take apart: it has its size and no shapes. */
export interface Drawn { readonly width: number; readonly height: number; readonly across: number; readonly down: number; readonly shapes: readonly Shape[]; readonly isLeftOut: boolean; readonly lost: readonly string[] }

/** Where a drawing stands in a room of another shape, as `xMidYMid meet` says it: how far over the room is to each side, and how much of that is before it. */
function fitIn(said: string | undefined, across: number, down: number, width: number, height: number): { readonly across: number; readonly down: number; readonly x: number; readonly y: number } {
  const [align = '', how] = (said ?? '').trim().split(/\s+/), sides = /^x(Min|Mid|Max)Y(Min|Mid|Max)$/.exec(align), at = (side: string | undefined) => (side === 'Min' ? 0 : side === 'Max' ? 1 : 0.5)
  if (align === 'none' || !(across > 0 && down > 0 && width > 0 && height > 0)) return { across, down, x: 0, y: 0 }
  const by = (how === 'slice' ? Math.max : Math.min)(width / across, height / down), room = { across: width / by, down: height / by }
  return { ...room, x: (room.across - across) * at(sides?.[1]), y: (room.down - down) * at(sides?.[2]) }
}

const HANDED_ON = ['fill', 'fill-opacity', 'fill-rule', 'clip-rule', 'color', 'stroke', 'stroke-width', 'stroke-opacity', 'stroke-linecap', 'stroke-linejoin', 'stroke-miterlimit', 'stroke-dasharray', 'stroke-dashoffset']
/** These hold what others ask for, or say something of the drawing. */
const NOT_SEEN = /^(defs|title|desc|metadata|clipPath|linearGradient|radialGradient|symbol|stop)$/
type Said = ReadonlyMap<string, string>
const saidBy = (e: Tree.Element): Said => new Map([...e.attrs.map(a => [a.name, a.value.trim()] as const), ...(attributeOf(e, 'style') ?? '').split(';').flatMap(one => { const at = one.indexOf(':'); return at < 0 ? [] : [[one.slice(0, at).trim(), one.slice(at + 1).trim()] as const] })])
const numbersIn = (text: string | undefined): readonly number[] => (text?.match(/[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) ?? []).map(Number)
const numberIn = (all: Said, name: string, otherwise = 0): number => numbersIn(all.get(name))[0] ?? otherwise
const named = (value: string | undefined): string | undefined => /^url\(["']?#([^"')]+)["']?\)/.exec(value ?? '')?.[1]
const faded = (colour: Hex, share: number): Hex => { const own = fromHex(colour)!; return share >= 1 ? colour : toHex({ ...own, a: own.a * share }) as Hex }
const shares = (all: Said, name: string): number => { const value = all.get(name), n = numberIn(all, name, 1); return Math.min(1, Math.max(0, value?.endsWith('%') ? n / 100 : n)) }

/** How large the view is that something stands in, in its own units. */
interface View { readonly w: number; readonly h: number }
/** 100% are as much as that view has to this side. */
const lengthIn = (all: Said, name: string, { w, h }: View, otherwise = 0): number => {
  const n = numberIn(all, name, otherwise)
  return all.get(name)?.endsWith('%') ? (n / 100) * (/^(?:c?x[12]?|rx|width)$/.test(name) ? w : /^(?:c?y[12]?|ry|height)$/.test(name) ? h : Math.hypot(w, h) / Math.SQRT2) : n
}
/** Where a drawing within another one lies in the units of that, and how large its own view is. */
function viewIn(own: Said, around: View): { readonly to: Matrix; readonly view: View } {
  const [x, y, w, h] = [lengthIn(own, 'x', around), lengthIn(own, 'y', around), lengthIn(own, 'width', around, around.w), lengthIn(own, 'height', around, around.h)], [left = 0, above = 0, across = 0, down = 0] = numbersIn(own.get('viewBox'))
  if (!(across > 0 && down > 0)) return { to: [1, 0, 0, 1, x, y], view: { w, h } }
  const room = fitIn(own.get('preserveAspectRatio'), across, down, w, h)
  return { to: by([w / room.across, 0, 0, h / room.down, x, y], [1, 0, 0, 1, room.x - left, room.y - above]), view: { w: across, h: down } }
}

const DEGREES = Math.PI / 180
function turnIn(text: string | undefined): Matrix {
  return [...(text ?? '').matchAll(/(\w+)\s*\(([^)]*)\)/g)].reduce<Matrix>((all, [, what, given]) => {
    const [a = 0, b, c = 0, d = 0, e = 0, f = 0] = numbersIn(given), turn = a * DEGREES
    switch (what) {
      case 'matrix': return by(all, [a, b ?? 0, c, d, e, f])
      case 'translate': return by(all, [1, 0, 0, 1, a, b ?? 0])
      case 'scale': return by(all, [a, 0, 0, b ?? a, 0, 0])
      case 'rotate': return by(by(by(all, [1, 0, 0, 1, b ?? 0, c]), [Math.cos(turn), Math.sin(turn), -Math.sin(turn), Math.cos(turn), 0, 0]), [1, 0, 0, 1, -(b ?? 0), -c])
      case 'skewX': return by(all, [1, 0, Math.tan(turn), 1, 0, 0])
      case 'skewY': return by(all, [1, Math.tan(turn), 0, 1, 0, 0])
      default: return all
    }
  }, STAYS)
}
/** The path that a shape is. None for what is no shape. */
function shapeOf(tag: string, all: Said, view: View): string | undefined {
  const at = (name: string, otherwise = 0) => lengthIn(all, name, view, otherwise), [x, y, w, h, cx, cy, r] = ['x', 'y', 'width', 'height', 'cx', 'cy', 'r'].map(name => at(name)) as [number, number, number, number, number, number, number]
  // Its line begins at the right and goes down from there, and so do its dashes.
  const round = (a: number, b: number) => (a > 0 && b > 0 ? `M${cx + a} ${cy}a${a} ${b} 0 1 1 ${-2 * a} 0a${a} ${b} 0 1 1 ${2 * a} 0z` : '')
  switch (tag) {
    case 'path': return all.get('d') ?? ''
    case 'circle': return round(r, r)
    case 'ellipse': return round(at('rx'), at('ry'))
    case 'line': return `M${at('x1')} ${at('y1')}L${at('x2')} ${at('y2')}`
    case 'polyline': case 'polygon': { const points = numbersIn(all.get('points')); return points.length < 4 ? '' : `M${points.slice(0, points.length - (points.length % 2)).join(' ')}${tag === 'polygon' ? 'z' : ''}` }
    case 'rect': {
      if (!(w > 0 && h > 0)) return ''
      const [a, b] = [Math.min(at('rx', at('ry')), w / 2), Math.min(at('ry', at('rx')), h / 2)]
      return a > 0 && b > 0 ? `M${x + a} ${y}h${w - 2 * a}a${a} ${b} 0 0 1 ${a} ${b}v${h - 2 * b}a${a} ${b} 0 0 1 ${-a} ${b}h${2 * a - w}a${a} ${b} 0 0 1 ${-a} ${-b}v${2 * b - h}a${a} ${b} 0 0 1 ${a} ${-b}z` : `M${x} ${y}h${w}v${h}h${-w}z`
    }
  }
}

/** `inside` are the parts that this one is drawn within. */
interface Around { readonly says: Said; readonly to: Matrix; readonly opacity: number; readonly clips: readonly string[]; readonly view: View; readonly inside: readonly Tree.Element[] }
/** A drawing can ask for its parts again and again, and a few lines of it can stand for millions of strokes. All shapes of one go into a single function of an app, and the JVM takes none above 64 KB. */
const MOST_SHAPES = 1_000, MOST_STEPS = 200_000, MOST_DASHES = 20_000, DEEPEST = 64
/** Without its styles, which a page has already written on every stroke. */
export function drawnFrom(svg: string): Drawn {
  const root = [...nodesOf(partOf(svg))].find((node): node is Tree.Element => isElement(node) && node.tagName === 'svg'), shapes: Shape[] = [], lost = new Set<string>()
  if (!root) return { width: 0, height: 0, across: 0, down: 0, shapes, isLeftOut: false, lost: ['a drawing that nobody can read'] }
  const byId = new Map([...nodesOf(root)].flatMap(node => (isElement(node) ? [[attributeOf(node, 'id') ?? '', node] as const] : []))), top = saidBy(root), view = numbersIn(top.get('viewBox'))
  const isSized = (name: string) => numberIn(top, name) > 0 && !top.get(name)!.endsWith('%'), [left = 0, above = 0, across = isSized('width') ? numberIn(top, 'width') : 300, down = isSized('height') ? numberIn(top, 'height') : 150] = view
  const width = isSized('width') ? numberIn(top, 'width') : isSized('height') ? (numberIn(top, 'height') * across) / down : across, height = isSized('height') ? numberIn(top, 'height') : (width * down) / across
  const room = fitIn(top.get('preserveAspectRatio'), across, down, width, height)
  let spent = 0, dashesLeft = MOST_DASHES
  const isTooMuch = () => shapes.length > MOST_SHAPES || spent > MOST_STEPS

  const inkOf = (value: string, says: Said): Hex | undefined => {
    if (/^(none|transparent)$/i.test(value)) return undefined
    const known = colourIn(/^currentcolor$/i.test(value) ? says.get('color') ?? '#000000' : value)
    if (!known) lost.add(`the colour ${value.slice(0, 40)}`)
    return known ? toHex(known) as Hex : '#000000'
  }
  /** What a gradient has itself, and what it takes from the one that it names. */
  const gradientAt = (id: string, deep = 0): { readonly tag: string; readonly says: Said; readonly stops: readonly Tree.Element[] } | undefined => {
    const one = byId.get(id)
    if (!one || !/Gradient$/.test(one.tagName)) return undefined
    const says = saidBy(one), from = (says.get('href') ?? says.get('xlink:href'))?.slice(1), other = from && deep < 8 ? gradientAt(from, deep + 1) : undefined, stops = one.childNodes.filter(node => isElement(node)).filter(node => node.tagName === 'stop')
    return { tag: one.tagName, says: new Map([...(other?.says ?? []), ...says]), stops: stops.length ? stops : other?.stops ?? [] }
  }
  const shineOf = (value: string, says: Said, share: number, steps: () => readonly Step[], to: Matrix, { w: across, h: down }: View): Shine | undefined => {
    const id = named(value), gradient = id === undefined ? undefined : gradientAt(id)
    if (!gradient) {
      if (id !== undefined) lost.add('a pattern')
      const colour = inkOf(id === undefined ? value : value.replace(/^url\([^)]*\)\s*/, '') || 'none', says)
      return colour && share > 0 ? { is: 'colour', colour: faded(colour, share) } : undefined
    }
    const { tag, says: its } = gradient, stops = gradient.stops.map((stop): Stop => { const own = saidBy(stop); return { at: shares(new Map([['offset', own.get('offset') ?? '0']]), 'offset'), colour: faded(inkOf(own.get('stop-color') ?? '#000000', own) ?? '#00000000', shares(own, 'stop-opacity') * share) } })
    const last = stops.at(-1), isWhole = its.get('gradientUnits') !== 'userSpaceOnUse', room = isWhole ? roomOf(steps()) : { x: 0, y: 0, w: across, h: down }
    if (!last) return undefined
    if (stops.length === 1 || !(room.w && room.h)) return { is: 'colour', colour: last.colour }
    const at = (name: string, otherwise: number, whole: number) => { const text = its.get(name); return text === undefined ? otherwise * (isWhole ? 1 : whole) : text.endsWith('%') ? (parseFloat(text) / 100) * (isWhole ? 1 : whole) : parseFloat(text) || 0 }
    const goes = by(by(to, isWhole ? [room.w, 0, 0, room.h, room.x, room.y] : STAYS), turnIn(its.get('gradientTransform')))
    // One that is wider than high would need a turn of its own, which not every toolkit has.
    if (tag === 'radialGradient' && isWhole && Math.abs(room.w - room.h) > 0.05 * Math.max(room.w, room.h)) lost.add('a gradient that is wider than it is high, and is round here')
    if (tag === 'radialGradient') return { is: 'radial', about: movedBy(goes, { x: at('cx', 0.5, across), y: at('cy', 0.5, down) }), far: at('r', 0.5, Math.hypot(across, down) / Math.SQRT2) * growsBy(goes), stops }
    const [begins, ends] = [{ x: at('x1', 0, across), y: at('y1', 0, down) }, { x: at('x2', 1, across), y: at('y2', 0, down) }], from = movedBy(goes, begins), end = movedBy(goes, ends)
    // Its colours lie across the way that it goes, and stay so beside each other where a room that is not square makes the way lean.
    const along = movedBy([goes[0], goes[1], goes[2], goes[3], 0, 0], { x: begins.y - ends.y, y: ends.x - begins.x }), long = Math.hypot(along.x, along.y)
    if (!long) return { is: 'colour', colour: last.colour }
    const side = { x: along.y / long, y: -along.x / long }, far = (end.x - from.x) * side.x + (end.y - from.y) * side.y
    return { is: 'linear', from, to: { x: from.x + side.x * far, y: from.y + side.y * far }, stops }
  }
  /** Where the shapes of a clip are, in the units of the drawing. What nobody can cut with cuts nothing. */
  const clipAt = (id: string, to: Matrix, steps: readonly Step[], view: View): string | undefined => {
    const clip = byId.get(id)
    if (clip?.tagName !== 'clipPath') return undefined
    const its = saidBy(clip), room = its.get('clipPathUnits') === 'objectBoundingBox' ? roomOf(steps) : undefined, whole = by(by(to, turnIn(its.get('transform'))), room ? [room.w, 0, 0, room.h, room.x, room.y] : STAYS)
    const kids = clip.childNodes.filter(node => isElement(node)).filter(node => !NOT_SEEN.test(node.tagName)), shapes = kids.map(node => { const own = saidBy(node); return { own, path: shapeOf(node.tagName, own, view) } })
    if (shapes.some(({ path }) => path === undefined)) { lost.add('a clip that is no shape'); return undefined }
    return shapes.map(({ own, path = '' }) => { const edge = stepsOf(path); spent += 1 + edge.length; return writtenPath(movedSteps(edge, by(whole, turnIn(own.get('transform'))))) }).join('') || 'M0 0'
  }

  /** `sized` is what somebody who draws a view again says of how large it is. */
  const go = (e: Tree.Element, around: Around, deep: number, sized?: Said): void => {
    const own = sized ? new Map([...saidBy(e), ...sized]) : saidBy(e), tag = sized ? 'svg' : e.tagName, { view } = around
    spent += 1
    if (NOT_SEEN.test(tag) || own.get('display') === 'none' || isTooMuch()) return
    if (deep > DEEPEST) { lost.add('what lies too deep in it'); return }
    const says: Said = new Map([...around.says, ...HANDED_ON.flatMap(name => { const value = own.get(name); return value === undefined || value === 'inherit' ? [] : [[name, value] as const] })]), to = by(around.to, turnIn(own.get('transform'))), opacity = around.opacity * shares(own, 'opacity'), path = shapeOf(tag, own, view)
    for (const what of ['mask', 'filter', 'marker-start', 'marker-mid', 'marker-end']) if ((own.get(what) ?? 'none') !== 'none') lost.add(`a ${what.split('-')[0]}`)
    const steps = path === undefined ? [] : stepsOf(path), inside = [...around.inside, e], clip = named(own.get('clip-path')), cut = clip === undefined ? undefined : clipAt(clip, to, steps, view), clips = cut === undefined ? around.clips : [...around.clips, cut]
    spent += steps.length
    if (path === undefined) {
      if (tag === 'use') {
        const of = byId.get((own.get('href') ?? own.get('xlink:href') ?? '').slice(1))
        // No browser draws a part within itself.
        if (of && inside.includes(of)) lost.add('a part that is drawn within itself')
        else if (of) go(of, { says, to: by(to, [1, 0, 0, 1, lengthIn(own, 'x', view), lengthIn(own, 'y', view)]), opacity, clips, view, inside }, deep + 1, /^(svg|symbol)$/.test(of.tagName) ? new Map([...own].filter(([name]) => name === 'width' || name === 'height')) : undefined)
        return
      }
      if (!/^(g|a|svg|switch)$/.test(tag)) { lost.add(tag === 'text' ? 'words' : tag === 'style' ? 'styles' : `a part of it called ${tag}`); return }
      const its = tag === 'svg' && e !== root ? viewIn(own, view) : { to: STAYS, view }
      for (const kid of e.childNodes) if (isElement(kid)) go(kid, { says, to: by(to, its.to), opacity, clips, view: its.view, inside }, deep + 1)
      return
    }
    if (!steps.length) return
    const fill = shineOf(says.get('fill') ?? '#000000', says, opacity * shares(says, 'fill-opacity'), () => steps, to, view), stroke = shineOf(says.get('stroke') ?? 'none', says, opacity * shares(says, 'stroke-opacity'), () => steps, to, view)
    const width = numberIn(says, 'stroke-width', 1) * growsBy(to), dashes = numbersIn(says.get('stroke-dasharray')), long = numberIn(own, 'pathLength'), stays = to.every((n, i) => n === STAYS[i]), moved = stays && tag === 'path' ? path.trim() : writtenPath(movedSteps(steps, to)), evenOdd = says.get('fill-rule') === 'evenodd'
    const line: Line | undefined = stroke && width > 0 ? { shine: stroke, width, cap: (says.get('stroke-linecap') ?? 'butt') as Line['cap'], join: (/^(round|bevel)$/.exec(says.get('stroke-linejoin') ?? '')?.[0] ?? 'miter') as Line['join'], miter: numberIn(says, 'stroke-miterlimit', 4) } : undefined
    // An author can say how long the strokes are, and then the dashes are parts of that.
    const share = line && dashes.length && long > 0 ? lengthOf(steps) / long : 1, pieces = line && dashes.length ? dashedSteps(steps, dashes.map(n => n * share), numberIn(says, 'stroke-dashoffset') * share, dashesLeft) : undefined
    if (line && dashes.length && !pieces) lost.add('dashes that are too fine to count, and are one line here')
    if (line && pieces) {
      dashesLeft -= pieces.length
      if (fill) shapes.push({ path: moved, evenOdd, fill, clips })
      shapes.push({ path: writtenPath(movedSteps(pieces, to)), evenOdd, stroke: line, clips })
    } else if (fill || line) shapes.push({ path: moved, evenOdd, ...(fill ? { fill } : {}), ...(line ? { stroke: line } : {}), clips })
  }
  go(root, { says: new Map(), to: [1, 0, 0, 1, room.x - left, room.y - above], opacity: 1, clips: [], view: { w: across, h: down }, inside: [] }, 0)
  return { width, height, across: room.across, down: room.down, ...(isTooMuch() ? { shapes: [], isLeftOut: true, lost: [] } : { shapes, isLeftOut: false, lost: [...lost] }) }
}
