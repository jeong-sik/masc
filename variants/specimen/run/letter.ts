// Third design. One page of words, as somebody marks a letter that matters:
// each reason is written on, and the marker is the colour that it is the reason
// for. The page beside it is the same letter on the other side of the day.
import type { Facts, Paint } from './facts.ts'
import { classOf, common, edgeOf, esc, labelOf, ledger, ledgerStyle, loudOf, roomOf, space, tagOf, TWO_COLUMNS, v, worn } from './kit.ts'
import { type Asked, compositionOf, lineOf, nameTag } from './set.ts'

const NIGHT = 390

export function letter(facts: Facts, asked: Asked): string {
  const { paper, areas, night } = facts, { said, title, lines } = compositionOf(facts, asked, roomOf(facts, night ? NIGHT : 0)), all = [...(paper ? [paper] : []), ...areas]
  const inks = facts.paints.filter(p => !all.includes(p) && p.name !== 'rule'), loud = classOf(loudOf(facts)), label = classOf(labelOf(facts)), at = new Map(all.map((a, i) => [a, `m${i}`]))
  const edge = edgeOf(facts), tight = space(facts, 'gap.tight', '.4em'), gap = space(facts, 'gap', '14px'), wide = space(facts, 'gap.wide', '1.4em'), section = space(facts, 'gap.section', '2.4em')
  const marked = (a: Paint, side: 'light' | 'dark') => `<span class="marked ${at.get(a)!}${side === 'dark' ? ' other' : ''}">${esc(a.because ?? a.name)}</span> <span class="tag ${label}">${tagOf(facts, a, side, side === 'light')}</span>`
  // The reason for a colour of words is written in that colour, where it can be read.
  const written = (p: Paint) => { const pair = facts.pairs.find(x => x.ink === p.name && x.ground === 'paper'); return pair && p.because !== undefined ? `<span style="color: ${v(p.name)}">${esc(p.because)}</span> <span class="tag ${label}"><span class="n">${esc(p.name)}</span></span>` : '' }
  const page = (side: 'light' | 'dark') => `<article class="page ${side === 'light' ? 'here' : 'other'}">
${lines.map(l => `<div class="line">${lineOf(l, title, side === 'light')}${side === 'light' ? nameTag(l.style, label) : ''}</div>`).join('\n')}
<p class="${loud} running">${[said.rest ? esc(said.rest) : '', ...all.map(a => marked(a, side)), ...inks.map(written)].filter(Boolean).join('\n')}</p>
</article>`
  const told = new Set([...all.map(a => a.name), ...inks.filter(p => written(p)).map(p => p.name), ...lines.map(l => l.style.name)])
  return `<style>
${common(facts)}
.pages { display: grid; grid-template-columns: minmax(0, 1fr)${night ? ` minmax(0, ${NIGHT}px)` : ''} }
.page { display: grid; align-content: start; gap: ${section}; padding: ${section} ${edge}; ${paper ? `background: ${v(paper.name)}` : ''}${facts.values.has('ink') ? `; color: ${v('ink')}` : ''} }
.line { display: flex; flex-wrap: wrap; align-items: baseline; column-gap: 1em; row-gap: ${tight} }
.piece { display: inline-block }
.tag { display: inline-flex; flex-wrap: wrap; column-gap: 1em } .line .tag { display: flex }
.running { max-width: 44em; line-height: 1.9 }
.marked { padding: .22em .4em; box-decoration-break: clone; -webkit-box-decoration-break: clone }
.running .tag { margin-inline: .2em 1.2em; vertical-align: baseline }
.after { padding: ${gap} ${edge} ${section} }
${ledgerStyle(facts)}
${all.map(a => worn(facts, at.get(a)!, a)).join('\n')}
@media (max-width: ${TWO_COLUMNS - 1}px) { .pages { grid-template-columns: minmax(0, 1fr) } .page { gap: ${wide} } }
</style>
<main>
<div class="pages">
${page('light')}${night ? `\n${page('dark')}` : ''}
</div>
<div class="after"><div class="names">
${ledger(facts, told)}
</div></div>
</main>`
}
