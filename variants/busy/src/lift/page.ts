// A foundation read off a page that was made elsewhere, and the page again with
// the names of the foundation in it. It has to draw the same picture. So it is
// drawn once more and held against the first drawing, and a value that came out
// otherwise is put back.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { MARK } from '../expand.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import { isElement, isPlain, isText, nodesOf, pageOf } from '../tree.ts'
import type { Lifted } from './account.ts'
import { type Apart, apart, type Change, changesOf } from './against.ts'
import { type Choice, choices, type Stays } from './choices.ts'
import { decides } from './decides.ts'
import { promising } from './draft.ts'
import { isOwn, laid, marksOf, readingOf, readingsOf, screensFor, type Sheets, sheetsOf } from './drawn.ts'
import { isApart, type Statement } from './places.ts'
import { promisesOf } from './promised.ts'
import { pictured } from './readings.ts'
import { isWhole, type Original, renamed } from './renamed.ts'
import { askedFor, grew, leftOut, noted, reworded, tell, tellAll, type Told } from './told.ts'
import { marked, wear, type Wearer } from './won.ts'

/** How often the page is drawn with names in it, at most. */
const ROUNDS = 3
const OTHERWISE = 'with a name in their place the page came out otherwise'
const PLAINLY = 'Nothing on the page shows for certain what they are for, so they are called by their look or their place in a row. Where you know what one is for, call it that.'
const NOTHING = 'the page writes no colour, size or font of its own, so there is nothing to read off it; its style sheets have to stand in it'

export async function fromPage(source: string, name: string, lang: string, browser: Browser): Promise<Lifted> {
  const sheets = await sheetsOf(browser, source), { said, watched, screen } = sheets, screens = screensFor(sheets, /color-scheme|light-dark\(/.test(source)), { frames } = screens
  const first = await laid(browser, { html: marked(source, said), css: '', lang }, screens, marksOf(sheets), (drawing, frame) => readingOf(drawing, frame, sheets))
  const readings = readingsOf(first), { made, stay } = choices(said, readings, { isWhole, sortOf: () => undefined }), tree = pageOf(source)
  const original: Original = { name, about: titleOf(tree), sheets, readings, seen: first.seen, scheme: first.scheme, made }, kept = new Map<Choice, string>()

  for (let round = 1; ; round++) {
    const now = renamed(original, kept) ?? refuse(NOTHING)
    const second = await laid(browser, { html: now.sheet, css: now.css, lang }, { frames, between: [] }, [], async drawing => new Map((await drawing.run(wear, MARK, watched, [])).wearers.map(w => [w.id, w])))
    const back = behind(made, said, pictured(readings).flatMap(({ wearers }, i) => changesOf(wearers, second.read[i] ?? new Map<string, Wearer>()))).filter(c => !kept.has(c))
    if (back.length && round < ROUNDS) { for (const c of back) kept.set(c, OTHERWISE); continue }

    const put = [...kept].flatMap(([c, why]): Stays[] => (c.own === undefined ? c.places.map(p => p.text) : [c.own]).map(what => ({ what, sort: c.sort, why })))
    const { far, near } = differing(frames.flatMap((frame, i) => { const before = first.pixels[i], after = second.pixels[i]; return before && after ? [{ ...apart(before, after), at: `${frame.width}${frame.dark ? ' dark' : ''}` }] : [] }))
    return {
      from: 'page', read: promising(now.read, promisesOf(now.values, second.seen)), sheet: now.sheet,
      told: [
        ...far, ...(first.seen.some(s => s.facts.height > s.whole.height) ? [tell('the end of the page', 'approximated', `Only its first ${first.seen[0]?.whole.height}px were held against the original.`)] : []),
        ...tellAll(now.decisions.filter(d => d.isPlain).map(d => d.name), 'approximated', PLAINLY),
        ...grew(now.decisions, screen), ...reworded(now.decisions, now.lines, now.plainly, readings), ...near,
        ...leftOut([...stay, ...now.stay, ...put], 'frozen', 'They stay in the sheet as they are'), ...inside(sheets, now.stops), ...noted(now.notes), ...askedFor(first.refused), ...unread(tree),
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

/** Colours are rounded once more on the way, and nobody sees a point that is off by so little. */
const UNSEEN = 3
function differing(all: readonly (Apart & { readonly at: string })[]): { readonly far: readonly Told[]; readonly near: readonly Told[] } {
  const least = Math.max(0, ...all.filter(({ most }) => most <= UNSEEN).map(({ most }) => most))
  return {
    far: all.filter(({ most }) => most > UNSEEN).map(({ at, points, of, most }) => tell(`the picture at ${at}`, 'approximated', `${points} of ${of} points differ from the original, by ${most} of 255 at most.`)),
    near: least ? [tell('the picture', 'approximated', `Colours are rounded once more on the way, so some points differ from the original by ${least} of 255.`)] : [],
  }
}

function inside({ regions }: Sheets, stops: number): Told[] {
  const steps = regions.flatMap(r => r.declarations.filter(d => isApart(d) && !isOwn(d.property) && decides(d)?.slots.length)).length
  return [
    ...(stops ? [tell('gradients in drawings', 'frozen', `${stops} of their colours stay as they are written. With a name they would run through other colours.`)] : []),
    ...(steps ? [tell('steps of animations', 'frozen', `${steps} of their values stay as they are written.`)] : []),
  ]
}

/** What was not run or not read of the page. */
function unread(page: Tree.Document): Told[] {
  const tags = [...nodesOf(page)].flatMap(n => (isElement(n) ? [n.tagName] : [])), scripts = tags.filter(tag => tag === 'script').length
  return [
    ...(page.mode === 'quirks' ? [tell('<!doctype html>', 'approximated', 'The page does not begin with it, so browsers lay it out as very old pages were. It was read as if it did.')] : []),
    ...(scripts ? [tell(scripts > 1 ? `${scripts} scripts` : 'a script', 'dropped', 'The page was read without running them. What they draw or change is not in the foundation.')] : []),
    ...(tags.includes('iframe') ? [tell('iframe', 'frozen', 'What stands in another page inside of this one was not read.')] : []),
  ]
}
