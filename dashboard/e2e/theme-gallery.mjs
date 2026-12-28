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

const dimensions = `
  .dl-pictures { --columns: 3; --gap: var(--sp-3); }
  @container (min-width:45rem) { .dl-pictures { --columns: 4; } }
  @container (max-width:36rem) { .dl-pictures { --columns: 2; --gap: var(--sp-2); } }
  @container (inline-size < 18em) { .dl-pictures { --columns: 1; } }
`
const flex = dimensions + '.dl-pictures {display:flex;flex-wrap:wrap} .dl-pictures>.up-theme-swatch{flex:0 0 calc((100% + var(--gap))/var(--columns) - var(--gap))}'
const variants = {
  flex,
  flexWidth:dimensions + '.dl-pictures { display:flex; flex-wrap:wrap; } .dl-pictures>.up-theme-swatch{ width:calc((100% + var(--gap)) / var(--columns) - var(--gap)) }',
  rowStart:'.dl-pictures { align-items:start; }',
  rowMin:'.dl-pictures { grid-auto-rows:min-content; }',
  rowMax:'.dl-pictures { grid-auto-rows:max-content; }',
  container:'.dl-pictures { container-type:inline-size; }',
  gridCqi:dimensions+'.dl-pictures {grid-template-columns:repeat(var(--columns),calc((100cqi + var(--gap)) / var(--columns) - var(--gap)));}',
  printCqi:'@container (inline-size >= 18em){.dl-pictures .up-theme-swatch{container-type:inline-size}} .dl-pictures .dl-print {height:calc(100cqi / 3); aspect-ratio:auto; width:100%;}',
  gridFlex:'.dl-pictures { grid-template-rows: none; align-items: start; } .dl-print { flex: none; }',
  natural:'.dl-options { display: flow-root } .dl-pictures { align-items:baseline; }',
}
async function scenario(origin, mobile, journey, variant) {
  const size = mobile ? 'phone' : 'desktop'
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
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
    if (variants[variant]) await page.addStyleTag({content:variants[variant]})
    await trigger.click()
    await dialog.locator('.dl-files summary').click()
    await dialog.getByRole('button', {name:'직접 만들기'}).click()
    const maker = dialog.locator('.dl-maker')
    const field = maker.getByRole('textbox',{name:'버튼',exact:true})
    const geometry = () => field.evaluate(async el => {
      await new Promise(resolve=>requestAnimationFrame(resolve))
      const host=el.closest('.dl-gallery-body')
      const cards=host.querySelector('.dl-pictures')
      const btn=cards.querySelector('button')
      const sample=btn.querySelector('.dl-print')
      const h=el=>el.getBoundingClientRect().height,w=el=>el.getBoundingClientRect().width
      return { y:el.getBoundingClientRect().y, scroll:host.scrollTop, grid:h(cards), width:w(cards),
        count:[...cards.children].filter(b=>b.getBoundingClientRect().top===btn.getBoundingClientRect().top).length, bh:h(btn), bw:w(btn), ph:h(sample), pw:w(sample), focused:document.activeElement===el }
    })
    const probe=async label=>{
      await field.fill('#ffc98a')
      await maker.evaluate(async el=>{await document.fonts.ready;el.scrollIntoView({block:'end',behavior:'instant'})})
      const before=await geometry()
      await field.fill('#')
      const part=await geometry()
      await field.fill('#0d3036')
      const bad=await geometry()
      await capture(page, label+'-'+variant+'-input')
      const shot=await geometry()
      await field.fill('#ffc98a')
      const good=await geometry()
      const report={before,part,bad,shot,good}
      console.info('Geometry',variant,label,JSON.stringify(report))
      await capture(page, label+'-'+variant+'-complete')
      if (Object.values(report).some(t=>!t.focused || t.y!==before.y || t.grid!==before.grid)) process.exitCode=1
    }
    await probe(size)
    if(mobile) {
      await resizeDashboard(page,{width:320,height:568})
      await probe('narrow')
      await resizeDashboard(page,{width:390,height:844})
      await probe('expand')
    }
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
  for (const variant of Object.keys(variants)){
    for(const mobile of [false,true]){
      try { await scenario(origin,mobile,'palettes',variant) }
      catch(error){ errors.push(String(error)); console.error(variant, mobile, String(error)) }
    }
  }
  assert.deepEqual({ missing: [...fixtures.missing], errors }, { missing: [], errors: [] },
    'Check the example responses and the browser scenarios')
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
