// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One Chromium process. Each viewport has its own storage, media and session.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { chromium } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES } from '../src/lib/appearance-names.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { REFRESH_MIN_BUSY_MS } from '../src/components/primitives/refresh-button.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkRoutes } from './theme-routes.mjs'
import { checkExtension, inspect, checkButton } from './theme-inspection.mjs'
import { inspectSchedule } from './schedule-inspection.mjs'
import { checkMusicScore } from './theme-music-score.mjs'

const directory = join('..', 'artifacts', 'dashboard', 'looks', new Date().toISOString().replaceAll(':', '-'))
await mkdir(directory, { recursive: true })
console.info('Captures', directory)
const fixtures = await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET = fixtures.origin
let vite
let browser
const errors = []

async function capture(page, name) {
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  await page.screenshot({ path: join(directory, name + '.png'), animations: 'disabled' })
}

// The app marks the shell on window blur. Clearing an animation on blur and
// adding it back on focus used to wipe a completed illustration a second time.
async function checkWindowReturn(page) {
  const art = page.locator('.dl-vignette')
  await art.evaluate(async el => {
    await Promise.all(el.getAnimations().map(animation => animation.finished))
    window.dispatchEvent(new Event('blur'))
  })
  await page.locator('.ap-shell[data-window-focused="false"]').waitFor()
  await page.evaluate(() => window.dispatchEvent(new Event('focus')))
  await page.locator('.ap-shell[data-window-focused="true"]').waitFor()
  assert(await art.evaluate(el => el.getAnimations().every(animation => animation.playState !== 'running')),
    'Returning to the window must leave the illustration in place')
}

async function checkLanesPicture(page, choose) {
  // Reload with a saved Lanes scene, then switch the surrounding dashboard
  // twice. A remount would lose canvas state even if the same name came back.
  await page.getByTestId('lanes-look-glass').click()
  await page.getByTestId('lanes-looks').click()
  await page.getByTestId('lanes-look-cult').click()
  await page.locator('.ln-root[data-look="cult"]').waitFor()
  await page.reload()
  const canvas = page.locator('.ln-root[data-look="cult"] .lk-stage canvas').first()
  await canvas.waitFor()
  const original = await canvas.elementHandle()
  for (const theme of ['machine', 'ink']) {
    await choose(theme)
    assert.equal((await inspect(page, false)).selected, theme)
    assert(await canvas.evaluate((el, before) => before === el, original), 'Keep the Lanes scene mounted')
  }
  await capture(page, 'desktop-ink-with-candle-lanes')
  await page.getByTestId('lanes-view-flows').click()
  await page.locator('.ln-spot-card').first().waitFor()
}

async function checkNarrowBar(page) {
  await page.setViewportSize({ width: 320, height: 568 })
  await page.route(url => url.pathname === '/health/ready', route =>
    route.fulfill({ json: { ready: true, phase: 'degraded' } }))
  await page.route(url => url.pathname === '/graphql', route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'ShellStateHostDiskQuery') {
      return route.fallback()
    }
    return route.fulfill({ json: { data: { hostDisk: {
      status: 'CRITICAL', healthStatus: 'CRITICAL_SPACE', exhaustionTotal: 0,
      filesystem: { __typename: 'DashboardShellDiskFilesystemMeasured', capacityPercent: 99 },
    } } } })
  })
  await page.reload()
  await page.getByTestId('server-boot-pill').waitFor()
  await page.getByTestId('topbar-disk-pressure-pill').waitFor()
  await capture(page, 'phone-alerts')
  for (const selector of ['.ap-switcher-trigger', '.dl-trigger', '[data-testid=cmdk-trigger]', '[data-disk-level]', '[data-boot]']) {
    const reachable = await page.locator('.ap-topbar ' + selector).evaluate(el => {
      const r = el.getBoundingClientRect()
      const centre = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)
      return r.left >= 0 && r.right <= innerWidth && el.contains(centre)
    })
    assert(reachable, 'Clipped or covered header control ' + selector)
  }
  await page.locator('.dl-trigger').tap()
  await page.locator('.dl-gallery [data-theme-option=machine]').tap()
  assert.equal((await inspect(page, true)).selected, 'machine')
}

// The phone hides the whole list when its detail opens. The actual row must
// be focusable as soon as the list returns, even with reduced motion.
async function checkScheduleReturn(page) {
  const list = page.getByRole('region', { name: '예약 목록', exact: true })
  const detail = page.getByRole('region', { name: '예약 상세', exact: true })
  const first = list.locator('.wk-schedule-row').first()
  await first.focus()
  const opener = await first.elementHandle()
  for (const key of ['Enter', 'Space']) {
    await page.keyboard.press(key)
    await detail.and(page.locator(':focus')).waitFor()
    await page.keyboard.press('Escape')
    await list.and(page.locator(':focus-within')).waitFor()
    assert(await opener.evaluate(button => document.activeElement === button),
      `Escape must restore the schedule button opened with ${key}`)
  }
}

// Measurement only. Reuse the same installed Chromium and fixture server.
async function measurePulse(origin, width, height, mobile) {
  const viewport = { width, height }
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: mobile,
    hasTouch: mobile, reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' })
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(String(error)))
  page.setDefaultTimeout(12000)
  const row = { width, height, minimum: REFRESH_MIN_BUSY_MS, statuses: [], passed: false }
  const requestIsWorld = r => graphqlOperation(r.url(), { body: r.postData() }) === 'PulseDataWorldMemoryQuery'
  let unavailable = true
  try {
    await context.route('**/*', route => {
      const request = route.request()
      const url = new URL(request.url())
      if (url.origin !== origin || url.pathname === DASHBOARD_WORKER_URL) return route.abort()
      if (unavailable && requestIsWorld(request)) {
        return route.fulfill({ status: 503, json: { error: 'retry fixture' } })
      }
      return route.continue()
    })
    page.on('response', response => {
      if (requestIsWorld(response.request())) row.statuses.push(response.status())
    })
    row.step = 'loading'
    await page.goto(origin + '/dashboard/#' + ROUTE.pulse, { waitUntil: 'domcontentloaded' })
    const button = page.locator('.pulse-header [data-testid=read-again] button')
    await button.waitFor()
    await page.locator('.pulse-kpi-value[data-absent=false]').first().waitFor()
    row.step = 'failed-read'
    assert.ok(row.statuses.includes(503))
    await capture(page, 'pulse-' + width + '-retry')
    row.before = await button.evaluate(node => {
      const { left, width, height, right } = node.getBoundingClientRect()
      return { left, width, height, right, overflow: document.documentElement.scrollWidth - innerWidth }
    })
    assert.equal(row.before.overflow, 0)
    assert.ok(row.before.left >= 0 && row.before.right <= width)
    row.step = 'immediate-answer'
    unavailable = false
    const accepted = page.waitForResponse(r => requestIsWorld(r.request()) && r.status() === 200)
    await button.evaluate(node => {
      // HTMLElement.click does not move focus. Record the lifetime of the
      // exact clicked node and measure the page at the busy paint.
      const evidence = window.pulseRetry = { pressed: performance.now(), focus: document.activeElement === node }
      const observer = new MutationObserver(() => {
        const connected = node.isConnected
        if (!evidence.busy && connected && node.getAttribute('aria-busy') === 'true') {
          const { left, width, height, right } = node.getBoundingClientRect()
          evidence.busy = { left, width, height, right, at: performance.now(), overflow: document.documentElement.scrollWidth - innerWidth }
        }
        if (!connected) {
          evidence.removed = performance.now()
          observer.disconnect()
        }
      })
      observer.observe(document.body, { subtree: true, attributes: true, childList: true })
      node.click()
    })
    await accepted
    row.resultAt = await page.evaluate(() => performance.now() - window.pulseRetry.pressed)
    await page.waitForFunction(() => window.pulseRetry.removed !== undefined)
    row.trace = await page.evaluate(() => window.pulseRetry)
    assert.equal(row.trace.focus, false)
    assert.ok(row.trace.busy)
    assert.equal(row.trace.busy.width, row.before.width)
    assert.equal(row.trace.busy.overflow, 0)
    row.elapsed = row.trace.removed - row.trace.pressed
    assert.ok(row.elapsed >= row.minimum)
    assert.equal(await button.count(), 0)
    await capture(page, 'pulse-' + width + '-done')
    row.passed = true
  } catch (error) {
    row.error = String(error)
    row.trace ??= await page.evaluate(() => window.pulseRetry).catch(() => undefined)
    errors.push(String(error))
    await capture(page, 'pulse-' + width + '-failure').catch(() => {})
  } finally {
    await writeFile(join(directory, 'pulse-' + width + '.json'), JSON.stringify(row, null, 2))
    await context.close()
  }
}

async function scenario(origin, mobile) {
  const size = mobile ? 'phone' : 'desktop'
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: mobile, hasTouch: mobile,
    reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul' })
  try {
    // Playwright's serviceWorkers:block injects a navigator.serviceWorker
    // read even into sandboxed srcdoc frames. Keep those opaque and stop
    // workers at the script request in each fresh context instead.
    context.on('serviceworker', () => errors.push('Unexpected service worker in theme preview'))
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin !== origin || url.pathname === DASHBOARD_WORKER_URL) {
        errors.push('Unexpected request outside the preview: ' + url.pathname)
        return route.abort()
      }
      return route.continue()
    })
    const page = await context.newPage()
    page.on('pageerror', error => errors.push(String(error)))
    const trigger = page.locator('.dl-trigger')
    const dialog = page.locator('[role=dialog].dl-gallery')
    const option = id => dialog.locator(`[data-theme-option="${id}"]`)
    const choose = async id => {
      await trigger.click()
      await option(id).click()
      await dialog.waitFor({ state: 'detached' })
      assert(await trigger.evaluate(button => document.activeElement === button), 'Restore focus')
    }
    const visit = async (path, selector) => {
      await page.evaluate(address => { location.hash = address }, path)
      await page.locator('.ap-main:not([aria-busy]) ' + selector).first().waitFor()
    }
    await page.goto(origin + '/dashboard/#' + ROUTE.lanes)
    const filter = page.getByTestId('lanes-filter-input')
    const dawn = page.getByTestId('lanes-spotlight-card-dawn')
    await dawn.waitFor()
    if (!mobile && await page.locator('.ap-rail[data-expanded=false]').count()) await page.locator('.ap-rail-toggle').click()
    const original = await inspect(page, mobile)
    assert.equal(original.selected, null)
    await trigger.focus()
    await page.keyboard.press('Enter')
    await option('dark').waitFor()
    await capture(page, size + '-gallery')
    await page.keyboard.press('ArrowRight')
    assert(await option('glass').evaluate(button => document.activeElement === button))
    await page.keyboard.press('ArrowDown')
    assert(await option(mobile ? 'btop' : 'machine').evaluate(button => document.activeElement === button))
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })
    assert.equal((await inspect(page, mobile)).selected, null)

    const backgrounds = new Set([original.background])
    for (const id of PICTURE_THEMES) {
      await filter.fill('dawn')
      await dawn.waitFor()
      await choose(id)
      assert.equal(await filter.inputValue(), 'dawn')
      assert.equal(await page.locator('.ln-spot-card').count(), 1)
      await filter.fill('')
      await page.getByTestId('lanes-spotlight-card-moon').waitFor()
      const result = await inspect(page, mobile)
      console.info(size, id, result)
      assert.equal(result.selected, id)
      assert.equal(result.scheme, id === 'machine' || id === 'ink' ? 'light' : 'dark')
      assert(result.bodyContrast >= 4.5 && result.actionContrast >= 4.5 && result.messageContrast >= 4.5)
      assert(!backgrounds.has(result.background), 'The header palette must change')
      backgrounds.add(result.background)
      if (mobile) assert(result.animations.every(anim => anim === 'none'))
      else if (id === 'ink') await checkWindowReturn(page)
      await capture(page, size + '-' + id)
    }

    await checkExtension(page, choose, PICTURE_THEMES)
    if (!mobile) await checkLanesPicture(page, choose)
    await visit(ROUTE.workSchedules, '.wk-schedule-row')
    assert.equal((await inspect(page, mobile)).selected, 'ink')
    await page.reload()
    await page.locator('.wk-schedule-row').first().waitFor()
    assert.equal((await inspect(page, mobile)).selected, 'ink')
    await capture(page, size + '-schedules')
    await checkScheduleReturn(page)
    await page.emulateMedia({ contrast: 'more' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ contrast: 'no-preference' })
    await page.waitForFunction(() => document.documentElement.dataset.dashboardLook === 'ink')
    await page.emulateMedia({ forcedColors: 'active' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ forcedColors: 'none' })
    await page.waitForFunction(() => document.documentElement.dataset.dashboardLook === 'ink')
    await inspectSchedule(page, mobile, () => capture(page, size + '-schedule-zone'))

    if (!mobile) {
      for (const [path, selector, id] of [
        [ROUTE.keepers, '.kp-msg[data-role="assistant"]', 'cult'],
        [ROUTE.knowledgeBoard, '.kn-detail-pad .dtable-absent', 'glass'],
        [ROUTE.pulse, '.pulse-kpi-value[data-absent="false"]', 'btop'],
        [ROUTE.models, '[data-testid=models-order][data-order=main]', 'machine'],
        [settingsPagePath('records'), '[data-field-key="server.log_level"] select', 'ink'],
        [ROUTE.accountProfile, '[data-testid=account-sessions-panel] [data-session-id]', 'glass'],
      ]) {
        await visit(path, selector)
        const draft = page.locator('.kp-composer textarea.kp-textarea')
        if (path === ROUTE.keepers) await draft.fill('어제 메모부터 보여줘')
        await choose(id)
        if (path === ROUTE.keepers) assert.equal(await draft.inputValue(), '어제 메모부터 보여줘')
        if (path === ROUTE.models) await checkButton(page.locator('.mdl-head-acts [data-focus-home]'))
        assert.equal((await inspect(page, false)).selected, id)
        if (path === ROUTE.accountProfile) {
          const appearance = page.getByTestId('account-appearance')
          await appearance.locator(`[data-theme-option="${id}"][aria-pressed=true]`).waitFor()
          await page.getByTestId('account-sessions-panel').evaluate(panel =>
            panel.scrollIntoView({ block: 'start', behavior: 'instant' }))
        }
        await capture(page, size + '-' + path.split('?')[0].split('/').at(-1))
      }
      await page.getByTestId('account-appearance').locator('[data-theme-option="btop"]').click()
      assert.equal((await inspect(page, false)).selected, 'btop')
    }
    await checkRoutes({ page, choose, size, directory, capture, errors })
    await checkCustomPalettes(page, choose, size, capture)
    for (const theme of COLOR_THEMES) {
      await choose(theme)
      assert.equal((await inspect(page, mobile)).selected, null)
    }
    await choose('dark')
    assert.equal((await inspect(page, mobile)).background, original.background)
    await visit(ROUTE.accountProfile, '[data-testid=account-appearance]')
    await checkMusicScore(page, choose, directory, size)
    await visit(ROUTE.lanes, '.ln-spot-card')
    await capture(page, size + '-default')
    if (mobile) await checkNarrowBar(page)
    console.info(size, 'selected, navigated, reloaded, restored')
  } catch (error) {
    const [page] = context.pages()
    if (page) await capture(page, size + '-failure')
    throw error
  } finally {
    await context.close()
  }
}

try {
  const local = { host: '127.0.0.1', port: 0 }
  if (process.argv.includes('--built')) {
    vite = await preview({ preview: local, logLevel: 'error' })
  } else {
    vite = await createServer({ server: { ...local, hmr: false, watch: null }, logLevel: 'error' })
    await vite.listen()
  }
  const origin = `http://127.0.0.1:${vite.httpServer.address().port}`
  browser = await chromium.launch()
  for (const [width, height, mobile] of [[320, 784, true], [390, 844, true], [1440, 900, false]]) {
    await measurePulse(origin, width, height, mobile)
  }
  for (const mobile of [false, true]) {
    try {
      await scenario(origin, mobile)
    } catch (error) {
      errors.push(error instanceof Error ? error.stack : String(error))
    }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
