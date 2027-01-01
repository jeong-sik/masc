// What the choices of a page are for, told from what wears them in the
// drawing. A role is given only where the drawing leaves no doubt: a wrong name
// is worse than a plain one.
import { type Colour, contrast, fromHex, toHex, toRgb } from '../colour.ts'
import type { Seen } from '../eyes/look.ts'
import { area } from '../eyes/palette.ts'
import { toNumber } from '../share.ts'
import type { Choice } from './choices.ts'
import type { Sort } from './decides.ts'
import { spaced } from './kept.ts'
import { isOurs } from './places.ts'
import type { Reading } from './readings.ts'
import { type Role, sharedAs } from './shared.ts'
import { isDecision, same } from './value.ts'
import type { Worn } from './wearing.ts'
import type { Wearer } from './won.ts'

/** Says that a choice has a role, with how much of the page wears it so. */
type Say = (choice: Choice, role: Role | undefined, weight: number) => void

/** The most of something, by weight. */
export function most<K>(pairs: Iterable<readonly [K, number]>): [K, number][] {
  const sums = new Map<K, number>()
  for (const [key, weight] of pairs) sums.set(key, (sums.get(key) ?? 0) + weight)
  return [...sums].sort((a, b) => b[1] - a[1])
}
/** What wears it on the wide screen in the light, where all roles are read. */
const wornOn = ({ worn }: Choice) => worn.filter(w => w.screen === 'wide' && w.by.shown)
const isWords = ({ by }: Worn) => by.chars > 0
const letters = (c: Choice) => wornOn(c).filter(isWords).reduce((n, w) => n + w.by.chars, 0)
const px = (w: Wearer, property: string) => parseFloat(w.styles[property] ?? '') || 0
/** An element and all that are around it, up to the page. */
function* outwards(w: Wearer, { wearers }: Reading): Generator<Wearer> { for (let e: Wearer | undefined = w; e; e = e.parent === undefined ? undefined : wearers.get(e.parent)) yield e }

/** What a colour came to in the drawing. */
export function shownAs(c: Choice): string | undefined {
  const plain = c.worn.find(w => w.screen === 'wide' && /^(?:color|fill|stroke|background-color|border-.*-color)$/.test(w.property))
  return plain?.by.styles[plain.property] ?? (c.light.kind === 'colour' ? toHex(c.light.colour) : undefined)
}

// -- Colours. --

const COLOURED = 0.05, ONE_HUE = 40, STRONGER = 0.03
const colourOf = (hex: string): Colour => fromHex(hex) ?? { l: 0, c: 0, h: 0, a: 1 }
const sameHue = (a: Colour, b: Colour) => Math.abs(((a.h - b.h + 540) % 360) - 180) < ONE_HUE
/** Buttons and cards often have a border that lets everything through, and only takes up its room. */
const isSeen = (hex: string) => colourOf(hex).a > 0
/** The sides of an element where a line is seen. */
const linedOn = (w: Wearer) => ['top', 'right', 'bottom', 'left'].filter(s => px(w, `border-${s}-width`) > 0 && isSeen(w.styles[`border-${s}-color`] ?? ''))

/** The colours by what they do. What `named` says of some of them holds, and no other one has its role. */
function colourRoles(all: readonly Choice[], wide: Reading, seen: readonly Seen[], named: ReadonlyMap<Choice, Role>): Map<string, Role> {
  const roles = new Map(all.flatMap(c => { const role = named.get(c), hex = shownAs(c); return role && hex ? [[hex, role] as const] : [] })), held = new Set(roles.values())
  const wearers = [...wide.wearers.values()].filter(w => w.shown), known = new Set(all.flatMap(c => (c.worn.length ? shownAs(c) ?? [] : [])).filter(isSeen))
  const take = (hex: string | undefined, role: Role) => { if (hex && known.has(hex) && !roles.has(hex) && !held.has(role)) roles.set(hex, role) }
  const light = seen.filter(s => !s.frame.dark), page = light.at(-1), share = (hex: string) => Math.min(...light.map(s => toNumber(area(s.tally, toRgb(colourOf(hex))))))
  if (!page) return roles
  const { facts: { page: canvas }, whole } = page, size = whole.width * whole.height, given = (w: Wearer | undefined, property: string) => (w?.won[property] === undefined ? undefined : w.styles[property])

  // The paper is the ground of the page, or of the one sheet that covers it.
  const GROUND = 0.25, COVERS = 0.8
  const sheet = wearers.map(w => (w.w * w.h >= size * COVERS ? given(w, 'background-color') : undefined)).find(hex => hex !== undefined && known.has(hex) && hex !== canvas)
  const paper = share(canvas) >= GROUND ? canvas : sheet && share(sheet) >= GROUND ? sheet : undefined
  if (!paper) return roles
  take(paper, 'paper')

  // A card is often a little lighter or darker than the paper, and has words of the same ink.
  const ground = colourOf(paper), NEAR = 0.13, isNear = (hex: string) => { const { l, c, a } = colourOf(hex); return a === 1 && Math.abs(l - ground.l) < NEAR && Math.abs(c - ground.c) < COLOURED }
  const reads = (hex: string) => contrast(colourOf(hex), ground), words = wearers.filter(w => w.chars), inkOf = (w: Wearer) => w.styles['color'] ?? '', count = (some: readonly Wearer[]) => some.reduce((n, w) => n + w.chars, 0)
  const near = words.filter(w => w.on !== undefined && isNear(w.on)), onPaper = most(near.map(w => [inkOf(w), w.chars] as const)), MANY = 0.15, SOME = 0.03, READABLE = 3
  // The page can say itself what its words are written in. A list of links can hold more letters than all else.
  const usual = ['body', 'html'].flatMap(tag => given(wearers.find(w => w.tag === tag), 'color') ?? [])[0], isUsual = usual !== undefined && count(words.filter(w => inkOf(w) === usual)) >= count(words) * SOME
  const [much] = onPaper.filter(([, chars]) => chars >= count(near) * MANY).sort((a, b) => reads(b[0]) - reads(a[0])), ink = isUsual ? usual : much?.[0]
  if (ink && reads(ink) >= READABLE) take(ink, 'ink')

  // What calls is what is pressed, or else the one colour that is not of the paper or the ink.
  const isQuiet = (hex: string) => { const c = colourOf(hex); return c.c < COLOURED || [colourOf(ink ?? paper), ground].some(one => sameHue(c, one) && c.c < one.c + STRONGER) }
  const isLoud = (hex: string) => known.has(hex) && hex !== paper && hex !== ink && colourOf(hex).a === 1 && !isQuiet(hex)
  const pressed = wearers.filter(w => w.pressed), fills = most(pressed.map(w => [given(w, 'background-color') ?? '', w.w * w.h] as const).filter(([hex]) => isLoud(hex)))
  const links = most(pressed.filter(w => w.chars).map(w => [inkOf(w), w.chars] as const).filter(([hex]) => isLoud(hex)))
  const [one, other] = [...known].filter(isLoud), LITTLE = 0.1
  take((fills[0] ?? links[0])?.[0] ?? (one && !other && share(one) < LITTLE ? one : undefined), 'accent')

  if (ink) take(onPaper.find(([hex, chars]) => hex !== ink && chars >= count(near) * SOME && isQuiet(hex) && reads(hex) < reads(ink) && known.has(hex) && !roles.has(hex))?.[0], 'ink.soft')
  const grounds = most(wearers.map(w => [given(w, 'background-color') ?? '', w.w * w.h] as const))
  take(grounds.find(([hex, covers]) => known.has(hex) && !roles.has(hex) && covers >= size * SOME && isNear(hex))?.[0], 'paper.alt')
  const [edge] = most(wearers.flatMap(w => linedOn(w).map(s => [given(w, `border-${s}-color`) ?? '', 1] as const)).filter(([hex]) => hex)), FEW = 2
  if (edge && edge[1] > FEW) take(edge[0], 'rule')
  return roles
}

// -- Words. --

/** What the words of a page are, by their elements. `usual` is the size that most letters have. */
interface Words { readonly usual: number; readonly title: ReadonlySet<string>; readonly head: ReadonlySet<string>; readonly text: ReadonlySet<string>; readonly lead: string | undefined }

function wordsOf(wide: Reading): Words {
  const all = [...wide.wearers.values()].filter(w => w.chars > 0 && w.shown), size = (w: Wearer) => px(w, 'font-size'), largest = Math.max(0, ...all.map(size))
  const [usual] = most(all.map(w => [size(w), w.chars] as const))[0] ?? [0], isIn = (w: Wearer, tag: RegExp) => [...outwards(w, wide)].some(e => tag.test(e.tag))
  // The largest words can be the figures of a table. They are a title when they stand in one, or alone.
  const large = all.filter(w => size(w) === largest && largest > usual), title = large.length === 1 || large.some(w => isIn(w, /^h[12]$/)) ? large : []
  const last = title.at(-1), after = last ? all.slice(all.indexOf(last) + 1) : [], NEXT = 3, LONG = 20
  // An opening paragraph follows the title at once, and is larger than the text.
  const lead = after.slice(0, NEXT).find(w => w.chars >= LONG && size(w) > usual && size(w) < largest && !isIn(w, /^h[1-6]$/))
  const ids = (list: readonly Wearer[]) => new Set(list.map(w => w.id))
  return { usual, title: ids(title), head: ids(all.filter(w => size(w) > usual && size(w) < largest && isIn(w, /^h[2-6]$/))), text: ids(all.filter(w => size(w) === usual)), lead: lead?.id }
}

function wordRoles(of: (sort: Sort) => readonly Choice[], wide: Reading, words: Words, say: Say): void {
  const set = (c: Choice) => wornOn(c).filter(isWords).map(w => w.by), every = (c: Choice, ...groups: readonly ReadonlySet<string>[]) => { const by = set(c); return by.length > 0 && by.every(w => groups.some(g => g.has(w.id))) }
  for (const c of of('size')) {
    const by = set(c), heads = by.filter(w => words.head.has(w.id)), FIRST = 1000
    if (by.length && by.every(w => px(w, 'font-size') === words.usual)) say(c, 'text.size', letters(c))
    else if (by.some(w => words.title.has(w.id))) say(c, 'title.size', letters(c))
    else if (by.some(w => w.id === words.lead)) say(c, 'lead.size', letters(c))
    else if (heads.length) say(c, 'head.size', heads.filter(w => w.tag === 'h2').length * FIRST + heads.length)
    else if (by.length && by.every(w => px(w, 'font-size') < words.usual)) say(c, 'note.size', letters(c))
  }
  // What most of the words wear is only what the page has decided for its text when more than half of them were given it.
  const HALF = 0.5, all = [...wide.wearers.values()].filter(w => w.shown && w.chars), count = (some: readonly Wearer[]) => some.reduce((n, w) => n + w.chars, 0), isText = (w: Wearer) => words.text.has(w.id)
  const face = of('face').find(c => letters(c) > count(all) * HALF)
  for (const c of of('face')) say(c, face && same(c.light, face.light) ? 'text.face' : set(c).some(w => words.title.has(w.id)) ? 'title.face' : undefined, letters(c))
  const ROLES = { weight: ['title.weight', 'head.weight', 'text.weight'], lead: ['title.lead', undefined, 'text.lead'], track: ['title.track', undefined, 'text.track'] } as const
  for (const sort of ['weight', 'lead', 'track'] as const) {
    const [title, head, text] = ROLES[sort], inText = (c: Choice) => count(set(c).filter(isText))
    for (const c of of(sort)) say(c, every(c, words.title) ? title : every(c, words.title, words.head) ? head : inText(c) > count(all.filter(isText)) * HALF ? text : undefined, letters(c))
  }
}

// -- Spaces, corners, lines and times. --

function boxRoles(of: (sort: Sort) => readonly Choice[], wide: Reading, say: Say): void {
  const sums = new Map<string, number>(), HALF = 0.5
  // Letters by the elements that they are inside of.
  for (const w of wide.wearers.values()) if (w.chars && w.shown) for (const e of outwards(w, wide)) sums.set(e.id, (sums.get(e.id) ?? 0) + w.chars)
  const total = Math.max(0, ...sums.values()), holds = ({ by }: Worn) => sums.get(by.id) ?? 0
  for (const c of of('space')) {
    const by = wornOn(c), sides = by.filter(w => /^padding-(?:left|right)$/.test(w.property)), rows = by.filter(w => /^(?:padding|margin)-(?:top|bottom)$/.test(w.property) && w.by.w > wide.width * HALF && holds(w) > 0)
    // The margin of the page holds most of its words, on both sides.
    const isEdge = ({ by: e }: Worn) => e.styles['padding-left'] === e.styles['padding-right'] && Math.abs(e.x + e.w / 2 - wide.width / 2) < 2, held = Math.max(0, ...sides.map(holds))
    if (sides.length && sides.length === by.length && sides.every(isEdge) && held >= total * HALF) { say(c, 'edge', held); continue }
    // Sections stand under each other, are as wide as each other, and carry the same large space.
    const [first] = rows, LARGE = 40, SEVERAL = 2, elements = new Map(rows.map(w => [w.by.id, w.by])).values()
    const beside = most([...elements].map(e => [`${e.parent} ${e.w}`, 1] as const))[0]?.[1] ?? 0
    if (first && rows.length === by.length && beside >= SEVERAL && px(first.by, first.property) >= LARGE) say(c, 'gap.section', px(first.by, first.property))
  }
  // A measure holds running text to a width that it would not have by itself.
  const ROWS = 3
  for (const c of of('measure')) {
    const by = wornOn(c), full = by.filter(w => w.by.rows >= ROWS && Math.abs(px(w.by, 'max-width') - w.by.w) < 1)
    if (full.length && full.length === by.filter(w => w.by.rows).length) say(c, 'measure', full.reduce((n, w) => n + w.by.chars, 0))
  }
  const WIDE_BOX = 120, HIGH_BOX = 48
  for (const c of of('radius')) {
    const by = wornOn(c).map(w => w.by)
    if (by.length) say(c, by.every(w => w.pressed) ? 'radius.control' : by.every(w => !w.pressed) && by.some(w => w.w > WIDE_BOX && w.h > HIGH_BOX) ? 'radius' : undefined, by.length)
  }
  const drawn = (c: Choice) => wornOn(c).filter(w => linedOn(w.by).some(s => w.property === `border-${s}-width`)).length, FEW = 2
  const [line] = most(of('line').map(c => [c, drawn(c)] as const))
  for (const c of of('line')) if (line && line[1] > FEW && same(c.light, line[0].light)) say(c, 'rule.width', drawn(c))
  const QUICK = 250
  for (const c of of('time')) if (c.light.kind === 'number' && isDecision('time', c.light)) say(c, c.light.wide <= QUICK ? 'quick' : 'slow', c.places.length + c.worn.length)
  for (const c of of('curve')) say(c, 'ease', c.places.length + c.worn.length)
}

/** The role of every choice that has one. Two values never share a role: the one that has its name already takes it, and else the one that more words or boxes wear. */
export function rolesOf(all: readonly Choice[], wide: Reading, seen: readonly Seen[]): Map<Choice, Role> {
  const found: { readonly choice: Choice; readonly role: Role; readonly weight: number }[] = []
  const of = (sort: Sort) => all.filter(c => c.sort === sort), say: Say = (choice, role, weight) => { if (role && weight > 0) found.push({ choice, role, weight }) }

  // Whoever goes on with a page that has an --ink means that one, whatever its words are written in.
  const named = new Map(all.flatMap(c => { const said = c.own === undefined ? undefined : sharedAs(spaced(c.own)); return said?.sort === c.sort ? [[c, said.role] as const] : [] }))
  const colours = colourRoles(of('colour'), wide, seen, named), [accent] = [...colours].find(([, role]) => role === 'accent') ?? []
  for (const c of of('colour')) {
    const hex = shownAs(c), by = wornOn(c), on = by.filter(w => w.property === 'color' && isWords(w))
    if (accent && hex && isSeen(hex) && on.length && by.every(w => w.property === 'color' && (!isWords(w) || w.by.on === accent))) say(c, 'accent.ink', letters(c))
    else if (hex) say(c, colours.get(hex), 1 + by.reduce((n, w) => n + (w.property === 'background-color' ? w.by.w * w.by.h : w.by.chars), 0))
  }
  wordRoles(of, wide, wordsOf(wide), say)
  boxRoles(of, wide, say)

  const roles = new Map<Choice, Role>(), taken = new Map<Role, string>()
  const give = (choice: Choice, role: Role) => {
    const value = JSON.stringify([choice.own, choice.light, choice.dark]), holder = taken.get(role)
    if (roles.has(choice) || (holder !== undefined && holder !== value)) return
    taken.set(role, value); roles.set(choice, role)
  }
  for (const [choice, role] of named) give(choice, role)
  // What a foundation of ours calls it was decided there, and others may use that name.
  for (const { choice, role } of found.toSorted((a, b) => b.weight - a.weight)) if (!choice.by.some(isOurs)) give(choice, role)
  return roles
}
