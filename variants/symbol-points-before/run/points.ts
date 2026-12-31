// Three drawings with a symbol, as a browser shows them and as an app is given them: the colour of a few points in both.
import { startBrowser } from '../src/eyes/browser.ts'
import type { LayoutBox } from '../src/eyes/layout.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'

const BARE = '<style>body { margin: 0; color: #2b1a10 } svg { display: block }</style>', frame = readFrame('390')!
const svg = (inner: string) => `<svg viewBox="0 0 60 60" width="120" height="120">${inner}</svg>`
const CASES: readonly (readonly [string, string, readonly (readonly [string, number, number])[]])[] = [
  ['a symbol that says its own lines', svg('<symbol id="lined" viewBox="0 0 8 8" fill="none" stroke="currentColor"><path d="M1 1H7V7H1z"/></symbol><use href="#lined" width="40" height="40" color="#b06c34"/>'), [['the line', 10, 40], ['inside', 40, 40]]],
  ['a rule by the name of a symbol', `<style>#icon use { color: #5c7a3d }</style>${svg('<defs><path id="dot" fill="currentColor" d="M0 0H8V8H0z"/></defs><symbol id="icon" viewBox="0 0 8 8"><use href="#dot"/></symbol><use href="#icon" width="40" height="40" color="#b06c34"/>')}`, [['the dot', 40, 40]]],
  ['a symbol that is turned', svg('<symbol id="turned" viewBox="0 0 8 8" transform="translate(4 0)"><path fill="#8a3b12" d="M0 0H2V8H0z"/></symbol><use href="#turned" width="40" height="40"/>'), [['unmoved', 10, 40], ['moved by 4', 18, 40], ['moved by 20', 50, 40]]],
  ['a drawing in it that is turned', svg('<svg id="inner" viewBox="0 0 8 8" width="0" height="0" transform="translate(4 0)"><path fill="#8a3b12" d="M0 0H2V8H0z"/></svg><use href="#inner" width="40" height="40"/>'), [['unmoved', 10, 40], ['moved by 4', 18, 40], ['moved by 20', 50, 40]]],
  ['a symbol that a style moves', `<style>#swung { transform: translateX(4px) }</style>${svg('<symbol id="swung" viewBox="0 0 8 8"><path fill="#8a3b12" d="M0 0H2V8H0z"/></symbol><use href="#swung" width="40" height="40"/>')}`, [['unmoved', 10, 40], ['moved by 4', 25, 40], ['moved by 20', 50, 40]]],
  ['a drawing in it that a style moves', `<style>#swung { translate: 4px }</style>${svg('<svg id="swung" viewBox="0 0 8 8" width="0" height="0"><path fill="#8a3b12" d="M0 0H2V8H0z"/></svg><use href="#swung" width="40" height="40"/>')}`, [['unmoved', 10, 40], ['moved by 4', 25, 40], ['moved by 20', 50, 40]]],
  ['a drawing elsewhere, moved by a style', `<style>.icon { transform: translateX(4px) }</style><svg id="alone" class="icon" viewBox="0 0 8 8" width="0" height="0" style="position: absolute"><path fill="#8a3b12" d="M0 0H2V8H0z"/></svg>${svg('<use href="#alone" width="40" height="40"/>')}`, [['unmoved', 10, 40], ['moved by 4', 25, 40], ['moved by 20', 50, 40]]],
  ['a symbol that a style turns', `<style>#swung { rotate: 30deg }</style>${svg('<symbol id="swung" viewBox="2 2 8 8"><path fill="#8a3b12" d="M4 4H9V6H4z"/></symbol><use href="#swung" x="20" y="6" width="30" height="20"/>')}`, [['one', 60, 30], ['two', 70, 40], ['three', 64, 36], ['four', 76, 46]]],
  ['a symbol turned about its middle', `<style>#swung { transform: rotate(90deg); transform-box: fill-box; transform-origin: center }</style>${svg('<symbol id="swung" viewBox="0 0 8 8"><path fill="#8a3b12" d="M0 3H8V5H0z"/></symbol><use href="#swung" width="40" height="40"/>')}`, [['across', 8, 40], ['along', 40, 8], ['middle', 40, 40]]],
  ['a symbol that is hidden', svg('<symbol id="away" viewBox="0 0 8 8" style="display: none"><path fill="#8a3b12" d="M0 0H2V8H0z"/></symbol><use href="#away" width="40" height="40"/>'), [['the stripe', 10, 40]]],
  ['a drawing in it that is hidden', svg('<svg id="away" viewBox="0 0 8 8" style="display: none"><path fill="#8a3b12" d="M0 0H2V8H0z"/></svg><use href="#away" width="40" height="40"/>'), [['the stripe', 10, 40]]],
  ['a symbol that is half seen', svg('<symbol id="half" viewBox="0 0 8 8" opacity=".5"><path fill="#8a3b12" d="M0 0H2V8H0z"/></symbol><use href="#half" width="40" height="40"/>'), [['the stripe', 10, 40]]],
  ['a group that draws itself', svg('<symbol id="nest" viewBox="0 0 8 8"><g id="egg"><path fill="#8a3b12" d="M0 0H2V2H0z"/><use href="#egg" x="4"/></g></symbol><use href="#nest" width="40" height="40"/>'), [['the egg', 10, 10], ['beside it', 50, 10]]],
]
const eyes = await startBrowser((await findBrowser(undefined))!), hand = openHand(eyes, openFonts('/tmp/design-fonts'))
const drawn = (box: LayoutBox): readonly string[] => [...(box.drawing === undefined ? [] : [box.drawing]), ...box.kids.flatMap(kid => (isWords(kid) ? [] : drawn(kid)))]
for (const [name, page, points] of CASES) {
  const app = drawn(await hand.layout({ html: `${BARE}${page}`, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] } as never, frame)).at(-1) ?? ''
  const [there, here] = await Promise.all([page, app].map(async html => { const one = await draw(eyes, `<!doctype html>${BARE}${html}`); await one.wants(frame); return one.pixels({ x: 0, y: 0, width: 120, height: 120 }) }))
  /** Two ways to mix a colour differ by one at times. */
  const near = (a: string, b: string) => [1, 3, 5].every(i => Math.abs(parseInt(a.slice(i, i + 2), 16) - parseInt(b.slice(i, i + 2), 16)) <= 1)
  const at = ({ data, channels, width }: typeof there & {}, x: number, y: number) => `#${Buffer.from(data.subarray((y * width + x) * channels, (y * width + x) * channels + 3)).toString('hex')}`
  const apart = [...there!.data].filter((v, i) => Math.abs(v - here!.data[i]!) > 8).length / there!.channels
  console.log(`${name.padEnd(38)} the picture: ${Math.ceil(apart)} of ${there!.width * there!.height} dots apart`)
  for (const [what, x, y] of points) { const a = at(there!, x, y), b = at(here!, x, y); console.log(`${name.padEnd(38)} ${what.padEnd(11)} page ${a}  app ${b}  ${near(a, b) ? 'same' : 'OTHER'}`) }
}
await eyes.close()
