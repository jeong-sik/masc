// Second design. A quilt block that is built like a log cabin: a square in the
// middle, which was the hearth, and strips around it, light on two sides and
// dark on the other two. The paper lies outside, since there is most of it, and
// the colour that calls is the hearth.
import type { Facts, Paint } from './facts.ts'
import { classOf, common, edgeOf, esc, labelOf, ledger, ledgerStyle, loudOf, roomOf, space, tagOf, TWO_COLUMNS, worn } from './kit.ts'
import { type Asked, compositionOf, heightOf, lineOf, nameTag } from './set.ts'

const MOST_RINGS = 12, SMALL = 0.08
/** Of the height of the block, in parts. */
const TOP = 4, FOOT = 2.5, PLAIN_FOOT = 1.6
/** About how high one of those parts is with a line of words in it, in px, and with the lines that it takes on a phone. */
const PART = 15, PART_SMALL = 24
const share3 = (n: number) => Math.round(n * 100) / 100

export function hearth(facts: Facts, asked: Asked): string {
  const { paper, areas, night } = facts, room = roomOf(facts), composition = compositionOf(facts, asked, room), { said, title, lines } = composition, high = heightOf(composition, room)
  const middle = areas.filter(a => a.share !== undefined).toSorted((a, b) => a.share! - b.share!)[0] ?? areas.at(-1), around = areas.filter(a => a !== middle)
  const blocks: (readonly Paint[])[] = around.length <= MOST_RINGS + 6 ? [around] : Array.from({ length: Math.ceil(around.length / MOST_RINGS) }, (_, i) => around.slice(i * MOST_RINGS, (i + 1) * MOST_RINGS))
  const loud = classOf(loudOf(facts)), label = classOf(labelOf(facts)), all = [...(paper ? [paper] : []), ...areas], at = new Map(all.map((a, i) => [a, `k${i}`]))
  const share = middle?.share ?? 0.03, edge = edgeOf(facts), tight = space(facts, 'gap.tight', '.4em'), gap = space(facts, 'gap', '14px'), wide = space(facts, 'gap.wide', '1.4em'), section = space(facts, 'gap.section', '2.4em')
  const area = (top: number, left: number, bottom: number, right: number) => ` style="grid-area: ${top} / ${left} / ${bottom} / ${right}"`
  const because = (a: Paint, quiet = false) => (a.because === undefined ? '' : `<p class="${quiet ? label : loud} say">${esc(a.because)}</p>`)
  const tag = (a: Paint, side: 'light' | 'dark') => `<p class="tag ${label}">${tagOf(facts, a, side, side === 'light')}</p>`
  const opening = (marked: boolean) => `${lines.map(l => `<div class="line">${lineOf(l, title, marked)}${marked ? nameTag(l.style, label) : ''}</div>`).join('\n')}${said.rest ? `<p class="${loud} say">${esc(said.rest)}</p>` : ''}`

  /** A strip above, one at the left, and on the other side of the day one at the right and one below. */
  const ring = (a: Paint, i: number, n: number) => {
    const k = at.get(a)!, last = 2 * n - i, words = a === paper ? `${opening(true)}<div class="own">${because(a)}${tag(a, 'light')}</div>` : `${because(a)}${tag(a, 'light')}`, open = a === paper ? ' open' : ''
    return `<div class="${k}"${area(i + 1, i + 1, last, last)}></div>${a.changes ? `<div class="${k} other"${area(i + 2, last - 1, last, last)}></div><div class="${k} other"${area(last - 1, i + 1, last, last)}></div>` : ''}
<div class="strip t-${k}${open}"${area(i + 1, i + 1, i + 2, last)}>${words}</div>
${a.changes ? `<div class="strip foot t-${k} other${open}"${area(last - 1, i + 1, last, last)}>${a === paper ? opening(false) : ''}${tag(a, 'dark')}</div>` : ''}`
  }
  const centre = (a: Paint, n: number) => {
    const k = at.get(a)!, quiet = (a.share ?? 0) < SMALL
    return `<div class="centre"${area(n, n, n + 1, n + 1)}><div class="${k} strip">${because(a, quiet)}${tag(a, 'light')}</div>${a.changes ? `<div class="${k} strip other">${tag(a, 'dark')}</div>` : ''}</div>`
  }
  const block = (some: readonly Paint[], first: boolean) => {
    const own = first && middle !== undefined, rings = [...(first && paper ? [paper] : []), ...(own ? some : some.slice(0, -1))], heart = own ? middle : some.at(-1)!, n = rings.length + 1
    const row = (parts: number) => `minmax(min-content, ${share3(parts)}fr)`, part = own ? share : 1 / (some.length + 1)
    const columns = (width: number) => { const side = (1 - width) * 100 / 2 / (rings.length + 0.6), sides = rings.map((_, i) => (i ? side : side * 1.6)); return [...sides, width * 100, ...sides.toReversed()].map(c => `minmax(0, ${share3(c)}fr)`).join(' ') }
    const rows = (width: number, size: number, words: number) => {
      const open = Math.max(14, (words + 120) / size), tops = rings.map(a => (a === paper ? open : TOP)), feet = rings.map(a => (a === paper ? (night ? open * 0.8 : 5) : night ? FOOT : PLAIN_FOOT)).toReversed()
      const sum = [...tops, ...feet].reduce((a, b) => a + b, 0), tall = Math.min(0.9, part / width)
      return [...tops, tall / (1 - tall) * sum, ...feet].map(row).join(' ')
    }
    const width = Math.max(0.24, Math.sqrt(part)), small = Math.max(0.56, Math.sqrt(part))
    return `<div class="block" style="--columns: ${columns(width)}; --rows: ${rows(width, PART, high.wide)}; --columns-small: ${columns(small)}; --rows-small: ${rows(small, PART_SMALL, high.narrow)}">
${rings.map((a, i) => ring(a, i, n)).join('\n')}
${centre(heart, n)}
</div>`
  }
  const told = new Set([...all.map(a => a.name), ...lines.map(l => l.style.name)])
  return `<style>
${common(facts)}
.quilt { display: grid; grid-template-columns: ${blocks.length > 1 ? 'repeat(auto-fit, minmax(min(100%, 600px), 1fr))' : 'minmax(0, 1fr)'} }
.block { display: grid; grid-template-columns: var(--columns); grid-template-rows: var(--rows) }
.centre { display: grid; grid-auto-rows: minmax(min-content, 1fr) }
.strip { display: flex; flex-wrap: wrap; align-items: baseline; align-content: center; column-gap: 2em; row-gap: ${tight}; padding: ${gap} 14px }
.strip .say { max-width: 32em }
.open { display: grid; align-content: start; gap: ${wide}; padding: ${section} ${edge} } .own { display: grid; gap: ${tight} }
.line { display: flex; flex-wrap: wrap; align-items: baseline; column-gap: 1em; row-gap: ${tight} }
.piece { display: inline-block }
.tag { display: flex; flex-wrap: wrap; column-gap: 1em }
.after { padding: ${section} ${edge} }
${ledgerStyle(facts)}
${all.map(a => `${worn(facts, at.get(a)!, a)}\n${worn(facts, `t-${at.get(a)!}`, a, false)}`).join('\n')}
@media (max-width: ${TWO_COLUMNS - 1}px) { .block { grid-template-columns: var(--columns-small); grid-template-rows: var(--rows-small) } .strip { padding-inline: 8px } .strip.open { padding-inline: ${edge} } }
</style>
<main>
<div class="quilt">
${middle ? blocks.map((some, i) => block(some, i === 0)).join('\n') : `<section class="strip open${paper ? ` ${at.get(paper)!}` : ''}">${opening(true)}${paper ? `<div class="own">${because(paper)}${tag(paper, 'light')}</div>` : ''}</section>`}
</div>
<div class="after"><div class="names">
${ledger(facts, told)}
</div></div>
</main>`
}
