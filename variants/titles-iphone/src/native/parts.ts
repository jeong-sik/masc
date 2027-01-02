// The parts of a design as components. What a part is at all of its places
// becomes one view, and what changes from one place to the next is what that
// view takes. A place where that cannot be said keeps everything written out.
import type { Built } from '../built.ts'
import type { LayoutBox } from '../eyes/layout.ts'
import { few, type Loss } from '../loss.ts'
import { isAlike } from './alike.ts'
import { naming, plainly } from './code.ts'
import { wordsOf } from './gifts.ts'
import { isOff } from './means.ts'
import { type Described, doneBy, HOLE, isMade, joined, keyOf, type Placed, readAt, type Reads, seenAt, type Signing, SLOT, WHY, wovenIn } from './places.ts'
import { type Component, FILLS, type Gift, HUGS, type Made, type Node, nodesIn, nodesOf, type Run, type Screen, type Taken, turned, type Use, withEach } from './screen.ts'
import { isChoice } from './seen.ts'
import { boxesIn } from './widths.ts'

type Side = 'width' | 'height'
const SIDES = ['width', 'height'] as const
/** What a tap is called. Nothing else has that name. */
export const ACTION = 'action'
/** What turns off something that a part draws: what is around its place, or the part itself. */
type Shut = 'around' | 'itself'
interface Standing {
  readonly place: Placed
  /** The sides of its room that it fills there. */
  readonly fills: Readonly<Record<Side, boolean>>
  readonly shut: Shut | undefined
  /** What it was given that names how it looks. */
  readonly kind: string
}

/** Those that a tree can tell from what is around them, by the marks of the elements that name them. */
export const usesIn = ({ places }: Built): ReadonlyMap<string, string> => new Map(Object.entries(places).flatMap(([at, { part, draws, bare }]) => (draws.length === 1 && bare === undefined ? [[at, part] as const] : [])))
/** The places where something that a part draws is off, by their marks. Those of all that it draws there begin with that of the place. */
export function shutIn(page: LayoutBox): ReadonlyMap<string, Shut> {
  const all = new Map<string, Shut>()
  for (const { mark = '', attributes: { disabled: by } } of boxesIn(page).filter(isOff)) mark.split('/').forEach((_, i, steps) => {
    const at = steps.slice(0, i + 1).join('/')
    if (!`${by}/`.startsWith(`${at}/`)) all.set(at, 'around'); else if (!all.has(at)) all.set(at, 'itself')
  })
  return all
}
/** The outermost nodes of the parts. A cell can stretch one that would only be as large as what it holds. */
function rootsIn(screen: Screen): readonly { readonly node: Node; readonly use: Use; readonly fills: Standing['fills'] }[] {
  const all = nodesOf(screen), cells = new Map(all.flatMap(node => (node.is === 'grid' ? node.cells.map(cell => [cell.node, cell] as const) : [])))
  return all.flatMap(node => {
    const cell = cells.get(node), fills = (side: Side, across: string | undefined) => /^(fill|part)$/.test(node[side].is) || (node[side].is === 'hug' && across === 'stretch')
    return node.use ? [{ node, use: node.use, fills: { width: fills('width', cell?.x), height: fills('height', cell?.y) } }] : []
  })
}

/** Whether it is as large as what it holds or as its room belongs to the place, and whether it gives way there. So neither is a difference between two of them. */
const sized = ({ body }: Placed): Node => ({ ...body, ...Object.fromEntries(SIDES.map(side => { const size = body[side]; return [side, size.is === 'fill' ? HUGS : size.is === 'fixed' ? { is: 'fixed', px: size.px } : size] })) } as Node)
function alikeIn(all: readonly Standing[]): readonly (readonly [Standing, ...Standing[]])[] {
  const groups: [Standing, ...Standing[]][] = []
  for (const one of all) {
    const group = groups.find(([first]) => isAlike(sized(first.place), sized(one.place)))
    if (group) group.push(one); else groups.push([one])
  }
  return groups
}
/** One of each that were given the same for how they look, and any of these can name them all. What most were given comes first. All of them are on where one of them is. Else what is around them turns them off where that is so for any, and then comes what they were given for that. */
function namesakes(group: readonly Standing[]): readonly Standing[] {
  const isOn = group.some(one => !one.shut)
  const by = (shut: Standing['shut']): readonly Standing[] => [...Map.groupBy(group.filter(one => one.shut === shut), ({ kind }) => kind).values()].toSorted((a, b) => b.length - a.length).flatMap(same => same.slice(0, 1))
  return isOn ? [...by(undefined), ...by('around')].map(one => ({ ...one, shut: undefined })) : [...by('around'), ...by('itself')]
}
/** How many of them can go by one of their names that no other goes by. */
function namedIn(all: readonly (readonly string[])[]): number {
  const owners = new Map<string, readonly string[]>()
  /** Whether it gets one. The owner of a name can go by another of its own. */
  const give = (names: readonly string[], asked: Set<string>): boolean => names.some(name => {
    const owner = owners.get(name), isFree = !asked.has(name) && (!owner || give(owner, asked.add(name)))
    if (isFree) owners.set(name, names)
    return isFree
  })
  return all.filter(names => give(names, new Set())).length
}
/** One of its own names for each, that no other has, and for as many of them as can be. Those that come first have their first one, as far as nobody goes without for that. */
export function namesFor<T extends { readonly names: ReadonlyMap<string, unknown> }>(all: readonly T[]): ReadonlyMap<T, string> {
  const left = all.map(({ names }): readonly string[] => [...names.keys()]), most = namedIn(left), goes = new Map<T, string>()
  all.forEach((one, i) => {
    const taken = new Set(goes.values()), name = left[i]!.find(name => !taken.has(name) && namedIn(left.with(i, [name])) === most)
    left[i] = name === undefined ? [] : [name]
    if (name !== undefined) goes.set(one, name)
  })
  return goes
}

const isWhole = (words: string): boolean => /^-?\d+$/.test(words)
/** What a component takes: what its markup names first, and in that order. */
function takenBy(places: readonly Placed[], { holes }: Described): readonly Taken[] {
  const all = [...places[0]?.holds ?? []], order = [...holes.keys()], rankOf = (key: string) => { const at = key.startsWith(HOLE) ? order.indexOf(key.slice(HOLE.length)) : -1; return at < 0 ? order.length : at }
  // A tap has one name everywhere, unless there are several of them or an author calls something else by that.
  const isOnly = all.filter(([, { raw }]) => raw.is === 'action').length === 1 && !all.some(([, { name, raw }]) => raw.is !== 'action' && name === ACTION)
  return all.toSorted(([a], [b]) => rankOf(a) - rankOf(b)).map(([key, { name, raw }]): Taken => {
    if (raw.is === 'action') return { is: 'action', name: isOnly ? ACTION : name }
    if (raw.is === 'state') return { is: 'state', name, of: raw.of }
    const main = key === SLOT ? { main: true as const } : {}
    if (raw.is === 'nodes') return { is: 'nodes', name, ...main }
    const said = places.flatMap(({ holds }) => { const its = holds.get(key)?.raw; return its && 'words' in its ? [wordsOf(its.words)] : [] }), otherwise = key.startsWith(HOLE) ? holes.get(key.slice(HOLE.length)) : undefined
    if (raw.is === 'words') return { is: 'words', name, ...(otherwise ? { otherwise } : {}), ...main }
    return { is: 'number', name, whole: [...said, ...(otherwise ? [otherwise] : [])].every(isWhole), ...(otherwise?.trim() && Number.isFinite(Number(otherwise)) ? { otherwise: Number(otherwise) } : {}) }
  })
}

const rowsIn = ({ body }: Placed): number => nodesIn(body).reduce((sum, node) => sum + (node.is === 'words' ? node.rows : 0), 0)
/** The body with every letter that a place gives, since these tell which fonts it needs. */
function lettered(from: Placed, places: readonly Placed[]): Node {
  const letters = new Map<Run | Node, Set<string>>(), all = places.map(({ body }) => nodesIn(body))
  nodesIn(from.body).forEach((node, i) => { if (node.is === 'words') node.runs.forEach((run, j) => { if (run.made) letters.set(run, new Set(all.flatMap(nodes => { const its = nodes[i]; return its?.is === 'words' ? [...its.runs[j]?.text ?? ''] : [] }))) }) })
  nodesIn(from.body).forEach((node, i) => { if (isChoice(node)) letters.set(node, new Set(all.flatMap(nodes => { const its = nodes[i]; return its && isChoice(its) ? [...its.value, ...(its.offers ?? []).flatMap(({ text }) => [...text])] : [] }))) })
  const said = (one: Run | Node): { readonly letters?: string } => { const its = letters.get(one); return its ? { letters: [...its].join('') } : {} }
  const turn = (node: Node): Node => { const held = withEach(node, turn); return held.is === 'words' ? { ...held, runs: held.runs.map(run => ({ ...run, ...said(run) })) } : held.is === 'field' ? { ...held, ...said(node) } : held }
  return turn(from.body)
}
/** A component, and the place that shows how it looks. */
interface Drawn { readonly component: Component; readonly from: Placed }
/** One that is as high as its room at every place still says so of each of them: on the page that is no more than what it holds, and in an app there can be more. */
function componentOf(group: readonly [Standing, ...Standing[]], name: string, described: Described): Drawn {
  const places = group.map(({ place }) => place), [first] = group
  // The place with the most words shows where its lines end, and how round something is that is as high as these.
  const from = places.toSorted((a, b) => rowsIn(b) - rowsIn(a) || (b.body.at?.h ?? 0) - (a.body.at?.h ?? 0))[0] ?? first.place, fills = SIDES.filter(side => group.some(one => one.fills[side]) && (side === 'height' || !group.every(one => one.fills[side])))
  const { use, ...body } = lettered(from, places), gives = places.some(({ body: { width } }) => width.is === 'fixed' && width.gives)
  const sides = SIDES.map(side => { const size = body[side]; return [side, size.is === 'fixed' ? { is: 'fixed', px: size.px, ...(gives && side === 'width' ? { gives } : {}) } : !/^(fill|hug)$/.test(size.is) ? size : !fills.includes(side) && first.fills[side] ? FILLS : HUGS] as const })
  return { from, component: { name, part: first.place.part, about: described.about, takes: takenBy(places, described), body: { ...body, ...Object.fromEntries(sides) } as Node, fills } }
}
/** Where there is one tap, its name is the same everywhere. */
function doing(node: Node): Node {
  const held = withEach(node, doing), all = held.is === 'words' ? { ...held, runs: held.runs.map(run => (run.does === undefined ? run : { ...run, does: ACTION })) } : held
  return node.means.does === undefined ? all : { ...all, means: { ...all.means, does: ACTION } }
}
const hasOneTap = ({ takes }: Component): boolean => takes.some(one => one.is === 'action' && one.name === ACTION)

/** Names that code can have for a component, and for something that it is given. */
export interface Named extends Pick<Reads, 'valueFor'> { readonly typeFor: (called: string) => string }
export interface Parted { readonly screen: Screen; readonly lost: readonly Omit<Loss, 'in'>[] }
/** The screen with the parts of its design as components. `screen` was read with the uses of `usesIn`. */
export function parted(screen: Screen, signing: Signing, built: Built, parts: ReadonlyMap<string, Described>, shuts: ReadonlyMap<string, Shut>, { typeFor, valueFor }: Named): Parted {
  const reads: Reads = { woven: wovenIn(screen, signing), signing, built, parts, valueFor }, roots = rootsIn(screen), once = naming(), made: Drawn[] = [], called = new Map<string, { readonly component: Component; readonly place: Placed }>()
  const left = new Map<string, { readonly part: string; readonly why: string; readonly marks: string[] }>()
  const leave = (part: string, at: string, why: string): void => { const key = `${part} ${why}`, one = left.get(key) ?? { part, why, marks: [] }; one.marks.push(at); left.set(key, one) }
  const seen = new Set(roots.map(({ use }) => use.at))
  for (const [at, { part, draws, bare }] of Object.entries(built.places)) if (!seen.has(at)) leave(part, at, draws.length > 1 || bare !== undefined ? WHY.several : WHY.among)

  const byPart = Map.groupBy(roots, ({ use }) => use.part), theirs = new Set([...byPart.keys()].map(part => typeFor(part)))
  for (const [part, all] of byPart) {
    const described = parts.get(part)
    if (!described) continue
    // What turns it off goes by the name that the part has for that, since a browser asks no more than whether `disabled` is there.
    const kindOf = (at: string, holes: ReadonlySet<string>): string => [...holes].flatMap(name => { const word = built.places[at]!.given[name]; return word === undefined ? [] : [word && !(shuts.get(at) === 'itself' && described.shuts.has(name)) ? word : name] }).join(' ')
    const read = (withNodes: ReadonlySet<string>): readonly Standing[] => all.map(({ node, use, fills }) => ({ place: readAt(node, use, reads, withNodes), fills, shut: shuts.get(use.at), kind: kindOf(use.at, described.looks) }))
    const first = read(new Set()), withNodes = new Set(first.flatMap(({ place }) => [...place.holds].flatMap(([key, { raw }]) => (raw.is === 'nodes' ? [key] : [])))), standing = withNodes.size ? read(withNodes) : first
    for (const { place } of standing) if (place.why !== undefined) leave(part, place.at, place.why)
    const groups = alikeIn(standing.filter(({ place }) => place.why === undefined)), nameOf = (kind: string, shut?: Shut) => typeFor(`${part} ${kind}${shut === 'around' ? ' off' : ''}`), alone = nameOf('')
    // What they were given for their look tells them from each other. One that is off always says so, by the word that it was given for that, or because of what is around it. Only a part that is never on has no word for it: that is how it is.
    const looks = groups.map(group => ({ group, names: new Map<string, { readonly shut: Shut | undefined; readonly name: string }>(namesakes(group).map(({ place, shut, kind: given }) => {
      const kind = groups.length > 1 ? given : shut === 'itself' ? kindOf(place.at, described.shuts) : ''
      return [`${shut} ${kind}`, { shut, name: nameOf(kind, shut) }]
    })) }))
    // Where there are fewer names than looks, those that most places have get one. Which one that is does not hang on how many they are.
    const kept = namesFor(looks.toSorted((a, b) => b.group.length - a.group.length)), goes = namesFor(looks.filter(look => kept.has(look)))
    const named = looks.flatMap(look => {
      const its = look.names.get(goes.get(look) ?? '')
      if (its) return [{ group: look.group, ...its }]
      for (const { place } of look.group) leave(part, place.at, WHY.other)
      return []
    })
    // The file of a part is called as the first of them. So that one goes without a word of its own that cannot stand in the name of a file.
    const leads = named.map(({ name }) => name).toSorted()[0]
    // Those that were given nothing are what the part is by itself, and then come those that most places have.
    for (const { group, shut, name } of named.toSorted((a, b) => Number(a.name !== alone) - Number(b.name !== alone) || b.group.length - a.group.length)) {
      // The name that another part has by itself stays with that one.
      const wanted = name === leads && plainly(name) !== name ? nameOf('', shut) : name, one = componentOf(group, once(wanted !== alone && theirs.has(wanted) ? `${wanted}2` : wanted), described)
      made.push(one)
      for (const { place } of group) called.set(place.at, { component: one.component, place })
    }
  }

  /** What one place gives, as the part of another place sees it that it stands in, or as the page does. */
  const givenAt = (place: Placed, { takes }: Component, by: Placed | undefined, turn: (node: Node) => Node): NonNullable<Use['gives']> => Object.fromEntries([...place.holds.values()].flatMap(({ name, raw }): readonly (readonly [string, Gift])[] => {
    const own = raw.is === 'action' ? by?.holds.get(doneBy(raw.mark))?.name : raw.is === 'state' ? by?.names.get(raw.mark) : undefined, outer = by && called.get(by.at)
    if (raw.is === 'action') return own === undefined ? [] : [[takes.some(one => one.is === 'action' && one.name === ACTION) ? ACTION : name, { is: 'action', does: outer && hasOneTap(outer.component) ? ACTION : own }]]
    if (raw.is === 'state') return [[name, { is: 'state', text: raw.text, on: raw.on, ...(raw.called ? { called: raw.called } : {}), ...(own !== undefined ? { keeps: own } : raw.among === undefined ? {} : { among: raw.among }) }]]
    if (raw.is === 'nodes') return [[name, { is: 'nodes', nodes: (by ? raw.nodes.flatMap(node => by.became.get(node) ?? []) : raw.nodes).map(turn) }]]
    const text = wordsOf(raw.words), all = by ? joined(seenAt(raw.words, by.at).flatMap((piece): Made => (typeof piece === 'string' ? [piece] : piece ? [{ takes: by.holds.get(keyOf(piece.gift))?.name ?? '' }] : []))) : [], [only] = all
    return [[name, raw.is === 'number' ? { is: 'number', number: Number(text), ...(typeof only === 'object' && all.length === 1 ? { by: { takes: only.takes, of: 1 } } : {}) } : { is: 'words', text, ...(isMade(all) ? { made: all } : {}) }]]
  }))
  const using = (by: Placed | undefined): (node: Node) => Node => {
    const turn = (node: Node): Node => {
      const { use, ...all } = withEach(node, turn), its = use && called.get(use.at)
      // In a component it has the mark that its element has in the part.
      return (use ? { ...all, use: { ...use, ...(by ? { at: use.at.slice(by.at.length + 1) } : {}), ...(its ? { is: its.component.name, gives: givenAt(its.place, its.component, by, turn) } : {}) } } : all) as Node
    }
    return turn
  }
  const components = made.map(({ component, from }) => ({ ...component, body: using(from)(hasOneTap(component) ? doing(component.body) : component.body) }))
  const standing = new Set(Object.values(built.places).map(({ part }) => part))
  return {
    screen: { ...turned(screen, using(undefined)), components: components.toSorted((a, b) => (a.name < b.name ? -1 : 1)) },
    lost: [
      ...[...left.values()].map(({ part, why, marks }) => ({ what: `${part} at ${few(marks)}`, outcome: 'approximated' as const, say: `It is written out there, and not as a component. ${why}` })),
      ...[...parts.keys()].filter(part => !standing.has(part)).map(part => ({ what: part, outcome: 'dropped' as const, say: 'It does not stand on the page, so nobody saw how it looks on a phone.' })),
    ],
  }
}
