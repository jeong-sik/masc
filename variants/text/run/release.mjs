// What a release does in a site that is not its own. Its pages open from the disk, in the browser of the engine.
// The first argument is a folder to write the sites into. With DRY set no browser is started.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { carry } from '../src/carry/carry.ts'
import { decided } from '../test/decided.ts'

const at = process.argv[2], beside = name => readFile(new URL(`release/${name}`, import.meta.url), 'utf8')
const RUNS = {
  'x-set': `<svg viewBox="0 0 90 20" width="90" height="20"><a href="#a"><set attributeName="href" to="javascript:void ran.push('set')"/><text y="15">go</text></a></svg>`,
  'x-animate': `<svg viewBox="0 0 90 20" width="90" height="20"><a href="#a"><animate attributeName="href" values="javascript:void ran.push('animate')" dur="1s" fill="freeze"/><text y="15">go</text></a></svg>`,
  'x-old': `<svg viewBox="0 0 90 20" width="90" height="20"><a xlink:href="#a"><animate attributeName="xlink:href" values="javascript:void ran.push('xlink')" dur="1s" fill="freeze"/><text y="15">go</text></a></svg>`,
  'x-frame': '<iframe srcdoc="<p>{words}</p>"></iframe>',
  'x-data': `<iframe src="data:text/html,<script>parent.postMessage('data','*')</script>"></iframe>`,
}
const CARD = `<style>.card { padding: var(--gap); border-radius: var(--card-radius) }</style>
<article class="card"><h2>{day}</h2><p>Baked <a href="#a">slowly</a>, <small>48 left</small></p><ul><li>rye</li><li>fig</li></ul><input value="a name"></article>`
const WORDS = `words="&lt;script&gt;parent.ran.push('srcdoc')&lt;/script&gt;"`
const parts = [...Object.entries(RUNS), ['x-card', CARD]].map(([name, html]) => ({ name, html }))
const sheet = `<x-card day="Thursday"></x-card>${Object.keys(RUNS).map(name => `<${name}${name === 'x-frame' ? ` ${WORDS}` : ''}></${name}>`).join('')}`
const { files, lost } = await carry({
  name: 'slow-bread', version: '1.0.0', story: [], lang: 'en', foundation: decided(await beside('foundation.txt')), sheet, parts, assets: new Map(), page: '<!doctype html>\n<html><head></head><body></body></html>\n', drawings: [],
}, { whole: async () => undefined })
for (const { name, data } of files) { await mkdir(dirname(join(at, name)), { recursive: true }); await writeFile(join(at, name), data) }
console.log(`told as lost: ${[...new Set(lost.filter(l => l.in.startsWith('components') || l.in === 'sheet.html').map(l => `${l.in} ${l.what}`))].join('; ') || 'nothing of the parts'}`)

const NAMES = `:root, [data-wear="slow-bread"]`, ALONE = `:root:where(:not(:has([data-wear="slow-bread"]))), [data-wear="slow-bread"]`
const names = await readFile(join(at, 'slow-bread/foundation.css'), 'utf8')
await writeFile(join(at, 'slow-bread/foundation-alone.css'), names.replaceAll(NAMES, ALONE))
for (const name of ['told', 'without']) await writeFile(join(at, `tailwind-${name}.css`), await beside(`tailwind-${name}.css`))
const link = file => `<link rel="stylesheet" href="${file}">`, script = name => `<script src="slow-bread/components/${name}.js" defer></script>`, card = link('slow-bread/components/x-card.css') + script('x-card')
const site = async (name, head, body) => { await writeFile(join(at, `${name}.html`), `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">${head}</head><body>${body}</body></html>`); return name }
await site('runs', `<script>var ran = []; addEventListener('message', e => ran.push(String(e.data)))</script>${Object.keys(RUNS).map(script).join('')}`, Object.keys(RUNS).map(name => `<${name}${name === 'x-frame' ? ` ${WORDS}` : ''}></${name}>`).join('\n'))
const OWN = '<style>body { background: #fff }</style>', TEXT = '<p id="own">Words of the site</p><input id="field" value="a field of the site">', THURSDAY = '<x-card day="Thursday"></x-card>', CORNER = `<div data-wear="slow-bread">${THURSDAY}</div>`
await site('site-before', OWN, TEXT)
await site('site-with-foundation', link('slow-bread/foundation.css') + card + OWN, TEXT + CORNER)
await site('site-with-foundation-alone', link('slow-bread/foundation-alone.css') + card + OWN, TEXT + CORNER)
await site('ground-too', link('slow-bread/ground.css') + link('slow-bread/foundation.css') + card, THURSDAY)
for (const name of ['told', 'without']) await site(`tailwind-${name}`, link(`tailwind-${name}.css`) + card, THURSDAY)
const LINE = '<style>@media (max-width: 600px) { .t br { display: none } }</style>'
await site('line-drawn', LINE, '<h1 class="t">Bread that <br>takes a night</h1>')
await site('line-react', LINE, '<h1 class="t">Bread that<br/>takes a night</h1>')
if (process.env.DRY) process.exit(0)

const { startBrowser } = await import('../src/eyes/browser.ts'), { findBrowser } = await import('../src/find-browser.ts'), { visit } = await import('../test/visit.ts')
const eyes = await startBrowser(await findBrowser(undefined))
const see = async (name, frame, look) => { const page = await visit(eyes, join(at, `${name}.html`), frame); try { return await page.run(look) } finally { await page.close() } }
const running = async () => {
  window.ran ??= []
  await new Promise(done => setTimeout(done, 1500))
  const links = [...document.querySelectorAll('svg a')].map(a => `${a.href.baseVal} is now ${a.href.animVal}`)
  for (const a of document.querySelectorAll('svg a')) { a.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window })); await new Promise(done => setTimeout(done, 200)) }
  return { links, ran }
}
const own = () => {
  const at = (id, property) => getComputedStyle(document.getElementById(id)).getPropertyValue(property)
  return { scheme: getComputedStyle(document.documentElement).colorScheme, words: at('own', 'color'), paper: getComputedStyle(document.body).backgroundColor, field: `${at('field', 'color')} on ${at('field', 'background-color')}`, accent: getComputedStyle(document.documentElement).getPropertyValue('--accent') || 'none' }
}
const look = () => Object.fromEntries(['h2', 'p', 'a', 'small', 'ul', 'li', 'input', 'article'].map(tag => {
  const e = document.querySelector(`.card${tag === 'article' ? '' : ` ${tag}`}`), s = getComputedStyle(e), { width, height } = e.getBoundingClientRect()
  return [tag, `${s.fontFamily.slice(0, 20)} ${s.fontSize}/${s.lineHeight} ${s.fontWeight} ${s.color}; margin ${s.marginTop}, padding ${s.paddingLeft}, border ${s.borderTopWidth}, ${s.listStyleType}, ${s.textDecorationLine}, on ${s.backgroundColor}; ${Math.round(width)}x${Math.round(height)}`]
}))
try {
  console.log('== what runs in a site without a rule of its own'); console.log(JSON.stringify(await see('runs', '390', running), null, 1))
  console.log('== the same parts in sheet.html, which has one'); console.log(JSON.stringify(await see('slow-bread/sheet', '390', running), null, 1))
  for (const name of ['site-before', 'site-with-foundation', 'site-with-foundation-alone']) console.log(`== ${name}, on a dark screen\n${JSON.stringify(await see(name, '390 dark', own))}`)
  const drawn = await see('slow-bread/sheet', '390', look)
  console.log(`== the card as it was drawn\n${Object.entries(drawn).map(([tag, all]) => `  ${tag}: ${all}`).join('\n')}`)
  for (const name of ['ground-too', 'site-with-foundation', 'tailwind-told', 'tailwind-without']) { const now = await see(name, '390', look), other = Object.entries(now).filter(([tag, all]) => all !== drawn[tag]); console.log(`== the card in ${name}: ${other.length ? `\n${other.map(([tag, all]) => `  ${tag}: ${all}`).join('\n')}` : 'the same'}`) }
  for (const name of ['line-drawn', 'line-react']) console.log(`== ${name}: ${await see(name, '390', () => document.querySelector('h1').innerText)}`)
} finally { await eyes.close() }
