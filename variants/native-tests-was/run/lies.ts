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
// The block whose last line came out lower, as it is read, as its tree has it, and as it is laid out again.
const find = (box: any, named: (box: any) => boolean): any => named(box) ? box : box.kids.filter((k: any) => !isWords(k)).map((k: any) => find(k, named)).find(Boolean)
const short = (box: any): any => isWords(box) ? { words: (box as any).text, rows: (box as any).rows, tall: (box as any).tall, at: (box as any).at } : { tag: box.tag, mark: box.mark ?? box.attributes?.[AT], at: box.at, font: box.style['font-family'], size: box.style['font-size'], lead: box.style['line-height'], margin: [box.style['margin-top'], box.style['margin-bottom']].join(' '), padding: [box.style['padding-top'], box.style['padding-bottom']].join(' '), align: box.style['align-items'], display: box.style['display'], kids: box.kids.map(short) }
const nodeIn = (node: any, mark: string): any => node.mark === mark ? node : [...(node.kids ?? []), ...(node.cells ?? []).map((c: any) => c.node)].map((k: any) => nodeIn(k, mark)).find(Boolean)
const brief = (node: any): any => ({ is: node.is, mark: node.mark, at: node.at, apart: node.apart, pad: node.pad, across: node.across, runs: node.runs?.map((r: any) => [r.text, r.type.size, r.type.lead, r.type.families]), kids: node.kids?.map(brief) })
console.log('\nREAD', JSON.stringify(short(find(await hand.layout(job(PAGE), frameOf('390')), b => b.mark === 'e35')), null, 1))
console.log('\nTREE', JSON.stringify(brief(nodeIn(screen.body, 'e35')), null, 1))
console.log('\nAGAIN', JSON.stringify(short(find(await hand.layout(job(laidAgain(screen, false)), frameOf('390')), b => b.attributes[AT] === 'e35')), null, 1))
await eyes.close()
