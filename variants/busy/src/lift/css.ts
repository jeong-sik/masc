// A foundation read off the custom properties of a style sheet. They are laid
// out in an empty page, so the browser says which one wins and what it comes to.
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import { SCREEN } from '../foundation.ts'
import type { Answers } from '../protocol.ts'
import { deep } from '../syntax.ts'
import { type Choice, choices } from './choices.ts'
import { refersTo, type Sort } from './decides.ts'
import { type Decision, decisionsOf, spelled } from './decisions.ts'
import { draft, promising } from './draft.ts'
import { isOwn, laid, marksOf, readingOf, readingsOf, screensFor, type Sheets, sheetsOf } from './drawn.ts'
import { heldBy } from './kept.ts'
import { linesOf } from './lines.ts'
import { PRIVATE, type Statement } from './places.ts'
import { everyOne, type Readings } from './readings.ts'
import { noteBeside } from './rewrite.ts'
import { dress, selectorOf, type Themes, themesOf } from './themes.ts'
import { askedFor, grew, leftOut, listed, listing, noted, reworded, teller } from './told.ts'
import { screenText } from './widths.ts'
import { marked } from './won.ts'

/** What a style sheet tells by the way that it names its custom properties. */
export interface Naming {
  /** What one is for. */
  sortOf(property: string): Sort | undefined
  /** What it is called in a foundation. */
  nameOf(property: string): string | undefined
  /** Why one gets no line, and the one that has it where there is another. */
  without(one: Choice, all: ReadonlyMap<string, Choice>): { readonly why: string; readonly of?: string } | undefined
}
/** What is said of a kind of style sheet. */
export interface Kind {
  readonly from: string
  naming(said: readonly Statement[], readings: Readings): Naming
  /** Why names are other ones here. */
  readonly renamed: string
  /** Where names are that values are made of, and that are not here. */
  readonly missing: string
  readonly nothing: string
}

const CSS: Kind = {
  from: 'css', naming: () => ({ sortOf: () => undefined, nameOf: spelled, without: () => undefined }),
  renamed: 'They have other names here: a name of a foundation begins with a small letter and has no capitals.',
  missing: 'Values are made of them, and they stand in another style sheet. Put both into one file, and import that.',
  nothing: 'this style sheet gives the page no custom property, such as :root { --ink: #222 }, so no value in it has a name; import a page that uses it, and its values are read there',
}

/** A page that holds nothing but the style sheet. What ends a style would end it here, too. */
export const pageWith = (css: string): string => `<style>${css.replace(/<\/(?=style)/gi, '<\\/')}</style>`
export const propertiesOf = ({ said }: Sheets): Statement[] => said.filter(s => isOwn(s.declaration.property))

export async function fromCss(source: string, name: string, lang: string, browser: Browser, kind = CSS): Promise<Answers['lift']> {
  const sheets = await sheetsOf(browser, pageWith(source)), themes = themesOf(propertiesOf(sheets)), screens = screensFor(sheets, themes.dark !== undefined || /color-scheme|light-dark\(/.test(source))
  const all = await laid(browser, { html: marked(sheets.source, sheets.said), css: '', lang }, screens, marksOf(sheets), async (drawing, frame) => {
    // The screens in between come after the dark one, and are light again.
    await drawing.run(dress, [...themes.light, ...themes.dark ?? []], (frame.dark ? themes.dark : undefined) ?? themes.light)
    return readingOf(drawing, frame, sheets)
  })
  return carried(name, sheets, themes, readingsOf(all), all.refused, kind)
}

const properOf = ({ choices: [{ own = '' }] }: Decision) => own
const scopeOf = ({ declaration: { selectors, within } }: Statement) => [...within, ...selectors].join(' ')
const isPrivate = (property = ''): boolean => property.startsWith(PRIVATE)

/** The foundation that these custom properties make, and what is not in it. */
export function carried(name: string, sheets: Sheets, themes: Themes, readings: Readings, asked: readonly string[], kind = CSS): Answers['lift'] {
  const { said, own, screen } = sheets, { sortOf, nameOf, without } = kind.naming(said, readings), { made, stay } = choices(said, readings, { isWhole: () => true, sortOf })
  // A style sheet that we wrote says the screen, too, and a foundation has a line for that already.
  const isScreen = ({ own: is, light }: Choice) => is === cssName(SCREEN) && light.kind === 'number' && light.narrow === screen.narrow && light.wide === screen.wide
  // Nothing wears them here, so what they are for is only told by the names that their author gave them.
  const mine = new Map(made.flatMap(c => (c.own === undefined || isPrivate(c.own) || isScreen(c) ? [] : [[c.own, c] as const])))
  const apart = new Map([...mine].flatMap(([property, c]) => { const why = without(c, mine); return why ? [[property, why] as const] : [] }))
  const { decisions } = decisionsOf([...mine].flatMap(([property, c]) => (apart.has(property) ? [] : [c])), new Map<Choice, never>(), [], nameOf)
  const lines = linesOf(decisions, readings, property => apart.get(property)?.of ?? property), { read, values, plainly, refused } = draft({ name, about: undefined, screen: screenText(screen) }, lines), held = decisions.filter(d => values.has(d.name))

  // One with a comma has a value of its own for this case.
  const properties = propertiesOf(sheets), here = new Set(properties.map(s => s.declaration.property)), missing = [...new Set(properties.flatMap(s => [...deep(s.declaration.terms)].flatMap(t => { const of = refersTo(t); return of !== undefined && t.kind === 'call' && t.inside.length === 1 && !here.has(of) ? [of] : [] })))]
  if (!held.length) return refuse(missing.length ? `nothing in it can be a line of a foundation. ${listed(missing)}: ${kind.missing}` : kind.nothing)
  const taken = new Set(held.map(properOf)), seen = new Set(everyOne(readings).flatMap(r => Object.keys(r.held).flatMap(p => { const by = heldBy(said, r, p); return by ? [scopeOf(by)] : [] })))
  const tell = teller(kind.from), some = listing(tell), notes = properties.flatMap(({ region, declaration }) => { const note = taken.has(declaration.property) ? noteBeside(region.text, declaration) : undefined; return note ? [`${declaration.property} ${note}`] : [] })
  return {
    foundation: promising(read, []),
    lost: [
      ...grew(held, screen, tell), ...reworded(held, lines, plainly, readings, tell),
      ...some(themes.light.length ? [selectorOf(themes.light)] : [], 'approximated', 'These are the values of a page that wears it.'),
      ...some(themes.dark ? [selectorOf(themes.dark)] : [], 'approximated', 'What a page has that wears it is taken for the dark.'),
      ...some(held.flatMap(d => (properOf(d) === cssName(d.name) ? [] : [`${properOf(d)} is ${d.name}`])), 'approximated', kind.renamed),
      ...leftOut([
        ...stay.filter(s => isOwn(s.what) && !isPrivate(s.what)), ...[...apart].map(([what, { why }]) => ({ what, sort: undefined, why })), ...[...refused].map(([line, why]) => ({ what: cssName(line.name), sort: undefined, why })),
      ], tell, 'dropped', 'They are not in the foundation'),
      ...some(missing, 'dropped', kind.missing),
      ...some(properties.map(scopeOf).filter(scope => !seen.has(scope)), 'dropped', 'Custom properties have other values there. A foundation has one for the light and one for the dark.'),
      ...some([...here].filter(p => p.includes('\\')), 'dropped', 'Names with a backslash in them are not read.'),
      ...some([...own].filter(isPrivate), 'dropped', 'By their names they are for the style sheet alone.'),
      ...some(properties.length < said.length ? ['rules'] : [], 'dropped', 'A foundation holds values, and not what wears them. Import a page that uses this style sheet to get that too.'),
      ...noted(notes, tell), ...askedFor(asked, tell),
    ],
  }
}
