// How far everything of the page of the test lies from where its tree lays it, to the hundredth of a px.
import { readFileSync, writeFileSync } from 'node:fs'
const source = readFileSync('test/native.test.ts', 'utf8'), from = source.indexOf('const PAGE = `') + 'const PAGE = '.length, page = source.slice(from, source.indexOf('</footer>`', from) + '</footer>`'.length)
writeFileSync('run/page.ts', `export const PAGE = ${page}\n`)
const { PAGE } = await import('./page.ts'), { startBrowser } = await import('../src/eyes/browser.ts'), { findBrowser } = await import('../src/find-browser.ts'), { openHand } = await import('../src/studio.ts'), { frameOf } = await import('../src/serve/draft.ts')
const { screenOf } = await import('../src/native/tree.ts'), { AT, laidAgain } = await import('../test/native/relaid.ts'), { isWords } = await import('../src/native/words.ts'), { noFonts } = await import('../test/program.ts')
const eyes = await startBrowser((await findBrowser(undefined))!), hand = openHand(eyes, noFonts), job = (html: string) => ({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] })
const all = (box: any, named: (box: any) => string | undefined, to = new Map<string, any>()): Map<string, any> => { const name = named(box); if (name && box.at) to.set(name, { ...box.at, tag: box.tag, words: box.kids.filter(isWords).map((w: any) => `${w.text}|${w.rows}|${w.tall}|${JSON.stringify(w.at)}`).join(' ') }); for (const kid of box.kids) if (!isWords(kid)) all(kid, named, to); return to }
const { screen } = screenOf(await hand.layout(job(PAGE), frameOf('390')), { frame: frameOf('390'), pictureAt: () => undefined })
for (const width of ['360', '390', '430']) {
  const was = all(await hand.layout(job(PAGE), frameOf(width)), b => b.mark), is = all(await hand.layout(job(laidAgain(screen, false)), frameOf(width)), b => b.attributes[AT])
  for (const [mark, at] of is) { const page = was.get(mark); if (!page) continue; const by = ['x', 'y', 'w', 'h'].map(side => Math.round((at[side] - page[side]) * 100) / 100); if (by.some(n => Math.abs(n) > 0.05)) console.log(width, mark, page.tag, 'x y w h', page.x, page.y, page.w, page.h, 'away by', by.join(' '), page.words.slice(0, 150), '->', at.words.slice(0, 150)) }
}
await eyes.close()
