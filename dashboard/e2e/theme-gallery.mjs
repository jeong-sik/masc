// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One Chromium process. Each viewport has its own storage, media and session.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { join } from 'node:path'
import { chromium } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES } from '../src/lib/appearance-names.ts'
import { ROUTE, keeperPath } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkExtension, inspect, checkButton } from './theme-inspection.mjs'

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

async function scenario(origin, mobile) {
  const size = mobile ? 'phone' : 'desktop'
  const viewport = mobile ? { width: 390, height: 844 } : { width: 1440, height: 900 }
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: mobile, hasTouch: mobile,
    reducedMotion: mobile ? 'reduce' : 'no-preference', timezoneId: 'Asia/Seoul', serviceWorkers: 'block' })
  try {
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      return url.origin === origin ? route.continue() : route.abort()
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
    await page.emulateMedia({ contrast: 'more' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ contrast: 'no-preference' })
    await page.waitForFunction(() => document.documentElement.dataset.dashboardLook === 'ink')
    await page.emulateMedia({ forcedColors: 'active' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    await page.emulateMedia({ forcedColors: 'none' })
    await page.waitForFunction(() => document.documentElement.dataset.dashboardLook === 'ink')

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
    if (page) await capture(page, size + '-failure')
    throw error
  } finally {
    await context.close()
  }
}

// Manual measurements on the attachment change. The views and upload code
// come from the production bundle. The server and the response are fixtures.
async function attachmentScenario(origin, viewport, phone) {
  const { width } = viewport
  const c = await browser.newContext({ viewport, screen: viewport, reducedMotion: 'reduce',
    timezoneId: 'Asia/Seoul', isMobile: phone, hasTouch: phone, serviceWorkers: 'block' })
  const p = await c.newPage()
  p.setDefaultTimeout(15000)
  const summary = { viewport, views: [], choices: 0, uploads: [], passed: false }
  const bytes = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=', 'base64')
  const sha = createHash('sha256').update(bytes).digest('hex')
  const id = 'att_' + sha
  const filename = 'sample.png'
  const step = name => { summary.step = name }
  p.on('filechooser', () => { summary.choices++ })
  await c.route('**/*', route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/api/v1/attachments' && req.method() === 'POST') {
      summary.uploads.push({ filename: req.headers()['x-filename'], type: req.headers()['content-type'],
        sameFile: bytes.equals(req.postDataBuffer()) })
      return route.fulfill({ status: 201, json: { ok: true, data: {
        id, attachment_id: id, sha256: sha, url: '/api/v1/attachments/' + id,
        mime_type: 'image/png', kind: 'image', bytes: bytes.length,
        width: 1, height: 1, filename, origin: 'tool_capture',
      } } })
    }
    return route.continue()
  })
  try {
    step('board-first')
    await p.goto(origin + '/dashboard/#' + ROUTE.knowledgeBoard, { waitUntil: 'domcontentloaded' })
    const composer = p.getByTestId('attachment-composer')
    const exercise = async (name, button, select) => {
      step(name + '-geometry')
      const zone = composer.filter({ has: button })
      await button.waitFor()
      await button.scrollIntoViewIfNeeded()
      await p.evaluate(() => document.fonts.ready)
      const trigger = await button.boundingBox()
      const geometry = await zone.evaluate(el => {
        const nodes = Array.from(el.querySelectorAll('input[type=file]'))
        const attachments = nodes.filter(node => node.dataset.testid === 'attachment-file-input')
        const voice = nodes.filter(node => node.accept === 'audio/*')
        const [input] = attachments
        const active = nodes.filter(node => node.getClientRects().length > 0)
        return { count: attachments.length, voice: voice.length, total: nodes.length,
          visible: active.length, native: input.getBoundingClientRect().toJSON(),
          rendered: input.checkVisibility(), display: window.getComputedStyle(input).display,
          zone: el.getBoundingClientRect().toJSON(), zoneOverflow: el.scrollWidth - el.clientWidth,
          rootOverflow: document.documentElement.scrollWidth - innerWidth }
      })
      summary.views.push({ name, trigger, ...geometry })
      await capture(p, name + '-' + width)
      assert.equal(geometry.count, 1)
      // Desktop administrators have a second, independent VoiceInput for transcription.
      assert.equal(geometry.voice, name === 'keeper' && !phone ? 1 : 0)
      assert.equal(geometry.total, geometry.count + geometry.voice)
      assert.equal(geometry.visible, 0)
      assert.equal(geometry.rootOverflow, 0)
      assert.equal(geometry.zoneOverflow, 0)
      assert.ok(trigger.width > 0 && trigger.height > 0 && trigger.x >= 0 && trigger.x + trigger.width <= width)
      step(name + '-picker')
      const [chooser] = await Promise.all([p.waitForEvent('filechooser'), button.click()])
      assert.equal(chooser.isMultiple(), true)
      assert.equal(await chooser.element().evaluate((node, expected) => node === expected,
        await zone.getByTestId('attachment-file-input').elementHandle()), true)
      assert.equal(await chooser.element().evaluate(el => el.getClientRects().length), 0)
      if (!select) {
        await chooser.setFiles([])
        return
      }
      step(name + '-select')
      await chooser.setFiles({ name: filename, mimeType: 'image/png', buffer: bytes })
      const ready = zone.locator('[data-testid=attachment-chip][data-status=ready]')
      await ready.waitFor()
      await capture(p, 'uploaded-' + width)
      step(name + '-remove')
      await ready.getByRole('button', { name: filename + ' 첨부 제거', exact: true }).click()
      await ready.waitFor({ state: 'detached' })
    }
    const open = async () => {
      await p.getByRole('button', { name: /새 글/ }).click()
      await p.getByPlaceholder('제목', { exact: true }).fill('현장 기록')
    }
    await open()
    const board = p.getByRole('button', { name: /이미지 · 파일 첨부/ })
    await exercise('board', board, true)
    step('keeper-chat')
    await p.evaluate(hash => { location.hash = hash }, keeperPath('dawn', 'chat'))
    await exercise('keeper', p.getByRole('button', { name: '첨부', exact: true }), false)
    step('board-return')
    await p.evaluate(hash => { location.hash = hash }, ROUTE.knowledgeBoard)
    await open()
    await exercise('returned', board, false)
    assert.equal(summary.choices, 3)
    assert.deepEqual(summary.uploads, [{ filename, type: 'image/png', sameFile: true }])
    summary.passed = true
  } catch (e) {
    await capture(p, 'failed-' + width).catch(() => {})
    throw e
  } finally {
    await writeFile(join(directory, 'attachment-' + width + '.json'), JSON.stringify(summary, null, 2))
    await c.close()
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
  for (const [width, height, phone] of [[320, 784, true], [390, 844, true], [1280, 900, false]]) {
    try {
      await attachmentScenario(origin, { width, height }, phone)
    } catch (error) {
      errors.push(error instanceof Error ? error.stack : String(error))
    }
  }
  assert.deepEqual(errors, [])
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
