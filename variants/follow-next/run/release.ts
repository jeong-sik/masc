// One invented design as somebody gets it: made by the program that the add-on runs, and unpacked by the tar of the system.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { decided } from '../test/decided.ts'
import { start } from '../test/program.ts'

const FOUNDATION = `foundation bread "A bakery that takes its time"
screen = 390px..1440px
colour
  paper = #faf3e6
  ink = #2b1a10
  crust = #b06c34
type
  text.face = "Noto Sans KR", sans-serif
space
  gap = 24px..32px`
const BUTTON = `<style>
.order { display: flex; justify-content: center; padding: 14px 20px; border-radius: 12px; background: var(--crust); color: #fff; font: 700 17px/24px var(--text-face, "Noto Sans KR"), sans-serif; text-decoration: none }
</style><a class="order" href="#order">{label}</a>`
const SHEET = `<style>
body { margin: 0; background: var(--paper); color: var(--ink); font: 400 17px/27px "Noto Sans KR", sans-serif }
main { display: flex; flex-direction: column; gap: 20px; padding: 28px 20px 40px }
h1 { margin: 0; padding-right: 80px; background: url(asset:loaf.webp) right center / 72px 40px no-repeat; font-size: 34px; line-height: 42px; font-weight: 700 }
p { margin: 0 }
img { width: 100%; height: 190px; object-fit: cover; border-radius: 16px }
.when { display: flex; align-items: center; gap: 10px }
.when svg { width: 28px; height: 28px; flex: none }
label { display: flex; flex-direction: column; gap: 8px; font-weight: 700 }
input { box-sizing: border-box; width: 100%; padding: 13px 14px; border: 1px solid #b9a48c; border-radius: 10px; background: #fff; color: var(--ink); font: 400 17px/24px "Noto Sans KR", sans-serif }
</style>
<main>
  <h1>느린빵</h1>
  <img src="asset:loaf.webp" alt="막 구운 호밀빵">
  <p class="when"><svg viewBox="0 0 24 24" fill="none" stroke="#b06c34" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg><span>호밀빵은 오전 11시에 나와요</span></p>
  <order-button label="호밀빵 주문"></order-button>
  <order-button label="식빵도 함께 주문"></order-button>
  <label>받을 분 이름<input type="text" placeholder="예: 새벽"></label>
</main>`
const out = '/tmp/released', name = 'slow-bread'
test('releases', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  const draft = {
    lang: 'ko', foundation: await told({ ask: 'read', text: FOUNDATION }), order: [...decided(FOUNDATION).values.keys()], sheet: await kept.put(SHEET),
    parts: [{ name: 'order-button', text: await kept.put(BUTTON) }], pictures: [{ name: 'loaf.webp', type: 'image/webp', bytes: await kept.put(readFileSync('run/loaf.webp')) }],
  }
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
  const { tar, bytes, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name, story: [] })
  console.log(`${files.length} files, ${(bytes / 1e6).toFixed(1)} MB`)
  for (const one of lost) console.log('lost', JSON.stringify(one))
  writeFileSync(join(out, `${name}.tar`), (await drawn.get(tar))!)
  writeFileSync(join(out, 'was.390.webp'), (await drawn.get(frames[0]!.picture))!)
  execFileSync('tar', ['-xf', join(out, `${name}.tar`), '-C', out])
})
