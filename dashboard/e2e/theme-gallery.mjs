// From dashboard/: agent-check -- pnpm exec tsx e2e/theme-gallery.mjs
// One Chromium process. Each viewport has its own storage, media and session.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { join } from 'node:path'
import { chromium } from 'playwright'
import { createServer, preview } from 'vite'
import { PICTURE_THEMES, COLOR_THEMES } from '../src/lib/appearance-names.ts'
import { USER_PREFS_STORAGE_KEY } from '../src/lib/user-prefs.ts'
import { ROUTE, keeperPath } from '../src/routes/paths.ts'
import { gqlScheduleRequestFromRest, gqlScheduledAutomationPageData, gqlScheduledAutomationDetailData } from '../src/test-support/gate-graphql.ts'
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

// Probe-only data for the browser. No writes reach an operator's workspace.
const post = {
  postId: 'post-1', author: 'dawn', title: '연구 기록', body: '첫 번째 글', origin: null, hearth: null,
  postKind: 'HUMAN', visibility: 'PUBLIC', audience: null, pinned: false, votes: 0, currentVote: null, replyCount: 0,
  createdAtIso: '2026-12-01T01:00:00Z', updatedAtIso: '2026-12-01T01:00:00Z',
  reactions: [], supportedReactionEmojis: [], attachments: [], metaJson: null, closed: null,
  successionChainRootId: null, chainDepth: 0, isSignal: true,
}
const task = {
  id: btoa('Task:task-1'), taskId: 'task-1', title: '작업 결과 확인', description: '진행 중인 일',
  priority: 2, createdAt: '2026-12-01T01:00:00Z', lastTransitionAt: '2026-12-01T01:00:00Z',
  goalId: null, lifecycle: { __typename: 'TaskInProgress', assigneeName: 'dawn' },
  unansweredRejection: null, flawRejections: [], handoff: null,
}
const schedule = gqlScheduleRequestFromRest({
  schedule_id: 'sched-1', status: 'pending', payload_keeper_name: 'dawn', payload_summary: '작업 예약 확인',
  due_at: 1795478400, due_at_iso: '2026-11-24T00:00:00Z',
})
const answers = {
  BoardTabPostsQuery: { boardPosts: { hasMore: false, filteredOutCount: 0, signalScanTruncated: false, posts: [post] } },
  BoardTabPostQuery: { boardPost: { __typename: 'BoardPostFound', post, comments: [],
    commentPage: { offset: 0, returned: 0, total: 0, nextOffset: null }, commentContext: [] } },
  TaskSourcesExecutionQuery: { tasks: { __typename: 'TasksSnapshot', currentTasks: [task],
    backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 } } },
  ScheduledAutomationPageQuery: gqlScheduledAutomationPageData([schedule]),
  ScheduledAutomationDetailQuery: gqlScheduledAutomationDetailData(schedule),
}
const screens = [
  ['keeper', keeperPath('dawn', 'chat')],
  ['tasks', ROUTE.workTasks, 'Task', task.title], ['schedule', ROUTE.workSchedules, '예약', '작업 예약 확인'],
  ['board', ROUTE.knowledgeBoard, '게시글', post.title],
]
async function exercise(origin, viewport, phone, [name, path, label, title], pref = 'system') {
  const c = await browser.newContext({ viewport, screen: viewport, reducedMotion: pref === 'on' ? 'no-preference' : 'reduce', timezoneId: 'Asia/Seoul',
    storageState: { cookies: [], origins: [{ origin, localStorage: [{ name: USER_PREFS_STORAGE_KEY, value: JSON.stringify({ reduceMotion: pref }) }] }] },
    isMobile: phone, hasTouch: phone, serviceWorkers: 'block' })
  const p = await c.newPage()
  p.setDefaultTimeout(10000)
  const prefix = name + '-' + viewport.width + (pref === 'system' ? '' : '-' + pref)
  const log = { name, viewport, phone, views: {}, clicks: [], uploads: [], pickers: 0, operations: [], passed: false }
  log.returns = []
  log.preference = pref
  await p.addInitScript(() => {
    const events = window.__paneEvents = []
    const ids = new WeakMap()
    let id = 0
    const identify = node => {
      if (!(node instanceof Element)) return null
      if (!ids.has(node)) ids.set(node, ++id)
      return node.localName + '.' + node.classList[0] + '@' + ids.get(node)
    }
    let opener
    const focus = HTMLElement.prototype.focus
    HTMLElement.prototype.focus = function (...args) {
      const result = Reflect.apply(focus, this, args)
      if (this.closest('.md-split')) {
        const style = getComputedStyle(this)
        events.push({ type: 'focus()', target: identify(this), active: identify(document.activeElement),
          visible: style.visibility, display: style.display, inert: !!this.closest('[inert]'), disabled: this.disabled,
          rects: this.getClientRects().length, transition: style.transitionProperty, duration: style.transitionDuration,
          caller: new Error().stack?.split('\n').slice(2, 5) })
      }
      return result
    }
    function record(type, target) {
      if (type === 'click' && target instanceof Element && target.closest('[data-opens-detail]')) {
        opener = target.closest('[data-opens-detail]')
      }
      const split = document.querySelector('.md-split')
      if (!split) return
      events.push({ type, pane: split.dataset.pane, target: identify(target), active: identify(document.activeElement),
        opener: identify(opener), mounted: opener?.isConnected, current: identify(split.querySelector('.md-master [data-opens-detail]')),
        master: getComputedStyle(split.querySelector('.md-master')).visibility })
    }
    for (const event of ['keydown', 'click', 'focusin', 'focusout']) {
      document.addEventListener(event, e => record(e.key ?? event, e.target), true)
    }
    const observer = new MutationObserver(changes => {
      for (const change of changes) {
        if (change.type === 'attributes') record('pane', change.target)
        if (opener && [...change.removedNodes].some(node => node.contains(opener))) record('removed', change.target)
      }
    })
    observer.observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ['data-pane'] })
  })
  const step = value => { log.step = value }
  const bytes = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=', 'base64')
  const sha = createHash('sha256').update(bytes).digest('hex')
  const id = 'att_' + sha
  const filename = 'sample.png'
  let resume
  const firstUpload = new Promise(resolve => { resume = resolve })
  log.messages = 0
  p.on('request', req => {
    if (req.method() === 'POST' && new URL(req.url()).pathname === '/api/v1/keepers/chat/stream') log.messages++
  })
  p.on('filechooser', () => { log.pickers++ })
  await c.route('**/*', route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname.endsWith('/graphql')) {
      const operation = graphqlOperation(req.url(), { body: req.postData() })
      if (operation && Object.hasOwn(answers, operation)) {
        log.operations.push(operation)
        return route.fulfill({ status: 200, json: { data: answers[operation] } })
      }
    }
    if (url.pathname === '/api/v1/attachments' && req.method() === 'POST') {
      log.uploads.push({ type: req.headers()['content-type'], matches: bytes.equals(req.postDataBuffer()) })
      if (log.uploads.length === 1) return firstUpload.then(() => route.fulfill({ status: 507, json: { ok: false, error: '공간이 부족합니다' } }))
      return route.fulfill({ status: 201, json: { ok: true, data: {
        id, attachment_id: id, sha256: sha, url: '/api/v1/attachments/' + id,
        mime_type: 'image/png', kind: 'image', bytes: bytes.length, width: 1, height: 1, filename, origin: 'user_upload',
      } } })
    }
    return route.continue()
  })
  const take = async (key, control) => {
    await control.scrollIntoViewIfNeeded()
    await capture(p, prefix + '-' + key)
    log.views[key] = await control.evaluate(el => {
      const rect = node => {
        const { x, y, width, height } = node.getBoundingClientRect()
        return { x, y, width, height, overflow: node.scrollWidth - node.clientWidth }
      }
      const pane = el.closest('.md-master,.md-detail') ?? el.closest('[data-testid=attachment-composer]')
      return { control: rect(el), pane: rect(pane), root: rect(document.documentElement),
        visible: getComputedStyle(pane).visibility, focused: pane.contains(document.activeElement) }
    })
  }
  const activate = button => phone ? button.tap() : button.click()
  try {
    step('visit')
    await p.goto(origin + '/dashboard/#' + path, { waitUntil: 'domcontentloaded' })
    const submitBlocked = async (zone, input) => {
      const status = zone.locator('[aria-live=polite][aria-atomic=true]').filter({ hasText: '업로드' })
      await status.waitFor({ state: 'attached' })
      await input.press(name === 'keeper' ? 'Enter' : 'Control+Enter')
      log.pending = { live: await status.textContent(), alerts: await zone.getByRole('alert').count() }
      assert.equal(log.pending.alerts, 0)
      resume()
    }
    if (name === 'keeper') {
      const picker = p.getByRole('button', { name: '첨부', exact: true })
      const zone = p.getByTestId('attachment-composer').filter({ has: picker })
      const input = zone.locator('textarea')
      await input.fill('전송 전 확인')
      step('choose')
      const [chooser] = await Promise.all([p.waitForEvent('filechooser'), activate(picker)])
      await chooser.setFiles({ name: filename, mimeType: 'image/png', buffer: bytes })
      step('uploading')
      await submitBlocked(zone, input)
      const retry = zone.getByRole('button', { name: filename + ' 재시도', exact: true })
      await retry.waitFor()
      step('failure')
      await input.press('Enter')
      await take('failure', retry)
      assert.equal(await zone.getByRole('alert').count(), 1)
      assert.equal(log.messages, 0)
      await activate(retry)
      step('retry')
      await zone.locator('[data-testid=attachment-chip][data-status=ready]').waitFor()
      const remove = zone.getByRole('button', { name: filename + ' 첨부 제거', exact: true })
      await take('ready', remove)
      assert.equal(await zone.getByRole('alert').count(), 0)
      await activate(remove)
      step('removed')
      await zone.getByTestId('attachment-chip').waitFor({ state: 'detached' })
      assert.equal(await input.inputValue(), '전송 전 확인')
      assert.equal(await zone.getByRole('alert').count(), 0)
      assert.equal(log.pickers, 1)
      assert.equal(log.messages, 0)
      assert.deepEqual(log.uploads, Array(2).fill({ type: 'image/png', matches: true }))
      await take('removed', picker)
      for (const { root, pane } of Object.values(log.views)) {
        assert.equal(root.overflow, 0)
        assert.equal(pane.overflow, 0)
      }
      log.passed = true
      return
    }
    const master = p.getByRole('region', { name: label + ' 목록', exact: true })
    const row = master.getByRole('button').filter({ has: p.getByText(title, { exact: true }) })
    const detail = p.getByRole('region', { name: label + ' 상세', exact: true })
    const heading = detail.getByRole('heading', { name: title, level: 2, exact: true })
    const back = p.getByRole('button', { name: label + ' 목록', exact: true })
    step('list')
    await row.waitFor()
    await p.locator('.md-detail h2').filter({ hasText: title }).waitFor({ state: 'attached' })
    await take('list', row)
    if (name === 'schedule') {
      step('day')
      await activate(master.locator('.wk-schedule-day'))
      assert.equal(await row.isVisible(), true)
      log.dayStayed = true
    }
    if (name === 'board') {
      step('open')
      await activate(master.getByRole('button', { name: /새 글/ }))
      const box = master.getByPlaceholder('제목', { exact: true })
      const body = master.getByPlaceholder(/Markdown/)
      await box.fill('다음 글')
      await body.fill('첨부를 지워도 같은 폼입니다')
      const postButton = master.getByRole('button', { name: '게시', exact: true })
      step('choose')
      const [chooser] = await Promise.all([p.waitForEvent('filechooser'),
        activate(master.getByRole('button', { name: /이미지 · 파일 첨부/ }))])
      await chooser.setFiles({ name: filename, mimeType: 'image/png', buffer: bytes })
      const chip = master.getByTestId('attachment-chip')
      step('uploading')
      await submitBlocked(master, body)
      const retry = chip.getByRole('button', { name: filename + ' 재시도', exact: true })
      step('failed')
      await retry.waitFor()
      await body.press('Control+Enter')
      assert.equal(await master.getByRole('alert').count(), 1)
      assert.equal(await postButton.isEnabled(), false)
      await take('failed', retry)
      step('retry')
      await activate(retry)
      await master.locator('[data-testid=attachment-chip][data-status=ready]').waitFor()
      assert.equal(await postButton.isEnabled(), true)
      assert.equal(await master.getByRole('alert').count(), 0)
      const remove = chip.getByRole('button', { name: filename + ' 첨부 제거', exact: true })
      await take('ready', remove)
      step('remove')
      await activate(remove)
      await chip.waitFor({ state: 'detached' })
      assert.equal(await postButton.isVisible(), true)
      assert.equal(await postButton.isEnabled(), true)
      assert.equal(await box.inputValue(), '다음 글')
      assert.equal(await body.inputValue(), '첨부를 지워도 같은 폼입니다')
      assert.equal(log.pickers, 1)
      assert.deepEqual(log.uploads, Array(2).fill({ type: 'image/png', matches: true }))
      log.kept = true
      log.attachmentAlerts = await master.getByRole('alert').allTextContents()
      assert.deepEqual(log.attachmentAlerts, [])
      await take('removed', postButton)
      await activate(master.getByRole('button', { name: phone ? '새 글 닫기' : '닫기', exact: true }))
    }
    step('pointer-open')
    await activate(row)
    await heading.waitFor()
    if (phone) assert.equal(await master.isVisible(), false)
    log.clicks.push(phone ? 'tap' : 'click')
    await take('opened', heading)
    step('return')
    if (phone) await activate(back)
    else await detail.press('Escape')
    await row.waitFor()
    const motion = () => row.evaluate((el, key) => ({
      system: matchMedia('(prefers-reduced-motion: reduce)').matches,
      applied: document.documentElement.dataset.reduceMotion,
      saved: JSON.parse(localStorage.getItem(key)).reduceMotion,
      transition: getComputedStyle(el).transitionProperty,
    }), USER_PREFS_STORAGE_KEY)
    log.motion = [await motion()]
    assert.equal(log.motion[0].saved, pref)
    assert.equal(log.motion[0].applied, 'on')
    assert.equal(log.motion[0].transition, 'none')
    const original = await row.elementHandle()
    for (const key of ['Enter', 'Space']) {
      step('open-' + key)
      await row.press(key)
      await heading.waitFor()
      await detail.and(p.locator(':focus')).waitFor()
      step('return-' + key)
      await p.keyboard.press('Escape')
      await row.waitFor()
      await master.and(p.locator(':focus-within')).waitFor()
      log.returns.push({ key, rowFocused: await original.evaluate(el => el === document.activeElement) })
      log.clicks.push(key + '/Escape')
    }
    await take('returned', row)
    step('geometry')
    for (const { pane, control, root, visible } of Object.values(log.views)) {
      assert.equal(visible, 'visible')
      assert.equal(root.overflow, 0)
      assert.ok(pane.width > 0 && control.width > 0 && control.height > 0)
      assert.ok(control.x >= 0 && control.x + control.width <= viewport.width + .5)
    }
    assert.deepEqual(log.returns.filter(entry => !entry.rowFocused), [])
    if (pref === 'off') {
      await p.emulateMedia({ reducedMotion: 'no-preference' })
      await p.waitForFunction(() => document.documentElement.dataset.reduceMotion === 'off')
      log.motion.push(await motion())
      assert.equal(log.motion.at(-1).saved, 'off')
      await p.keyboard.press('Enter')
      await detail.and(p.locator(':focus')).waitFor()
      await p.keyboard.press('Escape')
      await master.and(p.locator(':focus-within')).waitFor()
      assert(await original.evaluate(el => el === document.activeElement))
    }
    if (name === 'board') assert.deepEqual(log.attachmentAlerts, [])
    log.passed = true
  } catch (e) {
    log.error = e.message.slice(0, 440)
    await capture(p, prefix + '-error').catch(() => {})
    throw e
  } finally {
    resume()
    log.events = await p.evaluate(() => window.__paneEvents)
    await writeFile(join(directory, prefix + '.json'), JSON.stringify(log, null, 2))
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
    for (const screen of screens) {
      for (const pref of (screen[0] === 'tasks' ? ['system', 'on', 'off'] : ['system'])) {
        try {
          await exercise(origin, { width, height }, phone, screen, pref)
        } catch (error) {
          errors.push(error instanceof Error ? error.stack : String(error))
        }
      }
    }
  }
  assert.deepEqual(errors, [])
} finally {
  await browser?.close()
  fixtures.close()
  await vite?.close()
}
