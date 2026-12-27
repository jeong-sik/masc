// What React draws of parts, held against their drawing, in the browser of the engine: the words as they are seen, and the place of every element.
// The pairs in react.json were made where React is: random parts, one in another, under random styles.
import { readFile } from 'node:fs/promises'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'

const pairs = JSON.parse(await readFile(new URL('react.json', import.meta.url), 'utf8')), eyes = await startBrowser(await findBrowser(undefined)), page = await eyes.open()
const seen = (drawing, styles, made) => {
  const look = () => ({ words: document.body.innerText, places: [...document.body.querySelectorAll('*')].map(e => { const { x, y, width, height } = e.getBoundingClientRect(); return [e.localName, x, y, width, height] }) })
  document.open(); document.write(drawing); document.close()
  const drawn = look(), put = one => {
    if (typeof one === 'string') return document.createTextNode(one)
    const [tag, attributes, ...inside] = one, e = document.createElement(tag)
    for (const [name, value] of Object.entries(attributes)) e.setAttribute(name, value)
    e.append(...inside.map(put))
    return e
  }
  document.head.innerHTML = `<style>${styles}</style>`
  document.body.replaceChildren(...made.map(put))
  return { drawn, react: look(), mode: document.compatMode }
}
// A text in two pieces is as wide as both, each of them rounded to a 64th of a pixel.
const NEAR = 1 / 16, alike = (a, b) => a.words === b.words && a.places.length === b.places.length && a.places.every((one, i) => one.every((n, k) => (k ? Math.abs(n - b.places[i][k]) < NEAR : n === b.places[i][k])))
let same = 0, words = 0
const wrong = [], modes = new Set()
try {
  await page.call('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: false })
  for (const { page: drawing, styles, made } of pairs) {
    const { drawn, react, mode } = await page.run(seen, drawing, styles, made)
    modes.add(mode); words += drawn.words.length
    if (alike(drawn, react)) same++
    else wrong.push({ styles, body: drawing.slice(drawing.indexOf('<body>'), drawing.lastIndexOf('</body>')), made: JSON.stringify(made), drawn, react })
  }
} finally { await eyes.close() }
console.log(`${same} of ${pairs.length} the same, with ${words} letters on them, in ${[...modes]}`)
for (const w of wrong.sort((a, b) => a.body.length - b.body.length).slice(0, 4)) console.log(JSON.stringify(w, null, 1))
