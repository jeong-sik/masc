// A release as somebody gets it: made by the program that the add-on runs,
// unpacked by the tar of the system, and opened from a disk.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { promisify } from 'node:util'
import { startBrowser } from '../src/eyes/browser.ts'
import { QUALITY } from '../src/eyes/look.ts'
import type { Shown } from '../src/protocol.ts'
import { frameOf } from '../src/serve/draft.ts'
import { fineness } from '../src/studio.ts'
import { decided } from './decided.ts'
import { browser, drawing, start } from './program.ts'
import { visit } from './visit.ts'

const FOUNDATION = `foundation slow-bread "Bread that takes a night"
screen = 390px..1440px
colour
  paper = oklch(0.97 0.01 80) | dark: oklch(0.2 0.01 60)
  ink = oklch(0.25 0.03 60) | dark: oklch(0.93 0.01 80)
  ink.soft = mix(ink, paper, 40%) because a number stands back behind the day
  veil = alpha(ink, 20%)
type
  text.face = "Georgia", serif
  text.lead = 1.6
scale
  text.size = 16px..18px
  title.size = text.size * (2.4..3.6)
space
  gap = 20px..40px
  gap.tight = gap * 0.6
shape
  card.corner = 12px
  card.shadow = shadow(0, 2px, 8px, veil)`
const PARTS = [
  { name: 'day-card', html: `<style>.card { margin-top: var(--gap); padding: var(--gap-tight); border-radius: var(--card-corner); box-shadow: var(--card-shadow) } .card small { color: var(--ink-soft) }</style>
<article class="card"><h2>{day}요일</h2><small>{count=48}개</small><slot></slot><more-link to="{day}"><slot name="link" slot="words"></slot></more-link></article>` },
  { name: 'more-link', html: '<style>.more { padding-left: 24px; background: url(asset:loaf.svg) 0 / 20px no-repeat }</style><a class="more" href="#{to}" title="{note}"><slot name="words">예약하기</slot></a>' },
  // No page takes this one as an element, so sheet.html has its markup.
  { name: 'hour-row', html: '<style>:root { --row: 3em } .hour { height: var(--row); background: var(--veil) }</style><tr class="hour"><th>{day}</th><td><slot>쉽니다</slot></td><td><img src="asset:{picture=loaf.svg}" width="40" alt=""></td></tr>' },
]
// The styles of the sheet win over those of a part of the same weight, and only over those. What they say of elements
// beside each other, and right inside of another, means those of the parts as well.
const SHEET = `<style>* { margin: 0; padding: 0 } main { padding: var(--gap) } h1 { font-size: var(--title-size) } .card small { letter-spacing: 2px; color: var(--ink) }
.card + .card { border-top: 6px solid var(--ink-soft) } main > :nth-child(3) { outline: 2px solid var(--ink) } .card > :last-child { letter-spacing: 1px }</style>
<main><h1>느린빵</h1><img src="asset:loaf.svg" alt="">
<day-card day="목" count="60"><p>밤새 부푼 빵</p><b slot="link">남은 빵 보기</b></day-card>
<day-card day="금"><p>늦게 굽는 빵</p></day-card>
<table><tbody><hour-row day="목">10시~6시</hour-row><hour-row day="금" picture="roll.svg"/></tbody></table></main>`
// One of the two has a style of its own.
const SHOP = `<style>main { padding: var(--gap) } a[aria-current] { color: var(--ink-soft) } footer { counter-reset: page var(--page-number) } footer::after { content: counter(page) }</style>
<header><a href="home.html">느린빵</a> <a href="order.html">주문</a></header>
<main data-page="home"><h1>느린빵</h1><day-card day="목" count="60"><p>밤새 부푼 빵</p></day-card></main>
<main data-page="order"><style>h1 { font-size: var(--title-size) }</style><h1>몇 개 드릴까요</h1><img src="asset:loaf.svg" alt=""></main>
<footer>쪽 </footer>`
const PICTURES = Object.entries({ 'loaf.svg': '#c96', 'roll.svg': '#a53' }).map(([name, fill]) => ({ name, drawing: `<svg xmlns="http://www.w3.org/2000/svg" width="200" height="120"><ellipse cx="100" cy="60" rx="90" ry="50" fill="${fill}"/></svg>` }))

/** Draws a design, and unpacks its release into a folder. */
async function unpacked(t: TestContext, sheet: string, at: readonly string[]) {
  const { hello, told, kept, drawn } = await start(t), folder = await mkdtemp(join(tmpdir(), 'design-release-')), eyes = await startBrowser(browser!)
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  await hello()
  const draft = {
    lang: 'ko', foundation: await told({ ask: 'read', text: FOUNDATION }), order: [...decided(FOUNDATION).values.keys()], sheet: await kept.put(sheet),
    parts: await Promise.all(PARTS.map(async ({ name, html }) => ({ name, text: await kept.put(html) }))),
    pictures: await Promise.all(PICTURES.map(async ({ name, drawing }) => ({ name, type: 'image/svg+xml', bytes: await kept.put(drawing) }))),
  }
  const { pages, frames } = await told({ ask: 'draw', draft, frames: at, brief: '' })
  const { tar } = await told({ ask: 'carry', draft, pages, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name: 'slow-bread', version: '1.0.0', story: [] })
  const packed = join(folder, 'release.tar')
  await writeFile(packed, (await drawn.get(tar))!)
  await promisify(execFile)('tar', ['-xf', packed, '-C', folder])
  const open = (file: string, frame: string) => visit(eyes, join(folder, 'slow-bread', file), frame)
  /** A file looks as its drawing, to the last point. */
  const isDrawn = async (file: string, { frame, width, height, picture }: Shown) => {
    const opened = await open(file, frame), whole = { x: 0, y: 0, width, height }
    const { data } = await opened.call('Page.captureScreenshot', { format: 'webp', quality: QUALITY, captureBeyondViewport: true, clip: { ...whole, scale: fineness({ frame: frameOf(frame), whole }) } })
    await opened.close()
    assert.ok(Buffer.from(String(data), 'base64').equals((await drawn.get(picture))!), `${file} at ${frame} is not what was drawn`)
  }
  return { frames, open, isDrawn }
}

test('page.html and sheet.html open from a disk as the design was drawn', { ...drawing, timeout: 300_000 }, async t => {
  const { frames, isDrawn } = await unpacked(t, SHEET, ['390', '390 dark', '1440'])
  for (const one of frames) for (const file of ['page.html', 'sheet.html']) await isDrawn(file, one)
})

test('each of several pages opens from a disk as it was drawn, and a link there leads to the file of another', { ...drawing, timeout: 300_000 }, async t => {
  const { frames, open, isDrawn } = await unpacked(t, SHOP, ['390 dark', '1440'])
  for (const page of ['home', 'order']) for (const size of ['390 dark', '1440']) await isDrawn(`${page}.html`, frames.find(({ frame }) => frame === `${page} ${size}`)!)
  const opened = await open('home.html', '1440'), loaded = opened.once('Page.loadEventFired')
  await opened.run(() => { document.querySelector<HTMLAnchorElement>('a[href="order.html"]')!.click() })
  await loaded
  assert.equal(await opened.run(() => document.querySelector('h1')!.textContent), '몇 개 드릴까요')
})
