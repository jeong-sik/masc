// Runs stays.tsx in a page that has the elements of the design "reset", with the React of the site.
import { copyFile, mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { build } from 'esbuild'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { visit } from '../test/visit.ts'

const [site = ''] = process.argv.slice(2), at = join(site, 'stays'), parts = ['day-card', 'more-link', 'loaf-item']
await mkdir(at, { recursive: true })
await copyFile(join(import.meta.dirname, 'stays.tsx'), join(at, 'stays.tsx'))
for (const [kind, mode] of [['development', true], ['production', false]] as const) {
  await build({ entryPoints: [join(at, 'stays.tsx')], bundle: true, outfile: join(at, `${kind}.js`), jsx: 'automatic', jsxDev: mode, format: 'iife', minify: !mode, define: { 'process.env.NODE_ENV': `"${kind}"` }, logLevel: 'warning' })
  await writeFile(join(site, `stays-${kind}.html`), `<!doctype html>\n<html lang="en"><head><meta charset="utf-8">${parts.map(p => `<link rel="stylesheet" href="reset/components/${p}.scoped.css"><script src="reset/components/${p}.js" defer></script>`).join('')}<script src="stays/${kind}.js" defer></script></head><body><div id="here"></div><div id="there"></div></body></html>\n`)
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
