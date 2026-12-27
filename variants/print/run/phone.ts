// Whether the picture of a frame is drawn with the pointer that its page was measured with:
// a finger on a phone, a mouse on all others.   node run/phone.ts
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { readFrame } from '../src/frames.ts'

const SHEET = '<style>body{margin:0}button{display:block;width:200px;height:32px;padding:0;border:0;background:#00f}@media (pointer:coarse){button{height:48px;background:#f00}}</style><button aria-label="OK"></button>'
const { drawn } = compose({ html: SHEET, lang: 'en', css: '', parts: [], assets: new Map() })
const eyes = await startBrowser((await findBrowser(undefined))!)
console.log(eyes.product)
try {
  for (const name of ['390', '1440', '390 dark', '390x844']) {
    const page = await draw(eyes, drawn)
    await page.see(readFrame(name)!)
    const button = await page.run(() => { const b = document.querySelector('button')!; return { colour: getComputedStyle(b).backgroundColor, high: b.getBoundingClientRect().height } })
    const { data, width, channels } = await page.pixels()
    const at = (x: number, y: number) => [...data.subarray((y * width + x) * channels, (y * width + x) * channels + 3)].join(',')
    console.log(`${name}: measured ${button.high} px, ${button.colour}; in its picture ${at(10, 16)} at 16 px and ${at(10, 40)} at 40 px`)
    await page.close()
  }
} finally { await eyes.close() }
