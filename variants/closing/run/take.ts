import { readFileSync, writeFileSync } from 'node:fs'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openHand } from '../src/studio.ts'
import { frameOf } from '../src/serve/draft.ts'
import { noFonts } from '../test/program.ts'
const source = readFileSync('test/native-touched.test.ts', 'utf8'), from = source.indexOf("test('what somebody does in something that closes"), half = source.slice(from)
const tick = (label: string) => `<label><input type="checkbox">${label}</label>`, long = '<p>빵</p>'.repeat(60)
const parts = [{ name: 'fold-box', html: '<details><summary>{title}</summary><slot></slot></details>' }]
const html = new Function('tick', 'long', `return ${/const html = (`[\s\S]*?`)\n/.exec(half)![1]!}`)(tick, long) as string
const eyes = await startBrowser((await findBrowser(undefined))!)
const layout = await openHand(eyes, noFonts).layout({ html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }, frameOf('390'))
writeFileSync(`${process.argv[2]}/layout.json`, JSON.stringify({ html, parts, layout }))
console.log(html.length, JSON.stringify(layout).length)
await eyes.close()
