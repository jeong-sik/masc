// How often a shape is written that stands in a symbol which draws itself once.
import { startBrowser } from '../src/eyes/browser.ts'
import type { LayoutBox } from '../src/eyes/layout.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'

const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/design-fonts'))
const drawn = (box: LayoutBox): readonly string[] => [...(box.drawing === undefined ? [] : [box.drawing]), ...box.kids.flatMap(kid => (isWords(kid) ? [] : drawn(kid)))]
const html = '<svg viewBox="0 0 9 9" width="9" height="9"><symbol id="knot"><path d="M0 0h1"/><use href="#knot" x="1"/></symbol><use href="#knot"/></svg>'
const began = performance.now(), drawings = drawn(await hand.layout({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }, readFrame('390')!))
console.log(`a symbol that draws itself once: its shape is written ${drawings.map(one => one.match(/<path/g)?.length ?? 0).join(', ')} times, ${Math.round(drawings.join('').length / 1024)} KB, ${Math.round(performance.now() - began)} ms`)
await browser.close()
