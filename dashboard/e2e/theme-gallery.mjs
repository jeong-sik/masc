// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One Chromium process. Each viewport has its own storage, media and session.
import assert from 'node:assert/strict'
import { mkdir, readFile, readdir } from 'node:fs/promises'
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
import { checkConversations, readChat } from './theme-conversations.mjs'
import { checkDesignBoard } from './theme-design-board.mjs'
import { checkDesignQuestion } from './theme-design-question.mjs'
import { checkDesignNear } from './theme-design-near.mjs'
import { checkFlowOrders, withFlowReadings } from './theme-flow-orders.mjs'
import { checkCustomPalettes, checkPaletteFiles } from './theme-palette-check.mjs'
import { checkWorkshop } from './theme-workshop.mjs'
import { checkWorkshopChoices } from './theme-workshop-choices.mjs'
import { boardArticleSelector, checkRoutes } from './theme-routes.mjs'
import { checkStudy } from './theme-study.mjs'
import { checkPatchPlan } from './theme-patch-plan.mjs'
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

// Additional manually dispatched test with two user-importable examples.
// Run the actual file picker, export, browser reload and the two chat surfaces.
const samples = 'fixtures/keeper-palette-samples'
const files = (await readdir(samples)).filter(name => name.endsWith('.json')).sort()
const examples = await Promise.all(files.map(async name => ({
  file: join(samples,name), palette: JSON.parse(await readFile(join(samples,name),'utf8')),
})))
async function checkPalette({ choose, page, origin, mobile, visit, size, trigger, dialog }) {
  for (const { file, palette } of examples) {
    const { id, name, base, background, panel, text, accent, action } = palette
    const selected = page.locator('html[data-local-palette="'+id+'"][data-dashboard-look="'+base+'"]')
    const chat = page.locator('.kp-chat-main[data-illustration="'+base+'"]')
    const details = dialog.locator('.dl-files')
    await trigger.click()
    await details.locator('summary').click()
    await details.locator('input[type=file]').setInputFiles(file)
    await selected.waitFor()
    await dialog.locator('button[data-theme-option="palette:'+id+'"][aria-pressed=true]').waitFor()
    const entry = details.getByRole('group', {name:name+' · '+id, exact:true})
    await entry.and(details.locator('[aria-current=true]')).waitFor()
    const [download] = await Promise.all([
      page.waitForEvent('download'),entry.getByRole('button',{name:'내보내기'}).click(),
    ])
    assert.deepEqual(JSON.parse(await readFile(await download.path(),'utf8')), palette)
    await page.keyboard.press('Escape')
    await dialog.waitFor({state:'detached'})
    await page.reload()
    await selected.waitFor()
    await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
    const theme = await inspect(page, mobile)
    assert(theme.bodyContrast >= 7 && theme.actionContrast >= 4.5 && theme.messageContrast >= 4.5)
    assert.equal(theme.selected,base)
    const tokens = await page.evaluate(() => {
      const root = document.documentElement
      const style = getComputedStyle(root)
      return ['--bg-0','--bg-1','--fg-1','--brass-1','--cta-bg'].map(key=>style.getPropertyValue(key).trim())
    })
    assert.deepEqual(tokens,[background,panel,text,accent,action])
    await capture(page,size+'-'+id+'-roster')
    await visit(keeperPath('dawn','chat'),'.kp-chat-feed [data-role=assistant]')
    await chat.waitFor()
    const state = await readChat(chat)
    console.info('Imported colour sample',size,JSON.stringify({ id, base, tokens, bodyRatio:theme.bodyContrast, actionRatio:theme.actionContrast,...state }))
    assert(!state.overflow && !state.outside && !state.overlap && state.contrast>=4.5)
    await capture(page,size+'-'+id+'-chat')
    await page.emulateMedia({ forcedColors:'active' })
    await selected.waitFor({state:'detached'})
    await page.locator('.kp-chat-main:not([data-illustration])').waitFor()
    await page.emulateMedia({forcedColors:'none'})
    await selected.waitFor()
    await chat.waitFor()
    if (palette === examples[0].palette) {
      await visit(ROUTE.accountProfile,'[data-testid=account-appearance]')
      const account = page.getByTestId('account-appearance')
      const library = account.locator('.dl-files')
      await library.locator('summary').click()
      await checkPaletteFiles(page,account,library,palette,size,capture)
      await selected.waitFor()
    }
    await visit(ROUTE.lanes,'[data-testid=lanes-spotlight-card-dawn]')
  }
  await visit(ROUTE.accountProfile,'[data-testid=account-appearance]')
  const grid = page.getByTestId('account-appearance').locator('.dl-local-grid')
  assert.equal(await grid.locator('button').count(),examples.length)
  await grid.evaluate(el=>el.scrollIntoView({block:'center', behavior:'instant'}))
  await capture(page,size+'-sample-library')
  const all = page.getByTestId('account-appearance').locator('.dl-files')
  await all.locator('summary').click()
  await all.locator('[aria-current=true]').waitFor()
  await all.locator('.dl-files-row[role=group]').first().evaluate(el=>el.scrollIntoView({block:'center',behavior:'instant'}))
  await capture(page,size+'-files-saved')
}

async function renderSketches() {
  const context = await browser.newContext({viewport: {width:840,height:328}})
  const page = await context.newPage()
  try {
    for(const {palette} of examples) {
      const svg = (await readFile(join(samples,palette.id+'.svg'))).toString('base64')
      await page.setContent('<style>*{margin:0}img{width:100%;height:auto;display:block}</style><img src="data:image/svg+xml;base64,'+svg+'">')
      const picture=page.locator('img')
      await picture.evaluate(node=>node.decode())
      const bounds = await picture.boundingBox()
      assert.equal(bounds.width/bounds.height,840/328)
      await capture(page,'sketch-'+palette.id)
    }
  } finally {
    await context.close()
  }
}

async function scenario(origin, mobile, journey) {
  const size = mobile ? 'phone' : 'desktop'
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: mobile, hasTouch: mobile,
    deviceScaleFactor: journey === 'design-near-twice' ? 2 : 1,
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
    if (journey === 'design') return await checkDesignBoard({ page, origin, size, capture })
    if (journey === 'design-question') return await checkDesignQuestion({ page, origin, size, capture })
    if (journey.startsWith('design-near')) return await checkDesignNear({ page, origin, size, journey, capture })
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
    if (journey === 'palette') return await checkPalette({ choose, page, origin, mobile, visit, size, trigger, dialog })
    if (journey === 'patch-plan') return await checkPatchPlan({ page, origin, mobile, capture })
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
  await renderSketches()
  for (const mobile of [false,true]) {
    try { await scenario(origin,mobile,'palette') }
    catch(error) { errors.push(error instanceof Error ? error.stack : String(error)) }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
