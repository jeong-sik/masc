// Runs stays.tsx in a page that has the elements of the design "reset", with the React of the site.
// Then the same where a server has drawn the page first. That is told and does not count.
import { copyFile, mkdir, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { build } from 'esbuild'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { visit } from '../test/visit.ts'

const [site = ''] = process.argv.slice(2), at = join(site, 'stays'), parts = ['day-card', 'more-link', 'loaf-item']
await mkdir(at, { recursive: true })
for (const file of ['stays.tsx', 'stays-page.tsx']) await copyFile(join(import.meta.dirname, file), join(at, file))
const scripts = parts.map(p => `reset/components/${p}.js`), pageOf = (elements: readonly string[], kind: string, sent: string) => `<!doctype html>\n<html lang="en"><head><meta charset="utf-8">${parts.map(p => `<link rel="stylesheet" href="reset/components/${p}.scoped.css">`).join('')}${elements.map(src => `<script src="${src}" defer></script>`).join('')}<script src="stays/${kind}.js" defer></script></head><body><div id="here">${sent}</div><div id="there"></div></body></html>\n`
for (const [kind, mode] of [['development', true], ['production', false]] as const) {
  await build({ entryPoints: [join(at, 'stays.tsx')], bundle: true, outfile: join(at, `${kind}.js`), jsx: 'automatic', jsxDev: mode, format: 'iife', minify: !mode, define: { 'process.env.NODE_ENV': `"${kind}"` }, logLevel: 'warning' })
  await writeFile(join(site, `stays-${kind}.html`), pageOf(scripts, kind, ''))
  const eyes = await startBrowser((await findBrowser(undefined))!)
  try {
    const page = await visit(eyes, join(site, `stays-${kind}.html`), '390')
    const { steps, wrong, boxes, left, said } = await page.run(() => (globalThis as unknown as { go: () => Promise<{ steps: number; wrong: string[]; boxes: string[]; left: string; said: string[] }> }).go())
    console.log(`React for ${kind}: ${steps} steps, ${wrong.length} came out otherwise than when they are drawn from the start; an element that is awaited: ${boxes.join(', ')}; React says: ${said.length ? said.join('\n  ') : 'nothing'}`)
    for (const one of wrong) console.log(`NOT RIGHT: ${one}`)
    if (left) console.log(`NOT RIGHT: this is left after all was taken away: ${left}`)
    if (wrong.length || left || said.length || boxes.join() !== 'contents,none,contents') process.exitCode = 1
  } finally { await eyes.close() }
}

try {
const server = join(at, 'server.cjs'), contents = `import { StrictMode } from 'react'\nimport { renderToString } from 'react-dom/server'\nimport { Page, START } from './stays-page'\nexport const html = renderToString(<StrictMode><Page {...START} /></StrictMode>)\n`
await build({ stdin: { contents, resolveDir: at, loader: 'tsx' }, bundle: true, outfile: server, platform: 'node', format: 'cjs', jsx: 'automatic', jsxDev: true, define: { 'process.env.NODE_ENV': '"development"' }, logLevel: 'warning' })
const { html } = createRequire(import.meta.url)(server) as { html: string }
for (const [first, early, late] of [['the elements', scripts, []], ['React', [], scripts]] as const) {
  await writeFile(join(site, 'wakes.html'), pageOf(early, 'development', html))
  const eyes = await startBrowser((await findBrowser(undefined))!)
  try {
    const page = await visit(eyes, join(site, 'wakes.html'), '390')
    const { drawn, stayed, wrong, said } = await page.run((late: readonly string[]) => (globalThis as unknown as { wake: (late: readonly string[]) => Promise<{ drawn: boolean; stayed: boolean; wrong: string[]; said: string[] }> }).wake(late), late)
    console.log(`told alone: a server sent the page, and ${first} came first. ${drawn ? 'The elements had drawn themselves when React woke up' : 'The elements were as they were sent when React woke up'}; what was sent ${stayed ? 'stayed' : 'was thrown away'}; ${wrong.length} of 21 looks came out otherwise than when they are drawn from the start; React says: ${said.length ? [...new Set(said)].slice(0, 4).join('\n  ') : 'nothing'}`)
    for (const one of wrong.slice(0, 2)) console.log(`told alone: ${one.slice(0, 900)}`)
  } finally { await eyes.close() }
}
} catch (problem) { console.log(`told alone: a server sent the page, and then: ${String(problem).slice(0, 900)}`) }
