// node run/dead.ts OUT: pages that bring a rule of their own for a family, with an address that nobody answers, as saved pages do.
// The engine takes such a rule out. A line that begins with FAILED is a page that is another picture with the rule than without.
// The lines below each family tell what the browser itself does with a page that has that rule beside the one with the font.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { type CustomFontAsset, openFonts } from '../src/fonts.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Made, openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { visit } from '../test/visit.ts'

const out = join(process.argv[2]!, 'dead'), browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })
let failed = 0
const say = (isWrong: boolean, line: string) => { if (isWrong) failed++; console.log(`${isWrong ? 'FAILED ' : ''}${line}`) }

const page = (family: string) => `<title>x</title><style>body{margin:24px;font:26px/1.6 "${family}",serif}p{margin:0}</style><p>Paper Boats 0123456789 종이배</p><p style="font-weight:700">Paper Boats 0123456789 종이배</p>`
const rule = (family: string, weight: string, src: string) => `<style>@font-face{font-family:"${family}";font-weight:${weight};src:${src}}</style>`
const make = (html: string, given: readonly CustomFontAsset[] = []): Promise<Made> => hand.make({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [frameOf('900')], fonts: given })
const picture = ({ shown }: Made) => shown[0]!.picture
/** The page that leaves, opened as a file. */
async function opened(html: string): Promise<Buffer> {
  await writeFile('/tmp/opened.html', html)
  const one = await visit(browser, '/tmp/opened.html', '900'), { data } = await one.call('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: 900, height: 160, scale: 1 } })
  await one.close()
  return Buffer.from(String(data), 'base64')
}

for (const family of ['Pretendard', 'Inter', 'JetBrains Mono', 'Noto Sans KR', 'Dongle']) {
  for (const { family: missing, why } of await fetcher.bring(wantedBy([page(family)], new Map()))) say(true, `${missing} did not come: ${why}`)
  const alone = await make(page(family)), used = alone.fonts.find(f => f.asked === family)?.used ?? [], file = await opened(alone.page)
  say(!used.some(name => name.startsWith(family)), `${family} without a rule of the page: drawn by ${used.join(', ')}`)
  await writeFile(join(out, `${family.replaceAll(' ', '-')}.webp`), picture(alone))
  for (const weight of ['400', '700', '45 930']) {
    const one = await make(rule(family, weight, 'local("There"), url(https://there.example/a.woff2) format("woff2")') + page(family)), isSame = picture(one).equals(picture(alone))
    say(!isSame || !one.refused.includes('https://there.example/a.woff2'), `  ${weight}: ${isSame ? 'the same picture' : `ANOTHER PICTURE, drawn by ${one.fonts.map(f => `${f.asked}: ${f.used?.join(', ')}`).join('; ')}`}; told: ${JSON.stringify(one.refused)}`)
    if (!isSame) await writeFile(join(out, `${family.replaceAll(' ', '-')}.${weight.replace(' ', '-')}.webp`), picture(one))
    const beside = await opened(alone.page.replace('</head>', `${rule(family, weight, 'url("data:,")')}</head>`))
    console.log(`    a browser that has both rules draws ${beside.equals(file) ? 'the same' : 'ANOTHER PICTURE'}`)
    if (!beside.equals(file)) await writeFile(join(out, `${family.replaceAll(' ', '-')}.${weight.replace(' ', '-')}.both-rules.png`), beside)
  }
}

console.log('== the same with the whole font given along, which is drawn as large as it is')
const MONO = 'JetBrains Mono', [kept] = (JSON.parse(await readFile('/tmp/fonts/fonts.json', 'utf8')) as Record<string, readonly { readonly file: string }[]>)[MONO] ?? []
const given = [{ family: MONO, type: 'font/ttf', data: await readFile(join('/tmp/fonts', kept!.file)) }] as const, own = await make(page(MONO), given)
await writeFile(join(out, 'given.webp'), picture(own))
say(/size-adjust/.test(own.page), `without a rule of the page: ${own.fonts.map(f => `${f.asked} drawn by ${f.used?.join(', ')}`).join('; ')}`)
for (const weight of ['400', '45 930']) say(!picture(await make(rule(MONO, weight, 'url(/assets/mono.woff2)') + page(MONO), given)).equals(picture(own)), `  ${weight}: held against the page without a rule`)

await browser.close()
console.log(failed ? `${failed} FAILED` : 'no rule without its font took the place of one that has it')
process.exitCode = failed ? 1 : 0
