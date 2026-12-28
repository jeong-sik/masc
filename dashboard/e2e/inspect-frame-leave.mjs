import assert from 'node:assert/strict'
import { chromium } from 'playwright'
import { expect } from 'playwright/test'
import { preview } from 'vite'
import { themeFixtures } from './theme-fixtures.mjs'
import { documentId } from './theme-route-fixtures.mjs'
import { ROUTE, entityPath } from '../src/routes/paths.ts'

const fixtures = await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET = fixtures.origin
const vite = await preview({ preview: { host: '127.0.0.1', port: 0 }, logLevel: 'error' })
const origin = 'http://127.0.0.1:' + vite.httpServer.address().port
async function check(browser, mobile) {
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const context = await browser.newContext({ viewport, screen: viewport, hasTouch: mobile, isMobile: mobile,
    deviceScaleFactor: 1, reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul' })
  try {
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin !== origin || url.pathname === '/dashboard/sw.js') return route.abort()
      return route.continue()
    })
    const page = await context.newPage()
    await page.goto(origin + '/dashboard/#' + ROUTE.lanes)
    await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
    await page.evaluate(address => { location.hash = address }, entityPath(ROUTE.knowledgeArtifacts, documentId))
    const iframe = page.locator('.ap-main:not([aria-busy]) .kn-artifact-frame')
    const doc = iframe.contentFrame()
    const link = doc.locator('.masc-action')
    const heading = doc.locator('.masc-card h2')
    const outer = page.locator('.dl-trigger')
    await link.waitFor()
    assert.equal(await iframe.getAttribute('sandbox'), '')
    await outer.click()
    const dialog = page.locator('[role=dialog].dl-gallery')
    await dialog.locator('[data-theme-option="glass"]').click()
    await dialog.waitFor({ state:'detached' })
    const state = async (label) => {
      const result = await link.evaluate(el => ({
        over: el.matches(':hover'), color: getComputedStyle(el).backgroundColor,
        fill: getComputedStyle(el).getPropertyValue('--cta-bg').trim(),
        hovered: [...document.querySelectorAll(':hover')].map(n=>n.tagName)
      }))
      console.info('WPX', viewport.width, label, JSON.stringify(result))
      return result
    }
    const isOver = () => link.evaluate(el => el.matches(':hover'))
    await outer.hover()
    const first = await state('before')
    await link.hover()
    await expect.poll(isOver).toBe(true)
    await state('over link')
    await outer.hover()
    try {
      await expect.poll(isOver).toBe(false)
    } catch {
      console.info('WPX', viewport.width, 'direct move still over link')
    }
    await state('immediate jump to host')
    await link.hover()
    await expect.poll(isOver).toBe(true)
    await heading.hover()
    await expect.poll(isOver).toBe(false)
    const left = await state('leave in document')
    await outer.hover()
    await expect.poll(isOver).toBe(false)
    const back = await state('back to host')
    assert.equal(first.over, false)
    assert.equal(first.color, left.color)
    assert.equal(first.color, back.color)
    console.info('WPX', viewport.width, 'pass')
  } finally {
    await context.close()
  }
}
const browser = await chromium.launch({ channel:'chromium' })
try {
  for (const mobile of [false, true]) await check(browser, mobile)
} finally {
  await browser.close()
  fixtures.close()
  await vite.close()
}
