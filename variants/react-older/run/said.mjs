// Opens a page as somebody who develops it does. Prints what React and the browser say of it, and keeps the elements that React made.
import { createRequire } from 'node:module'
import { writeFileSync } from 'node:fs'
const { chromium } = createRequire('/tmp/pw/')('playwright-core')
const [address, name] = process.argv.slice(2), browser = await chromium.launch({ channel: 'chrome' }), page = await browser.newPage({ viewport: { width: 390, height: 844 } })
const said = new Map()
page.on('console', one => { if (['error', 'warning'].includes(one.type())) { const words = `${one.type()} ${one.text().replace(/\s+/g, ' ').replace(/ at \S+ \(http.*/, '').slice(0, 330)}`; said.set(words, (said.get(words) ?? 0) + 1) } })
page.on('pageerror', problem => console.log('thrown', String(problem).slice(0, 380)))
await page.goto(address); await page.waitForTimeout(5000)
for (const [words, times] of said) console.log(`${times}x ${words}`)
writeFileSync(`${name}.html`, (await page.evaluate(() => document.querySelector('#root').innerHTML)).replaceAll('><', '>\n<'))
console.log('inert:', JSON.stringify(await page.evaluate(() => [...document.querySelectorAll('section[aria-hidden]')].map(one => one.inert))), 'elements:', await page.evaluate(() => document.querySelectorAll('#root *').length))
await page.screenshot({ path: `${name}.png`, fullPage: true }); await browser.close(); console.log('ended')
