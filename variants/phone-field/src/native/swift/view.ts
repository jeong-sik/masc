// Writes the code of a screen in SwiftUI from its tree.
import { block, call, type Code, fine, indented, naming, number } from '../code.ts'
import { type Across, type Drawing, type Edges, type End, type Field, FILLS, type Free, type Grid, type Inset, isBare, leadOf, NARROWEST, type Node, type Part, type Row, type Run, type Screen, type Sides, type Size, type Stack, type Track, type Type, type Words } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { changed, nameFor, quoted } from './code.ts'
import { type Ink, wornBy } from './looks.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly ink: Ink
  readonly face: (type: Type) => string
  readonly drawing: (drawing: Drawing) => string
  /** The view that shows the picture of that file. */
  readonly picture: (file: string) => string
  /** Whether every view tells where it came to lie, for a test. */
  readonly tells: boolean
}
/** Where a view stands. */
type Way = 'column' | 'row' | 'flex' | 'grid' | 'free'
interface Views { readonly name: string; readonly code: Code }
/** `held` is what stays on the screen while the page moves, on the page and behind it. */
export interface Written { readonly body: Code; readonly views: readonly Views[]; readonly states: readonly string[]; readonly held: { readonly over: Code; readonly under: Code } }

/** So many lines of one view are easier to read, and to check for the compiler, under a name of their own. */
const LONG = 26
const ACROSS_ROW: Readonly<Record<Across, string>> = { start: '.top', center: '.center', end: '.bottom', stretch: '.top', baseline: '.firstTextBaseline' }
const ACROSS_COLUMN: Readonly<Record<Across, string>> = { start: '.leading', center: '.center', end: '.trailing', stretch: '.leading', baseline: '.leading' }
const LEVELS = 6
const X = { start: 'leading', center: '', end: 'trailing' } as const, Y = { start: 'top', center: '', end: 'bottom' } as const

const corner = (x: End, y: End): string => { const [a, b] = [Y[y], X[x]]; return `.${a && b ? a + b[0]!.toUpperCase() + b.slice(1) : a || b || 'center'}` }
const endOf = (across: Across): End => (across === 'center' || across === 'end' ? across : 'start')
const alongEnd = (along: Stack['along']): End => (along === 'center' || along === 'end' ? along : 'start')
/** Where what it holds stands in it where there is more room than that takes. */
const holdsAt = (node: Node): string =>
  (node.is === 'row' ? corner(alongEnd(node.along), endOf(node.across)) : node.is === 'column' ? corner(endOf(node.across), alongEnd(node.along)) : node.is === 'words' ? corner(node.align, node.down ?? 'start') : node.is === 'grid' ? '.topLeading' : '.center')

const isFill = (size: Size): size is Extract<Size, { is: 'fill' }> => size.is === 'fill'
const kidsOf = (node: Node): readonly Node[] => (node.is === 'row' || node.is === 'column' ? node.kids : node.is === 'grid' ? node.cells.map(c => c.node) : [])
const isEmpty = (node: Node): boolean => (node.is === 'row' || node.is === 'column' || node.is === 'grid') && !kidsOf(node).length
/** It has words that took more than one line, so its width was not its own to choose. */
const isBroken = (node: Node): boolean => (node.is === 'words' ? node.rows > 1 && !node.straight : kidsOf(node).some(isBroken))
/** A line of it can end somewhere, and the rest go on in the next one. */
const hasBreak = (node: Words): boolean => /\s/.test(node.runs.map(run => run.text).join('').trim())
const hasWords = (node: Node): boolean => node.is === 'words' || kidsOf(node).some(hasWords)

function paddingOf(sides: Sides): string[] {
  const { top, right, bottom, left } = sides, one = (side: string, n: number) => (n ? [`.padding(.${side}, ${number(n)})`] : [])
  if (top === bottom && left === right) return top === left ? (top ? [`.padding(${number(top)})`] : []) : [...one('horizontal', left), ...one('vertical', top)]
  return [...(left === right ? one('horizontal', left) : [...one('leading', left), ...one('trailing', right)]), ...(top === bottom ? one('vertical', top) : [...one('top', top), ...one('bottom', bottom)])]
}
const partOf = ({ of, and }: Part, more = 0): string => { const all = (and ?? 0) + more; return Math.abs(all) < 0.05 ? fine(of) : `Share(${fine(of)}, and: ${number(all)})` }
const trackOf = (track: Track): string => (track.is === 'fixed' ? `.fixed(${number(track.px)})` : track.is === 'part' ? `.part(${fine(track.of)})` : track.is === 'hug' ? '.content' : track.share ? `.share(${number(track.share)})` : '.auto')

/** A row is as high as what stands in it, but for one that says more. */
const rowOf = (row: Row): string => (row.is === 'fixed' ? `.fixed(${number(row.px)})` : row.is === 'fill' ? call('.share', [number(row.share), row.least !== undefined && `least: ${number(row.least)}`]) : row.least === undefined ? '.content' : `.least(${number(row.least)})`)
/** Words as they are. In a string alone SwiftUI reads marks, so that 4*6*8 loses its stars. */
const textOf = (words: string): string => `Text(verbatim: ${quoted(words)})`

export function writeScreen({ frame, body, over, under }: Screen, { ink, face, drawing, picture, tells }: Names, missAt: (node: Node) => Miss): Written {
  const views: Views[] = [], states: string[] = [], free = naming()

  // -- Words --
  const styled = ({ type }: Run): string[] => [`${face(type)}, ${number(type.size)}`, ...(type.tracking ? [`tracking: ${number(type.tracking)}`] : []), `ink: ${ink(type.ink)}`, ...(type.lined ? [`lined: .${type.lined.is}(${type.lined.ink ? ink(type.lined.ink) : ''})`] : []), ...(type.even ? ['even: true'] : []), ...(type.italic ? ['italic: true'] : [])]
  const runOf = (run: Run): string => `${textOf(run.text)}.run(${[...styled(run), ...(run.raised ? [`raised: ${number(run.raised)}`] : [])].join(', ')})`
  const wordsOf = (node: Words): Code => {
    const { runs, align, straight, balanced, mostRows, rows } = node, first = runs[0]!, line = `line: ${number(leadOf(runs))}${balanced ? ', balanced: true' : ''}`
    if (runs.some(run => run.ground)) missAt(node)('a colour behind a few words', 'They stand on the same ground as the others.')
    if (runs.some(run => run.to !== undefined)) missAt(node)('a link among other words', 'It looks like one, and leads nowhere yet.')
    const set = runs.length === 1 && !first.raised ? changed([textOf(first.text)], [`.set(${[...styled(first), line].join(', ')})`]) : [...['Text(of:', ...indented(runs.map((run, i) => runOf(run) + (i < runs.length - 1 ? ',' : ''))), ')'], `.set(${face(first.type)}, ${number(first.type.size)}, ${line})`]
    return changed(set, [...(align !== 'start' && !(straight && rows === 1) ? [`.multilineTextAlignment(.${align === 'center' ? 'center' : 'trailing'})`] : []), ...(mostRows ? [`.lineLimit(${mostRows})`] : straight ? ['.fixedSize(horizontal: true, vertical: false)'] : [])])
  }

  // -- Rows, columns and grids --
  const leasts = new Map<Node, number>()
  /** What it holds, and it with its padding, cannot get narrower than this. */
  const leastIn = (node: Node): number => {
    const known = leasts.get(node), way = node.is === 'row' || node.is === 'grid' ? node.is : 'column', beside = (kid: Node) => leastOf(kid, way) + kid.apart.left + kid.apart.right, sum = (all: readonly number[], gap: number) => all.reduce((a, b) => a + b, 0) + gap * Math.max(0, all.length - 1)
    if (known !== undefined) return known
    const inside = node.is === 'words' ? (node.straight || !hasBreak(node) ? node.wide : 0)
      : node.is === 'row' && node.wraps === undefined ? (node.scrolls ? 0 : sum(node.kids.map(beside), node.gap))
      : node.is === 'row' || node.is === 'column' ? Math.max(0, ...node.kids.map(beside))
      : node.is === 'grid' ? sum(node.columns.map((track, i) => (track.is === 'fixed' ? track.px : Math.max(0, ...node.cells.filter(cell => cell.column === i && cell.across === 1).map(cell => beside(cell.node))))), node.gapX) : 0
    leasts.set(node, inside + node.pad.left + node.pad.right)
    return inside + node.pad.left + node.pad.right
  }
  const leastOf = (node: Node, way: Way): number => (node.width.is === 'fixed' ? (node.width.gives ? 0 : node.width.px) : sticksOut(node, way) ? 0 : Math.max(node.least.width ?? 0, node.width.is === 'hug' && !kidsOf(node).length ? node.at?.w ?? 0 : leastIn(node)))
  /** A browser leaves what stands in a column as wide as that, also where what it holds has to stick out, on this frame or on the narrowest phone. SwiftUI would make it, and all around it, wider.
   *  In a row or a grid it gets as wide as what it holds in a browser as well. Where a page keeps it from that, it came out narrower on this frame. */
  const sticksOut = (node: Node, way: Way): boolean => node.look.cuts || (node.width.is === 'fill' && node.at !== undefined && node.at.w * (way === 'column' || way === 'free' ? NARROWEST / frame.width : 1) < leastIn(node) - 1)
  /** In a column whose things begin at one side it is not seen whether this is as wide as the column, so nothing is said of it. */
  const isLoose = (node: Node, way: Way, across: Across): boolean => {
    if (sticksOut(node, way)) return false
    const { width, least, most, look, over, under, means, ratio, self } = node, begins = (at: Across) => at === 'start' || at === 'stretch'
    if (way !== 'column' || !begins(self ?? across) || width.is !== 'fill' || least.width !== undefined || most.width !== undefined || ratio !== undefined || !isBare(look) || over.length || under.length || means.button || means.link !== undefined) return false
    // What is spread over a row makes that as wide as it can get.
    return node.is === 'words' ? node.align === 'start' : node.is === 'column' ? begins(node.across) : node.is === 'row' ? (node.along === 'start' || (node.along === 'between' && node.kids.length > 1)) && !node.scrolls : false
  }
  /** What it has before the room is shared. */
  const baseOf = ({ width, pad }: Node): 'content' | number | Part => { const from = isFill(width) ? width.from ?? 0 : 0; return typeof from === 'number' ? Math.max(from, pad.left + pad.right) : from }
  /** An HStack gives the same as a browser where at most one thing gives way to the others, or all that do have the same before that. */
  const isShared = ({ kids, wraps, along }: Stack): boolean => {
    const grow = kids.flatMap(k => (isFill(k.width) ? [{ share: k.width.share, base: baseOf(k) }] : [])), [first] = grow, broken = kids.filter(k => !isFill(k.width) && k.width.is !== 'fixed' && isBroken(k))
    return wraps !== undefined || along === 'around' || kids.some(k => k.width.is === 'part' || (k.width.is === 'fixed' && k.width.gives)) || (grow.length > 1 && grow.some(g => g.share !== first!.share || typeof g.base !== 'number' || g.base !== first!.base)) || broken.length > 1 || (broken.length > 0 && grow.length > 0)
  }
  const lineOf = (row: Stack): Code => {
    const { kids, gap, along, across, wraps } = row
    if (isShared(row)) return block(call('Flex', [gap !== 0 && `gap: ${number(gap)}`, wraps !== undefined && `wraps: ${number(wraps)}`, along !== 'start' && `along: .${along}`, across !== 'stretch' && `across: .${across}`]), kids.flatMap(kid => viewOf(kid, 'flex', across)))
    const isSpread = along === 'between' || along === 'evenly', space = `Spacer(minLength: ${number(isSpread ? gap : 0)})`, grows = kids.some(k => isFill(k.width) && hasWords(k))
    const all = kids.flatMap((kid, i) => [...(isSpread && i ? [space] : []), ...changed(viewOf(kid, 'row', across), grows && !isFill(kid.width) && hasWords(kid) ? ['.layoutPriority(1)'] : [])])
    const code = block(call('HStack', [across !== 'center' && `alignment: ${ACROSS_ROW[across]}`, `spacing: ${number(isSpread ? 0 : gap)}`]), along === 'evenly' ? ['Spacer(minLength: 0)', ...all, 'Spacer(minLength: 0)'] : all)
    // Those that reach from its top to its bottom are as high as the highest, and not as high as there is room.
    return kids.some(k => isFill(k.height) || k.self) && row.height.is === 'hug' ? changed(code, ['.fixedSize(horizontal: false, vertical: true)']) : code
  }
  const columnOf = ({ kids, gap, along, across, height, pad }: Stack): Code => {
    const isSpread = along === 'between' && height.is !== 'hug', room = height.is === 'fixed' ? height.px - pad.top - pad.bottom : undefined
    // A VStack offers each the same. A part of a height that is known is known as well.
    const known = (kid: Node): Node => (kid.height.is === 'part' && room !== undefined ? { ...kid, height: { is: 'fixed', px: room * kid.height.of + (kid.height.and ?? 0) } } : kid)
    const all = kids.map(known).flatMap((kid, i) => [...((isSpread && i) || kid.pushes.top ? [`Spacer(minLength: ${number(isSpread ? gap : 0)})`] : []), ...viewOf(kid, 'column', across), ...(kid.pushes.bottom ? ['Spacer(minLength: 0)'] : [])])
    return block(call('VStack', [endOf(across) !== 'center' && `alignment: ${ACROSS_COLUMN[across]}`, `spacing: ${number(isSpread ? 0 : gap)}`]), all)
  }
  const foldsOf = ({ kids: [title, ...rest], folds, gap, across }: Stack): Code => [
    `${call('Folds', [folds === 'open' && 'isOpen: true', gap !== 0 && `spacing: ${number(gap)}`]).replace('()', '')} {`, ...indented(title ? viewOf(title, 'column', across) : []), '} rest: {', ...indented(rest.flatMap(kid => viewOf(kid, 'column', across))), '}',
  ]
  const gridOf = ({ columns, rows, height, least, pad, gapX, gapY, cells }: Grid): Code => block(call('Tracks', [`columns: [${columns.map(trackOf).join(', ')}]`, rows && `rows: [${rows.map(rowOf).join(', ')}]`, height.is !== 'hug' && 'fills: true', least.height !== undefined && least.height > pad.top + pad.bottom && `least: ${number(least.height - pad.top - pad.bottom)}`, gapX !== 0 && `gapX: ${number(gapX)}`, gapY !== 0 && `gapY: ${number(gapY)}`]), cells.flatMap(({ column, row, across, down, x, y, node }) => {
    // What reaches to the ends of its cell does so by itself.
    const fills = { ...node, width: x === 'stretch' && node.width.is === 'hug' ? { is: 'fill', share: 1 } as const : node.width, height: y === 'stretch' && node.height.is === 'hug' ? { is: 'fill', share: 1 } as const : node.height }
    return changed(viewOf(fills, 'grid', y), [`.${call('cell', [`${column}`, `${row}`, across > 1 && `across: ${across}`, down > 1 && `down: ${down}`, x !== 'stretch' && `x: .${x}`, y !== 'stretch' && `y: .${y}`])}`])
  }))

  // -- Fields --
  const fieldOf = (field: Field): Code => {
    const { kind, value, hint, hintInk, type, on, ends, means, called } = field, name = free(nameFor(means.label ?? called ?? '') ?? 'field'), set = `.set(${face(type)}, ${number(type.size)}, line: ${number(type.lead)}, ink: ${ink(type.ink)}, typed: .${kind === 'long text' ? 'many' : 'one'})`
    // Nobody sees what it is called, and a screen reader says it.
    const says = means.label ?? hint, label = says ? `{ ${textOf(says)} }` : '{}', change = (what: string, say: string) => missAt(field)(what, say, 'approximated')
    if (kind === 'check' || kind === 'one of') { change('a box to tick', 'It is the switch of the system.'); states.push(`@State private var ${name} = ${on}`); return changed([`Toggle(isOn: $${name}) ${label}`], ['.labelsHidden()']) }
    if (kind === 'range') { change('a slider', 'It is the one of the system.'); states.push(`@State private var ${name}: Double = ${number(Number(value) || 0)}`); return [`${call('Slider', [`value: $${name}`, ends && `in: ${ends.map(number).join('...')}`])}${says ? ` ${label}` : ''}`] }
    if (kind === 'choice' || kind === 'other') change('a field with a list or a picker', 'It is a field to write in. A Menu or a DatePicker can take its place.')
    states.push(`@State private var ${name} = ${quoted(value)}`)
    const isLong = kind === 'long text', words = [...styled({ text: hint, type: { ...type, ink: hintInk } }), `line: ${number(type.lead)}`]
    const hinted = hint ? [`.hint(${textOf(hint)}.set(${words.join(', ')}), shows: ${name}.isEmpty${isLong ? ', many: true' : ''})`, ...(says === hint ? [] : [`.accessibilityHint(${textOf(hint)})`])] : []
    // Without words of its own for an empty field the system would show there what it is called.
    return changed([`${call('TextField', [`text: $${name}`, `prompt: ${textOf('')}`, isLong && 'axis: .vertical'])} ${label}`], [set, ...hinted, '.textFieldStyle(.plain)'])
  }

  const contentOf = (node: Node): Code => {
    if (isEmpty(node)) return ['Color.clear']
    // One thing alone stands where the frame around it puts it.
    const [only, second] = node.is === 'row' || node.is === 'column' ? node.kids : []
    if (only && !second && (node.is === 'row' || node.is === 'column') && !node.scrolls && node.wraps === undefined && only.width.is !== 'part' && !only.pushes.top && !only.pushes.bottom) return viewOf(only, node.is, node.across)
    switch (node.is) {
      case 'words': return wordsOf(node)
      // What it keeps free goes to the side with what it holds.
      case 'row': return node.scrolls ? block('ScrollView(.horizontal, showsIndicators: false)', changed(lineOf(node), paddingOf(node.pad))) : lineOf(node)
      case 'column': return node.folds ? foldsOf(node) : columnOf(node)
      case 'grid': return gridOf(node)
      case 'drawing': return [`Image(${quoted(drawing(node))}, bundle: .design).resizable()`]
      case 'picture': return node.picture === undefined ? ['Color.clear'] : node.fit === 'cover' ? block('Color.clear.overlay', [`${picture(node.picture)}.resizable().scaledToFill()`]) : [`${picture(node.picture)}${node.fit === 'none' ? '' : `.resizable()${node.fit === 'contain' ? '.scaledToFit()' : ''}`}`]
      case 'field': return fieldOf(node)
    }
  }

  // -- What stands freely --
  const far = (inset: Inset | undefined): string | undefined => inset && ('px' in inset ? `.points(${number(inset.px)})` : `.part(${fine(inset.part)})`)
  const freeOf = ({ from, node }: Free, where: 'overlay' | 'background', edges: Edges = {}): Code => {
    const { top, right, bottom, left } = from, { width, height, apart } = node, px = (at: Inset | undefined) => (at && 'px' in at ? at.px : 0)
    // A part of a side is one of the room inside its edges.
    const edge = (side: keyof Edges) => edges[side]?.width ?? 0, inside = (side: keyof Edges, at: Inset | undefined) => far(at && 'px' in at ? { px: at.px - edge(side) } : at)
    if (width.is === 'part' || height.is === 'part' || [top, right, bottom, left].some(at => at && 'part' in at)) {
      const whole: Node = { ...node, ...(width.is === 'part' ? { width: FILLS } : {}), ...(height.is === 'part' ? { height: FILLS } : {}) }
      return block(`.${where}`, changed(block(call('Pinned', [
        top && `top: ${inside('top', top)}`, right && `right: ${inside('right', right)}`, bottom && `bottom: ${inside('bottom', bottom)}`, left && `left: ${inside('left', left)}`,
        width.is === 'part' && `width: ${partOf(width, apart.left + apart.right)}`, height.is === 'part' && `height: ${partOf(height, apart.top + apart.bottom)}`,
      ]), viewOf(whole, 'free', 'start')), paddingOf({ top: edge('top'), right: edge('right'), bottom: edge('bottom'), left: edge('left') })))
    }
    return block(`.${where}(alignment: ${corner(left ? 'start' : 'end', top ? 'start' : 'end')})`, changed(viewOf(node, 'free', 'start'), paddingOf({ top: px(top), right: px(right), bottom: px(bottom), left: px(left) })))
  }

  /** The room that a view takes, once its own padding is around what it holds. */
  const framesOf = (node: Node, way: Way, across: Across): Code => {
    const { width, height, least, most, pad, ratio, apart } = node, fixed: string[] = [], open: string[] = [], isBlank = isEmpty(node), loose = isLoose(node, way, across)
    const side = (name: 'width' | 'height', size: Size) => {
      const Name = name === 'width' ? 'Width' : 'Height', lower = least[name], upper = most[name], [a, b] = name === 'width' ? [pad.left, pad.right] : [pad.top, pad.bottom]
      // In a stack that has no height to give away, what grows downwards takes what it holds.
      if (size.is === 'fixed' && size.gives) open.push('minWidth: 0', `maxWidth: ${number(size.px)}`)
      else if (size.is === 'fixed') fixed.push(`${name}: ${number(Math.min(Math.max(size.px, lower ?? 0), upper ?? Infinity))}`)
      else if (size.is === 'hug' && isBlank && lower === undefined && ratio === undefined) fixed.push(`${name}: ${number(a + b)}`)
      else {
        if (lower !== undefined) open.push(`min${Name}: ${number(lower)}`)
        else if (name === 'width' && size.is === 'fill' && sticksOut(node, way)) open.push('minWidth: 0')
        // A view with nothing in it takes all the room by itself.
        // The row around it gives it its part, and it takes all of that.
        const reaches = size.is === 'fill' || (size.is === 'part' && way === 'flex' && name === 'width')
        if (reaches && !(upper === undefined && (isBlank || (loose && name === 'width')))) open.push(`max${Name}: ${upper === undefined ? '.infinity' : number(upper)}`)
      }
    }
    side('width', width)
    side('height', height)
    const at = holdsAt(node), aligned = at === '.center' || isBlank ? [] : [`alignment: ${at}`], beside = apart.left + apart.right, over = apart.top + apart.bottom
    // What it keeps free around it is taken from the room before it takes its part.
    const part = [width.is === 'part' && way !== 'flex' && `width: ${partOf(width, width.of * beside)}`, height.is === 'part' && `height: ${partOf(height, height.of * over)}`].filter(Boolean)
    return [...(fixed.length ? [`.frame(${[...fixed, ...aligned].join(', ')})`] : []), ...(open.length ? [`.frame(${[...open, ...aligned].join(', ')})`] : []), ...(part.length ? [`.part(${part.join(', ')})`] : [])]
  }

  /** A name for what holds others is that of each of them, unless it says what it is for. */
  const spokenAs = ({ is, means }: Node): Code => {
    if ((is !== 'row' && is !== 'column' && is !== 'grid') || means.button || means.link !== undefined) return []
    return means.whole ? ['.accessibilityElement()'] : means.label ? ['.accessibilityElement(children: .contain)'] : means.heading ? ['.accessibilityElement(children: .combine)'] : []
  }
  function viewOf(node: Node, way: Way, across: Across): Code {
    const { width, most, apart, pushes, pad, over, under, look, means, at, self, ratio, mark } = node
    let code = node.is === 'row' && node.scrolls ? contentOf(node) : changed(contentOf(node), paddingOf(pad))
    // A block is as wide as there is room. One that hugs is as wide as the widest that it holds, and those fill that.
    const kids = kidsOf(node), isHugging = width.is === 'hug' && (most.width !== undefined || ('folds' in node && node.folds !== undefined) || kids.some(k => k.width.is === 'part' || (k.width.is === 'fill' && !(node.is === 'column' && isLoose(k, 'column', node.across))))) && !(node.is === 'row' && node.scrolls)
    if (isHugging) code = block(call('Fit', [most.width !== undefined && `most: ${number(most.width)}`]).replace('()', ''), code)
    // What it holds does not make it as large as that by itself.
    if (ratio !== undefined) code = changed(code, [...(node.is === 'drawing' || node.is === 'picture' || isEmpty(node) ? [] : [`.frame(maxWidth: .infinity, maxHeight: .infinity${holdsAt(node) === '.center' ? '' : `, alignment: ${holdsAt(node)}`})`]), `.aspectRatio(${fine(ratio)}, contentMode: .fit)`])
    const worn = wornBy(look, at, ink, picture, missAt(node))
    code = changed(code, [...framesOf(node, way, across), ...under.toReversed().flatMap(one => freeOf(one, 'background', look.edges)), ...worn.behind, ...worn.above, ...over.flatMap(one => freeOf(one, 'overlay', look.edges)), ...worn.whole])
    if (means.button || means.link !== undefined) code = changed(block(`Button {} label:`, look.ground.length ? code : changed(code, ['.contentShape(Rectangle())'])), ['.buttonStyle(.plain)'])
    if (means.silent) code = changed(code, ['.accessibilityHidden(true)'])
    else code = changed(code, [...spokenAs(node), ...(means.label && node.is !== 'field' ? [`.accessibilityLabel(${textOf(means.label)})`] : []), ...(means.done === undefined ? [] : [`.accessibilityValue(${textOf(`${Math.round(means.done * 100)}%`)})`]), ...(means.heading ? ['.accessibilityAddTraits(.isHeader)', `.accessibilityHeading(.h${Math.min(LEVELS, means.heading)})`] : [])])
    if (tells && mark !== undefined) code = changed(code, [`.tells(${quoted(mark)}${isLoose(node, way, across) || (node.is === 'words' && width.is === 'hug' && node.rows > 1) ? ', loose: true' : ''})`])
    if (code.length > LONG && node !== body) {
      const name = free(nameFor(node.called ?? '') ?? node.is)
      views.push({ name, code })
      code = [name]
    }
    return changed(code, [...paddingOf(apart), ...placedOf(node, way, self ?? across, self !== undefined, pushes)])
  }
  /** What tells the row or the column around a view how to set it. */
  const placedOf = (node: Node, way: Way, across: Across, isOwn: boolean, pushes: Node['pushes']): Code => {
    const { width, apart } = node, x = pushes.left && pushes.right ? 'center' : pushes.left ? 'end' : pushes.right ? 'start' : undefined, all: string[] = [], sideways = apart.left + apart.right
    if (x && way !== 'free') all.push(`.frame(maxWidth: .infinity${x === 'center' ? '' : `, alignment: ${corner(x, 'center')}`})`)
    if (way === 'column' && !x && isOwn && width.is !== 'fill') all.push(`.frame(maxWidth: .infinity, alignment: ${corner(endOf(across), 'center')})`)
    if (way === 'row' && isOwn && node.height.is !== 'fill') all.push(`.frame(maxHeight: .infinity, alignment: ${corner('center', endOf(across))})`)
    if (way === 'flex') {
      const sits = isOwn ? `.${across}` : undefined, from = baseOf(node)
      if (x) all.push(call('.grows', ['from: nil', sits && `across: ${sits}`]))
      else if (isFill(width)) all.push(call('.grows', [width.share !== 1 && number(width.share), ...(typeof from === 'object' ? [`part: ${fine(from.of)}`, from.and !== undefined && `and: ${number(from.and)}`] : [from === 'content' ? 'from: nil' : from + sideways !== 0 && `from: ${number(from + sideways)}`]), sits && `across: ${sits}`]))
      else if (width.is === 'fixed' && width.gives) all.push(call('.grows', ['0', `from: ${number(width.px)}`, sits && `across: ${sits}`]))
      else if (width.is === 'part') { const more = (width.and ?? 0) + sideways; all.push(call('.takes', [fine(width.of), more !== 0 && `and: ${number(more)}`, sits && `across: ${sits}`])) }
      else if (sits) all.push(`.sits(${sits})`)
    }
    return all
  }

  // The last of a list lies on the others, and the first background of a view is the one next to it.
  const placed = (all: readonly Free[], isHeld: boolean, where: 'overlay' | 'background') => (where === 'overlay' ? all : all.toReversed()).filter(one => one.held === isHeld).flatMap(one => freeOf(one, where))
  const written = changed(viewOf(body, 'column', 'stretch'), [...placed(under, false, 'background'), ...placed(over, false, 'overlay')])
  return { body: written, views, states, held: { over: placed(over, true, 'overlay'), under: placed(under, true, 'background') } }
}
