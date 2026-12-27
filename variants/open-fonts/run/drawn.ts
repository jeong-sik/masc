// node run/drawn.ts OUT: brings every new family from its maker and draws with each of its names. A line that begins
// with FAILED is a family that did not come, that another font drew, or whose second name draws something else.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { families, namesOf } from '../src/faces.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Made, openHand, swapped } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const out = join(process.argv[2]!, 'drawn'), browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })
let failed = 0
const say = (isWrong: boolean, line: string) => { if (isWrong) failed++; console.log(`${isWrong ? 'FAILED ' : ''}${line}`) }

async function made(html: string): Promise<{ readonly made: Made; readonly fetched: number }> {
  const began = performance.now(), missing = await fetcher.bring(wantedBy([html], new Map())), fetched = performance.now() - began
  for (const { family, why } of missing) say(true, `${family} did not come: ${why}`)
  return { made: await hand.make({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [frameOf('900')] }), fetched }
}

const open = [...new Set([...families.values()].filter(f => f.open))], WORDS = '종이배는 물때를 보고 띄웁니다. Paper Boats 0123456789'
const page = (list: string, weights: readonly number[]) => `<title>x</title><style>body{margin:24px;font-family:${list};font-size:26px;line-height:1.6}p{margin:0}</style>${weights.map(w => `<p style="font-weight:${w}">${WORDS}</p>`).join('')}`
const picture = ({ shown }: Made) => shown[0]!.picture

console.log('== each by all of its names')
const plain = picture((await made(page('"Noto Sans KR",sans-serif', [100, 200, 300, 400, 500, 600, 700, 800, 900]))).made)
for (const family of open) {
  let first: Buffer | undefined
  for (const name of namesOf(family)) {
    const { made: one, fetched } = await made(page(`"${name}","Noto Sans KR",sans-serif`, [100, 200, 300, 400, 500, 600, 700, 800, 900])), font = one.fonts.find(f => f.asked === name), seen = picture(one)
    const wrong = [
      ...(!font?.carried || swapped(font) ? [`it was drawn by ${font?.used?.join(', ') ?? 'nothing'}`] : []), ...(one.unfetched.length ? [`not fetched: ${JSON.stringify(one.unfetched)}`] : []),
      ...(seen.equals(plain) ? ['the picture is that of Noto Sans KR'] : []), ...(first && !seen.equals(first) ? ['this name draws another picture than the first one'] : []),
    ]
    first ??= seen
    say(wrong.length > 0, `${name}: drawn by ${font?.used?.join(', ')}; ${Math.round(fetched)} ms to have it; lacks ${JSON.stringify(one.lacking.map(l => `${l.family} ${l.letters}`))}${wrong.length ? `; ${wrong.join('; ')}` : ''}`)
    await writeFile(join(out, `${name.replaceAll(' ', '-')}.webp`), seen)
  }
}

console.log('== all of them under each other, to see whether their letters are equally high')
const rows = [{ family: 'Noto Sans KR' }, ...open].map(({ family }) => `<p style="font-family:'${family}'">${family} 가나다 이는을 Hx 0123</p>`).join('')
await writeFile(join(out, 'all.webp'), picture((await made(`<title>x</title><style>body{margin:24px;font-size:40px;line-height:1.5}p{margin:0;border-bottom:1px solid #ccc}</style>${rows}`)).made))
console.log('== a syllable of D2Coding beside two Latin letters')
await writeFile(join(out, 'columns.webp'), picture((await made(`<title>x</title><pre style="font:32px/1.4 D2Coding">가나다라|1\nabcdefgh|2\n가b다dㅏa|3</pre>`)).made))

// Nothing of the engine was changed for these. They are looked at, and are no failure.
console.log('== pages that also bring the font in their own way, as pages of the web do')
for (const [what, name, head] of [
  ['the link that its maker gives', 'Pretendard Variable', '<link rel="stylesheet" href="https://cdn.jsdelivr.net/gh/orioncactus/pretendard@v1.3.9/dist/web/variable/pretendardvariable.min.css">'],
  ['a rule for one weight', 'Pretendard', '<style>@font-face{font-family:Pretendard;font-weight:400;src:url(https://there.example/p.woff2) format("woff2")}</style>'],
  ['a rule for all weights', 'Pretendard', '<style>@font-face{font-family:Pretendard;font-weight:45 930;src:url(https://there.example/p.woff2) format("woff2")}</style>'],
  ['a rule for a family of Google Fonts', 'Dongle', '<style>@font-face{font-family:Dongle;src:url(https://there.example/d.woff2) format("woff2")}</style>'],
] as const) {
  const { made: one } = await made(`${head}${page(`"${name}","Noto Sans KR",sans-serif`, [400])}`), font = one.fonts.find(f => f.asked === name)
  console.log(`${what}: ${name} was drawn by ${font?.used?.join(', ')}; told: ${JSON.stringify(one.refused)}`)
}

console.log('== a list that begins with the names of the system, as that of masc\'s dashboard')
const list = (await made(page('ui-sans-serif, -apple-system, BlinkMacSystemFont, "Pretendard Variable", "Pretendard", "Apple SD Gothic Neo", "Malgun Gothic", system-ui, sans-serif', [400, 700]))).made
console.log(list.fonts.map(f => `${f.asked} was drawn by ${f.used?.join(', ')}`).join('\n'))
await writeFile(join(out, 'after-the-system.webp'), picture(list))

await browser.close()
console.log(failed ? `${failed} FAILED` : 'every family was drawn by itself')
process.exitCode = failed ? 1 : 0
