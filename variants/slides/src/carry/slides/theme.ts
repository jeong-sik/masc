// The theme of a presentation: twelve places for colours and two for faces.
// What is written by its place follows it, so whoever changes a colour of the
// theme changes it on every slide.
import { type Colour, contrast, fromHex } from '../../colour.ts'
import { tag, type Xml } from './xml.ts'

/** The places as the file has them, and what PowerPoint calls them. */
const PLACES = {
  dk1: 'Dark 1', lt1: 'Light 1', dk2: 'Dark 2', lt2: 'Light 2', accent1: 'Accent 1', accent2: 'Accent 2', accent3: 'Accent 3', accent4: 'Accent 4', accent5: 'Accent 5', accent6: 'Accent 6',
  hlink: 'Hyperlink', folHlink: 'Followed Hyperlink',
} as const
type Place = keyof typeof PLACES
/** Office gives these to links alone. */
const LINKS: ReadonlySet<Place> = new Set(['hlink', 'folHlink']), ALL = Object.keys(PLACES) as Place[]

/** Six digits of sRGB, and how much of what is behind it is covered, from 0 to 1. */
export interface Paint { readonly colour: string; readonly alpha: number }
/** What draws Latin letters, and what draws Hangul and all of its neighbours. */
export interface Faces { readonly latin: string; readonly asian: string }
/** A kind of words, with the size that most of them have, in 1/100 pt. */
export interface Voice { readonly faces: Faces; readonly size: number }
/** A colour with the name that its foundation has for it. */
export interface Named { readonly name: string; readonly colour: string }

export interface Theme {
  readonly name: string
  readonly colours: Readonly<Record<Place, string>>
  readonly named: readonly Named[]
  /** The largest words, and the most. */
  readonly title: Voice
  readonly text: Voice
  /** Whether its words are lighter than its ground. */
  readonly dark: boolean
}

/** How much of the sheet each colour takes, in px². */
export type Rooms = ReadonlyMap<string, number>
export interface Worn {
  readonly ground: string
  readonly words: Rooms
  readonly shapes: Rooms
  readonly links: Rooms
}

const BLACK = '000000', WHITE = 'FFFFFF'
/** What is more than a grey, in OKLCH. */
const COLOURED = 0.05, MIDDLE = 0.5
const colourOf = (digits: string): Colour => fromHex(`#${digits}`)!
const mostOf = (rooms: Rooms): string[] => [...rooms].sort((a, b) => b[1] - a[1]).map(([colour]) => colour)

/**
 * The first two are the ground and the colour of most words. Greys come next,
 * and then what is coloured, each by how much of the sheet it takes. No colour
 * is made up: a place that nothing is left for has one that is there already.
 */
export function coloursOf({ ground, words, shapes, links }: Worn, named: readonly Named[]): Pick<Theme, 'colours' | 'dark'> {
  const light = (colour: string) => colourOf(colour).l, [ink = contrast(colourOf(BLACK), colourOf(ground)) > contrast(colourOf(WHITE), colourOf(ground)) ? BLACK : WHITE] = mostOf(words).filter(colour => colour !== ground)
  const dark = light(ground) < light(ink), [dk1, lt1] = dark ? [ground, ink] : [ink, ground], room = (colour: string) => (words.get(colour) ?? 0) + (shapes.get(colour) ?? 0)
  const left = [...new Set(named.length ? named.map(n => n.colour) : [...shapes.keys(), ...words.keys()])].filter(colour => colour !== ground && colour !== ink).sort((a, b) => room(b) - room(a))
  const greys = left.filter(colour => colourOf(colour).c < COLOURED), dk2 = greys.find(colour => light(colour) < MIDDLE), lt2 = greys.find(colour => light(colour) >= MIDDLE)
  const others = left.filter(colour => colour !== dk2 && colour !== lt2), accents = [...others.filter(colour => !greys.includes(colour)), ...others.filter(colour => greys.includes(colour))]
  const link = mostOf(links)[0] ?? ink, accent = (i: number) => (accents.length ? accents[i % accents.length]! : ink)
  return { dark, colours: { dk1, lt1, dk2: dk2 ?? dk1, lt2: lt2 ?? lt1, accent1: accent(0), accent2: accent(1), accent3: accent(2), accent4: accent(3), accent5: accent(4), accent6: accent(5), hlink: link, folHlink: link } }
}

/** A master says which of the first two is the ground, and slides call them by what they are for. */
export const roles = (dark: boolean): Readonly<Record<'bg1' | 'tx1' | 'bg2' | 'tx2', Place>> => (dark ? { bg1: 'dk1', tx1: 'lt1', bg2: 'dk2', tx2: 'lt2' } : { bg1: 'lt1', tx1: 'dk1', bg2: 'lt2', tx2: 'dk2' })

const placeOf = (colours: Theme['colours'], colour: string): Place | undefined => ALL.find(place => !LINKS.has(place) && colours[place] === colour)

/** A colour by its place in the theme, or by its own digits where it has none. */
export function paint({ colours, dark }: Pick<Theme, 'colours' | 'dark'>, { colour, alpha }: Paint): Xml {
  const WHOLE = 100_000, place = placeOf(colours, colour), role = Object.entries(roles(dark)).find(([, p]) => p === place)?.[0], thin = alpha < 1 ? tag('a:alpha', { val: Math.round(alpha * WHOLE) }) : undefined
  return place ? tag('a:schemeClr', { val: role ?? place }, thin) : tag('a:srgbClr', { val: colour }, thin)
}

/** A font by its place in the theme, or by its own name where it has none. The largest words look at that of titles first. */
export function typeface({ title, text }: Pick<Theme, 'title' | 'text'>, side: keyof Faces, name: string, size: number): string {
  const ENDS = { latin: 'lt', asian: 'ea' }, voices = [['mj', title], ['mn', text]] as const, place = (size < title.size ? voices.toReversed() : voices).find(([, { faces }]) => faces[side] === name)?.[0]
  return place ? `+${place}-${ENDS[side]}` : name
}

/** Which names went where, and which have to be picked by hand. */
export function told({ colours, named }: Pick<Theme, 'colours' | 'named'>): string {
  const homes = named.map(({ name, colour }) => ({ name, place: placeOf(colours, colour) })), listed = (all: readonly string[]) => all.join(', ').replace(/, ([^,]*)$/, ' and $1')
  const placed = homes.flatMap(({ name, place }) => (place ? [`${name} is ${PLACES[place]}`] : [])), without = homes.flatMap(({ name, place }) => (place ? [] : [name]))
  return [
    ...(placed.length ? [`In its theme ${listed(placed)}, so a change of the theme changes what has these colours.`] : []),
    ...(without.length ? [`The theme has no place left for ${listed(without)}, which ${without.length > 1 ? 'are' : 'is'} among the custom colours under ${without.length > 1 ? 'these names' : 'this name'}.`] : []),
  ].join(' ')
}

/** The theme as its own part of the file. */
export function themeXml({ name, colours, named, title, text }: Theme): Xml {
  const digits = (val: string) => tag('a:srgbClr', { val }), LEAST = 3, thrice = (one: Xml) => Array.from({ length: LEAST }, () => one), PLAIN = tag('a:solidFill', {}, tag('a:schemeClr', { val: 'phClr' }))
  const faces = ({ faces: { latin, asian } }: Voice) => [tag('a:latin', { typeface: latin }), tag('a:ea', { typeface: asian }), tag('a:cs', { typeface: '' })]
  return tag('a:theme', { 'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main', name },
    tag('a:themeElements', {},
      tag('a:clrScheme', { name }, ...ALL.map(place => tag(`a:${place}`, {}, digits(colours[place])))),
      tag('a:fontScheme', { name }, tag('a:majorFont', {}, ...faces(title)), tag('a:minorFont', {}, ...faces(text))),
      // Nothing of ours goes by these, and the file has to have three of each.
      tag('a:fmtScheme', { name }, tag('a:fillStyleLst', {}, ...thrice(PLAIN)), tag('a:lnStyleLst', {}, ...thrice(tag('a:ln', {}, PLAIN))), tag('a:effectStyleLst', {}, ...thrice(tag('a:effectStyle', {}, tag('a:effectLst')))), tag('a:bgFillStyleLst', {}, ...thrice(PLAIN)))),
    named.length ? tag('a:custClrLst', {}, ...named.map(one => tag('a:custClr', { name: one.name }, digits(one.colour)))) : undefined)
}
