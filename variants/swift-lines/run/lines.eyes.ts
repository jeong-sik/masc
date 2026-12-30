// What Chromium makes of a few lines, for a Swift program to hold itself against.
import { readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { cutFont } from '../src/cut.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'

const [folder, out] = process.argv.slice(2) as [string, string]
const kept = JSON.parse(await readFile(join(folder, 'fonts.json'), 'utf8')) as Record<string, { weight: string; italic: boolean; file: string }[]>
const faces = Object.entries(kept).flatMap(([family, files]) => files.filter(f => !f.italic).map(f => ({ family, ...f })))
const WANTED: readonly (readonly [string, number])[] = [['Do Hyeon', 400], ['Gothic A1', 700], ['Gothic A1', 500], ['Gowun Batang', 400], ['Noto Serif KR', 600], ['IBM Plex Sans KR', 400], ['Archivo', 500], ['Archivo', 800], ['Red Hat Mono', 400]]
const SIZES = [16, 21, 47], LEADS = [1, 1.12, 1.4, 1.75]
const TALE = '점심 먹은 뒤에 한 알씩 드세요. 물을 많이 마시고, 저녁 약은 저녁 봉지에 들어 있습니다. Take one after lunch.'
const cases = WANTED.flatMap(([family, weight]) => {
  const file = faces.find(f => f.family === family && f.weight.split(' ').map(Number).some((w, i, all) => (all.length > 1 ? weight >= all[0]! && weight <= all[1]! : w === weight)))
  return file ? SIZES.flatMap(size => LEADS.map(lead => ({ family, weight, varies: file.weight.includes(' '), file: file.file, size, lead: Math.round(size * lead * 100) / 100 }))) : (console.log(`no ${family} ${weight}`), [])
})
const used = new Set(cases.map(c => c.file)), LETTERS = new Set([...TALE, ...'Hg한글가나다라 Hamburg 1234x'])
const fonts = await Promise.all([...new Map(faces.filter(f => used.has(f.file)).map(f => [f.file, f])).values()].map(async f => {
  const cut = await cutFont(await readFile(join(folder, f.file)), LETTERS, f.weight.includes(' ') ? ['wght'] : [])
  return `@font-face{font-family:"${f.family}";font-weight:${f.weight};src:url(data:font/ttf;base64,${cut.toString('base64')})}`
}))
console.log(`${used.size} files, ${Math.round(fonts.join('').length / 1000)} KB`)
const html = `<!doctype html><html lang="ko"><meta charset="utf-8"><style>${fonts.join('\n')} *{margin:0;padding:0} .case{width:390px} i{display:inline-block;width:0;height:0} p{overflow-wrap:break-word} .keep{word-break:keep-all}</style><body>${cases.map(c => {
  const type = `font:${c.weight} ${c.size}px/${c.lead}px '${c.family}'`
  return `<div class="case" style="${type}"><div class="lines"><i></i>Hg한글<br><i></i>Hg한글<br><i></i>Hg한글</div><span class="wide">가나다라 Hamburg 1234</span><span class="apart" style="letter-spacing:.05em">가나다라 Hamburg 1234</span><div class="normal" style="line-height:normal">Hg한글</div><p class="keep" style="width:${c.size * 14}px">${TALE}</p><p class="any" style="width:${c.size * 14}px">${TALE}</p></div>`
}).join('')}`
const browser = await startBrowser((await findBrowser(undefined))!)
const page = await draw(browser, html)
await page.run(async () => { document.body.getBoundingClientRect(); await document.fonts.ready })
const read = await page.run(() => [...document.querySelectorAll('.case')].map(e => {
  const q = (s: string) => e.querySelector(s)!, box = (x: Element) => x.getBoundingClientRect(), lines = box(q('.lines'))
  const broken = (p: Element) => {
    const text = p.firstChild as Text, range = document.createRange(), out: string[] = []
    let top = -1e9
    for (let i = 0; i < text.length; i++) {
      range.setStart(text, i); range.setEnd(text, i + 1)
      const r = range.getClientRects()[0]
      if (r && r.width && r.top > top + 4) { out.push(''); top = r.top }
      out[out.length - 1] += text.data[i]
    }
    return out
  }
  const s = getComputedStyle(q('.lines')), cell = document.createElement('canvas').getContext('2d')!
  cell.font = `${s.fontWeight} ${s.fontSize} ${s.fontFamily}`
  const m = cell.measureText('x')
  return { height: lines.height, baselines: [...q('.lines').querySelectorAll('i')].map(i => box(i).bottom - lines.top), wide: box(q('.wide')).width, apart: box(q('.apart')).width, natural: box(q('.normal')).height, ascent: m.fontBoundingBoxAscent, descent: m.fontBoundingBoxDescent, keep: broken(q('.keep')), any: broken(q('.any')) }
}))
await browser.close()
await writeFile(out, JSON.stringify({ tale: TALE, cases: cases.map((c, i) => ({ ...c, ...read[i]! })) }, null, 1))
console.log(`${cases.length} cases`)
