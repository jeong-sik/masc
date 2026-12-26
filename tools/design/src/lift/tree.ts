// Design tokens as a foundation, whichever file they stood in, and what its
// lines say in another way than the tokens did.
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import type { Loss } from '../loss.ts'
import type { Answers } from '../protocol.ts'
import type { Stays } from './choices.ts'
import { type Drafted, draft, promising } from './draft.ts'
import type { Json, Token, Tokens } from './dtcg.ts'
import { calledIn, type Held, linesOfTokens, type Naming } from './lines-of-tokens.ts'
import { grewBefore, type Ours } from './ours.ts'
import { type Leave, type Part, partsOf, pathOf } from './parts.ts'
import { ALONE, anew, grew, leftOut, listing, type Tell } from './told.ts'
import { screenText } from './widths.ts'

export interface Tree {
  readonly day: Tokens
  /** The same tokens in the dark, where that is another way. */
  readonly night: Tokens | undefined
  /** What this engine wrote beside them, where the file is one of its own. */
  readonly ours: Ours | undefined
  readonly nameOf: Naming
  /** What a line would be called by the rule that is told of the file, where that says it, and why some are called something else. */
  readonly ruled: (part: Part) => string | undefined
  readonly renamed: string
  readonly about: string | undefined
}

export interface Settled extends Pick<Answers['lift'], 'foundation' | 'lost'> { /** Those that have a line. */ readonly taken: readonly Token[] }

export async function fromTree({ day, night, ours, nameOf, ruled, renamed, about }: Tree, name: string, browser: Browser, tell: Tell): Promise<Settled> {
  const stay: Stays[] = [], leave: Leave = (what, why) => { stay.push({ what, sort: undefined, why }) }, light = partsOf(day, leave), dark = night && partsOf(night, leave)
  const { held, screen } = await linesOfTokens(browser, light, dark, nameOf, ours, leave), partOf = new Map(held.map(one => [one.line, one.part]))
  for (const part of dark?.all.values() ?? []) if (!day.all.has(pathOf(part.token))) leave(calledIn(part), 'they are only there in the dark')
  const drafted = draft({ name, about, screen: ours?.screen ?? screenText(screen) }, held.map(one => one.line)), kept = held.filter(one => drafted.values.has(one.line.name))
  for (const [line, why] of drafted.refused) { const part = partOf.get(line); if (part) leave(calledIn(part), why) }
  if (!kept.length) return refuse(`none of its tokens can be a line of a foundation, since ${[...new Set(stay.map(s => s.why))].join('; ')}`)
  // In CSS a full stop and a hyphen are the same.
  const isCalled = (is: string, rule = is) => cssName(rule) === cssName(is)
  return {
    taken: kept.map(({ part }) => part.token),
    foundation: promising(drafted.read, []),
    lost: [
      ...listing(tell)(ours ? [] : kept.flatMap(({ line, part }) => (isCalled(line.name, ruled(part)) ? [] : [`${calledIn(part)} is ${line.name}`])), 'approximated', renamed),
      ...grew(kept.map(({ line, went }) => ({ name: line.name, light: line.light, choices: [{ went }] })), screen, tell),
      ...changed(kept, drafted, ours, tell),
      ...leftOut(stay, tell, 'dropped', 'They are not in the foundation', 'tokens'),
      ...listing(tell)([...light.missing, ...(dark?.missing ?? [])], 'dropped', 'Values are made of them, and they are not in this file. Where they stand in another one, put both into one and import that.'),
    ],
  }
}

/** What the lines say in another way than the tokens did. */
function changed(kept: readonly Held[], { plainly }: Drafted, ours: Ours | undefined, tell: Tell): Loss[] {
  const some = listing(tell), namesOf = (which: (one: Held) => boolean) => kept.filter(which).map(({ line }) => line.name)
  return [
    ...anew(kept.flatMap(({ line, from }) => (!line.made || plainly.has(line) ? [{ name: line.name, from }] : [])), tell),
    ...some(namesOf(({ line, part }) => plainly.has(line) || (line.made === undefined && holdsReference(part.json))), 'frozen', ALONE),
    ...some(ours ? [] : namesOf(({ line }) => line.because !== undefined), 'approximated', 'What is said of them stands after the word because, also where it tells what a value is and not why.'),
    ...some(namesOf(({ line, part }) => grewBefore(line.light, part.beside)), 'approximated', 'They grew with the screen when this engine wrote them. Another tool has changed them since, and says one value only.'),
    ...some(namesOf(({ part }) => part.token.deprecated), 'approximated', 'Their author has marked them as deprecated, and a foundation has no word for that.'),
  ]
}
/** Whether any part of a value is a reference. */
const holdsReference = (json: Json): boolean => /"\s*\{[^{}"]+\}\s*"|"\$ref"/.test(JSON.stringify(json))
