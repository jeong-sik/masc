// A picture with `captureBeyondViewport` and one without, of the same page in the same state: the same points or not,
// how long each takes, and with which pointer a phone is drawn.   node run/ways.ts
import { readdir, readFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw, type Drawing, emulate, type Region, TALLEST } from '../src/eyes/look.ts'
import { readPng } from '../src/eyes/png.ts'
import { FAR, holdLeft, letGo } from '../src/eyes/side.ts'
import { findBrowser } from '../src/find-browser.ts'
import { readFrame } from '../src/frames.ts'

const words = '밤새 부푼 반죽을 새벽 네 시에 굽습니다. We bake at four in the morning. ', paragraphs = (n: number) => Array.from({ length: n }, (_, i) => `<p>${i + 1}. ${words.repeat(3)}</p>`).join('')
const AWKWARD: Readonly<Record<string, string>> = {
  'a pointer': '<style>body{margin:0}button{display:block;width:200px;height:32px;border:0;background:#00f}@media (pointer:coarse) and (hover:none){button{height:48px;background:#f00}}</style><button aria-label="Order"></button>',
  'a pointer, and all moves': `<style>button,p{transition:all 1s}button{display:block;width:200px;height:32px;border:0;background:#00f}@media (pointer:coarse){button{height:48px;background:#f00}p{font-size:20px}}</style><button aria-label="Order"></button>${paragraphs(4)}`,
  'held to the window': `<style>header{position:fixed;inset:0 0 auto;padding:12px;background:#fffc;backdrop-filter:blur(6px)}h2{position:sticky;top:0;background:#fed}section{min-height:100vh}body{background:linear-gradient(#cde,#fff) fixed}</style><header>느린빵</header>${[1, 2, 3, 4].map(n => `<section><h2>${n}</h2>${paragraphs(2)}</section>`).join('')}`,
  'from the right': `<style>html{direction:rtl}img,div{width:520px;height:80px;background:#a53}</style><h1>خبز بطيء</h1><div></div>${paragraphs(6)}`,
  'upright': `<style>body{writing-mode:vertical-rl;height:700px}</style><h1>느린빵</h1>${paragraphs(6)}`,
  'as long as can be': `<style>main{height:15600px;background:repeating-linear-gradient(#fff 0 40px,#eef 40px 80px)}footer{background:#234;color:#fff;padding:20px}</style><main>${paragraphs(50)}</main><footer>끝</footer>`,
  'wider than its screen': `<style>div{width:620px;background:#fc9}</style><div>${paragraphs(3)}</div>${paragraphs(3)}`,
  'grounds': `<style>html{background:#eef url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='20'%3E%3Ccircle cx='10' cy='10' r='3' fill='%23c96'/%3E%3C/svg%3E")}body{margin:20px;background:radial-gradient(#fff,#fff0)}</style>${paragraphs(8)}`,
  'layers': `<style>h1{will-change:transform;rotate:-2deg}.a{opacity:.7;transform:translateZ(0)}.b{mix-blend-mode:multiply;background:#fd8}.c{overflow:auto;height:120px;border:1px solid}</style><h1>느린빵</h1><div class="a">${paragraphs(2)}</div><div class="b">${paragraphs(1)}</div><div class="c">${paragraphs(5)}</div>`,
  'for ever': `<style>b{display:inline-block;animation:up 2s infinite alternate}@keyframes up{to{translate:0 20px;color:#a53}}</style><h1><b>느린빵</b></h1>${paragraphs(3)}`,
  'a window one px wide': `<style>div{transition:all 1s;height:200px;background:#39c}@media (max-width:100px){div{height:20px;background:#c39}}</style><div></div>${paragraphs(3)}`,
}
const PLANTED = new URL('../scripts/planted/', import.meta.url)
const pages = [...Object.entries(AWKWARD), ...await Promise.all((await readdir(PLANTED)).filter(n => n.endsWith('.html')).map(async n => [n, await readFile(new URL(n, PLANTED), 'utf8')] as const))]

const shoot = async (page: Drawing, beyond: boolean, clip: Region, scale: number) => {
  const left = await page.run(holdLeft, FAR), begun = performance.now()
  const { data } = await page.call('Page.captureScreenshot', { format: 'png', optimizeForSpeed: true, captureBeyondViewport: beyond, clip: { ...clip, x: clip.x + left, scale } })
  const ms = performance.now() - begun
  if (left) await page.run(letGo)
  return { ...readPng(Buffer.from(String(data), 'base64')), ms }
}
type Shot = Awaited<ReturnType<typeof shoot>>
/** How many points are other ones, and by how many steps of 256 at most. */
const apart = (a: Shot, b: Shot): string => {
  if (a.width !== b.width || a.height !== b.height || a.channels !== b.channels) return `${a.width}x${a.height} and ${b.width}x${b.height}`
  let points = 0, most = 0
  for (let i = 0; i < a.data.length; i += a.channels) { let by = 0; for (let c = 0; c < a.channels; c++) by = Math.max(by, Math.abs(a.data[i + c]! - b.data[i + c]!)); if (by) { points++; most = Math.max(most, by) } }
  return points ? `${points} points by up to ${most}` : 'the same'
}

const eyes = await startBrowser((await findBrowser(undefined))!), took = new Map<string, number[]>(), notTheSame: string[] = []
console.log(eyes.product)
const keep = (what: string, ms: number) => { took.set(what, [...took.get(what) ?? [], ms]) }
for (const [name, html] of pages) {
  for (const frame of ['390', '390 dark', '1440'].map(f => readFrame(f)!)) {
    const page = await draw(eyes, compose({ html, lang: 'ko', css: '', parts: [], assets: new Map() }).drawn), what = `${name} at ${frame.width}${frame.dark ? ' dark' : ''}`
    try {
      const { whole } = await page.see(frame), long = whole.height > 9000
      const again = async () => { await emulate({ call: page.call }, frame); await page.settle() }
      for (const [scale, clip] of [[1, whole], [long ? 1 : 2, { ...whole, height: Math.min(whole.height, TALLEST / 2) }], [4, { x: 10, y: 10, width: 60, height: 40 }]] as const) {
        const first = await shoot(page, false, clip, scale), old = await shoot(page, true, clip, scale)
        await again()
        const second = await shoot(page, false, clip, scale), oldAgain = await shoot(page, true, clip, scale)
        await again()
        keep(`${frame.width} without`, first.ms); keep(`${frame.width} without`, second.ms); keep(`${frame.width} beyond`, old.ms); keep(`${frame.width} beyond`, oldAgain.ms)
        const said = [['new and old', apart(first, old)], ['new and new', apart(first, second)], ['old and old', apart(old, oldAgain)]].filter(([, s]) => s !== 'the same').map(([k, s]) => `${k}: ${s}`)
        if (said.length) notTheSame.push(`${what} x${scale}: ${said.join('; ')}`)
      }
      if (name.startsWith('a pointer')) {
        const at = ({ data, width, channels }: Shot, y: number) => [...data.subarray((y * width + 30) * channels, (y * width + 30) * channels + 3)].join(',')
        const read = () => page.run(() => { const b = document.querySelector('button')!, { top } = b.getBoundingClientRect(); return { top: Math.round(top), high: b.getBoundingClientRect().height, colour: getComputedStyle(b).backgroundColor } })
        await again()
        const { top, high, colour } = await read(), now = await shoot(page, false, whole, 1), after = await read(), was = await shoot(page, true, whole, 1), afterOld = await read()
        console.log(`${what}: measured ${high} px and ${colour}; drawn ${at(now, top + 16)} at 16 px and ${at(now, top + 40)} at 40 px, and after that it is ${after.high} px; as before drawn ${at(was, top + 16)} and ${at(was, top + 40)}, and after that it is ${afterOld.high} px`)
      }
    } catch (problem) { console.log(`${what}: ${String(problem)}`) } finally { await page.close().catch(() => undefined) }
  }
}
console.log(`== of ${pages.length} pages at 3 frames and 3 sizes, not the same`)
console.log(notTheSame.join('\n') || 'none')
console.log('== ms for a picture, middle and slowest')
for (const [what, all] of took) { const sorted = all.toSorted((a, b) => a - b); console.log(`${what}: ${Math.round(sorted[sorted.length >> 1]!)} and ${Math.round(sorted.at(-1)!)} of ${sorted.length}`) }
await eyes.close()
