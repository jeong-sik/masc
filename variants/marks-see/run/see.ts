import { readFileSync, writeFileSync } from 'node:fs'
const out = process.argv[2]!
const source = readFileSync('test/native.test.ts', 'utf8'), from = source.indexOf('const GROUNDS = `') + 'const GROUNDS = '.length, page = source.slice(from, source.indexOf('</main>`', from) + '</main>`'.length)
writeFileSync('run/page.ts', `export const GROUNDS = ${page}\n`)
const { GROUNDS } = await import('./page.ts'), { startBrowser } = await import('../src/eyes/browser.ts'), { findBrowser } = await import('../src/find-browser.ts'), { openHand } = await import('../src/studio.ts'), { frameOf } = await import('../src/serve/draft.ts')
const { compose } = await import('../src/compose.ts'), { draw } = await import('../src/eyes/look.ts'), { screenOf } = await import('../src/native/tree.ts'), { laidAgain } = await import('../test/native/relaid.ts'), { noFonts } = await import('../test/program.ts'), { nodesOf } = await import('../src/native/screen.ts')
const eyes = await startBrowser((await findBrowser(undefined))!), hand = openHand(eyes, noFonts), frame = frameOf('390'), job = { html: GROUNDS, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }
const read = await hand.layout(job, frame), { screen } = screenOf(read, { frame, pictureAt: () => undefined })
writeFileSync(`${out}/read.json`, JSON.stringify(read, null, 1)); writeFileSync(`${out}/screen.json`, JSON.stringify(screen, null, 1))
const again = laidAgain(screen, true)
writeFileSync(`${out}/again.html`, again)
for (const [name, html] of [['was', compose({ ...job, css: '' }).leaving('')], ['is', again]] as const) {
  const drawn = await draw(eyes, html)
  await drawn.wants(frameOf('360'))
  writeFileSync(`${out}/${name}.webp`, await drawn.picture({ x: 0, y: 0, width: 360, height: 1720 }, 1))
  // Where the browser itself says that everything is.
  console.log(name, JSON.stringify(await drawn.run(() => [...document.querySelectorAll('li, [style*="84px"]')].map(e => { const r = e.getBoundingClientRect(), range = document.createRange(); range.selectNodeContents(e); return [e.localName, r.x, r.y, r.width, r.height, [...range.getClientRects()].map(q => [q.x, q.y, q.width, q.height].map(n => Math.round(n * 100) / 100))] }))))
  console.log(name, JSON.stringify(await drawn.run(() => { const pen = document.createElement('canvas').getContext('2d')!; pen.font = '400 84px sans-serif'; const m = pen.measureText(' '); return [m.fontBoundingBoxAscent, m.fontBoundingBoxDescent, m.width] })))
  console.log(name, JSON.stringify(await drawn.fonts()))
  await drawn.close()
}
await eyes.close()
