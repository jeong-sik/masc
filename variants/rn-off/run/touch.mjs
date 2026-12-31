// Holds what is off on the screen, and what is on after each touch, against the page in a browser. Then writes in fields that are on and off.
import { readFile, writeFile } from 'node:fs/promises'
import puppeteer from 'puppeteer-core'

const [out] = process.argv.slice(2), told = JSON.parse(await readFile(`${out}/turns.json`, 'utf8'))
await writeFile('index.html', '<!doctype html><html lang="ko" style="height:100%"><meta charset="utf-8"><style>body{margin:0;height:100%}#root{display:flex;height:100%}</style><body><div id="root"></div><script src="bundle.js"></script>')
const browser = await puppeteer.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome', args: ['--no-sandbox', '--allow-file-access-from-files'] }), page = await browser.newPage(), said = []
page.on('console', line => said.push(line.text())); page.on('pageerror', error => said.push(`error ${error.message}`))
await page.setViewport({ width: 390, height: 844, deviceScaleFactor: 2 })
await page.goto(`file://${process.cwd()}/index.html`, { waitUntil: 'load' })
const settled = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
await settled()
await page.setViewport({ width: 390, height: 1500, deviceScaleFactor: 2 }); await settled(); await page.screenshot({ path: `${out}/begins.png` }); await page.setViewport({ width: 390, height: 844, deviceScaleFactor: 2 }); await settled()
const wrong = []
/** The element with that name: by what it is called, or by its words. */
const find = name => page.evaluateHandle(name => [...document.querySelectorAll('[role], input, textarea, select, button, a')].find(e => e.getAttribute('aria-label') === name || (!e.getAttribute('aria-label') && e.textContent.trim() === name)) ?? null, name)
let right = 0
for (const { name, kind, off } of told.named) {
  const its = await (await find(name)).evaluate(e => e && { role: e.getAttribute('role') ?? e.localName, isOff: e.getAttribute('aria-disabled') === 'true' || e.disabled === true, isFixed: e.readOnly === true })
  if (its && its.isOff === off && (kind !== 'write' || its.isFixed === off)) right++; else { wrong.push(name); console.log(`${name} (${kind}) is ${off ? 'off' : 'on'} on the page, and here`, its) }
}
console.log(`${right} of ${told.named.length} are on or off as on the page`)
const at = label => `[aria-label="${label}"]:is([role="radio"], [role="checkbox"])`, on = async () => { await settled(); return Promise.all(told.labels.map(label => page.$eval(at(label), one => one.getAttribute('aria-checked') === 'true'))) }
const held = async (what, asked) => { const now = await on(); if (JSON.stringify(now) !== JSON.stringify(asked)) { wrong.push(what); console.log(`${what}: ${now} and not ${asked}`) } }
await held('begins', told.on)
const before = wrong.length
for (const { touch, on: asked } of told.turns) {
  const spot = await page.$eval(at(touch), one => { one.scrollIntoView({ block: 'center' }); const { x, y, width, height } = one.getBoundingClientRect(); return [x + width / 2, y + height / 2] })
  await page.mouse.click(...spot)
  await held(touch, asked)
}
console.log(`${told.turns.length - (wrong.length - before)} of ${told.turns.length} touches leave on what the page has on`)
for (const { name, off } of told.named.filter(({ kind }) => kind === 'write')) {
  const field = await find(name), was = await field.evaluate(e => e.value)
  await field.evaluate(e => e.scrollIntoView({ block: 'center' })); await field.click(); await page.keyboard.type('!'); await settled()
  const now = await field.evaluate(e => e.value)
  console.log(`${name} (${off ? 'off' : 'on'}): ${was} → ${now}`)
  if ((was === now) !== off) wrong.push(`${name} to write in`)
}
console.log(wrong.length ? `WRONG: ${wrong.join(', ')}` : 'nothing is otherwise')
console.log([...new Set(said)].join(' | ').slice(0, 900))
await browser.close()
