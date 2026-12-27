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
import { checkChooser, checkNarrowChooser, chooseWithMotion } from './theme-chooser.mjs'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkConversations } from './theme-conversations.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { boardArticleSelector, checkRoutes } from './theme-routes.mjs'
import { checkStudy } from './theme-study.mjs'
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
  // Reload with a saved Lanes scene. A remount would lose canvas state even
  // if the same name came back after switching the surrounding dashboard.
  await page.getByTestId('lanes-look-glass').click()
  await page.getByTestId('lanes-looks').click()
  await page.getByTestId('lanes-look-cult').click()
  await page.locator('.ln-root[data-look="cult"]').waitFor()
  await page.reload()
  const canvas = page.locator('.ln-root[data-look="cult"] .lk-stage canvas').first()
  await canvas.waitFor()
  const original = await canvas.elementHandle()
  for (const theme of PICTURE_THEMES) {
    await choose(theme)
    assert.equal((await inspect(page, false)).selected, theme)
    assert(await canvas.evaluate((el, before) => before === el, original), 'Keep the Lanes scene mounted')
    if (theme === 'ink') await capture(page, 'desktop-ink-with-candle-lanes')
  }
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
  await checkNarrowChooser(page, () => capture(page, 'phone-gallery-narrow'))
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

// One-off observation on the parent production tree. No changes to product or workflow.
async function inspectTouch(origin, variant) {
  const { id, width, height, language, scale, forced, keyboard, system } = variant
  const viewport = { width, height }
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: true, hasTouch: true,
    reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' })
  const page = await context.newPage()
  try {
    page.on('pageerror', error => errors.push(String(error)))
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin !== origin || url.pathname === DASHBOARD_WORKER_URL) {
        errors.push('Unexpected request outside the preview: ' + url.pathname)
        return route.abort()
      }
      return route.continue()
    })
    await page.addInitScript(({ language, scale }) => {
      localStorage.setItem('masc:user-prefs:v1', JSON.stringify({ language, uiScale: scale }))
    }, { language, scale })
    await page.goto(origin + '/dashboard/?lang=' + language + '#' + keeperPath('dawn','chat') + '?chatPicture=lodge')
    const chat = page.locator('.kp-chat-main')
    const trigger = chat.locator('.kp-chat-picture')
    const jump = chat.locator('.kp-chat-jump')
    await page.locator('.kp-chat-main[data-illustration=lodge]').waitFor()
    await jump.waitFor()
    if (forced) {
      await page.emulateMedia({ forcedColors: 'active' })
      await page.locator('.kp-chat-main:not([data-illustration])').waitFor()
    }
    if (system) {
      // Exploratory comparison with explicit system colours only.
      await page.addStyleTag({ content: '@media (forced-colors: active) { .kp-chat-toolbar button.kp-chat-picture { forced-color-adjust:none; background:ButtonFace; color:ButtonText; border-color:ButtonText; outline-color:Highlight } }' })
    }
    await trigger.scrollIntoViewIfNeeded()
    await page.evaluate(() => document.fonts.ready)
    const info = async stage => {
      const value = await trigger.evaluate(el => {
        const css = getComputedStyle(el)
        const root = document.documentElement
        const rect = el.getBoundingClientRect()
        const from = document.elementFromPoint(rect.left + rect.width/2,rect.top + rect.height/2)
        const box = node => {
          const { x,y,width,height } = node.getBoundingClientRect()
          return [x,y,width,height]
        }
        return {
          lang: root.lang, uiScale: root.style.getPropertyValue('--ui-scale'),
          time: performance.now(), tapHighlight: css.webkitTapHighlightColor,
          active: el.matches(':active'), focused: el === document.activeElement,
          feedback: css.outline, paint: [css.color, css.backgroundColor, css.forcedColorAdjust],
          hit: el.contains(from), hitClass: from?.tagName, trigger: box(el),
          toolbar: box(el.closest('.kp-chat-toolbar')), target: box(document.querySelector('.kp-chat-jump')),
          stage: box(document.querySelector('.kp-chat-stage')), overflow: root.scrollWidth-root.clientWidth,
        }
      })
      console.info('Trigger',id,stage,JSON.stringify(value))
      return value
    }
    const before = await info('before')
    await capture(page, id + '-before')
    if (keyboard) {
      await trigger.focus()
      await trigger.press('Enter')
    } else await trigger.tap()
    const dialog = page.locator('.dl-gallery[role=dialog]')
    const active = dialog.locator('button[data-theme-option=lodge][aria-pressed=true]:focus')
    await active.waitFor()
    await capture(page, id + '-opened')
    await info('opened')
    const metrics = await dialog.evaluate(panel => {
      const body = panel.querySelector('.dl-gallery-body')
      const area = body.getBoundingClientRect()
      const buttons = [...panel.querySelectorAll('button[data-theme-option]')]
      const reachable = button => {
        const r = button.getBoundingClientRect()
        return r.top >= area.top && r.bottom <= area.bottom &&
          button.contains(document.elementFromPoint(r.left + r.width/2, r.top + r.height/2))
      }
      const clipped = buttons.filter(el => el.scrollWidth > el.clientWidth || el.scrollHeight > el.clientHeight)
      return { reachable: buttons.filter(reachable).map(el => el.dataset.themeOption),
        selected: reachable(document.activeElement), buttons: buttons.length,
        horizontal: Math.max(panel.scrollWidth-panel.clientWidth,body.scrollWidth-body.clientWidth),
        cut: clipped.map(el => el.dataset.themeOption), height: Math.min(...buttons.map(el => el.clientHeight)) }
    })
    console.info('Picker',id,JSON.stringify(metrics))
    await page.keyboard.press('End')
    await dialog.locator('button[data-theme-option]').last().and(page.locator(':focus')).waitFor()
    await capture(page, id + '-end')
    await page.keyboard.press('Home')
    await dialog.locator('button[data-theme-option=""]:focus').waitFor()
    await capture(page, id + '-home')
    await page.keyboard.press('ArrowRight')
    await page.keyboard.press('ArrowDown')
    await capture(page, id + '-down')
    await page.keyboard.press('ArrowUp')
    await dialog.locator('button[data-theme-option=glass]:focus').waitFor()
    await capture(page, id + '-up')
    await info('afterKeys')
    await page.keyboard.press('Escape')
    await trigger.and(page.locator(':focus')).waitFor()
    await info('returned')
    await capture(page, id + '-returned')
    await jump.press('Enter')
    await chat.locator('[data-role=request_failure][data-chat-landmark]:focus').waitFor()
    assert(before.hit)
    assert.equal(before.overflow, 0)
    assert.equal(before.lang, language)
    assert.equal(Number(before.uiScale), scale)
    assert(metrics.selected && metrics.horizontal === 0 && metrics.cut.length === 0)
    console.info('Returned to the selected picture and reached its recorded failure',id)
  } catch (error) {
    await capture(page,id+'-error')
    throw error
  } finally {
    await context.close()
  }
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
    const listening = journey === 'study' ? Promise.all(
      ['/api/v1/auth/events', '/api/v1/lane-addons/asks'].map(path =>
        page.waitForResponse(response => new URL(response.url()).pathname === path && response.ok())),
    ) : null
    await Promise.all([page.goto(origin + '/dashboard/#' + ROUTE.lanes), listening])
    const filter = page.getByTestId('lanes-filter-input')
    const dawn = page.getByTestId('lanes-spotlight-card-dawn')
    await dawn.waitFor()
    if (journey === 'flows') return await checkFlowOrders(page, capture)
    if (journey === 'conversation') {
      await checkConversations({ page, mobile, size, visit, choose, capture })
      return
    }
    if (!mobile && await page.locator('.ap-rail[data-expanded=false]').count()) await page.locator('.ap-rail-toggle').click()
    if (journey === 'study') {
      await checkStudy({ page, mobile, choose, capture, notify: fixtures.notifyDataset })
      return
    }
    const original = await inspect(page, mobile)
    assert.equal(original.selected, null)
    await checkChooser(page, () => capture(page, size + '-gallery'))
    assert.equal((await inspect(page, mobile)).selected, null)

    const backgrounds = new Set([original.background])
    const entrances = new Set()
    for (const id of PICTURE_THEMES) {
      await filter.fill('dawn')
      await dawn.waitFor()
      const played = mobile ? await choose(id) : await chooseWithMotion(page, choose, id)
      assert.equal(await filter.inputValue(), 'dawn')
      assert.equal(await page.locator('.ln-spot-card').count(), 1)
      await filter.fill('')
      await page.getByTestId('lanes-spotlight-card-moon').waitFor()
      const result = await inspect(page, mobile)
      console.info(size, id, result)
      assert.equal(result.selected, id)
      assert.equal(result.scheme, THEMES[id].scheme)
      assert.equal(result.scheme, result.lightSurface ? 'light' : 'dark')
      assert(result.bodyContrast >= 4.5 && result.actionContrast >= 4.5 && result.messageContrast >= 4.5)
      assert(!backgrounds.has(result.background), 'The header palette must change')
      backgrounds.add(result.background)
      if (mobile) assert(result.animations.every(anim => anim === 'none'))
      else {
        assert.deepEqual(played, result.animations, id + ' panorama and vignette must finish')
        const [panorama, vignette] = result.animations
        assert.notEqual(panorama, 'none')
        assert.equal(vignette, panorama)
        assert(!entrances.has(panorama), 'Each illustration has its own entrance')
        entrances.add(panorama)
        if (id === 'ink') await checkWindowReturn(page)
      }
      await capture(page, size + '-' + id)
    }

    await checkExtension(page, choose, PICTURE_THEMES)
    // On the phone, finish editing before the schedule success toast appears.
    if (mobile) await checkWorkshop({ page, size, capture, fixtures })
    else await checkLanesPicture(page, choose)
    const previousPicture = (await inspect(page, mobile)).selected
    assert.equal(previousPicture, PICTURE_THEMES.at(-1))
    await visit(ROUTE.workSchedules, '.wk-schedule-row')
    assert.equal((await inspect(page, mobile)).selected, previousPicture)
    await choose('ink')
    const schedulePicture = (await inspect(page, mobile)).selected
    assert.equal(schedulePicture, 'ink')
    await page.reload()
    await page.locator('.wk-schedule-row').first().waitFor()
    assert.equal((await inspect(page, mobile)).selected, schedulePicture)
    await capture(page, size + '-schedules')
    await checkScheduleReturn(page)
    await page.emulateMedia({ contrast: 'more' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ contrast: 'no-preference' })
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, schedulePicture)
    await page.emulateMedia({ forcedColors: 'active' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ forcedColors: 'none' })
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, schedulePicture)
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
      await checkWorkshop({ page, size, capture, fixtures })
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
  const phone = { width: 390, height: 844, language: 'ko', scale: 1, forced: true }
  const smaller = { width: 320, height: 568, forced: false }
  for (const variant of [
    { ...phone, id: 'touch' },
    { ...phone, id: 'keys', keyboard: true },
    { ...phone, id: 'system', system: true },
    { ...phone, id: 'light-touch', forced: false },
    { ...phone, id: 'english', forced: false, language: 'en' },
    { ...phone, ...smaller, id: 'english-small', language: 'en' },
    { ...phone, ...smaller, id: 'english-large', language: 'en', scale: 1.35 },
    { ...phone, ...smaller, id: 'korean-large', scale: 1.35 },
    { ...phone, ...smaller, id: 'korean-large-forced', forced: true, scale: 1.35 },
  ]) {
    try { await inspectTouch(origin, variant) }
    catch (error) { errors.push([variant.id,error instanceof Error ? error.stack : String(error)]) }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
