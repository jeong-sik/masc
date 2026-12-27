// Photographs the built page in one headless browser, without a server: every request is answered from the built folder.
// node shoot.mjs <built> <pictures>. What it measures and what goes wrong stands in log.txt beside the pictures.
import { createHash } from 'node:crypto'
import { appendFile, readFile, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { cost } from './cost.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const dash = resolve(process.env.DASHBOARD ?? resolve(here, '../dashboard'))
const [built, out] = process.argv.slice(2).map(one => resolve(one))
const from = createRequire(resolve(dash, 'package.json'))
const { chromium, webkit } = from('playwright')
const axe = await readFile(resolve(dirname(createRequire(from.resolve('jest-axe')).resolve('axe-core')), 'axe.min.js'), 'utf8')

const LOG = resolve(out, 'log.txt')
await writeFile(LOG, '')
const log = async (...words) => {
  const line = words.map(word => (typeof word === 'string' ? word : JSON.stringify(word))).join(' ')
  console.log(line.slice(0, 600))
  await appendFile(LOG, `${line}\n`)
}

const TYPES = { html: 'text/html; charset=utf-8', js: 'text/javascript; charset=utf-8', css: 'text/css; charset=utf-8' }
// What a server with several accounts sends (server_utils.ml). The fonts are inside the styles here, so they may be data.
const CSP = "default-src 'self'; script-src 'self'; style-src 'self'; style-src-attr 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'"
const PAGE = '<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><title>Design Studio</title><link rel="stylesheet" href="board.css"></head><body><div id="app"></div><script src="board.js"></script></body></html>'
const board = '#/lanes/addons/design-studio/board'
const question = `${board}?design=slow-bread&round=3`
const story = `${board}?design=slow-bread`
const draft = (n, design = 'slow-bread') => `${board}?design=${design}&draft=${n}`

const browser = await chromium.launch()
/** The pages that are touched. The others have a mouse. */
const touched = new WeakSet()
/** `tallest` holds the pictures of one more question, the largest there can be. */
async function open({ width, height, theme, hash = board, scale, on = browser, tallest }) {
  const phone = width < 768
  const context = await on.newContext({
    viewport: { width, height }, isMobile: phone, hasTouch: phone, deviceScaleFactor: phone ? 3 : 1, locale: 'ko-KR',
  })
  const page = await context.newPage()
  if (phone) touched.add(page)
  page.setDefaultTimeout(20_000)
  page.on('pageerror', error => log('PAGE ERROR', error.message))
  page.on('console', message => { if (['error', 'warning'].includes(message.type())) log('console', message.type(), message.text().slice(0, 400)) })
  await page.route('http://localhost:4321/**', async route => {
    const name = new URL(route.request().url()).pathname.slice(1) || 'index.html'
    if (name === 'tallest.json' && tallest !== undefined) { await route.fulfill({ body: tallest, contentType: 'application/json' }); return }
    if (!/^(index\.html|board\.(js|css))$/.test(name)) { await route.fulfill({ status: 404, body: '' }); return }
    const body = name === 'index.html' ? PAGE : await readFile(resolve(built, name))
    await route.fulfill({ body, contentType: TYPES[name.split('.').pop()], headers: { 'content-security-policy': CSP } })
  })
  await page.goto(`http://localhost:4321/?theme=${theme}${tallest === undefined ? '' : '&tallest'}${hash}`)
  await page.waitForSelector('.db-room, .wk-row-btn', { timeout: 60_000 })
  if (scale !== undefined) await page.evaluate(to => document.documentElement.style.setProperty('--ui-scale', to), String(scale))
  await settled(page)
  return page
}
/** Waits until no picture in view is still on its way. */
async function settled(page) {
  await page.waitForFunction(() => {
    const inView = (node) => {
      const box = node.getBoundingClientRect()
      return box.bottom > 0 && box.top < innerHeight && box.right > 0 && box.left < innerWidth
    }
    return ![...document.querySelectorAll('.db-coming, .db-leaf[data-coming]')].some(inView)
  }, null, { timeout: 60_000 })
  await page.waitForTimeout(600)
}
const go = async (page, hash) => {
  await page.evaluate((to) => { location.hash = to }, hash)
  await page.waitForTimeout(400)
  await settled(page)
}
/** One picture, with what goes before it. A step that fails is written down, and the picture is taken all the same. */
const steps = (page, mark) => async (name, before = async () => {}) => {
  try { await before() } catch (error) { await log('FAILED', mark, name, error.message.split('\n').slice(0, 6).join(' / ')) }
  await page.screenshot({ path: resolve(out, `${name}-${mark}.png`) })
}
async function heard(page, where) {
  await log(`\n--- heard: ${where}\n${await page.locator('.db-room').ariaSnapshot()}\n`)
}
async function judged(page, where) {
  await page.evaluate(axe)
  const found = await page.evaluate(async () => {
    const rules = ['wcag2a', 'wcag2aa', 'wcag21aa', 'wcag22aa', 'best-practice']
    const { violations } = await axe.run('.db-room', { runOnly: rules })
    return violations.map(({ id, impact, nodes }) => `${id} (${impact}) x${nodes.length}: ${nodes.slice(0, 4).map(node =>
      `${node.target.join(' ')} ${(node.any[0] ?? node.all[0] ?? node.none[0])?.message ?? ''}`).join(' | ')}`)
  })
  await log(`axe, ${where}:`, found.length === 0 ? 'nothing' : `\n  ${found.join('\n  ')}`)
}
/** What sticks out of the room at its right side. */
async function beyond(page, where) {
  const out = await page.evaluate(() => {
    const room = document.querySelector('.db-room').getBoundingClientRect()
    const table = document.querySelector('.db-table')
    return {
      scrolls: table !== null && table.scrollWidth > table.clientWidth,
      nodes: [...document.querySelectorAll('.db-table *, .db-beam *')].filter(node => node.getBoundingClientRect().right > room.right + 1
        && !node.closest('.db-strap, .db-thumbs')).slice(0, 5).map(node => `${node.tagName}.${node.className}`),
    }
  })
  await log(`beyond the edge, ${where}:`, out)
}
const press = (page, locator) => (touched.has(page) ? locator.tap() : locator.click())
/** A finger, or the button of a mouse, that stays while something is done. */
async function hold(page, locator, during) {
  const box = await locator.boundingBox()
  const x = box.x + box.width / 2
  const y = box.y + box.height / 2
  if (touched.has(page)) {
    const cdp = await page.context().newCDPSession(page)
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] })
    await page.waitForTimeout(400)
    await during()
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] })
  } else {
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.waitForTimeout(300)
    await during()
    await page.mouse.up()
  }
  await page.waitForTimeout(200)
}
/** Brings a place of a page to the middle of the stage. */
const see = async (page, selector) => {
  await page.locator(selector).first().waitFor({ state: 'attached' })
  await page.evaluate((one) => {
    const stage = document.querySelector('.db-stage')
    const box = document.querySelector(one).getBoundingClientRect()
    stage.scrollTop += box.top - stage.getBoundingClientRect().top - stage.clientHeight / 2
  }, selector)
  await page.waitForTimeout(300)
}

try {
  for (const theme of ['light', 'dark']) for (const [width, height] of [[390, 844], [1440, 900]]) {
    const mark = `${width}-${theme}`
    const phone = width === 390
    const first = theme === 'light'
    const page = await open({ width, height, theme })
    const step = steps(page, mark)

    await step('01-waiting')
    if (first) { await heard(page, `볼 것 ${width}`); await judged(page, `볼 것 ${mark}`) }
    await step('02-designs', async () => {
      await page.getByRole('heading', { name: '디자인', exact: true }).scrollIntoViewIfNeeded()
      await page.evaluate(() => { document.querySelector('.db-table').scrollTop += innerHeight / 2 })
      await settled(page)
    })

    await step('03-choose', () => go(page, question))
    await step('04-pin-in-hand', async () => {
      const picture = page.locator('.db-page').first()
      const box = await picture.boundingBox()
      if (phone) await page.touchscreen.tap(210, 470)
      else await page.mouse.click(box.x + box.width * 0.4, 420)
      await page.locator('[data-in-hand]').waitFor()
      await page.waitForTimeout(400)
    })
    if (first) await judged(page, `a pin in the hand ${mark}`)
    await step('05-word-left', async () => {
      await press(page, page.getByRole('button', { name: '더 작게', exact: true }))
      await page.waitForTimeout(700)
    })
    await step('06-left-word-open', async () => {
      await press(page, page.getByRole('button', { name: '남긴 말: 더 작게' }))
      await page.waitForTimeout(500)
    })
    await step('07-own-word', async () => {
      await press(page, page.getByRole('button', { name: '그만두기' }))
      await press(page, page.getByRole('button', { name: '그림에 말 남기기' }))
      await page.getByLabel('직접 쓰기').fill('여기에 여는 시간도 적어 주세요')
      await press(page, page.getByRole('button', { name: '남기기', exact: true }))
      await page.waitForTimeout(700)
    })
    await step('08-earlier-word', async () => {
      await press(page, page.getByRole('button', { name: '2번 보기' }))
      await page.waitForTimeout(500)
      await see(page, '[data-draft="7"] .db-was')
    })
    try {
      await hold(page, page.locator('[data-draft="7"] .db-was').first(), () => step('09-earlier-draft-held'))
      await log('the earlier draft is gone when it is let go:', await page.locator('.db-earlier').count() === 0)
    } catch (error) { await log('FAILED', mark, 'hold', error.message.split('\n')[0]) }

    await step('10-story', () => go(page, story))
    if (first) { await heard(page, `내력 ${width}`); await judged(page, `내력 ${mark}`) }
    await step('11-readers', async () => {
      await press(page, page.getByRole('button', { name: 'Keeper 들이기' }))
      await page.getByRole('group', { name: '들일 Keeper' }).waitFor()
      await log('personal Keepers among those to let in:', await page.getByText('minas-own').count())
    })
    if (first) await judged(page, `들일 Keeper ${mark}`)
    await step('12-let-in', async () => {
      await press(page, page.getByRole('group', { name: '들일 Keeper' }).getByRole('button', { name: 'rye' }))
      await page.getByRole('button', { name: 'rye 빼기' }).waitFor()
      await page.waitForTimeout(400)
    })
    await step('13-download', async () => {
      await press(page, page.getByRole('button', { name: '접기', exact: true }))
      const button = page.getByRole('button', { name: '내려받기' }).first()
      await button.scrollIntoViewIfNeeded()
      const [download] = await Promise.all([page.waitForEvent('download'), press(page, button)])
      const saved = createHash('sha256').update(await readFile(await download.path())).digest('hex')
      const same = await page.evaluate(sha => globalThis.studio.calls.some(call => call.kind === 'picture' && call.sha === sha), saved)
      await log('downloaded', download.suggestedFilename(), 'the same bytes:', same)
      await page.waitForTimeout(300)
    })
    // All of it at once. A page this tall is drawn at a smaller scale, so it is a page of its own.
    try {
      const whole = await open({ width, height: phone ? 5200 : 4200, theme, hash: story })
      await whole.waitForTimeout(800)
      await steps(whole, mark)('14-story-whole')
      await whole.context().close()
    } catch (error) { await log('FAILED', mark, 'the whole story', error.message.split('\n')[0]) }

    await step('15-draft', () => go(page, draft(7)))
    if (first) { await heard(page, `시안 7 ${width}`); await judged(page, `시안 7 ${mark}`) }
    await step('16-draft-at-the-word', () => see(page, '[data-draft="7"] .db-was'))
    await step('17-findings', async () => {
      await go(page, draft(1))
      await press(page, page.getByRole('button', { name: '자세히' }))
      await page.waitForTimeout(500)
    })
    if (first) { await heard(page, `시안 1, 자세히 ${width}`); await judged(page, `시안 1, 자세히 ${mark}`) }
    await step('26-marked-pale', async () => {
      await press(page, page.getByRole('button', { name: '흐린 글자 4군데' }))
      await page.waitForTimeout(700)
    })
    await step('27-marked-in-both', async () => {
      await go(page, draft(6))
      await press(page, page.getByRole('button', { name: '자세히' }))
      await press(page, page.getByRole('button', { name: /^끊긴 낱말/ }))
      await page.waitForTimeout(700)
    })
    if (first) { await heard(page, `시안 6, 표시 ${width}`); await judged(page, `시안 6, 표시 ${mark}`) }
    await step('28-report-open', async () => {
      await press(page, page.getByText('Keeper가 받은 보고'))
      await page.waitForTimeout(300)
    })

    // What an edit did, on both drafts.
    for (const [design, chip, name] of [
      ['night', /^고쳐서 바뀐 곳/, '29-changed'], ['night', /^뜻밖에 바뀐 곳/, '30-unasked'],
      ['laundry', /^고쳐서 바뀐 곳/, '31-gone'], ['wheel', /^고쳐서 바뀐 곳/, '32-all-anew'], ['hut', /^고쳐서 바뀐 곳/, '33-night-page'],
    ]) {
      await step(name, async () => {
        await go(page, draft(2, design))
        const more = page.getByRole('button', { name: '자세히' })
        if (await more.count() > 0) await press(page, more)
        await press(page, page.getByRole('button', { name: chip }))
        await page.waitForTimeout(700)
        await log(mark, name, 'loops on the draft before and on this one:', await page.evaluate(() =>
          [1, 2].map(n => document.querySelectorAll(`[data-draft="${n}"] .db-loop`).length)))
      })
      if (first && name === '29-changed') { await heard(page, `달라진 곳 ${width}`); await judged(page, `달라진 곳 ${mark}`) }
    }
    await log(mark, 'asked what changed:', await page.evaluate(() =>
      globalThis.studio.calls.filter(call => call.kind === 'since').map(call => `${call.design}/${call.draft}`)))

    // Back in the story the person is where they were.
    if (first) {
      try {
        await go(page, story)
        await page.evaluate(() => { document.querySelector('.db-table').scrollTop = 700 })
        await page.waitForTimeout(300)
        await go(page, draft(6)); await go(page, story)
        await log('the story opens again at', await page.evaluate(() => document.querySelector('.db-table').scrollTop), 'of 700')
      } catch (error) { await log('FAILED', mark, 'the place', error.message.split('\n')[0]) }
      // With the keys alone: a pin at the middle of what is in view, moved, a word chosen, and the focus after it.
      try {
        await go(page, question)
        const focus = () => page.evaluate(() => document.activeElement?.getAttribute('aria-label') ?? document.activeElement?.textContent?.trim().slice(0, 30))
        await page.getByRole('button', { name: '그림에 말 남기기' }).focus()
        await page.keyboard.press('Enter'); await page.waitForTimeout(300)
        const at = () => page.evaluate(() => { const { left, top } = document.querySelector('[data-in-hand]').style; return `${left} ${top}` })
        const before = await at()
        await page.keyboard.press('ArrowRight'); await page.keyboard.press('Shift+ArrowDown'); await page.waitForTimeout(200)
        await log('the pin moved from', before, 'to', await at(), 'and the drafts did not:', await page.evaluate(() => location.hash))
        await page.keyboard.press('Enter'); await log('after Enter the focus is on', await focus())
        await page.keyboard.press('Enter'); await page.waitForTimeout(600); await log('after the word it is on', await focus())
      } catch (error) { await log('FAILED', mark, 'the keys', error.message.split('\n')[0]) }
      // Words that did not get there stay, and go when the way is open again.
      try {
        await page.evaluate(() => { globalThis.board.offline = true })
        await press(page, page.getByRole('button', { name: '그림에 말 남기기' }))
        await press(page, page.getByRole('button', { name: '답답합니다', exact: true }))
        await page.waitForTimeout(900)
        await step('18-word-lost', async () => {
          await press(page, page.getByRole('button', { name: '남긴 말: 답답합니다' })); await page.waitForTimeout(400)
        })
        await page.evaluate(() => { globalThis.board.offline = false })
        await press(page, page.getByRole('button', { name: '다시 보내기' })); await page.waitForTimeout(900)
        await step('19-word-sent-again')
        await log('pins that the studio has of 답답합니다:', await page.evaluate(() =>
          globalThis.studio.calls.filter(call => call.kind === 'pin' && call.say === '답답합니다').length))
      } catch (error) { await log('FAILED', mark, 'the lost word', error.message.split('\n')[0]) }
    }

    // The answer, on a page of its own: the steps before it need the question open.
    try {
      const asked = await open({ width, height, theme, hash: question })
      const one = steps(asked, mark)
      await one('24-marked', async () => {
        await press(asked, asked.getByRole('button', { name: '1번, 이것', exact: true }))
        await press(asked, asked.getByRole('button', { name: '색', exact: true }))
        await asked.getByLabel('하고 싶은 말').fill('가게 이름이 먼저 보여서 좋습니다')
        await asked.waitForTimeout(500)
      })
      await one('25-handed-in', async () => {
        await press(asked, asked.getByRole('button', { name: '맡기기', exact: true }))
        await asked.getByText('bakery에게 전했습니다.').waitFor()
        await asked.waitForTimeout(900)
      })
      await log('answers that the host has:', await asked.evaluate(() => globalThis.studio.answers))
      await asked.context().close()
    } catch (error) { await log('FAILED', mark, 'the answer', error.message.split('\n')[0]) }

    try {
      const inbox = await open({ width, height, theme, hash: '#/work/inbox' })
      await inbox.waitForTimeout(1200)
      await steps(inbox, mark)('20-inbox')
      if (first) {
        await press(inbox, inbox.getByRole('link', { name: /어느 쪽이 가게 앞/ }).first())
        await inbox.waitForSelector('.db-stage')
        await log('the inbox leads to', await inbox.evaluate(() => location.hash))
      }
      await inbox.context().close()
    } catch (error) { await log('FAILED', mark, 'the inbox', error.message.split('\n')[0]) }
    await page.context().close()
  }

  for (const [width, height] of [[320, 640], [390, 844], [600, 900], [820, 1180], [1180, 820], [1920, 1080]]) {
    const page = await open({ width, height, theme: 'light', hash: story })
    await beyond(page, `내력 at ${width}`)
    await go(page, draft(7)); await press(page, page.getByRole('button', { name: '자세히' })); await page.waitForTimeout(300)
    await beyond(page, `시안 at ${width}`)
    await steps(page, `${width}`)('21-width')
    await page.context().close()
  }
  // The largest letters that a person can set, and what a window of 1440x900 is at 200 percent.
  for (const [width, height, scale] of [[390, 844, 1.35], [720, 450, undefined]]) {
    const page = await open({ width, height, theme: 'dark', hash: story, scale })
    const step = steps(page, `${width}${scale === undefined ? '' : '-large'}`)
    await step('22-story')
    await beyond(page, `내력 at ${width}, larger`)
    await step('23-draft', async () => { await go(page, draft(1)); await press(page, page.getByRole('button', { name: '자세히' })); await page.waitForTimeout(400) })
    await beyond(page, `시안 at ${width}, larger`)
    await page.context().close()
  }
} finally {
  await browser.close()
}
await cost({ chromium, webkit, open, go, press, log })
