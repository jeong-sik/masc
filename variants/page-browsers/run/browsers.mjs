// Holds each page in a site against the page alone, in the same browser: where every element stands, each property of its look, and the picture.
import { createRequire } from 'node:module'
import { readdirSync, writeFileSync } from 'node:fs'
const { chromium, firefox, webkit } = createRequire('/tmp/pw/package.json')('playwright'), out = process.argv[2]
const FRAMES = [['390', { viewport: { width: 390, height: 844 }, colorScheme: 'light' }], ['1440-dark', { viewport: { width: 1440, height: 900 }, colorScheme: 'dark' }]]
const looks = within => {
  const root = document.querySelector(within), from = (root === document.body ? document.documentElement : root).getBoundingClientRect()
  return [...root.querySelectorAll('*')].filter(e => !e.localName.includes('-')).map(e => {
    const { x, y, width, height } = e.getBoundingClientRect(), style = getComputedStyle(e)
    const look = { place: [x - from.x, y - from.y, width, height].map(n => n.toFixed(2)).join(' '), ...Object.fromEntries([...style].map(name => [name, style.getPropertyValue(name)])) }
    for (const name of Object.keys(look)) if (name.startsWith('--')) delete look[name]
    if (look['color-scheme'] === 'normal') look['color-scheme'] = 'light'
    return { tag: e.localName, look }
  })
}
const STOOD = '[data-page-of]'
for (const [engine, kind] of [['chromium', chromium], ['firefox', firefox], ['webkit', webkit]]) {
  const eyes = await kind.launch(); console.log(`== ${engine} ${eyes.version()}`)
  let all = 0, wrong = 0
  for (const design of readdirSync('/tmp/pages').sort()) for (const [frame, options] of FRAMES) {
    const context = await eyes.newContext({ ...options, deviceScaleFactor: 1 })
    const seen = async (file, within) => {
      const page = await context.newPage(); await page.goto(`http://127.0.0.1:8300/${design}/${file}`, { waitUntil: 'load' }); await page.evaluate(() => document.fonts.ready.then(() => undefined))
      const elements = await page.evaluate(looks, within); await page.evaluate(() => document.querySelector('body > header')?.remove())
      const picture = await page.screenshot(); writeFileSync(`${out}/${engine}.${design}.${file.replaceAll('/', '-').replace('.html', '')}.${frame}.png`, picture); await page.close()
      return { elements, picture: picture.toString('base64') }
    }
    const drawn = await seen('slow-bread/page.html', 'body')
    for (const [file, within] of [['slow-bread/sheet.html', 'body'], ['react.html', STOOD], ['site-first.html', STOOD], ['site-last.html', STOOD]]) {
      const is = await seen(file, within), others = new Map(); all++
      if (is.elements.length !== drawn.elements.length) others.set('elements', `${is.elements.length}, and was ${drawn.elements.length}`)
      else is.elements.forEach(({ tag, look }, i) => { for (const [name, value] of Object.entries(drawn.elements[i].look)) if (look[name] !== value) { const key = `${name}`; others.has(key) || others.set(key, `<${tag}> ${look[name]}, and was ${value}`) } })
      if (others.size || is.picture !== drawn.picture) { wrong++; console.log(`${engine} ${design} ${frame} ${file}: picture ${is.picture === drawn.picture ? 'the same' : 'ANOTHER'}; ${[...others].slice(0, 12).map(([name, how]) => `${name}: ${how}`).join(' | ')}${others.size > 12 ? ` and ${others.size - 12} more` : ''}`) }
    }
    await context.close()
  }
  console.log(`== ${engine}: ${all} pages, ${wrong} not as drawn`); await eyes.close()
}
