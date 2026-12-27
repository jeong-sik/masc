// Writes a text box, in the order of elements that DrawingML asks for
// (ECMA-376-1, 21.1.2). Whatever the master of the slides would say is said
// here too where the sheet decided it, so that no other master changes it.
import { KERNED, type Ties } from './deck.ts'
import type { Tell } from './odd.ts'
import { growth, hundredths, emu, placed } from './place.ts'
import { paint, type Paint, type Theme, typeface } from './theme.ts'
import { called, type Paragraph, type Run, type Text } from './words.ts'
import { tag, text, type Xml } from './xml.ts'

/** What all shapes of a slide are written with. */
export interface Paper { readonly theme: Theme; readonly unit: number; readonly lang: string; readonly ties: Ties; readonly tell: Tell }

/** The lines of https://www.w3.org/TR/css-text-decor-4/#text-decoration-style-property, as ST_TextUnderlineType calls them. */
const UNDER: Readonly<Record<string, string>> = { solid: 'sng', double: 'dbl', dotted: 'dotted', dashed: 'dash', wavy: 'wavy' }
const WHOLE = 100_000

export const filled = (theme: Theme, colour: Paint): Xml => tag('a:solidFill', {}, paint(theme, colour))

/** `link` is the name that a run has for its link. One for all of a box belongs to the box. */
function lettersXml(name: string, { look, latin, asian, main, size, spacing, raised }: Run, { theme, unit, lang }: Paper, grown: number, link?: string): Xml {
  const { under, struck, small } = look, isOwn = under && (under.paint.colour !== look.paint.colour || under.paint.alpha !== look.paint.alpha), LEAST = 100, sz = Math.max(LEAST, hundredths(size * grown, unit)), spc = hundredths(spacing * grown, unit)
  return tag(name, {
    lang, sz, b: main.bold ? 1 : undefined, i: main.italic ? 1 : undefined, u: under && (UNDER[under.kind] ?? 'sng'), strike: struck && (struck === 'double' ? 'dblStrike' : 'sngStrike'),
    kern: KERNED, cap: small ? 'small' : undefined, spc: spc || undefined, baseline: Math.round(raised * WHOLE) || undefined,
  },
  filled(theme, look.paint), isOwn ? tag('a:uFill', {}, filled(theme, under.paint)) : undefined,
  tag('a:latin', { typeface: typeface(theme, 'latin', latin.typeface, sz) }), tag('a:ea', { typeface: typeface(theme, 'asian', asian.typeface, sz) }), link === undefined ? undefined : tag('a:hlinkClick', { 'r:id': link }))
}

function paragraphXml({ lines, lead, before, indent }: Paragraph, { align, rtl }: Text, paper: Paper, grown: number, linkOf: (run: Run) => string | undefined): Xml {
  const { unit } = paper, points = (name: string, px: number) => tag(name, {}, tag('a:spcPts', { val: hundredths(px * grown, unit) }))
  const inside = lines.flatMap(({ runs }, i) => {
    const last = runs.at(-1), written = runs.map(run => tag('a:r', {}, lettersXml('a:rPr', run, paper, grown, linkOf(run)), tag('a:t', {}, text(run.words))))
    return last && i < lines.length - 1 ? [...written, tag('a:br', {}, lettersXml('a:rPr', last, paper, grown))] : written
  })
  return tag('a:p', {}, tag('a:pPr', { marL: indent ? emu(indent * grown, unit) : undefined, algn: align, rtl: rtl ? 1 : undefined }, points('a:lnSpc', lead), before ? points('a:spcBef', before) : undefined), ...inside)
}

/** `title` is the one that the list of slides and a screen reader know the slide by. */
export function textXml(box: Text, id: number, paper: Paper, title = false): Xml {
  const { theme, unit, ties, tell } = paper, [, grown] = growth(box.way), runs = box.paragraphs.flatMap(p => p.lines.flatMap(line => line.runs)), words = box.paragraphs.flatMap(p => p.lines.map(line => line.runs.map(run => run.words).join('').trim())).join(' ')
  const NAMED = 40, name = [...words].slice(0, NAMED).join(''), [first] = runs, whole = first?.look.link !== undefined && runs.every(run => run.look.link === first.look.link) ? first.look.link : undefined
  const linkOf = ({ look: { link, under, paint: own } }: Run) => {
    if (link === undefined || whole !== undefined) return undefined
    if (!under || own.colour !== theme.colours.hlink) tell('linked', called(box.of))
    return ties.link(link)
  }
  return tag('p:sp', {},
    tag('p:nvSpPr', {}, tag('p:cNvPr', { id, name }, whole === undefined ? undefined : tag('a:hlinkClick', { 'r:id': ties.link(whole) })), title ? tag('p:cNvSpPr') : tag('p:cNvSpPr', { txBox: 1 }), tag('p:nvPr', {}, title ? tag('p:ph', { type: 'title' }) : undefined)),
    tag('p:spPr', {}, placed(box.box, box.way, unit), tag('a:prstGeom', { prst: 'rect' }), tag('a:noFill')),
    tag('p:txBody', {}, tag('a:bodyPr', { wrap: 'none', lIns: 0, tIns: 0, rIns: 0, bIns: 0, anchor: 't' }), tag('a:lstStyle'), ...box.paragraphs.map(p => paragraphXml(p, box, paper, grown, linkOf))))
}
