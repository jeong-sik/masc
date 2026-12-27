// node run/boxes.ts OUT bare|korean: which font draws Hangul where a list begins with the font of the machine and the page brings
// Noto Sans KR behind it, on a machine without a Korean font and on one that has some.
//
// Without one, a short text comes out as empty boxes and a longer one does not. The first time a page is laid out its fonts are not
// there yet. Chrome keeps how a text of up to 30 letters was set, by the first font that is there and the text, and where no font
// has the letters it keeps their boxes too, also when a font comes that has them: ng_shape_cache.h, up to version 159. Since
// chromium/chromium@c87698ceb427 of 11 November 2026 it keeps no boxes. With a Korean font on the machine nothing of the kind is kept.
// It ends with 1 when boxes are drawn on a machine that has a Korean font.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { browser, made, usedIn } from './made.ts'

const [, , to = '', machine = ''] = process.argv, out = join(to, 'boxes')
await mkdir(out, { recursive: true })
console.log(`${browser.product}, on a machine ${machine === 'bare' ? 'without' : 'with'} Korean fonts`)
const SHORT = '종이배는 물때를 보고', LONG = '종이배는 물때를 보고 띄운다. 바람이 자는 새벽에 띄우면 멀리 간다.'
for (const list of ['system-ui, "Noto Sans KR", sans-serif', '"Noto Sans KR", system-ui, sans-serif']) for (const [what, words] of [['short', SHORT], ['long', LONG]] as const) {
  const { missing, drawn } = await made([`text.face = ${list}`], `<p>${words}</p>`), used = usedIn(drawn), isWhole = used.some(name => /noto ?sans ?kr/i.test(name))
  console.log(`   ${list}, ${words.length} letters: ${used.join(', ')}${isWhole ? '' : ', so these are boxes'}${missing.map(({ family, why }) => `; ${family} did not come: ${why}`).join('')}`)
  if (!isWhole && machine !== 'bare') process.exitCode = 1
  await writeFile(join(out, `${machine}-${list.startsWith('system') ? 'machine-first' : 'page-first'}-${what}.webp`), drawn.shown[0]!.picture)
}
await browser.close()
