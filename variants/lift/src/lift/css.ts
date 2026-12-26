// A foundation read off the custom properties of a style sheet. They are laid
// out in an empty page, so the browser says which one wins and what it comes to.
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Answers } from '../protocol.ts'
import { type Choice, choices, heldBy, type Readings } from './choices.ts'
import { type Decision, decisionsOf } from './decisions.ts'
import { draft, promising } from './draft.ts'
import { framesFor, isOwn, laid, marksOf, readingOf, readingsOf, SCREENS, type Sheets, sheetsOf } from './drawn.ts'
import { refersTo } from './decides.ts'
import { linesOf } from './lines.ts'
import type { Statement } from './places.ts'
import { noteBeside } from './rewrite.ts'
import { deep } from './syntax.ts'
import { dress, selectorOf, type Themes, themesOf } from './themes.ts'
import { askedFor, leftOut, listed, noted, reworded, teller } from './told.ts'
import { marked } from './won.ts'

const NOTHING = 'this style sheet gives the page no custom property, such as :root { --ink: #222 }, so no value in it has a name; import a page that uses it, and its values are read there'

/** A page that holds nothing but the style sheet. What ends a style would end it here, too. */
export const pageWith = (css: string): string => `<style>${css.replace(/<\/(?=style)/gi, '<\\/')}</style>`
export const propertiesOf = ({ said }: Sheets): Statement[] => said.filter(s => isOwn(s.declaration.property))

export async function fromCss(source: string, name: string, lang: string, browser: Browser): Promise<Answers['lift']> {
  const sheets = await sheetsOf(browser, pageWith(source)), themes = themesOf(propertiesOf(sheets)), frames = framesFor(themes.dark !== undefined || /color-scheme|light-dark\(/.test(source))
  const { read, refused } = await laid(browser, { html: marked(sheets.source, sheets.said), css: '', lang }, frames, marksOf(sheets), async (drawing, frame) => {
    await drawing.run(dress, frame.dark ? themes.light : [], (frame.dark ? themes.dark : undefined) ?? themes.light)
    return readingOf(drawing, frame, sheets)
  })
  return carried(name, sheets, themes, readingsOf(read), refused)
}

/** Names that begin so are for the style sheet itself. */
const PRIVATE = '--_'
const properOf = ({ choices: [{ own = '' }] }: Decision) => own
const scopeOf = ({ declaration: { selectors, within } }: Statement) => [...within, ...selectors].join(' ')

/** The foundation that these custom properties make, and what is not in it. */
export function carried(name: string, sheets: Sheets, themes: Themes, readings: Readings, asked: readonly string[]): Answers['lift'] {
  const { said, own } = sheets, tell = teller('css'), { made, stay } = choices(said, readings, () => true)
  // Nothing wears them here, so what they are for is only told by the names that their author gave them.
  const { decisions } = decisionsOf(made.filter(c => c.own !== undefined && !c.own.startsWith(PRIVATE)), new Map<Choice, never>(), [])
  const lines = linesOf(decisions, readings), { read, values, plainly, refused } = draft({ name, about: undefined, screen: SCREENS }, lines), held = decisions.filter(d => values.has(d.name))
  if (!held.length) return refuse(NOTHING)

  const properties = propertiesOf(sheets), taken = new Set(held.map(properOf)), called = held.filter(d => properOf(d) !== cssName(d.name)), hidden = [...own].filter(p => p.startsWith(PRIVATE))
  const seen = new Set(readings.flatMap(r => Object.keys(r.held).flatMap(p => { const by = heldBy(said, r, p); return by ? [scopeOf(by)] : [] }))), elsewhere = properties.filter(s => !seen.has(scopeOf(s)))
  // One with a comma has a value of its own for this case.
  const here = new Set(properties.map(s => s.declaration.property)), missing = new Set(properties.flatMap(s => [...deep(s.declaration.terms)].flatMap(t => { const of = refersTo(t); return of !== undefined && t.kind === 'call' && t.inside.length === 1 && !here.has(of) ? [of] : [] })))
  const escaped = [...here].filter(p => p.includes('\\'))
  const notes = properties.flatMap(({ region, declaration }) => { const note = taken.has(declaration.property) ? noteBeside(region.text, declaration) : undefined; return note ? [`${declaration.property} ${note}`] : [] })
  return {
    foundation: promising(read, []),
    lost: [
      ...reworded(held, lines, plainly, said, tell),
      ...(themes.light.length ? [tell(selectorOf(themes.light), 'approximated', 'These are the values of a page that wears it.')] : []),
      ...(themes.dark ? [tell(selectorOf(themes.dark), 'approximated', 'What a page has that wears it is taken for the dark.')] : []),
      ...(called.length ? [tell(listed(called.map(d => `${properOf(d)} is ${d.name}`)), 'approximated', 'They have other names here: a name of a foundation begins with a small letter and has no capitals.')] : []),
      ...leftOut([...stay.filter(s => isOwn(s.what)), ...[...refused].map(([{ name: what }, why]) => ({ what: cssName(what), sort: undefined, why }))], tell, 'dropped', 'They are not in the foundation'),
      ...(missing.size ? [tell(listed([...missing]), 'dropped', 'Values are made of them, and they stand in another style sheet. Put both into one file, and import that.')] : []),
      ...(elsewhere.length ? [tell(listed(elsewhere.map(scopeOf)), 'dropped', 'Custom properties have other values there. A foundation has one for the light and one for the dark.')] : []),
      ...(escaped.length ? [tell(listed(escaped), 'dropped', 'Names with a backslash in them are not read.')] : []),
      ...(hidden.length ? [tell(listed(hidden), 'dropped', 'By their names they are for the style sheet alone.')] : []),
      ...(properties.length < said.length ? [tell('rules', 'dropped', 'A foundation holds values, and not what wears them. Import a page that uses this style sheet to get that too.')] : []),
      ...noted(notes, tell), ...askedFor(asked, tell),
    ],
  }
}
