// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One browser process. Each journey and viewport has its own storage and media.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import { parseArgs } from 'node:util'
import { chromium, firefox, webkit } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES, THEMES } from '../src/lib/appearance-names.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { checkChooser, checkNarrowChooser, checkSavedThemes, chooseWithMotion, followGlassLink } from './theme-chooser.mjs'
import { checkApprovalNotice } from './theme-approval-notice.mjs'
import { checkIssueTargets } from './connector-issue-touch.mjs'
import { checkConnectorRecords } from './connector-records.mjs'
import { checkSkillMarketplaces } from './skill-marketplaces.mjs'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkConversations } from './theme-conversations.mjs'
import { checkDelegatedReplies } from './keeper-delegation-reading.mjs'
import { checkRuntimeCache } from './runtime-cache-reading.mjs'
import { checkKeeperPrompt } from './keeper-prompt-reading.mjs'
import { checkKeeperServices } from './keeper-services.mjs'
import { checkStepRuns } from './keeper-step-run.mjs'
import { checkModelAccounts } from './model-accounts.mjs'
import { takeReadmePictures } from './readme-pictures.mjs'
import { checkDesignBoard } from './theme-design-board.mjs'
import { checkDesignByHand } from './theme-design-by-hand.mjs'
import { checkDesignFlow, checkFlowExample } from './theme-design-flow.mjs'
import { checkDesignProjects, drawProjectSheets } from './theme-design-projects.mjs'
import { checkDesignQuestion, drawQuestionSheets } from './theme-design-question.mjs'
import { checkDesignNear } from './theme-design-near.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkStudioPalettes } from './theme-studio.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { checkWorkshopChoices } from './theme-workshop-choices.mjs'
import { checkOwnPages } from './theme-workshop-own.mjs'
import { checkRadioProgrammes } from './theme-radio-programmes.mjs'
import { boardArticleSelector, checkRoutes, checkWebhookConditions } from './theme-routes.mjs'
import { checkStudy } from './theme-study.mjs'
import { checkWorld } from './theme-world.mjs'
import { checkWorldAccess } from './world-access.mjs'
import { checkAccountMenu } from './account-menu.mjs'
import { checkConstitution } from './theme-constitution.mjs'
import { checkMemoryJobs } from './theme-memory-jobs.mjs'
import { checkWorkflowToml } from './theme-workflow-toml.mjs'
import { checkPatchPlan } from './theme-patch-plan.mjs'
import { checkRackHandbook } from './theme-rack-handbook.mjs'
import { checkApprovalRoute } from './theme-approval-route.mjs'
import { checkRecipientRecovery } from './theme-recipient-recovery.mjs'
import { checkRackNames, withRackGoals } from './theme-rack.mjs'
import { checkGoalMeasurement } from './theme-goal-measurement.mjs'
import { writePatchbayExample } from '../fixtures/patchbay/export.ts'
import { checkPatchbayComparison, checkPatchbayExample } from './theme-patchbay-example.mjs'
import { checkRecipeExample } from './theme-patchbay-recipes.mjs'
import { checkCourse } from './theme-patchbay-course.mjs'
import { checkExtension, inspect, checkButton, checkLanesControls, resizeDashboard, setContrast } from './theme-inspection.mjs'
import { inspectSchedule } from './schedule-inspection.mjs'
import { checkMusicScore } from './theme-music-score.mjs'
import { checkClosedWaitPush } from './wait-push-language.mjs'
import { checkFirecracker, terminalFixture } from './theme-firecracker.mjs'
import { checkStage2Cmdk } from './stage2-cmdk-shortcuts.mjs'
import { checkStage3Observability } from './stage3-observability-workbench.mjs'
import { checkStage4IdeWorkbench } from './stage4-ide-workbench.mjs'

const { values } = parseArgs({ options: {
  constitution: { type: 'boolean' },
  built: { type: 'boolean' }, browser: { type: 'string', default: 'chromium' }, headed: { type: 'boolean' },
  journeys: { type: 'string', default: '' },
} })
const chromeChannel = values.browser === 'chrome'
const engine = chromeChannel
  ? chromium
  : [chromium, firefox, webkit].find(type => type.name() === values.browser)
assert(engine, 'Unknown Playwright browser: ' + values.browser)
const directory = join('..', 'artifacts', 'dashboard', 'looks', new Date().toISOString().replaceAll(':', '-'))
await mkdir(directory, { recursive: true })
console.info('Captures', directory)
const fixtures = await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET = fixtures.origin
let vite
let browser
const errors = []

// A page that is stuck may keep its context and its browser from closing.
async function closeOrLeave(opened) {
  const left = wait(10_000, 'left', { ref: false })
  if (await Promise.race([opened.close(), left]) === 'left') console.error('Left a browser that did not close')
}

async function capture(page, name, { keepMotion = false } = {}) {
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  return page.screenshot({ path: join(directory, name + '.png'), animations: keepMotion ? 'allow' : 'disabled' })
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

async function scenario(origin, mobile, journey, { route, sheets, example } = {}) {
  const size = mobile ? 'phone' : 'desktop'
  const label = [engine.name(), size, journey].join(' ')
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const deviceScaleFactor = journey === 'design-near-twice' ? 2 : journey === 'readme' ? (mobile ? 3 : 2) : 1
  // Firefox takes the touch viewport directly, without mobile meta-viewport emulation.
  const context = await browser.newContext({ viewport, screen: viewport, hasTouch: mobile, isMobile: mobile && engine !== firefox,
    deviceScaleFactor,
    reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul' })
  let crashed = false
  let closing = false
  try {
    // Playwright's serviceWorkers:block injects a navigator.serviceWorker
    // read even into sandboxed srcdoc frames. Keep those opaque and stop
    // workers at the script request in each fresh context instead. In
    // Chromium, context's `serviceworker` event can fire on target attach
    // before `route.abort()` cancels `/dashboard/sw.js`, so we verify at
    // teardown that `navigator.serviceWorker.getRegistrations()` is empty.
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin === origin && url.pathname === DASHBOARD_WORKER_URL) {
        // App startup registers the dashboard SW automatically; abort cleanly
        // so preview contexts stay isolated without recording an error.
        return route.abort()
      }
      if (url.origin !== origin) {
        errors.push('Unexpected request outside the preview: ' + url.pathname)
        return route.abort()
      }
      return route.continue()
    })
    const page = await context.newPage()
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
    if (journey === 'workflow-toml') return await checkWorkflowToml({ page, origin, size, capture })
    if (journey === 'runtime-cache') return await checkRuntimeCache({ page, origin, size, capture })
    if (journey === 'model-accounts') return await checkModelAccounts({ page, origin, size, capture })
    if (journey === 'keeper-roster-pin') {
      // The pin itself can preload the wall on hover or focus. Keep those
      // requests pending until the mouse click and its state change finish.
      const wallAsset = /\/keeper-split-wall(?:-[^/]+)?\.(?:js|css|ts)(?:\?|$)/
      let releaseWall
      const wallMayLoad = new Promise(resolve => { releaseWall = resolve })
      await page.route(wallAsset, async route => {
        await wallMayLoad
        await route.continue()
      })
      try {
        await page.goto(origin + '/dashboard/#' + ROUTE.keepers)
        const pin = page.getByTestId('keeper-pin-btn-dawn')
        await Promise.all([
          page.waitForRequest(wallAsset, { timeout: 5000 }),
          pin.click({ timeout: 5000 }),
        ])
        await page.getByTestId('keeper-pin-btn-dawn').and(page.locator('[aria-pressed="true"]')).waitFor({ timeout: 5000 })
        console.info('Keeper roster pin clicked before Split Wall loaded', size)
      } finally {
        releaseWall()
      }
      return
    }
    if (journey === 'keeper-prompt') return await checkKeeperPrompt({ page, origin, size, capture, notify: fixtures.notifyDataset })
    if (journey === 'approval-notice') return await checkApprovalNotice({ page, origin, size, capture })
    if (journey === 'palette-studio') return await checkStudioPalettes({ page, origin, size, capture, notify: fixtures.notifyDataset })
    if (journey === 'design') return await checkDesignBoard({ page, origin, size, capture })
    if (journey === 'design-by-hand') return await checkDesignByHand({ page, origin, size, capture })
    if (journey === 'design-flow') return await checkDesignFlow({ page, origin, size, capture })
    if (journey === 'design-example') return await checkFlowExample({ page, directory, capture })
    if (journey === 'patchbay-example') return await checkPatchbayExample({ page, example, size, capture })
    if (journey === 'patchbay-recipes') return await checkRecipeExample({ page, example, size, capture })
    if (journey === 'patchbay-comparison') return await checkPatchbayComparison({ page, example, size, capture })
    if (journey === 'design-question') return await checkDesignQuestion({ page, origin, size, capture, sheets })
    if (journey === 'design-projects') return await checkDesignProjects({ page, origin, size, capture, sheets })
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
    if (journey === 'keeper-services') return await checkKeeperServices({ page, origin, size, capture, choose })
    const visit = async (path, selector, follow) => {
      if (follow) await follow(page, path)
      else await page.evaluate(address => { location.hash = address }, path)
      await page.locator('.ap-main:not([aria-busy]) ' + selector).first().waitFor()
    }
    if (journey === 'world') return await checkWorld({ page, origin, size, capture, choose,
      notify: fixtures.notifyDataset, streamPost: fixtures.streamPost, pauseObserver: fixtures.pauseObserver })
    if (journey === 'readme') return await takeReadmePictures({ page, origin, size, directory, choose,
      notify: fixtures.notifyDataset, streamPost: fixtures.streamPost, pauseObserver: fixtures.pauseObserver })
    if (journey === 'constitution') return await checkConstitution({ page, origin, size, capture, choose, notifyBoard: fixtures.notifyBoard })
    if (journey === 'memory-jobs') return await checkMemoryJobs({ page, origin, size, capture, notify: fixtures.notifyDataset })
    if (journey === 'goal-measurement') return await checkGoalMeasurement({ page, origin, size, capture })
    if (journey === 'world-access') return await checkWorldAccess({ page, origin, size, capture })
    if (journey === 'account-menu') return await checkAccountMenu({ page, origin, size, capture })
    if (journey === 'choices') return await checkWorkshopChoices({ page, capture, size, origin })
    if (journey === 'own-pages') return await checkOwnPages({ page, capture, size, origin })
    if (journey === 'radio-programmes') return await checkRadioProgrammes({ page, capture, size, origin })
    if (journey === 'delegate-replies') return await checkDelegatedReplies({ page, origin, size, capture })
    if (journey === 'step-run') return await checkStepRuns({ page, origin, size, capture })
    if (journey === 'connector-records') return await checkConnectorRecords({ page, origin, size, capture, choose })
    if (journey === 'skill-marketplaces') return await checkSkillMarketplaces({ page, origin, size, capture, choose })
    if (journey === 'stage2-cmdk') return await checkStage2Cmdk({ page, origin, size, capture })
    if (journey === 'stage3-observability') return await checkStage3Observability({ page, origin, size, capture, choose })
    if (journey === 'stage4-ide-workbench') return await checkStage4IdeWorkbench({ page, origin, size, capture })
    const terminal = journey === 'firecracker' ? await terminalFixture(page) : null
    const addApprovalGate = journey === 'flows' ? await withFlowReadings(page, origin) : null
    const listening = journey === 'study' ? Promise.all(
      ['/api/v1/auth/events', '/api/v1/lane-addons/asks'].map(path =>
        page.waitForResponse(response => new URL(response.url()).pathname === path && response.ok())),
    ) : null
    if (journey === 'rack-names') await withRackGoals(page, origin)
    await Promise.all([page.goto(origin + '/dashboard/#' + ROUTE.lanes), listening])
    const filter = page.getByTestId('lanes-filter-input')
    const dawn = page.getByTestId('lanes-spotlight-card-dawn')
    await dawn.waitFor()
    for (const marked of ['html', '.ap-shell'])
      assert.equal(await page.locator(marked).getAttribute('data-mobile'), String(mobile))
    if (journey === 'patch-plan') return await checkPatchPlan({ page, origin, mobile, capture })
    if (journey === 'recipient-recovery') return await checkRecipientRecovery({ page, origin, size, capture })
    if (journey === 'rack-handbook') return await checkRackHandbook({ page, size, capture, choose, visit })
    if (journey === 'approval-route') return await checkApprovalRoute({ page, origin, size, capture, choose, notify: fixtures.notifyDataset })
    if (journey === 'rack-names') return await checkRackNames({ page, origin, size, capture, choose })
    if (journey === 'webhook-conditions') return await checkWebhookConditions({ page, size, capture, visit })
    if (journey === 'patchbay-course') return await checkCourse({ page, size, capture })
    if (journey === 'flows') return await checkFlowOrders(page, capture, addApprovalGate)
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
    if (journey === 'firecracker') return await checkFirecracker({ page, size, capture, choose, terminal })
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
    if (!crashed) {
      for (const openPage of context.pages()) {
        if (openPage.isClosed()) continue
        try {
          if (new URL(openPage.url()).origin !== origin) continue
          const swCount = await openPage.evaluate(async () => {
            if (!('serviceWorker' in navigator)) return 0
            return (await navigator.serviceWorker.getRegistrations()).length
          })
          if (swCount > 0) {
            errors.push(`Unexpected registered service worker in theme preview (${label}: ${swCount})`)
          }
        } catch {
          // Page may be closing or navigating away from origin during teardown.
        }
      }
    }
    closing = true
    await closeOrLeave(context)
  }
}

// A browser can fetch its worker script outside Playwright's route handler.
// Serve the built worker only during the push test, including for journeys
// that open their own contexts (such as Music Studio).
let testingPush = false
const isolateWorker = {
  name: 'theme-preview-worker',
  configurePreviewServer(server) {
    server.middlewares.use((request, response, next) => {
      if (!testingPush && request.url.split('?')[0] === DASHBOARD_WORKER_URL) {
        response.writeHead(404, { 'Cache-Control': 'no-store' }).end()
        return
      }
      next()
    })
  },
}

try {
  const local = { host: '127.0.0.1', port: 0 }
  if (values.built) {
    vite = await preview({ preview: local, plugins: [isolateWorker], logLevel: 'error' })
  } else {
    vite = await createServer({ server: { ...local, hmr: false, watch: null }, logLevel: 'error' })
    await vite.listen()
  }
  const origin = `http://127.0.0.1:${vite.httpServer.address().port}`
  // The default headless shell receives pushes but denies notifications.
  // Share the full browser process, with a fresh context for each journey.
  const testPush = values.built && engine === chromium && !values.constitution
  const channel = chromeChannel ? 'chrome' : testPush ? 'chromium' : undefined
  browser = await engine.launch({ headless: !values.headed, channel })
  // The built worker is a separate entry point. Keep it out of every
  // screenshot context and use Chromium's local push event for this check.
  if (testPush) {
    try {
      testingPush = true
      await checkClosedWaitPush(browser, origin)
    } catch (error) {
      recordFailure('wait-push', 'closed dashboard', error)
    } finally {
      testingPush = false
    }
  }
  if (values.built) {
    const worker = await fetch(origin + DASHBOARD_WORKER_URL, { method: 'HEAD' })
    assert.equal(worker.status, 404, 'The preview server must keep the push worker out of screenshot contexts')
  }
  // Walked in this order. --journeys chooses some of them, and a name after a minus sign leaves that one out.
  const journeys = [
    'keeper-prompt',
    'keeper-roster-pin',
    'keeper-services',
    'model-accounts',
    'world',
    'constitution',
    'memory-jobs',
    'world-access',
    'account-menu',
    'approval-notice',
    'approval-route',
    'rack-handbook',
    'recipient-recovery',
    'rack-names',
    'connector-records',
    'patchbay-example',
    'patchbay-recipes',
    'patchbay-course',
    'patchbay-comparison',
    'palette-studio',
    'patch-plan',
    'study',
    'conversation',
    'delegate-replies',
    'step-run',
    'flows',
    'design',
    'design-by-hand',
    'design-flow',
    'design-example',
    'design-question',
    'design-projects',
    'design-near',
    'design-near-twice',
    'choices',
    'own-pages',
    'gallery',
    'saved',
    'palettes',
    'studio',
    'editor',
    'routes',
  ]
  // The comparison shows the pictures that these take.
  const sources = { 'patchbay-comparison': ['approval-route', 'rack-names'] }
  const given = values.journeys.split(/\s+/).filter(Boolean)
  const names = given.filter(name => !name.startsWith('-'))
  const leftOut = given.filter(name => name.startsWith('-')).map(name => name.slice(1))
  // Targeted operator check. The scheduled gallery still covers the empty
  // Sandboxes preflight in the route tour without provisioning any worker.
  if (names.includes('workflow-toml')) journeys.push('workflow-toml')
  if (names.includes('runtime-cache')) journeys.push('runtime-cache')
  if (names.includes('firecracker')) journeys.push('firecracker')
  if (names.includes('skill-marketplaces')) journeys.push('skill-marketplaces')
  if (names.includes('webhook-conditions')) journeys.push('webhook-conditions')
  if (names.includes('goal-measurement')) journeys.push('goal-measurement')
  if (names.includes('radio-programmes')) journeys.push('radio-programmes')
  if (names.includes('readme')) journeys.push('readme')
  if (names.includes('stage2-cmdk')) journeys.push('stage2-cmdk')
  if (names.includes('stage3-observability')) journeys.push('stage3-observability')
  if (names.includes('stage4-ide-workbench')) journeys.push('stage4-ide-workbench')
  assert.deepEqual([...names, ...leftOut].filter(name => !journeys.includes(name)), [],
    'Unknown journeys. Choose from ' + journeys.join(' '))
  const chosen = new Set(names.flatMap(name => [name, ...(sources[name] ?? [])]))
  const walked = journeys.filter(name =>
    values.constitution ? name === 'constitution' : (chosen.size === 0 || chosen.has(name)) && !leftOut.includes(name),
  )
  assert(walked.length > 0, 'Nothing is left to walk in: ' + values.journeys)
  const runtime = {
    browser: engine.name(), channel, version: browser.version(), platform: process.platform, arch: process.arch,
    built: Boolean(values.built), headed: Boolean(values.headed), journeys: walked,
  }
  console.info('Theme browser', runtime)
  await writeFile(join(directory, 'browser.json'), JSON.stringify(runtime, null, 2))
  // Every journey called patchbay-… opens this page.
  let patchbayFiles
  if (walked.some(name => name.startsWith('patchbay-'))) {
    try {
      patchbayFiles = await writePatchbayExample(directory)
    } catch (error) {
      recordFailure('patchbay-example', 'export', error)
    }
  }
  for (const journey of walked) {
    // A failure to prepare the shared pictures is one failure. Readers have separate contexts and answers.
    let sheets
    let example
    if (journey === 'patchbay-recipes') {
      if (!patchbayFiles) continue
      example = patchbayFiles.file
    }
    if (journey === 'patchbay-example' || journey === 'patchbay-comparison') {
      if (!patchbayFiles) continue
      try {
        example = journey === 'patchbay-example' ? patchbayFiles.file : await patchbayFiles.writeComparison()
      } catch (error) {
        recordFailure(journey, 'export', error)
        continue
      }
    }
    const drawSheets = { 'design-question': drawQuestionSheets, 'design-projects': drawProjectSheets }[journey]
    if (drawSheets) {
      try {
        sheets = await drawSheets(browser)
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
          await scenario(origin, mobile, journey, { sheets, example })
        }
      } catch (error) {
        recordFailure(journey, mobile ? 'phone' : 'desktop', error)
      }
    }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  if (browser) await closeOrLeave(browser)
  fixtures.close()
  await vite?.close()
}
