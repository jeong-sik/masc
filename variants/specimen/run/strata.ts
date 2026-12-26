// First design. Every colour is a layer as wide as the sheet, as thick as its
// share, with the reason for it set on it. Paint makers pull one stroke over a
// card that is half white and half black: here the right side is the other side
// of the day, and what does not change runs through.
import { type Facts, type Paint } from './facts.ts'
import { classOf, common, edgeOf, esc, labelOf, ledger, ledgerStyle, loudOf, roomOf, space, tagOf, TWO_COLUMNS, v, worn } from './kit.ts'
import { type Asked, compositionOf, lineOf, nameTag } from './set.ts'

const MOST_LAYERS = 14, NIGHT = 390
/** Of a hundred: the most that a colour without a promise gets, and the least that the paper keeps. */
const EACH = 5, PAPER = 45, SMALL = 0.08

export function strata(facts: Facts, asked: Asked): string {
  const { paper, areas, night } = facts, room = roomOf(facts, night ? NIGHT : 0), { said, title, lines } = compositionOf(facts, asked, room)
  const said_ = areas.filter(a => a.share !== undefined), unsaid = areas.filter(a => a.share === undefined), many = areas.length > MOST_LAYERS
  const strips = many ? unsaid.filter(a => a.because === undefined) : [], layers = [...said_, ...unsaid.filter(a => !strips.includes(a))]
  const promised = said_.reduce((n, a) => n + a.share! * 100, 0), each = Math.min(EACH, Math.max(1, (100 - promised - PAPER) / Math.max(1, layers.length - said_.length)))
  const rest = Math.max(PAPER / 2, 100 - promised - each * (layers.length - said_.length)), shareOf = (a: Paint) => (a.share === undefined ? each : a.share * 100)
  const loud = classOf(loudOf(facts)), label = classOf(labelOf(facts)), told = new Set([...areas.map(a => a.name), ...(paper ? [paper.name] : []), ...lines.map(l => l.style.name)])
  const small = (a: Paint) => a.share !== undefined && a.share < SMALL

  const cells = (a: Paint, i: number) => {
    const words = small(a) || a.because === undefined ? '' : `<p class="${loud} say">${esc(a.because)}</p>`
    const here = `<div class="layer a${i} here${a.changes ? '' : ' whole'}">${words}<p class="tag ${label}">${tagOf(facts, a, 'light')}</p></div>`
    return a.changes ? `${here}\n<div class="layer a${i} other"><p class="tag ${label}">${tagOf(facts, a, 'dark', false)}</p></div>` : here
  }
  const called = layers.filter(small).flatMap(a => (a.because === undefined ? [] : [`<p class="${loud} say call">${esc(a.because)}</p>`]))
  const words = (marked: boolean) => `${lines.map(l => `<div class="line">${lineOf(l, title, marked)}${marked ? nameTag(l.style, label) : ''}</div>`).join('\n')}
${said.rest ? `<p class="${loud} say">${esc(said.rest)}</p>` : ''}`
  const foot = (side: 'light' | 'dark') => (paper ? `<div class="foot">${side === 'light' ? called.join('') : ''}${paper.because && side === 'light' ? `<p class="${loud} say">${esc(paper.because)}</p>` : ''}<p class="tag ${label}">${tagOf(facts, paper, side, side === 'light')}</p></div>` : '')
  const strip = (a: Paint, i: number) => `<div class="strip"><p class="layer c${i} tag ${label}">${tagOf(facts, a, 'light')}</p>${a.changes ? `<p class="layer c${i} other tag ${label}">${tagOf(facts, a, 'dark', false)}</p>` : ''}</div>`
  const edge = edgeOf(facts), tight = space(facts, 'gap.tight', '.4em'), gap = space(facts, 'gap', '14px'), wide = space(facts, 'gap.wide', '1.4em'), section = space(facts, 'gap.section', '2.4em')
  const row = (n: number) => `minmax(min-content, ${Math.round(n * 100) / 100}fr)`, below = layers.map(a => row(shareOf(a))), first = paper || lines.length > 0
  const rows = [...(first ? [row(rest)] : []), ...below], narrow = [...(first ? [row(rest * 0.7), row(rest * 0.3)] : []), ...below]
  return `<style>
${common(facts)}
.stack { display: grid; grid-template-columns: minmax(0, 1fr)${night ? ` minmax(0, ${NIGHT}px)` : ''}; grid-template-rows: ${rows.join(' ')} }
.paper { display: flex; flex-direction: column; gap: ${wide}; padding: ${section} ${edge} ${gap} }
.whole { grid-column: 1 / -1 }
.line { display: flex; flex-wrap: wrap; align-items: baseline; column-gap: 1em; row-gap: ${tight} }
.piece { display: inline-block }
.foot { margin-top: auto; display: grid; gap: ${tight}; padding-top: ${section} }
.say { max-width: 32em }
.tag { display: flex; flex-wrap: wrap; column-gap: 1em }
.layer { display: flex; flex-wrap: wrap; align-items: baseline; align-content: center; justify-content: space-between; column-gap: 2em; row-gap: ${tight}; padding: ${gap} ${edge} }
.layer .say { flex: 1 1 16em }
.strips { columns: 24em; column-gap: 0 }
.strip { display: flex; break-inside: avoid }
.strip .layer { flex: 2 1 0; justify-content: flex-start; min-height: 3.4em; padding-inline: 1em } .strip .other { flex: 1 1 0 }
.after { padding: ${section} ${edge} }
${ledgerStyle(facts)}
${paper ? worn(facts, 'paper', paper) : ''}
${layers.map((a, i) => worn(facts, `a${i}`, a)).join('\n')}
${strips.map((a, i) => worn(facts, `c${i}`, a)).join('\n')}
${facts.pairs.some(p => p.ink === 'accent' && p.ground === 'paper' && (p.least ?? 0) >= 4.5) ? `.call { color: ${v('accent')} }` : ''}
@media (max-width: ${TWO_COLUMNS - 1}px) { .stack { grid-template-columns: minmax(0, ${night ? 2 : 1}fr)${night ? ' minmax(0, 1fr)' : ''} } .stack .paper { grid-column: 1 / -1 }${night ? ` .stack { grid-template-rows: ${narrow.join(' ')} } .paper.other h2, .paper.other .say { display: none }` : ''} }
</style>
<main>
<div class="stack">
${paper || lines.length ? `<section class="paper here${night ? '' : ' whole'}">${words(true)}${foot('light')}</section>${night ? `\n<section class="paper other">${words(false)}${foot('dark')}</section>` : ''}` : ''}
${layers.map(cells).join('\n')}
</div>
${strips.length ? `<div class="strips">\n${strips.map(strip).join('\n')}\n</div>` : ''}
<div class="after"><div class="names">
${ledger(facts, told)}
</div></div>
</main>`
}
