// A foundation read off a file of design tokens.
import { OURS } from '../carry/tokens.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Loss } from '../loss.ts'
import type { Answers } from '../protocol.ts'
import { USUAL_SCREEN } from '../values.ts'
import type { Stays } from './choices.ts'
import { type Drafted, draft, type Line, promising } from './draft.ts'
import { documentOf, type Json, tokensOf, wordsUnder } from './dtcg.ts'
import { calledIn, type Lines, linesOfTokens } from './lines-of-tokens.ts'
import { byNight, grewBefore, type Ours, oursOf } from './ours.ts'
import { type Leave, type Part, partsOf, pathOf } from './parts.ts'
import { isResolver, resolvedIn } from './resolver.ts'
import { termsOf } from './syntax.ts'
import { ALONE, inRem, IN_REM, leftOut, listed, listing, type Tell, teller } from './told.ts'
import { screenText } from './widths.ts'

const NOTHING = 'this file holds no token: no object in it has a $value. The Design Tokens Format writes { "ink": { "$type": "color", "$value": "#222222" } }; where a file says type and value instead, put a $ before both'
const TOGETHER = 'Put what stands in them into this file, each under a name in "$defs", and let its "$ref" say "#/$defs/name"'

export async function fromTokens(source: string, name: string, browser: Browser): Promise<Answers['lift']> {
  const document = documentOf(source), { light, dark, left, files } = isResolver(document) ? resolvedIn(document) : { light: document, dark: undefined, left: [], files: [] }
  const stay: Stays[] = [], leave: Leave = (what, why) => { stay.push({ what, sort: undefined, why }) }
  const tokens = tokensOf(light), nightly = dark ? tokensOf(dark) : byNight(tokens), day = partsOf(tokens, leave), night = nightly && partsOf(nightly, leave)
  if (!tokens.all.size) return refuse(files.length ? `this file only says in which order others are read: ${listed(files)}. ${TOGETHER}` : NOTHING)

  const ours = oursOf(light), lines = await linesOfTokens(browser, day, night, ours, leave), { held } = lines
  for (const part of night?.all.values() ?? []) if (!tokens.all.has(pathOf(part.token))) leave(calledIn(part), 'they are only there in the dark')
  const about = ours ? ours.about : wordsUnder(light, '$description') ?? wordsUnder(document, 'description')
  const drafted = draft({ name, about, screen: ours?.screen ?? screenText(USUAL_SCREEN) }, [...held.keys()])
  for (const [line, why] of drafted.refused) { const part = held.get(line); if (part) leave(calledIn(part), why) }
  if (!drafted.values.size) return refuse(`none of its tokens can be a line of a foundation, since ${[...new Set(stay.map(s => s.why))].join('; ')}`)

  const tell = teller('tokens'), some = listing(tell)
  return {
    foundation: promising(drafted.read, []),
    lost: [
      ...changed(lines, drafted, ours, tell),
      ...leftOut(stay, tell, 'dropped', 'They are not in the foundation', 'tokens'),
      ...some([...day.missing, ...(night?.missing ?? [])], 'dropped', 'Values are made of them, and they stand in another file. Put the tokens of all files into one, and import that.'),
      ...some(files, 'dropped', `Tokens stand in them, and only what is in this file was read. ${TOGETHER}.`),
      ...some(left, 'dropped', 'These contexts were not read. A foundation has one value for the light and one for the dark.'),
      ...some(tokens.strays, 'dropped', 'They are neither groups nor tokens, or stand inside of a token, and the format has no place for them.'),
      ...some(tokens.described.map(group => `$description of ${group}`), 'dropped', 'A foundation has words for its lines, and none for a group of them.'),
      ...some([...tokens.all.values()].flatMap(({ beside }) => Object.keys(beside).filter(key => key !== OURS)), 'dropped', 'What tools have written beside tokens under these names was not read.'),
    ],
  }
}

/** What the lines say in another way than the tokens did. */
function changed({ held, texts }: Lines, { values, plainly }: Drafted, ours: Ours | undefined, tell: Tell): Loss[] {
  const kept = [...held].filter(([line]) => values.has(line.name)), some = listing(tell), namesOf = (which: (line: Line, part: Part) => boolean) => kept.filter(([line, part]) => which(line, part)).map(([line]) => line.name)
  const called = kept.flatMap(([{ name }, { token, end }]) => { const own = [...token.path.filter(one => one !== '$root'), ...(end === undefined ? [] : [end])].join('.'); return own === name ? [] : [`${own} is ${name}`] })
  return [
    ...some(ours ? [] : called, 'approximated', 'They have other names here: a name of a foundation has small letters, digits, hyphens and full stops, and begins with a letter.'),
    ...some(namesOf((_, part) => part.of === undefined && inRem(termsOf(texts.get(part) ?? ''))), 'approximated', IN_REM),
    ...some(namesOf((line, part) => plainly.has(line) || (line.made === undefined && holdsReference(part.json))), 'frozen', ALONE),
    ...some(ours ? [] : namesOf(line => line.because !== undefined).map(is => `$description of ${is}`), 'approximated', 'It stands after the word because, also where it tells what a value is and not why.'),
    ...some(namesOf((line, part) => grewBefore(line.light, part.beside)), 'approximated', 'They grew with the screen when this engine wrote them. Another tool has changed them since, and says one value only.'),
    ...some(namesOf((_, part) => part.token.deprecated), 'approximated', 'Their author has marked them as deprecated, and a foundation has no word for that.'),
  ]
}
/** Whether any part of a value is a reference. */
const holdsReference = (json: Json): boolean => /"\s*\{[^{}"]+\}\s*"|"\$ref"/.test(JSON.stringify(json))
