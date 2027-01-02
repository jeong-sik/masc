// A part of the design at one of its places, taken apart: what is its own there,
// and what the place gives it.
import type { Built } from '../built.ts'
import type { Gift } from '../expand.ts'
import { naming } from './code.ts'
import { type Pieces, SHARE, type Signed, wordsOf } from './gifts.ts'
import { type Field, type FieldKind, FILLS, heldBy, HUGS, isStack, type Made, type Means, type Node, NOWHERE, PLAINLY, type Run, type Screen, type Share, type Slot, type Stack, withEach, type Words } from './screen.ts'
import { isTurning } from './turning.ts'

/** What the markup of a part says of it. */
export interface Described {
  readonly about: readonly string[]
  /** What it takes by its attributes, in the order in which they are written, each with what it says where nobody gives it. */
  readonly holes: ReadonlyMap<string, string | undefined>
  readonly slots: ReadonlySet<string>
  /** Those of its holes that name how it looks, such as a class, and those that go into a length or a picture. */
  readonly looks: ReadonlySet<string>
  readonly shapes: ReadonlySet<string>
  /** Those that turn something in it off. */
  readonly shuts: ReadonlySet<string>
}
/** The screen once more with signs in it, and what these stand for. */
export interface Signing extends Omit<Signed, 'layout'> { readonly screen: Screen; readonly read: (words: string) => Pieces }

/** What all the words of a screen are made of, by the run, the field or the means that has them, and what shows in its bars how far something is. */
export interface Woven { readonly pieces: ReadonlyMap<object, Pieces>; readonly shares: ReadonlySet<Node> }
export function wovenIn(screen: Screen, { screen: signed, read }: Signing): Woven {
  const pieces = new Map<object, Pieces>(), shares = new Set<Node>()
  const put = (one: object, drawn: string | undefined, said: string | undefined): void => { const its = drawn && said ? read(said) : undefined; if (its && wordsOf(its) === drawn) pieces.set(one, its) }
  const walk = (node: Node, other: Node | undefined): void => {
    if (other?.is !== node.is || other.mark !== node.mark) return
    if (other.width.is === 'part' && Math.abs(other.width.of - SHARE) < 1e-6) shares.add(node)
    if (node.is === 'words' && other.is === 'words') node.runs.forEach((run, i) => put(run, run.text, other.runs[i]?.text))
    if (node.is === 'field' && other.is === 'field') { put(node, node.hint, other.hint); node.offers?.forEach((offer, i) => put(offer, offer.text, other.offers?.[i]?.text)) }
    put(node.means, node.means.label, other.means.label)
    const its = heldBy(other)
    heldBy(node).forEach((kid, i) => walk(kid, its[i]))
  }
  walk(screen.body, signed.body)
  for (const side of ['over', 'under'] as const) screen[side].forEach(({ node }, i) => walk(node, signed[side][i]?.node))
  return { pieces, shares }
}

/** Why a place has the part written out. */
export const WHY = {
  several: 'It has more than one element on the outside there, and a component is one view.',
  among: 'It has no box of its own there: its words stand among others, or nobody sees it.',
  counted: 'Something in it is counted, or comes from its styles, so nobody can tell what it was given there.',
  styled: 'What stands in it brings its own look among other words.',
  elsewhere: 'What stands in it lies in a grid or on something else, or opens and closes it.',
  turns: 'It looks another way there once something around it opens or closes, or what stands in it does.',
  twice: 'It shows something that it is given at two places, and not in the same way.',
  shaped: 'It is given a length or a picture there.',
  other: 'It looks another way there, and nothing that it is given says so.',
} as const

/** Something that a place gives, as it stands there. */
export type Raw =
  | { readonly is: 'words' | 'number'; readonly words: Pieces }
  | { readonly is: 'state'; readonly mark: string; readonly of: FieldKind; readonly text: string; readonly on: boolean; readonly called: string | undefined; readonly among: string | undefined }
  | { readonly is: 'nodes'; readonly nodes: readonly Node[] }
  | { readonly is: 'action'; readonly mark: string }
export interface Held { readonly name: string; readonly raw: Raw }
export interface Placed {
  readonly at: string
  readonly part: string
  /** What it is there, with names in the place of what it was given. */
  readonly body: Node
  /** What it was given, by what that came through: a hole, a slot, or the mark of a field or of a button. */
  readonly holds: ReadonlyMap<string, Held>
  /** The names of what is in its fields, by their marks. */
  readonly names: ReadonlyMap<string, string>
  /** What became of the nodes of the page. */
  readonly became: ReadonlyMap<Node, Node>
  /** Why it is written out there, if it is. */
  readonly why: string | undefined
}

export const HOLE = 'hole ', SLOT = 'slot '
export const keyOf = ({ is, name }: Gift): string => `${is === 'hole' ? HOLE : SLOT}${name}`
/** What comes of pressing something, by the mark of that. */
export const doneBy = (mark: string): string => `does ${mark}`
/** Words as the part at one place has them: its own, and what it was given there. Undefined for what nobody can tell. */
export type Seen = string | { readonly gift: Gift; readonly words: Pieces } | undefined
const isOne = (a: Seen, b: Seen): boolean => typeof a === 'object' && typeof b === 'object' && a.gift.is !== 'hole' && a.gift.is === b.gift.is && a.gift.name === b.gift.name
/** A break between two texts of one slot was given with them. */
function mended(all: readonly Seen[]): readonly Seen[] {
  const made: Seen[] = []
  for (const piece of all) {
    const [one, between] = [made.at(-2), made.at(-1)]
    if (typeof piece === 'object' && typeof between === 'object' && isOne(between, piece)) made.splice(-1, 1, { gift: between.gift, words: [...between.words, ...piece.words] })
    else if (typeof piece === 'object' && typeof one === 'object' && typeof between === 'string' && !between.trim() && isOne(one, piece)) made.splice(-2, 2, { gift: one.gift, words: [...one.words, between, ...piece.words] })
    else made.push(piece)
  }
  return made
}
const apart = (pieces: Pieces, at: string): readonly Seen[] => pieces.flatMap((piece): readonly Seen[] => (typeof piece === 'string' ? [piece] : !piece.gift ? [undefined] : piece.gift.at === at ? [{ gift: piece.gift, words: piece.words }] : apart(piece.words, at)))
export const seenAt = (pieces: Pieces, at: string): readonly Seen[] => mended(apart(pieces, at))
/** Its own letters that follow each other are one piece. */
export const joined = (all: Made): Made => all.reduce<Made>((made, piece) => { const last = made.at(-1); return typeof piece === 'string' && typeof last === 'string' ? [...made.slice(0, -1), last + piece] : [...made, piece] }, [])
export const isMade = (made: Made): boolean => made.some(piece => typeof piece !== 'string')

export interface Reads { readonly woven: Woven; readonly signing: Signing; readonly built: Built; readonly parts: ReadonlyMap<string, Described>; /** The name of something that a component is given. */ readonly valueFor: (called: string) => string }
/** `withNodes` are the slots that have more than words in them at another place, by their keys. */
export function readAt(root: Node, { at, part }: { readonly at: string; readonly part: string }, { woven: { pieces, shares }, signing, built, parts, valueFor }: Reads, withNodes: ReadonlySet<string>): Placed {
  const inside = `${at}/`, { slots, shapes } = parts.get(part)!, { given, fills } = built.places[at]!, whys = new Set<string>(), holds = new Map<string, Held>(), names = new Map<string, string>(), became = new Map<Node, Node>(), once = naming()
  const hold = (key: string, wanted: string, raw: Raw): string => {
    const known = holds.get(key), name = known?.name ?? once(valueFor(wanted))
    if (known && !('words' in raw && 'words' in known.raw && wordsOf(raw.words) === wordsOf(known.raw.words))) whys.add(WHY.twice)
    // One that is a number somewhere is one everywhere.
    if (!known || raw.is === 'number') holds.set(key, { name, raw })
    return name
  }
  /** What some words are made of. None where they are all of the part. */
  const madeOf = (its: Pieces | undefined): Made | undefined => {
    if (!its) whys.add(WHY.counted)
    const made = seenAt(its ?? [], at).flatMap((piece): Made => {
      if (typeof piece === 'string') return [piece]
      if (!piece || piece.gift.is === 'element') { whys.add(piece ? WHY.styled : WHY.counted); return [] }
      return [{ takes: hold(keyOf(piece.gift), piece.gift.name || 'text', { is: 'words', words: piece.words }) }]
    })
    return isMade(made) ? joined(made) : undefined
  }

  // -- What stands in its slots. --
  const said = (node: Node): readonly Seen[] => (node.is === 'words' ? node.runs.flatMap(run => seenAt(pieces.get(run) ?? [], at)).filter(piece => typeof piece !== 'string' || piece.trim()) : heldBy(node).flatMap(said))
  const isFromSlot = (piece: Seen): boolean => typeof piece === 'object' && piece.gift.is !== 'hole'
  /** It was given, and nothing of the part is in it. */
  const isGiven = (node: Node): boolean => {
    if (node.mark !== undefined) return node.mark !== at && !node.mark.startsWith(inside)
    const all = said(node)
    return isStack(node) ? node.kids.length > 0 && node.kids.every(isGiven) : all.length > 0 && all.every(isFromSlot)
  }
  const slotOf = (node: Node): string | undefined => {
    const [only, more] = slots
    return more === undefined ? only : said(node).flatMap(piece => (typeof piece === 'object' && isFromSlot(piece) ? [piece.gift.name] : []))[0] ?? Object.entries(fills).find(([, marks]) => node.mark !== undefined && marks?.includes(node.mark))?.[0]
  }
  /** The words alone that stand in a slot are a text. All else is for whoever uses the component to say. */
  const shown = (slot: string, nodes: readonly [Node, ...Node[]], { is, along, height, kids, folds }: Stack): Node => {
    const [first, second] = nodes, key = `${SLOT}${slot}`
    if (!second && first.is === 'words' && first.mark === undefined && !withNodes.has(key)) return own(first)
    // The title of what opens is one thing, and only a row can put room between things that it does not know.
    if ((folds !== undefined && first === kids[0]) || (second && is === 'column' && height.is !== 'hug' && !/^(start|center|end)$/.test(along))) whys.add(WHY.elsewhere)
    if (nodes.some(isTurning)) whys.add(WHY.turns)
    const shows: Slot = { ...PLAINLY, is: 'slot', takes: hold(key, slot || 'content', { is: 'nodes', nodes }), width: HUGS, height: HUGS }
    became.set(first, shows)
    return shows
  }
  const kidsIn = (stack: Stack): readonly Node[] => {
    const groups: { readonly slot: string | undefined; readonly nodes: [Node, ...Node[]] }[] = []
    for (const kid of stack.kids) {
      const slot = isGiven(kid) ? slotOf(kid) : undefined, last = groups.at(-1)
      if (last && slot !== undefined && last.slot === slot) last.nodes.push(kid); else groups.push({ slot, nodes: [kid] })
    }
    return groups.map(({ slot, nodes }) => (slot === undefined ? own(nodes[0]) : shown(slot, nodes, stack)))
  }

  // -- What is its own. --
  /** How far a bar is, where the place says that. */
  const shareOf = (mark: string): Share | undefined => {
    const bar = signing.counted.get(mark), [piece, more] = bar ? seenAt(signing.read(bar.value), at) : []
    if (!bar || typeof piece !== 'object' || more !== undefined) return undefined
    const words = wordsOf(piece.words)
    // One that is not written as a program writes it would show in other letters.
    if (String(Number(words)) !== words) { whys.add(WHY.shaped); return undefined }
    return { takes: hold(keyOf(piece.gift), piece.gift.name, { is: 'number', words: piece.words }), of: bar.most }
  }
  /** One element does one thing, also where it is there in several looks: a link among words, or what a title shows once its part is open. The outermost elements of a part that stands in this one have one mark, and each of them does something else. */
  const pressing = (mark: string, called: string): string => {
    const key = doneBy(mark), isSeveral = (built.places[mark]?.draws.length ?? 0) > 1
    return (isSeveral ? undefined : holds.get(key)?.name) ?? hold(key, called, { is: 'action', mark })
  }
  const meant = ({ mark = '', called, means }: Node): Means => {
    const made = means.label === undefined ? undefined : madeOf(pieces.get(means)), by = means.done === undefined ? undefined : shareOf(mark)
    // One that nobody can press waits for nothing.
    const does = !means.disabled && (means.button || means.link !== undefined) ? pressing(mark, called ?? (means.link === undefined ? 'button' : 'link')) : undefined
    return { ...means, ...(means.link === undefined ? {} : { link: '' }), ...(made ? { made } : {}), ...(by ? { by } : {}), ...(does === undefined ? {} : { does }) }
  }
  const linked = ({ mark = '', called }: Run): Pick<Run, 'to' | 'mark' | 'does'> => ({ to: '', mark: mark.slice(inside.length), does: pressing(mark, called ?? 'link') })
  const worded = ({ runs }: Words): Pick<Words, 'runs'> => ({ runs: runs.map(run => { const made = run.text ? madeOf(pieces.get(run)) : undefined; return { ...run, ...(run.to === undefined ? {} : linked(run)), ...(made ? { made } : {}) } }) })
  const offered = ({ offers }: Field): Pick<Field, 'offers'> => (offers ? { offers: offers.map(offer => { const made = offer.text ? madeOf(pieces.get(offer)) : undefined; return made ? { ...offer, made } : offer }) } : {})
  const kept = (field: Field): Pick<Field, 'keeps' | 'made' | 'offers'> => {
    const { mark = '', kind, value: text, on } = field, isTicked = kind === 'check' || kind === 'one of', value = isTicked ? undefined : signing.kept.get(mark), [piece, more] = value === undefined ? [] : seenAt(signing.read(value), at), gift = typeof piece === 'object' && more === undefined ? piece.gift : undefined
    const made = field.hint ? madeOf(pieces.get(field)) : undefined, keeps = hold(gift ? keyOf(gift) : `keeps ${mark}`, gift?.name ?? (isTicked ? 'is on' : 'value'), { is: 'state', mark, of: kind, text, on, called: field.means.label ?? field.called, among: field.among })
    names.set(mark, keeps)
    return { keeps, ...(made ? { made } : {}), ...offered(field) }
  }
  /** Which others go off when one goes on is for whoever uses the component to say, as all that is in its fields. */
  const alone = (node: Node): Node => { if (node.is !== 'field') return node; const { among, ...field } = node; return field }
  /** The bar that the walk is in. */
  let bar: { readonly done: number; readonly by: Share } | undefined
  function own(node: Node): Node {
    const isRoot = node === root, before = bar, means = meant(node)
    if (!isRoot && node.mark !== undefined && !node.mark.startsWith(inside)) whys.add(WHY.elsewhere)
    if (node.mark !== undefined && signing.redrawn.has(node.mark)) whys.add(WHY.shaped)
    if (means.by) bar = { done: means.done!, by: means.by }
    const said = node.is === 'words' ? worded(node) : node.is === 'field' ? kept(node) : {}, { mark, self, ...rest } = isStack(node) ? { ...withEach({ ...node, kids: [] }, own), kids: kidsIn(node) } : withEach(alone(node), own)
    bar = before
    const made = {
      ...rest, ...said, means, ...(isRoot ? { apart: NOWHERE, pushes: {} } : {}), ...(self === undefined || isRoot ? {} : { self }), ...(mark === undefined ? {} : { mark: mark.slice(inside.length) }),
      ...(before && shares.has(node) ? { width: { is: 'part', of: before.done, by: before.by } } : {}),
    } as Node
    became.set(node, made)
    return made
  }

  // What part of its room it has belongs to the place. There it takes all of what it is given.
  const body = own(root), sized = (side: 'width' | 'height') => (/^(fill|part)$/.test(body[side].is) ? { [side]: FILLS } : {})
  if ([...shapes].some(name => given[name] !== undefined)) whys.add(WHY.shaped)
  if (isTurning(root)) whys.add(WHY.turns)
  return { at, part, body: { ...body, ...sized('width'), ...sized('height') }, holds, names, became, why: [...whys][0] }
}
