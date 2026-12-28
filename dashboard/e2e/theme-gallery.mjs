// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One browser process. Each journey and viewport has its own storage and media.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { chromium, firefox, webkit } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES, THEMES } from '../src/lib/appearance-names.ts'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { checkChooser, checkNarrowChooser, checkSavedThemes, chooseWithMotion } from './theme-chooser.mjs'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkConversations } from './theme-conversations.mjs'
import { checkDesignBoard } from './theme-design-board.mjs'
import { checkDesignQuestion } from './theme-design-question.mjs'
import { checkDesignNear } from './theme-design-near.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes } from './theme-palette-check.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { checkWorkshopChoices } from './theme-workshop-choices.mjs'
import { boardArticleSelector, checkRoutes } from './theme-routes.mjs'
import { checkStudy } from './theme-study.mjs'
import { checkPatchPlan } from './theme-patch-plan.mjs'
import { checkExtension, inspect, checkButton, checkLanesControls, resizeDashboard, setContrast } from './theme-inspection.mjs'
import { inspectSchedule } from './schedule-inspection.mjs'
import { checkMusicScore } from './theme-music-score.mjs'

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

async function scenario(origin, mobile, journey, route) {
  const size = mobile === 'compact' ? 'compact' : mobile ? 'phone' : 'desktop'
  const viewport = mobile === 'compact' ? {width:320,height:720} : mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  mobile = Boolean(mobile)
  const deviceScaleFactor = journey === 'design-near-twice' ? 2 : 1
  // Firefox takes the touch viewport directly, without mobile meta-viewport emulation.
  const context = await browser.newContext({ viewport, screen: viewport, hasTouch: mobile, isMobile: mobile && engine !== firefox,
    deviceScaleFactor,
    reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul' })
  let crashed = false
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
    page.once('crash', () => { crashed = true })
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
    if (journey === 'design') return await checkDesignBoard({ page, origin, size, capture })
    if (journey === 'design-question') return await checkDesignQuestion({ page, origin, size, capture })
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
    const visit = async (path, selector) => {
      await page.evaluate(address => { location.hash = address }, path)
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
    if (journey.startsWith('issue-')) {
      page.setDefaultTimeout(15000)
      const theme = journey.slice('issue-'.length)
      const label = size + '-' + theme
      const items = ['alpha', 'beta', 'gamma', 'delta', 'epsilon', 'zeta', 'eta', 'theta', 'iota'].map((repo, i) => ({
        number: 12, title: repo + ' 프로젝트에서 같은 번호로 열린 이슈의 상태와 상세 링크 확인하기',
        html_url: 'https://github.com/example/' + repo + '/issues/12',
        ...(i === 2 ? { user: { login: 'example', avatar_url: 'https://avatars.githubusercontent.com/u/10?v=4' } } : {}),
        body: repo + '의 검토 내용', state: i === 1 ? 'closed' : 'open',
      }))
      await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/dawn/chat/history/page', route => {
        const now = Math.floor(Date.now() / 1000)
        return route.fulfill({ json: { has_more: false, next_cursor: null, messages: [
          { id: 'ask', role: 'user', ts: now - 15, speaker_authority: 'owner', content: '내가 열어 둔 이슈를 찾아 주세요.' },
          { id: 'hits', role: 'tool', ts: now - 10, tool_call_name: 'github_search_issues', status: 'ok',
            tool_output: { items, total_count: items.length }, content: JSON.stringify({ items }) },
          { id: 'answer', role: 'assistant', ts: now - 5, content: '담당 이슈를 모았어요.' },
        ] } })
      })
      const press = locator => mobile ? locator.tap() : locator.click()
      const scan = page.locator('.kp-chat-main .cr-scan-card')
      const rows = scan.locator('.cr-scan-item')
      const toggle = repo => scan.locator('.cr-scan-toggle').filter({ hasText: repo })
      const detail = scan.locator('a.cr-scan-ext')
      const measure = async state => {
        await page.evaluate(() => document.fonts.ready)
        const check = await scan.evaluate(el => {
          const root = document.documentElement
          const clicks = [...el.querySelectorAll('button, a')]
          const rects = clicks.map(control => control.getBoundingClientRect())
          return {
            theme: root.dataset.theme ?? 'dark', width: innerWidth,
            scroll: root.scrollWidth - root.clientWidth, card: el.scrollWidth - el.clientWidth,
            outside: rects.filter(r => r.left < -1 || r.right > innerWidth + 1 || r.width === 0).length,
            overlaps: rects.filter((r, i) => rects.slice(i + 1).some(s =>
              Math.min(r.right,s.right) - Math.max(r.left,s.left) > 1 &&
              Math.min(r.bottom,s.bottom) - Math.max(r.top,s.top) > 1)).length,
          }
        })
        console.info('Issues', label, state, JSON.stringify(check))
        await capture(page, label + '-' + state)
        assert.equal(check.theme, theme)
        assert.equal(check.width, viewport.width)
        assert.equal(check.outside + check.overlaps, 0)
        assert(check.scroll <= 1 && check.card <= 1)
      }
      await choose(theme)
      if (mobile) {
        const row = '[data-keeper-pane=list] .kp-roster-row[data-keeper=dawn]'
        await visit(ROUTE.keepers, row)
        await page.locator(row).tap()
      } else {
        await visit(keeperPath('dawn', 'chat'), '.kp-chat-main')
      }
      await page.getByTestId('chat-tool-card').first().waitFor()
      console.info(label, 'chat tools', (await page.getByTestId('chat-tool-card').first().innerText()).slice(0,210))
      await scan.waitFor()
      assert.equal(await rows.count(), 8)
      if (mobile) {
        const title = toggle('alpha').locator('.cr-scan-title')
        const hit = async () => {
          await title.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
          await page.evaluate(() => document.fonts.ready)
          return title.evaluate(el => {
            const bounds = el.getBoundingClientRect()
            const range = document.createRange()
            range.selectNodeContents(el.firstElementChild)
            const text = range.getClientRects()[0]
            let other = 0, misplaced = null
            const own = el.closest('button')
            const y = Math.ceil(Math.max(text.top,bounds.top)) + 1
            for (let x = Math.floor(Math.min(text.right,bounds.right))-2; x > Math.max(text.left,bounds.left); x--) {
              const found = document.elementFromPoint(x,y)?.closest('button')
              if (found !== own) {
                other++
                if (!misplaced) misplaced = {x, y, button:found?.className}
              }
            }
            return {other, misplaced, sample:{x: Math.floor(Math.min(text.right,bounds.right))-2,y}}
          })
        }
        // Recreate only the previous mobile grid positions, then remove them.
        const old = await page.addStyleTag({content: `
          .ap-shell[data-mobile=true] .cr-scan-toggle {grid-column:1 / -1}
          .ap-shell[data-mobile=true] .cr-scan-row :is(.cr-status-pill,.cr-scan-person) {grid-row:1;z-index:1}
          .ap-shell[data-mobile=true] .cr-scan-row :is(.cr-status-pill,.cr-scan-person) {min-width:auto}
        `})
        const before = await hit()
        if (before.misplaced) {
          await page.touchscreen.tap(before.misplaced.x, before.misplaced.y)
          const action = await page.evaluate(() => ({
            disclosure: !!document.querySelector('.cr-scan-detail'),
            filter: !!document.querySelector('.cr-scan-filter'),
          }))
          console.info('Previous grid touch', label, JSON.stringify({before,action}))
          if (action.filter) await press(page.getByRole('button', {name:'필터 해제',exact:true}))
          if (action.disclosure) await press(toggle('alpha'))
        } else console.info('Previous grid hit', label, JSON.stringify(before))
        await old.evaluate(el=>el.remove())
        const after = await hit()
        console.info('Product grid hit',label, JSON.stringify(after))
        assert.equal(after.other,0)
        await page.touchscreen.tap(after.sample.x, after.sample.y)
        await detail.waitFor()
        assert.equal(await detail.getAttribute('href'), items[0].html_url)
        assert.equal(await page.locator('.cr-scan-filter').count(), 0)
        await press(toggle('alpha'))
        await detail.waitFor({ state: 'detached' })
      }
      const more = page.getByRole('button', { name: '나머지 1건 보기' })
      await press(more)
      await toggle('iota').waitFor()
      assert.equal(await rows.count(), 9)
      if (mobile) await press(toggle('alpha'))
      else await toggle('alpha').press('Enter')
      await detail.waitFor()
      assert.equal(await detail.getAttribute('href'), items[0].html_url)
      await detail.scrollIntoViewIfNeeded()
      await measure('opened')
      await press(scan.getByRole('button', { name: 'closed', exact: true }))
      await toggle('alpha').waitFor({ state: 'detached' })
      assert.equal(await rows.count(), 1)
      assert.equal(await toggle('beta').getAttribute('aria-expanded'), 'false')
      assert.equal(await detail.count(), 0)
      await press(toggle('beta'))
      await detail.waitFor()
      assert.equal(await detail.getAttribute('href'), items[1].html_url)
      await detail.scrollIntoViewIfNeeded()
      await measure('filtered')
      await press(page.getByRole('button', { name: '필터 해제', exact: true }))
      await toggle('alpha').waitFor()
      assert.equal(await rows.count(), 8)
      assert.equal(await toggle('alpha').getAttribute('aria-expanded'), 'false')
      assert.equal(await detail.getAttribute('href'), items[1].html_url)
      await detail.scrollIntoViewIfNeeded()
      await measure('restored')
      return
    }
    if (journey === 'patch-plan') return await checkPatchPlan({ page, origin, mobile, capture })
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
  browser = await engine.launch({ headless: !values.headed })
  const runtime = {
    browser: engine.name(), version: browser.version(), platform: process.platform, arch: process.arch,
    built: Boolean(values.built), headed: Boolean(values.headed),
  }
  console.info('Theme browser', runtime)
  await writeFile(join(directory, 'browser.json'), JSON.stringify(runtime, null, 2))
  for (const journey of ['issue-light', 'issue-dark']) {
    for (const mobile of [false, true, 'compact']) {
      try {
        if (journey === 'routes') {
          const size = mobile ? 'phone' : 'desktop'
          const withView = (id, check) => scenario(origin, mobile, id, check)
          await checkRoutes({ withView, size, directory, capture, errors })
        } else {
          await scenario(origin, mobile, journey)
        }
      } catch (error) {
        const failure = [engine.name(), mobile ? 'phone' : 'desktop', journey,
          error instanceof Error ? error.stack : String(error)].join(' ')
        console.error(failure)
        errors.push(failure)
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
