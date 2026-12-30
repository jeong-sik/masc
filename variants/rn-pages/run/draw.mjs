// Draws the bundled screens with React Native Web, at three widths beside each other, and writes where every view came to lie.
import { readFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { extname, join, normalize } from 'node:path'
import puppeteer from 'puppeteer-core'

const [out, ...pages] = process.argv.slice(2), WIDTHS = [360, 390, 430], TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css' }
const html = `<!doctype html><html lang="ko"><meta charset="utf-8"><link rel="stylesheet" href="faces.css"><style>body{margin:0;display:flex;gap:20px;align-items:flex-start}.root{display:flex;height:844px;flex:none}*{transform:none!important}</style><body>${WIDTHS.map(w => `<div class="root" id="root${w}" style="width:${w}px"></div>`).join('')}<script src="bundle.js"></script>`
const server = createServer(async (asked, answer) => {
  const path = normalize(decodeURIComponent(new URL(asked.url, 'http://x').pathname))
  if (path.endsWith('/')) { answer.writeHead(200, { 'content-type': TYPES['.html'] }); answer.end(html); return }
  try { const data = await readFile(join(process.cwd(), path)); answer.writeHead(200, { 'content-type': TYPES[extname(path)] ?? 'application/octet-stream' }); answer.end(data) } catch { answer.writeHead(404); answer.end() }
}).listen(0, '127.0.0.1')
await new Promise(done => server.once('listening', done))
const browser = await puppeteer.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome', args: ['--no-sandbox', '--font-render-hinting=none', '--disable-lcd-text'] })
for (const name of pages) {
  const page = await browser.newPage(), said = []
  page.on('console', line => said.push(line.text())); page.on('pageerror', error => said.push(`error ${error.message}`)); page.on('requestfailed', r => said.push(`failed ${r.url()}`))
  await page.setViewport({ width: 1240, height: 900, deviceScaleFactor: 2 })
  await page.goto(`http://127.0.0.1:${server.address().port}/${name}/`, { waitUntil: 'load' })
  const is = await page.evaluate(async widths => {
    await document.fonts.ready
    await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
    return Object.fromEntries(widths.map(width => { const root = document.getElementById(`root${width}`), from = root.getBoundingClientRect(); return [width, Object.fromEntries([...root.querySelectorAll('[data-testid]')].map(view => { const at = view.getBoundingClientRect(); return [view.dataset.testid, [at.x - from.x, at.y - from.y, at.width, at.height, 0]] }))] }))
  }, WIDTHS)
  await writeFile(`${out}/${name}/is.json`, JSON.stringify(is))
  // The whole of it, as high as it is.
  const high = await page.evaluate(() => { const root = document.getElementById('root390'), all = Math.max(844, ...[...root.querySelectorAll('*')].map(one => one.scrollHeight)); for (const one of document.querySelectorAll('.root')) one.style.height = `${all}px`; return all })
  const root = await page.$('#root390'); await root.screenshot({ path: `${out}/${name}/is.390.png` })
  console.log(name, WIDTHS.map(w => `${w}: ${Object.keys(is[w]).length} boxes`).join(', '), `${high}px`, [...new Set(said)].slice(0, 8).join(' | ').slice(0, 900))
  await page.close()
}
await browser.close(); server.close()
