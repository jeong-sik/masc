// A foundation read off a page that was made elsewhere, and the page again with
// the names of the foundation in it. It has to draw the same picture. So it is
// drawn once more and held against the first drawing, and a value that came out
// otherwise is put back.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { MARK } from '../expand.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import { PAGE_NAME } from '../page-name.ts'
import { isElement, isPlain, isText, nodesOf, pageOf } from '../tree.ts'
import type { Lifted } from './account.ts'
import { type Change, changesOf, heldAgainst } from './against.ts'
import { type Choice, choices, type Stays } from './choices.ts'
import { decides } from './decides.ts'
import type { Decision } from './decisions.ts'
import { promising } from './draft.ts'
import { isOwn, laid, marksOf, readingOf, readingsOf, screensFor, type Sheets, sheetsOf } from './drawn.ts'
import { asOnePage, WHY_ONE } from './one-page.ts'
import type { Statement } from './places.ts'
import { promisesOf } from './promised.ts'
import { pictured, type Readings } from './readings.ts'
import { isWhole, type Original, renamed } from './renamed.ts'
import { askedFor, beginnings, calledAnew, grew, leftOut, listed, noted, reworded, tell, tellAll, type Told } from './told.ts'
import { marked, wear, type Wearer } from './won.ts'

/** How often the page is drawn with names in it, at most. */
const ROUNDS = 3
const OTHERWISE = 'with a name in their place the page came out otherwise'
const PLAINLY = 'Nothing on the page shows for certain what they are for, so they are called by their look or their place in a row. Where you know what one is for, call it that.'
const RENAMED = 'They have other names in the foundation, and in the sheet too: where the page shows what a value is for, the one that all foundations share for that.'
const NOTHING = 'the page writes no colour, size or font of its own, so there is nothing to read off it. No script of it runs here, and nothing is fetched. Take it as a browser has it after its scripts, put the rules of its style sheets into it, and import that'
const UNWORN = 'no rule of the page uses its custom properties, and it writes no other colour, size or font. Import its style sheet by itself to have them in a foundation, or take the page as a browser has it after its scripts'

export async function fromPage(written: string, name: string, lang: string, browser: Browser): Promise<Lifted> {
  const source = asOnePage(written), sheets = await sheetsOf(browser, source), { said, watched, screen, used } = sheets, screens = screensFor(sheets, /color-scheme|light-dark\(/.test(source)), [narrow] = screens.frames
  // No value is read off the narrow screen in the dark. It is there to see that the page stays what it was on that one too.
  const frames = [...screens.frames, ...(narrow && screens.frames.some(f => f.dark) ? [{ ...narrow, dark: true }] : [])]
  const first = await laid(browser, { html: marked(source, said), css: '', lang }, { ...screens, frames }, marksOf(sheets), (drawing, frame) => readingOf(drawing, frame, sheets))
  const readings = readingsOf(first), { made, stay } = choices(said, readings, { isWhole: one => isWhole(one, readings), sortOf: () => undefined, isUsed: property => used.has(property) }), tree = pageOf(source)
  const original: Original = { name, about: titleOf(tree), sheets, readings, seen: first.seen, scheme: first.scheme, made }, kept = new Map<Choice, string>()

  for (let round = 1; ; round++) {
    const now = renamed(original, kept) ?? refuse(`${given(sheets).length ? UNWORN : NOTHING}${first.refused.length ? `. It asks for ${listed(first.refused)}` : ''}`)
    const second = await laid(browser, { html: now.sheet, css: now.css, lang }, { frames, between: [] }, [], async drawing => new Map((await drawing.run(wear, MARK, watched, [])).wearers.map(w => [w.id, w])))
    const back = behind(made, said, first.read.flatMap(({ wearers }, i) => changesOf(wearers, second.read[i] ?? new Map<string, Wearer>()))).filter(c => !kept.has(c))
    if (back.length && round < ROUNDS) { for (const c of back) kept.set(c, OTHERWISE); continue }

    const put = [...kept].flatMap(([c, why]): Stays[] => (c.own === undefined ? c.places.map(p => p.text) : [c.own]).map(what => ({ what, sort: c.sort, why })))
    const { say: held, far, near } = heldAgainst(first.shown, second.shown), promised = promising(now.read, promisesOf(now.values, second.seen))
    return {
      from: 'page', read: promised.read, sheet: now.sheet, held,
      told: [
        ...far, ...(source === written ? [] : [tell(PAGE_NAME, 'approximated', WHY_ONE)]), ...(first.seen.some(s => s.facts.height > s.whole.height) ? [tell('the end of the page', 'approximated', `Only its first ${first.seen[0]?.whole.height}px and its height were held against the original.`)] : []),
        ...tellAll(calledAnew(now.decisions), 'approximated', RENAMED),
        ...tellAll(now.decisions.filter(d => d.isPlain).map(d => d.name), 'approximated', PLAINLY),
        ...grew(now.decisions, screen), ...reworded(now.decisions, now.lines, now.plainly, readings), ...near,
        ...leftOut([...stay, ...now.stay, ...put, ...scoped(sheets, readings)], 'frozen', 'They stay in the sheet as they are'), ...tellAll(beginnings(idle(sheets, now.decisions)), 'frozen', IDLE, 'custom properties'),
        ...tellAll(now.others, 'frozen', OTHERS, 'rules'), ...tellAll(beginnings(now.waiting), 'dropped', WAITING, 'custom properties'),
        ...inside(sheets, now.stops), ...noted(now.notes), ...promised.told, ...askedFor(first.refused), ...unread(tree, first.stilled),
      ],
    }
  }
}

/** The choices that gave an element what it no longer wears. */
function behind(made: readonly Choice[], said: readonly Statement[], changes: readonly Change[]): Choice[] {
  const places = new Set(changes.flatMap(({ was, property }) => said[(was.won[property] ?? 0) - 1]?.places.filter(p => p.sets.includes(property)) ?? []))
  const names = new Set([...places].flatMap(p => p.names))
  return made.filter(c => (c.own === undefined ? c.places.some(p => places.has(p)) : names.has(c.own)))
}

function titleOf(page: Tree.Document): string | undefined {
  const title = nodesOf(page).find((n): n is Tree.Element => isPlain(n) && n.tagName === 'title')
  return title?.childNodes.map(n => (isText(n) ? n.value : '')).join('')
}

// -- What the sheet keeps to itself. --

const OTHERS = 'They give names of the foundation other values, for a part of the page or for another state of it. Lines that are made of these names do not follow them there.'
const WAITING = 'The page has them from a class, an attribute or a style of its own, as with a theme. The values that it has without it are no longer in the sheet. A style sheet that is imported by itself is read without it.'
const given = ({ said }: Sheets) => [...new Set(said.map(s => s.declaration.property))].filter(isOwn)
const IDLE = 'No rule of the page uses them. They stay in the sheet, and one that you add there can. To have all of them in a foundation, import the style sheet by itself.'
/** Custom properties that style nothing, and that no line is made of. */
function idle(sheets: Sheets, decisions: readonly Decision[]): string[] {
  const named = new Set(decisions.flatMap(d => d.choices.map(c => c.own)))
  return given(sheets).filter(p => !sheets.used.has(p) && !named.has(p))
}
const SCOPED = 'they are for some elements alone, or for a screen that was not drawn'
/** Custom properties that the page as a whole had on none of its pictures. */
function scoped(sheets: Sheets, readings: Readings): Stays[] {
  const held = new Set(pictured(readings).flatMap(r => Object.keys(r.held)))
  return given(sheets).filter(p => sheets.used.has(p) && !held.has(p)).map(what => ({ what, sort: undefined, why: what.includes('\\') ? 'names with a backslash in them are not read' : SCOPED }))
}

const MOVES = /^@(?:-\w+-)?keyframes\b/i
function inside({ regions }: Sheets, stops: number): Told[] {
  const steps = regions.flatMap(r => r.declarations.filter(d => d.within.some(w => MOVES.test(w)) && (isOwn(d.property) || decides(d)?.slots.length))).length
  return [
    ...(stops ? [tell('gradients in drawings', 'frozen', `${stops} of their colours stay as they are written. With a name they would run through other colours.`)] : []),
    ...(steps ? [tell('steps of animations', 'frozen', `${steps} of their values stay as they are written.`)] : []),
  ]
}

/** What was not run or not read of the page. */
function unread(page: Tree.Document, stilled: readonly string[]): Told[] {
  return [
    ...(page.mode === 'quirks' ? [tell('<!doctype html>', 'approximated', 'The page does not begin with it, so browsers lay it out as very old pages were. It was read as if it did.')] : []),
    ...tellAll(stilled, 'dropped', 'Nothing runs in a drawing, so the page was read without them. What they draw or change is not in the foundation.'),
    ...(nodesOf(page).some(n => isElement(n) && n.tagName === 'iframe') ? [tell('iframe', 'frozen', 'What stands in another page inside of this one was not read.')] : []),
  ]
}
