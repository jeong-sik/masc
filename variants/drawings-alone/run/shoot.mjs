// Takes a picture of each page as it is, and one with each drawing alone in its place, as an image of its own.
import { readFile, writeFile } from 'node:fs/promises'
import puppeteer from 'puppeteer-core'
const [out, from] = process.argv.slice(2), pages = JSON.parse(await readFile(from)), places = {}
const browser = await puppeteer.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome', args: ['--no-sandbox', '--font-render-hinting=none', '--disable-lcd-text', '--hide-scrollbars'] })
const one = async ({ page: name, html, drawings }) => {
  const page = await browser.newPage()
  await page.setViewport({ width: 390, height: 844, deviceScaleFactor: 2 })
  // A font that comes late would move the page between the two pictures.
  await page.setRequestInterception(true)
  page.on('request', asked => (/^(data|about|blob):/.test(asked.url()) ? asked.continue() : asked.abort()))
  await page.setContent(html, { waitUntil: 'load' })
  // What lies over a drawing, and what moves, would be held against it.
  await page.addStyleTag({ content: '*, *::before, *::after { animation: none !important; transition: none !important }' })
  const high = await page.evaluate(() => Math.ceil(document.documentElement.scrollHeight))
  await page.setViewport({ width: 390, height: Math.max(844, high), deviceScaleFactor: 2 })
  const placesNow = () => page.evaluate(() => JSON.stringify([...document.querySelectorAll('svg')].filter(svg => !svg.parentElement.closest('svg')).map(svg => { const { x, y, width, height } = svg.getBoundingClientRect(); return [x, y, width, height] }))), first = await placesNow()
  await page.screenshot({ path: `${out}/${name}.page.png` })
  places[name] = await page.evaluate(files => {
    const outer = [...document.querySelectorAll('svg')].filter(svg => !svg.parentElement.closest('svg') && getComputedStyle(svg).display !== 'none' && svg.checkVisibility())
    return outer.map((svg, i) => {
      const at = svg.getBoundingClientRect(), file = files[i]
      if (file === undefined) return null
      svg.replaceChildren()
      for (const [p, is] of Object.entries({ 'background-image': `url("data:image/svg+xml,${encodeURIComponent(file)}")`, 'background-size': '100% 100%', 'background-repeat': 'no-repeat', 'background-origin': 'content-box' })) svg.style.setProperty(p, is, 'important')
      return [at.x, at.y, at.width, at.height]
    })
  }, drawings)
  await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
  await page.screenshot({ path: `${out}/${name}.alone.png` })
  const seen = places[name].filter(Boolean).length
  if (await placesNow() !== first) console.log(name, 'MOVED between the two pictures')
  console.log(name.padEnd(28), `${drawings.length} read`, `${seen} put back`, seen === drawings.length ? '' : 'NOT AS MANY')
  await page.close()
}
for (const each of pages) await one(each).catch(error => console.log(each.page, 'failed', String(error).slice(0, 300)))
await writeFile(`${out}/places.json`, JSON.stringify(places))
await browser.close()
