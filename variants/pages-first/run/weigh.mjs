// node run/weigh.mjs OUT: how much one question about many pages takes, and what the picture of all of them looks like.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { verdictOf } from '../src/verdict.ts'
import { engine, read } from './engine.mjs'

const out = join(process.argv[2], 'weigh'), n = x => x.toFixed(1)
await mkdir(out, { recursive: true })
const shop = { html: await read('shop.html'), foundation: await read('shop.txt') }
/** The four pages of the shop so many times over, each time under other names, which lead to each other. */
function sites(times) {
  const [head, ...pages] = shop.html.split(/(?=<main data-page=)/), last = pages.pop(), at = last.lastIndexOf('</main>') + '</main>'.length, own = [...pages, last.slice(0, at)]
  const more = Array.from({ length: times }, (_, i) => own.map(page => (i ? page.replace(/data-page="(\w+)"/, `data-page="$1-${i + 1}"`).replaceAll(/href="(\w+)\.html"/g, `href="$1-${i + 1}.html"`) : page))).flat()
  return { ...shop, html: `${head}${more.join('\n')}${last.slice(at)}` }
}
const TALK = `<style>
body { background: var(--ink); color: var(--paper); font: 400 30px/1.4 var(--text-face); }
section { box-sizing: border-box; min-height: 100vh; display: grid; align-content: center; gap: 48px; padding: 96px 128px; }
section:nth-of-type(3n) { background: var(--accent); color: var(--accent-ink); }
h1 { font: 400 150px/1.05 var(--title-face); text-wrap: balance; word-break: keep-all; }
.big { font: 400 420px/0.9 var(--title-face); } ul { display: grid; grid-template-columns: repeat(3, 1fr); gap: 40px; padding: 0; list-style: none; }
li { padding: 32px; border: 4px solid currentColor; } footer { position: fixed; right: 64px; bottom: 40px; counter-reset: n var(--page-number) m var(--page-count); } footer::after { content: counter(n) " / " counter(m); }
</style>`
const KINDS = [
  i => `<h1>${i}째 날, 반죽이 두 배로 부풉니다</h1><p>온도는 스물네 도, 습도는 칠십오 퍼센트입니다.</p>`,
  i => `<p class="big">${i * 7}</p><p>하루에 굽는 빵의 수입니다. 이 가운데 예약이 셋 중 하나입니다.</p>`,
  i => `<h1>세 가지를 바꿨습니다</h1><ul><li>밀가루를 ${i}번 체로 칩니다.</li><li>물을 하루 전에 받습니다.</li><li>소금은 마지막에 넣습니다.</li></ul>`,
]
const talk = slides => ({ foundation: shop.foundation, html: `${TALK}\n${Array.from({ length: slides }, (_, i) => `<section data-page="${i ? `p${i + 1}` : 'cover'}">${KINDS[i % KINDS.length](i + 1)}</section>`).join('\n')}\n<footer></footer>` })
/** One page without a name, which is what was drawn before there were several. */
const alone = { ...shop, html: sites(1).html.replace(/<main data-page="menu">[^]*(?=<\/main>)/, '').replace('<main data-page="home">', '<main>') }

for (const [name, design, frames] of [
  ['one page, 2 sizes', alone, ['390', '1440']],
  ['4 pages, 2 sizes', sites(1), ['390', '1440']],
  ['12 pages, 2 sizes', sites(3), ['390', '1440']],
  ['20 pages, 2 sizes', sites(5), ['390', '1440']],
  ['a talk of 12', talk(12), ['slide']],
  ['a talk of 40', talk(40), ['slide']],
  ['a talk of 60', talk(60), ['slide']],
]) {
  // A browser of its own for each, as after a pause.
  const one = await engine(), draft = await one.draftOf(design)
  await one.ask({ ask: 'draw', draft: await one.draftOf({ html: '<p>Warm</p>' }), frames: ['390'], brief: '' })
  const { came, clock, browser, own } = await one.weighed(() => one.ask({ ask: 'draw', draft, frames, brief: '' }))
  const said = 'no' in came ? `NO ${came.no.why}: ${came.no.say.join(' ')}` : `${came.ok.frames.length} pictures`
  console.log(`\n== ${name}: ${n(clock)} s by the clock, ${n(browser)} s of the browser, ${n(own)} s of the engine; ${said}`)
  if ('ok' in came) {
    const { frames: all, lacking, notes, bounds } = came.ok, broken = bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.slice(0, 2).map(r => r.say) : [] })
    for (const line of [...lacking, ...notes, ...broken.map(say => `broken: ${say}`)]) console.log(`  ${line}`)
    for (const { frame, width, height, picture, facts } of all.slice(0, frames.length)) {
      await writeFile(join(out, `${name.replaceAll(/[ ,]+/g, '-')}.${frame.replaceAll(' ', '-')}.webp`), await one.drawn.get(picture))
      const { scale, lying } = JSON.parse(String(await one.drawn.get(facts)))
      console.log(`  the picture ${frame}: ${width}x${height}${lying ? `, pages at ${Math.round(scale * 100)}%, the first at ${lying[0].x},${lying[0].y}, ${lying[0].width}x${lying[0].height}` : ''}`)
    }
  }
  await one.close()
}
