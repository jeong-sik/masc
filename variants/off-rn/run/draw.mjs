// Draws the bundled screens with React Native Web at three widths, and writes where every view came to lie.
import { readFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { extname, join, normalize } from 'node:path'
import puppeteer from 'puppeteer-core'

const [out, ...pages] = process.argv.slice(2), WIDTHS = [360, 390, 430], TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css' }
const html = '<!doctype html><html lang="ko" style="height:100%"><meta charset="utf-8"><link rel="stylesheet" href="faces.css"><style>body{margin:0;height:100%}#root{display:flex;height:100%}#root span{line-height:0!important}</style><body><div id="root"></div><script src="bundle.js"></script>'
const server = createServer(async (asked, answer) => {
  const path = normalize(decodeURIComponent(new URL(asked.url, 'http://x').pathname))
  if (path.endsWith('/')) { answer.writeHead(200, { 'content-type': TYPES['.html'] }); answer.end(html); return }
  try { const data = await readFile(join(process.cwd(), path)); answer.writeHead(200, { 'content-type': TYPES[extname(path)] ?? 'application/octet-stream' }); answer.end(data) } catch { answer.writeHead(404); answer.end() }
}).listen(0, '127.0.0.1')
await new Promise(done => server.once('listening', done))
const browser = await puppeteer.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome', args: ['--no-sandbox', '--font-render-hinting=none', '--disable-lcd-text', '--hide-scrollbars'] })
for (const name of pages) {
  const page = await browser.newPage(), said = [], is = {}
  let high = 0
  page.on('console', line => said.push(line.text())); page.on('pageerror', error => said.push(`error ${error.message}`)); page.on('requestfailed', r => said.push(`failed ${r.url()}`))
  for (const width of WIDTHS) {
    await page.setViewport({ width, height: 844, deviceScaleFactor: 2 })
    await page.goto(`http://127.0.0.1:${server.address().port}/${name}/`, { waitUntil: 'load' })
    is[width] = await page.evaluate(async () => {
      await document.fonts.ready
      await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
      // Where things lie is told without what turns them, and the picture has them as they are.
      const flat = document.head.appendChild(Object.assign(document.createElement('style'), { textContent: '#root *:not(svg *) { transform: none !important }' }))
      const all = Object.fromEntries([...document.querySelectorAll('[data-testid]')].map(view => { const at = view.getBoundingClientRect(), { position, top } = getComputedStyle(view); return [view.dataset.testid, [at.x, at.y - (position === 'relative' ? parseFloat(top) || 0 : 0), at.width, at.height, 0]] }))
      flat.remove()
      return all
    })
    if (width !== 390) continue
    // The whole of it, as high as it is.
    high = await page.evaluate(() => Math.max(844, ...[...document.querySelectorAll('#root *')].map(one => one.scrollHeight)))
    await page.setViewport({ width, height: high, deviceScaleFactor: 2 })
    await page.screenshot({ path: `${out}/${name}/is.390.png` })
  }
  await writeFile(`${out}/${name}/is.json`, JSON.stringify(is))
  console.log(name, WIDTHS.map(w => `${w}: ${Object.keys(is[w]).length} boxes`).join(', '), `${high}px`, [...new Set(said)].slice(0, 8).join(' | ').slice(0, 900))
  await page.close()
}
await browser.close(); server.close()
