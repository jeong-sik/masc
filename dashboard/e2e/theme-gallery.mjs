// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One Chromium process. Each viewport has its own storage, media and session.
import assert from 'node:assert/strict'
import { mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { chromium } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES, THEMES } from '../src/lib/appearance-names.ts'
import { ROUTE, keeperPath } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkConversations } from './theme-conversations.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { boardArticleSelector, checkRoutes } from './theme-routes.mjs'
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

async function operatorPicture(page, origin, mobile, size) {
  const roster = page.locator('[data-keepers-scope="operator"]')
  const editor = roster.locator('.kp-composer textarea.kp-textarea')
  const picture = roster.getByRole('combobox', { name: '대화 그림' })
  const row = who => roster.locator(`.kp-roster-row[data-keeper="${who}"]`)
  const path = keeperPath('dawn', 'chat')
  const read = async phase => {
    await page.evaluate(() => document.fonts.ready)
    const layout = await roster.evaluate(root => {
      const control = root.querySelector('.kp-chat-picture')
      const box = control?.getBoundingClientRect()
      return {
        hash: location.hash,
        width: innerWidth,
        overflow: document.documentElement.scrollWidth - innerWidth,
        chosen: root.querySelector('.kp-roster-row[aria-current=true]')?.dataset.keeper ?? null,
        selector: box && [box.left, box.right, box.width, box.height],
        fieldVisible: box && control.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2)),
        chat: !!root.querySelector('.kp-chat-main'),
      }
    })
    console.info('Operator picture', size, phase, JSON.stringify(layout))
    await capture(page, size + '-owner-' + phase)
    assert.equal(layout.overflow, 0)
    return layout
  }
  fixtures.showKeeper('dawn')
  // A phone shows only the roster until a conversation is opened.
  await page.goto(origin + '/dashboard/#' + (mobile ? path : ROUTE.keepers) + '?scope=operator')
  await roster.locator('.kp-chat-feed .kp-msg[data-role=assistant]').first().waitFor()
  if (!mobile) {
    assert.equal(await row('dawn').getAttribute('aria-current'), 'true')
    assert.equal(await page.evaluate(() => location.hash), '#' + ROUTE.keepers + '?scope=operator')
  }
  const text = 'dawn 전용 초안'
  await editor.fill(text)
  const link = async () => {
    const hash = await page.evaluate(() => location.hash)
    const address = new URL(hash.slice(1), origin)
    assert.equal(address.pathname, path)
    assert.deepEqual(Object.fromEntries(address.searchParams), { scope: 'operator', chatPicture: 'lodge' })
    return hash
  }
  await picture.selectOption('lodge')
  await roster.locator('.kp-chat-main[data-illustration=lodge]').waitFor()
  const selected = await link()
  assert.equal(await editor.inputValue(), text)
  const before = await read('selected')
  assert.ok(before.fieldVisible && before.selector[0] >= 0 && before.selector[1] <= before.width)

  const unavailable = async phase => {
    await roster.locator('.kp-stage .kp-empty[role=status]').waitFor()
    if (!mobile) await row('mist').waitFor()
    const layout = await read(phase)
    assert.equal(layout.chosen, null)
    assert.equal(layout.chat, false)
    assert.equal(await link(), selected)
    assert.equal(await row('dawn').count(), 0)
    assert.equal(await picture.count(), 0)
  }
  assert.ok(fixtures.showKeeper('mist') > 0)
  await unavailable('removed')
  await page.reload()
  await unavailable('reopened')
  await roster.locator('.kp-lifecycle-bar a').click()
  if (mobile) await row('mist').tap()
  await roster.locator('.kp-chat-feed .kp-msg[data-role=assistant]').first().waitFor()
  assert.equal(await picture.inputValue(), '')
  assert.equal(await editor.inputValue(), '')
  const next = await read('other')
  assert.equal(new URL(next.hash.slice(1), origin).searchParams.has('chatPicture'), false)
  if (!mobile) assert.equal(next.chosen, 'mist')
}

async function scenario(origin, mobile, journey) {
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
    if (journey === 'operator-picture') return await operatorPicture(page, origin, mobile, size)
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
    if (journey === 'flows') await withFlowReadings(page, origin)
    await page.goto(origin + '/dashboard/#' + ROUTE.lanes)
    const filter = page.getByTestId('lanes-filter-input')
    const dawn = page.getByTestId('lanes-spotlight-card-dawn')
    await dawn.waitFor()
    if (journey === 'flows') return await checkFlowOrders(page, capture)
    if (journey === 'conversation') {
      await checkConversations({ page, mobile, size, visit, choose, capture })
      return
    }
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
      assert.equal(result.scheme, THEMES[id].scheme)
      assert(result.bodyContrast >= 4.5 && result.actionContrast >= 4.5 && result.messageContrast >= 4.5)
      assert(!backgrounds.has(result.background), 'The header palette must change')
      backgrounds.add(result.background)
      if (mobile) assert(result.animations.every(anim => anim === 'none'))
      else if (id === 'ink') await checkWindowReturn(page)
      await capture(page, size + '-' + id)
    }

    await checkExtension(page, choose, PICTURE_THEMES)
    // On the phone, finish editing before the schedule success toast appears.
    if (mobile) await checkWorkshop({ page, size, capture })
    else await checkLanesPicture(page, choose)
    const previousPicture = (await inspect(page, mobile)).selected
    assert.equal(previousPicture, mobile ? PICTURE_THEMES.at(-1) : 'ink')
    await visit(ROUTE.workSchedules, '.wk-schedule-row')
    assert.equal((await inspect(page, mobile)).selected, previousPicture)
    await page.reload()
    await page.locator('.wk-schedule-row').first().waitFor()
    assert.equal((await inspect(page, mobile)).selected, previousPicture)
    await capture(page, size + '-schedules')
    await checkScheduleReturn(page)
    await page.emulateMedia({ contrast: 'more' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ contrast: 'no-preference' })
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, previousPicture)
    await page.emulateMedia({ forcedColors: 'active' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ forcedColors: 'none' })
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, previousPicture)
    await inspectSchedule(page, mobile, () => capture(page, size + '-schedule-zone'))

    if (!mobile) {
      for (const [path, selector, id] of [
        [ROUTE.keepers, '.kp-msg[data-role="assistant"]', 'cult'],
        [ROUTE.knowledgeBoard, boardArticleSelector, 'glass'],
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
      await checkWorkshop({ page, size, capture })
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
    if (page) await capture(page, size + '-' + journey + '-failure')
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
  const journeys = process.argv.includes('--operator-picture') ? ['operator-picture'] : ['conversation', 'flows', 'gallery']
  for (const journey of journeys) {
    for (const mobile of journey === 'flows' ? [false] : [false, true]) {
      try {
        await scenario(origin, mobile, journey)
      } catch (error) {
        errors.push(error instanceof Error ? error.stack : String(error))
      }
    }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
