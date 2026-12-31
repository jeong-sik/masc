// Touches everything on the screen that one can tick, in the turn of turns.json, and holds what is on then against the page in a browser.
import { readFile, writeFile } from 'node:fs/promises'
import puppeteer from 'puppeteer-core'

const [out] = process.argv.slice(2), told = JSON.parse(await readFile(`${out}/turns.json`, 'utf8'))
await writeFile('index.html', '<!doctype html><html lang="ko" style="height:100%"><meta charset="utf-8"><style>body{margin:0;height:100%}#root{display:flex;height:100%}</style><body><div id="root"></div><script src="bundle.js"></script>')
const browser = await puppeteer.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome', args: ['--no-sandbox', '--allow-file-access-from-files'] }), page = await browser.newPage(), said = []
page.on('console', line => said.push(line.text())); page.on('pageerror', error => said.push(`error ${error.message}`))
await page.setViewport({ width: 390, height: 844, deviceScaleFactor: 2 })
await page.goto(`file://${process.cwd()}/index.html`, { waitUntil: 'load' })
const settled = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
const at = label => `[aria-label="${label}"]:is([role="radio"], [role="checkbox"])`, on = async () => { await settled(); return Promise.all(told.labels.map(label => page.$eval(at(label), one => one.getAttribute('aria-checked') === 'true'))) }
const wrong = [], held = async (what, asked) => { const now = await on(); if (JSON.stringify(now) !== JSON.stringify(asked)) { wrong.push(what); console.log(`${what}: ${now} and not ${asked}`) } }
await settled(); await held('begins', told.on)
await page.screenshot({ path: `${out}/begins.png` })
for (const { touch, on: asked } of told.turns) {
  await page.$eval(at(touch), one => one.scrollIntoView({ block: 'center' }))
  await page.click(at(touch))
  await held(touch, asked)
}
console.log(`${told.turns.length + 1 - wrong.length} of ${told.turns.length} touches and the beginning are as on the page`)
await page.$eval('input', one => one.scrollIntoView({ block: 'center' })); await page.click('input'); await page.keyboard.type('bread')
console.log('typed:', await page.$eval('input', one => one.value))
const secret = 'input[type="password"]'
if (await page.$(secret)) { await page.$eval(secret, one => one.scrollIntoView({ block: 'center' })); await page.click(secret); await page.keyboard.type('rye-44'); console.log('a password:', await page.$eval(secret, one => `${one.getAttribute('aria-label')} ${one.value.length} letters`)); await page.screenshot({ path: `${out}/secret.png` }) } else console.log('a password: NONE')
const inside = () => page.evaluate(() => document.body.innerText.includes('열어야 보이는 글이에요')), before = await inside()
const more = await page.evaluateHandle(() => [...document.querySelectorAll('#root *')].filter(one => one.textContent === '더 보기').at(0))
await more.evaluate(one => one.scrollIntoView({ block: 'center' })); await more.click(); await settled()
console.log('open before:', before, 'and after a touch:', await inside())
await page.screenshot({ path: `${out}/ends.png` })
console.log([...new Set(said)].join(' | ').slice(0, 900))
await browser.close()
