// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One browser process. Each journey and viewport has its own storage and media.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { chromium, firefox, webkit } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES, THEMES } from '../src/lib/appearance-names.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation, parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { checkChooser, checkNarrowChooser, checkSavedThemes, chooseWithMotion, followGlassLink } from './theme-chooser.mjs'
import { checkApprovalNotice } from './theme-approval-notice.mjs'
import { checkIssueTargets } from './connector-issue-touch.mjs'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkConversations } from './theme-conversations.mjs'
import { checkDesignBoard } from './theme-design-board.mjs'
import { checkDesignFlow, checkFlowExample } from './theme-design-flow.mjs'
import { checkDesignQuestion, drawQuestionSheets } from './theme-design-question.mjs'
import { checkDesignNear } from './theme-design-near.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkStudioPalettes } from './theme-studio.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { checkWorkshopChoices } from './theme-workshop-choices.mjs'
import { boardArticleSelector, checkRoutes } from './theme-routes.mjs'
import { checkStudy } from './theme-study.mjs'
import { checkPatchPlan } from './theme-patch-plan.mjs'
import { checkApprovalRoute } from './theme-approval-route.mjs'
import { checkExtension, inspect, checkButton, checkLanesControls, resizeDashboard, setContrast } from './theme-inspection.mjs'
import { inspectSchedule } from './schedule-inspection.mjs'
import { checkMusicScore } from './theme-music-score.mjs'
import { checkClosedWaitPush } from './wait-push-language.mjs'

const { values } = parseArgs({ options: {
  built: { type: 'boolean' }, browser: { type: 'string', default: 'chromium' }, headed: { type: 'boolean' },
} })
const engine = [chromium, firefox, webkit].find(type => type.name() === values.browser)
assert(engine, 'Unknown Playwright browser: ' + values.browser)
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
  return page.screenshot({ path: join(directory, name + '.png'), animations: 'disabled' })
}

// A separate receipt on this manual branch. Count requests issued by the
// built dashboard, including any that fail before reaching the fixture.
async function checkNotificationDeparture(page, origin, size) {
  const feed = 'ScheduledAutomationPageQuery'
  const cacheLifetime = 15_000 // NOTIFICATION_FEED_TTL_MS in notifications/feed.ts
  const burstDelay = 1_500 // NOTIFICATION_SSE_DEBOUNCE_MS in notifications/install.ts
  const start = Date.now()
  const requests = []
  const steps = []
  const lifecycleKey = 'test:notification-navigation'
  let phase = 'initial'
  const stamp = () => Date.now() - start
  const isFeed = request => {
    if (new URL(request.url()).pathname !== '/graphql') return false
    const read = parseGraphqlRequest(request.url(), { body: request.postData() })
    return read?.op === feed && read.vars.activeOnly === true && read.vars.payloadTarget == null
  }
  const record = request => {
    if (isFeed(request)) requests.push({ phase, at: stamp(), method: request.method() })
  }
  page.on('request', record)
  const note = name => {
    const row = { name, at: stamp(), count: requests.length }
    steps.push(row)
    console.info('SCHEDULE_STEP', size, JSON.stringify(row))
  }
  const waitForRead = async (action, timeout) => {
    const [response] = await Promise.all([
      page.waitForResponse(result => isFeed(result.request()), { timeout }), action(),
    ])
    assert(response.ok(), 'The schedule feed must return a successful response')
    const body = await response.json()
    assert(body.data.scheduledAutomation, 'The response must contain the schedule page')
    note(phase + '-response')
  }
  const sleepInDocument = ms => page.evaluate(delay =>
    new Promise(resolve => setTimeout(resolve, delay)), ms)
  const readLifecycle = () => page.evaluate(key =>
    JSON.parse(sessionStorage.getItem(key) ?? '[]'), lifecycleKey)
  const notify = () => fixtures.notifyDataset({ dataset: 'dashboard_observation', topic: 'scheduled_automation' })
  await page.addInitScript(key => {
    if (window !== window.top || location.protocol !== 'http:') return
    for (const type of ['beforeunload', 'pagehide', 'pageshow', 'keydown']) {
      window.addEventListener(type, event => {
        const events = JSON.parse(sessionStorage.getItem(key) ?? '[]')
        events.push({ type, trusted: event.isTrusted, persisted: event.persisted, time: Date.now() })
        sessionStorage.setItem(key, JSON.stringify(events))
      })
    }
  }, lifecycleKey)
  try {
    await Promise.all([
      page.waitForResponse(response =>
        new URL(response.url()).pathname === '/api/v1/auth/events' && response.ok()),
      waitForRead(() => page.goto(origin + '/dashboard/#' + ROUTE.lanes)),
    ])
    const ready = page.getByTestId('lanes-spotlight-card-dawn')
    await ready.waitFor()
    assert.equal(await page.locator('.ap-shell').getAttribute('data-mobile'), String(size === 'phone'))

    // Positive control: the same frame in an active tab reads the feed.
    // Let the real cache expire so it cannot hide an unwanted request.
    await sleepInDocument(cacheLifetime + burstDelay)
    phase = 'active'
    await waitForRead(notify, 4 * burstDelay)
    await sleepInDocument(cacheLifetime + burstDelay)
    assert.deepEqual(requests.map(row => row.phase), ['initial', 'active'])
    note('cache-expired')

    // Model the interval between hiding the old document and restoring
    // it. Keep its stream and timers running, even after a trusted key.
    phase = 'away'
    await page.evaluate(() => {
      window.dispatchEvent(new Event('beforeunload'))
      window.dispatchEvent(Object.assign(new Event('pagehide'), { persisted: true }))
    })
    note('pagehide')
    notify()
    notify()
    await page.keyboard.press('Shift')
    await sleepInDocument(2 * burstDelay)
    note('two-schedule-events-and-key-while-away')
    assert.equal(requests.length, 2, 'No schedule request while the document is away')

    // No fresh event is sent here. Require the next read well before the
    // first one-minute periodic refresh, even if the fixture goes quiet.
    phase = 'restored'
    await waitForRead(() => page.evaluate(() => {
      window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
      window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
    }), 4 * burstDelay)
    await sleepInDocument(2 * burstDelay)
    note('after-second-pageshow')
    assert.deepEqual(requests.map(row => row.phase), ['initial', 'active', 'restored'])
    await capture(page, size + '-notification-restored')

    // Exercise a real navigation as well. Record native lifecycle events
    // separately so the replay above is never reported as a bfcache hit.
    phase = 'reload'
    await waitForRead(() => page.reload())
    await ready.waitFor()
    await page.waitForFunction(key => JSON.parse(sessionStorage.getItem(key) ?? '[]')
      .filter(entry => entry.type === 'pageshow' && entry.trusted).length >= 2, lifecycleKey)
    const events = await readLifecycle()
    assert(events.some(event => event.type === 'pagehide' && event.trusted))
    assert.deepEqual(events.filter(event => !event.trusted && event.persisted).map(event => event.type),
      ['pagehide', 'pageshow', 'pageshow'])
    assert.deepEqual(requests.map(row => row.phase), ['initial', 'active', 'restored', 'reload'])
    note('native-reload-complete')
    const evidence = { feed, size, cacheLifetime, burstDelay, steps, requests, events }
    await writeFile(join(directory, size + '-notification-navigation.json'), JSON.stringify(evidence, null, 2))
    console.info('SCHEDULE_NAVIGATION', JSON.stringify(evidence))
  } finally {
    console.info('SCHEDULE_REQUESTS', size, JSON.stringify(requests))
    page.off('request', record)
  }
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
  await resizeDashboard(page, { width: 320, height: 568 })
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
  await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
  await checkLanesControls(page, { singleRow: false })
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

function recordFailure(journey, stage, error) {
  const failure = [engine.name(), stage, journey, error instanceof Error ? error.stack : String(error)].join(' ')
  console.error(failure)
  errors.push(failure)
}

async function scenario(origin, mobile, journey, { route, sheets } = {}) {
  const size = mobile ? 'phone' : 'desktop'
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const deviceScaleFactor = journey === 'design-near-twice' ? 2 : 1
  // Firefox takes the touch viewport directly, without mobile meta-viewport emulation.
  const context = await browser.newContext({ viewport, screen: viewport, hasTouch: mobile, isMobile: mobile && engine !== firefox,
    deviceScaleFactor,
    reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul' })
  let crashed = false
  let closing = false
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
    const label = [engine.name(), size, journey].join(' ')
    page.once('crash', () => {
      crashed = true
      errors.push(label + ' crashed at ' + new Date().toISOString())
    })
    page.once('close', () => {
      if (!closing) errors.push(label + ' closed before teardown at ' + new Date().toISOString())
    })
    page.on('pageerror', error => {
      console.error('Page error', label, error.message)
      errors.push(label + ': ' + error)
    })
    // Keep the timing of interrupted reads alongside the actual navigation.
    // A cancelled request and an exception in the document are distinct.
    if (journey === 'gallery') {
      page.on('domcontentloaded', () => console.info('Document ready', label, Date.now()))
      page.on('requestfailed', request => {
        const url = new URL(request.url())
        const name = graphqlOperation(url, { body: request.postData() }) ?? url.pathname
        console.info('Interrupted request', label, name, request.timing().startTime, request.failure()?.errorText)
      })
    }
    if (journey === 'notification-navigation') return await checkNotificationDeparture(page, origin, size)
    if (journey === 'approval-notice') return await checkApprovalNotice({ page, origin, size, capture })
    if (journey === 'palette-studio') return await checkStudioPalettes({ page, origin, size, capture, notify: fixtures.notifyDataset })
    if (journey === 'design') return await checkDesignBoard({ page, origin, size, capture })
    if (journey === 'design-flow') return await checkDesignFlow({ page, origin, size, capture })
    if (journey === 'design-example') return await checkFlowExample({ page, directory, capture })
    if (journey === 'design-question') return await checkDesignQuestion({ page, origin, size, capture, sheets })
    if (journey.startsWith('design-near')) return await checkDesignNear({ page, origin, size, journey, capture, deviceScaleFactor })
    const trigger = page.locator('.dl-trigger')
    const dialog = page.locator('[role=dialog].dl-gallery')
    const option = id => dialog.locator(`[data-theme-option="${id}"]`)
    const choose = async id => {
      await trigger.click()
      await option(id).click()
      await dialog.waitFor({ state: 'detached' })
      assert(await trigger.evaluate(button => document.activeElement === button), 'Restore focus')
    }
    const visit = async (path, selector, follow) => {
      if (follow) await follow(page, path)
      else await page.evaluate(address => { location.hash = address }, path)
      await page.locator('.ap-main:not([aria-busy]) ' + selector).first().waitFor()
    }
    if (journey === 'choices') return await checkWorkshopChoices({ page, capture, size, origin })
    if (journey === 'flows') await withFlowReadings(page, origin)
    const listening = journey === 'study' ? Promise.all(
      ['/api/v1/auth/events', '/api/v1/lane-addons/asks'].map(path =>
        page.waitForResponse(response => new URL(response.url()).pathname === path && response.ok())),
    ) : null
    await Promise.all([page.goto(origin + '/dashboard/#' + ROUTE.lanes), listening])
    const filter = page.getByTestId('lanes-filter-input')
    const dawn = page.getByTestId('lanes-spotlight-card-dawn')
    await dawn.waitFor()
    assert.equal(await page.locator('.ap-shell').getAttribute('data-mobile'), String(mobile))
    if (journey === 'patch-plan') return await checkPatchPlan({ page, origin, mobile, capture })
    if (journey === 'approval-route') return await checkApprovalRoute({ page, origin, size, capture })
    if (journey === 'flows') return await checkFlowOrders(page, capture)
    if (journey === 'palettes') {
      // Start without toast notifications or saved files from the route tour.
      const folder = join(directory, 'routes', size)
      await mkdir(folder, { recursive: true })
      return await checkCustomPalettes(page, choose, size, capture, folder)
    }
    if (journey === 'conversation') {
      await checkConversations({ page, mobile, size, visit, choose, capture })
      return
    }
    if (!mobile && await page.locator('.ap-rail[data-expanded=false]').count()) await page.locator('.ap-rail-toggle').click()
    if (journey === 'study') {
      await checkStudy({ page, mobile, choose, capture, notify: fixtures.notifyDataset })
      return
    }
    if (journey === 'saved') {
      const saved = await checkSavedThemes(page, choose, dawn, mobile, name =>
        capture(page, size + '-saved-' + name))
      await writeFile(join(directory, size + '-saved.json'), JSON.stringify(saved, null, 2))
      console.info(label, saved.length, 'choices survived reload without a URL override')
      return
    }
    if (route) return await route(page, choose)
    if (journey === 'studio' || journey === 'editor') {
      await visit(ROUTE.accountProfile, '[data-testid=account-appearance]')
      return await checkMusicScore(page, choose, directory, size, journey)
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

    const extension = await checkExtension(page, choose)
    await writeFile(join(directory, size + '-extension.json'), JSON.stringify(extension, null, 2))
    console.info('Late-mounted shadow root and shared card follow the same themes', size, extension.length)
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
    await setContrast(page, 'more')
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await setContrast(page, 'no-preference')
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, schedulePicture)
    await page.emulateMedia({ forcedColors: 'active' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ forcedColors: 'none' })
    await page.waitForFunction(id => document.documentElement.dataset.dashboardLook === id, schedulePicture)
    await inspectSchedule(page, mobile, () => capture(page, size + '-schedule-zone'))

    if (!mobile) {
      for (const [path, selector, id, follow] of [
        [ROUTE.keepers, '.kp-msg[data-role="assistant"]', 'cult'],
        [ROUTE.knowledgeBoard, boardArticleSelector, 'glass'],
        [ROUTE.pulse, '.pulse-kpi-value[data-absent="false"]', 'btop', followGlassLink],
        [ROUTE.models, '[data-testid=models-order][data-order=main]', 'machine'],
        [settingsPagePath('records'), '[data-field-key="server.log_level"] select', 'ink'],
        [ROUTE.accountProfile, '[data-testid=account-sessions-panel] [data-session-id]', 'glass'],
      ]) {
        await visit(path, selector, follow)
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
    for (const theme of COLOR_THEMES) {
      await choose(theme)
      assert.equal((await inspect(page, mobile)).selected, null)
    }
    await choose('dark')
    assert.equal((await inspect(page, mobile)).background, original.background)
    await visit(ROUTE.lanes, '.ln-spot-card')
    await capture(page, size + '-default')
    if (mobile) await checkNarrowBar(page)
    console.info(size, 'selected, navigated, reloaded, restored')
  } catch (error) {
    const [page] = context.pages()
    if (page && !crashed && !page.isClosed()) {
      try {
        await capture(page, size + '-' + journey + '-failure')
      } catch (captureError) {
        console.error('Could not capture the failed scenario', captureError)
      }
    }
    throw error
  } finally {
    closing = true
    await context.close()
  }
}

try {
  const local = { host: '127.0.0.1', port: 0 }
  if (values.built) {
    vite = await preview({ preview: local, logLevel: 'error' })
  } else {
    vite = await createServer({ server: { ...local, hmr: false, watch: null }, logLevel: 'error' })
    await vite.listen()
  }
  const origin = `http://127.0.0.1:${vite.httpServer.address().port}`
  // The default headless shell receives pushes but denies notifications.
  // Share the full browser process, with a fresh context for each journey.
  const testPush = values.built && engine === chromium
  const channel = testPush ? 'chromium' : undefined
  browser = await engine.launch({ headless: !values.headed, channel })
  const runtime = {
    browser: engine.name(), channel, version: browser.version(), platform: process.platform, arch: process.arch,
    built: Boolean(values.built), headed: Boolean(values.headed),
  }
  console.info('Theme browser', runtime)
  await writeFile(join(directory, 'browser.json'), JSON.stringify(runtime, null, 2))
  // The built worker is a separate entry point. Keep it out of every
  // screenshot context and use Chromium's local push event for this check.
  if (testPush) {
    try {
      await checkClosedWaitPush(browser, origin)
    } catch (error) {
      recordFailure('wait-push', 'closed dashboard', error)
    }
  }
  for (const journey of [
    'notification-navigation',
    'approval-notice',
    'approval-route',
    'palette-studio',
    'patch-plan',
    'study',
    'conversation',
    'flows',
    'design',
    'design-flow',
    'design-example',
    'design-question',
    'design-near',
    'design-near-twice',
    'choices',
    'gallery',
    'saved',
    'palettes',
    'studio',
    'editor',
    'routes',
  ]) {
    // A failure to prepare the shared pictures is one failure. Readers have separate contexts and answers.
    let sheets
    if (journey === 'design-question') {
      try {
        sheets = await drawQuestionSheets(browser)
      } catch (error) {
        recordFailure(journey, 'drawing', error)
        continue
      }
    }
    for (const mobile of journey === 'flows' || journey === 'design-example' ? [false] : [false, true]) {
      try {
        if (journey === 'routes') {
          const size = mobile ? 'phone' : 'desktop'
          const withView = (id, check) => scenario(origin, mobile, id, { route: check })
          await checkRoutes({ withView, size, directory, capture, errors })
          await withView('connector-issues', page => checkIssueTargets({ page, origin, mobile, capture }))
        } else {
          await scenario(origin, mobile, journey, { sheets })
        }
      } catch (error) {
        recordFailure(journey, mobile ? 'phone' : 'desktop', error)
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
