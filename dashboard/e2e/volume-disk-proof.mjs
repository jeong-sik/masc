// Isolated CI measurement. The built dashboard owns all rendering, cache and refresh behavior.
import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { ROUTE } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { sandboxesFleetFromLegacy, SANDBOXES_FLEET_GQL_OP } from '../src/test-support/sandboxes-graphql.ts'

const empty = { count: 0, size_bytes: 0, size_unknown: 0, records_not_read: 0 }
const partial = { count: 3, size_bytes: 2 * 1024 ** 3, size_unknown: 1, records_not_read: 2 }
const pools = [
  ['current-box', { status: 'answered', shim_parity: { status: 'matched', build_identity: 'new/clean' } }, 'ok', ['new/clean']],
  ['behind-box', { status: 'answered', shim_parity: { status: 'mismatch', shim_identity: 'old/clean', server_identity: 'new/clean' } }, 'warn', ['old/clean', 'new/clean']],
  ['offline-box', { status: 'failed', detail: 'No reply' }, 'warn', ['No reply']],
  ['unasked-box', { status: 'not_asked' }, 'muted', ['not_asked']],
]
const scenarios = [
  { name: 'partial', left: partial, tone: 'warn' },
  { name: 'firecracker-no-report', noReport: true, tone: null },
  { name: 'empty', left: empty, tone: null },
  { name: 'unreadable', left: { error: '볼륨 목록을 열 수 없습니다' }, tone: 'warn' },
  { name: 'gap', left: { ...empty, records_not_read: 2 }, tone: 'warn' },
  { name: 'known', left: { ...partial, records_not_read: 0 }, tone: 'muted' },
  { name: 'failed-pass', failed: true, left: partial, tone: 'warn' },
]
function report({ left, failed, noReport }) {
  const result = failed
    ? { outcome: 'failed', reason: '일반 점검에 실패했습니다' }
    : { outcome: 'reported', answer: { summary: { kept: 5, reclaim_candidates: 2, reclaimed: 0, reclaim_failed: 0 } } }
  return sandboxesFleetFromLegacy({
    probe_state: { kind: 'fresh', measured_at_unix: 1700000000 },
    shim_parity: { status: 'undeclared' },
    ssh_pools: pools.map(([pool_name, shim_probe]) => ({
      pool_name, host: pool_name + '.example.test', unix_user: 'ops', remote_root: '/srv/masc',
      port: 22, max_sessions: 3, keeper_sessions: [],
      reachability: { status: 'reachable', rtt_ms: 4.2, measured_at_unix: 1700000000 }, shim_probe,
    })),
    microvm_guests: noReport
      ? [{ keeper: 'alpha', backend: 'firecracker', presence: 'unavailable' }] : [],
    volume_gc_report: noReport ? null : { ...result, observed_at: 1700000000, left_volumes: left },
  })
}

function measure(card) {
  const left = card.querySelector('[data-testid="sandbox-left-volumes"]')
  const word = left?.querySelector('[data-tone]')
  const button = card.querySelector('[data-testid="sandbox-volume-gc-raw"]')
  const b = button?.getBoundingClientRect()
  const box = card.getBoundingClientRect()
  const ranges = []
  const walker = document.createTreeWalker(card, NodeFilter.SHOW_TEXT)
  while (walker.nextNode()) {
    const node = walker.currentNode
    if (!node.textContent.trim() || button?.contains(node)) continue
    const range = document.createRange()
    range.selectNodeContents(node)
    for (const r of range.getClientRects()) if (r.width && r.height) ranges.push(r)
  }
  return {
    viewport: [innerWidth, innerHeight], card: box.toJSON(), button: b?.toJSON() ?? null,
    topmost: b ? button.contains(document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2)) : null,
    pageOverflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
    cardOverflow: card.scrollWidth - card.clientWidth,
    clipped: ranges.filter(r => r.left < box.left || r.right > box.right || r.top < box.top || r.bottom > box.bottom),
    covered: ranges.filter(r => b && r.left < b.right && r.right > b.left && r.top < b.bottom && r.bottom > b.top),
    lineBoxes: ranges.length,
    notice: left?.getBoundingClientRect().toJSON() ?? null, label: word?.innerText ?? null,
    tone: word?.getAttribute('data-tone') ?? null, tools: [...card.querySelectorAll('code')].map(e => e.innerText),
    failure: card.querySelector('.sbx-gc-line > .sbx-gc-summary > [data-tone="bad"]')?.innerText ?? null,
  }
}

async function exercise({ browser, origin, dir, rows, errors }, viewport) {
  const { width, height } = viewport
  const mobile = width !== 1280
  const context = await browser.newContext({ viewport, screen: viewport, isMobile: mobile,
    hasTouch: mobile, reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' })
  let active = scenarios[0]
  let reads = 0
  const page = await context.newPage()
  const fleet = request => graphqlOperation(request.url(), { body: request.postData() }) === SANDBOXES_FLEET_GQL_OP
  try {
    page.on('pageerror', err => errors.push(String(err)))
    await context.route('**/*', route => {
      const req = route.request()
      const url = new URL(req.url())
      if (url.origin !== origin || url.pathname === DASHBOARD_WORKER_URL) {
        errors.push('Unexpected request to ' + url.pathname)
        return route.abort()
      }
      if (!fleet(req)) return route.continue()
      reads++
      return route.fulfill({ json: report(active) })
    })
    await page.goto(origin + '/dashboard/#' + ROUTE.infraDisk, { waitUntil: 'domcontentloaded' })
    const tab = page.getByTestId('infra-disk-tab')
    const card = tab.getByTestId('sandbox-volume-gc')
    const refresh = tab.locator('button.refresh-btn')
    const raw = card.getByTestId('sandbox-volume-gc-raw')
    await card.waitFor()
    for (const [index, scenario] of scenarios.entries()) {
      active = scenario
      if (index) {
        const response = page.waitForResponse(res => fleet(res.request()))
        await refresh.click()
        assert((await response).ok())
        await tab.locator('button.refresh-btn[aria-busy="false"]').waitFor()
      }
      await card.waitFor()
      await page.evaluate(() => document.fonts.ready.then(() => undefined))
      await card.scrollIntoViewIfNeeded()
      const result = await card.evaluate(measure)
      const name = width + '-' + active.name
      console.log(name, reads, result.card.width, result.card.height, result.pageOverflow, result.label)
      rows.push({ name, reads, ...result })
      await card.screenshot({ path: join(dir, name + '.png'), animations: 'disabled' })
      try {
        assert.equal(reads, index + 1)
        assert.deepEqual(result.viewport, [width, height])
        assert.equal(result.tone, active.tone)
        assert.equal(Boolean(result.notice), active.tone !== null)
        assert.equal(Boolean(result.failure), Boolean(active.failed))
        assert.equal(result.tools.includes('masc_sandbox_old_volumes'), active.tone !== null)
        assert.equal(result.tools.includes('masc_sandbox_volume_gc'), !active.failed && !active.noReport)
        assert.equal(Boolean(result.button), !active.noReport)
        assert.equal(result.pageOverflow, 0)
        assert.equal(result.cardOverflow, 0)
        assert(result.lineBoxes > 0)
        if (!active.noReport) assert(result.topmost)
        assert.deepEqual([result.clipped, result.covered], [[], []])
      } catch (err) {
        errors.push({ name, error: String(err) })
      }
    }
    await raw.focus()
    await page.keyboard.press('Enter')
    await page.getByTestId('sandbox-volume-gc-inspect').waitFor()
    assert.equal(reads, scenarios.length)
    await page.screenshot({ path: join(dir, width + '-inspecting.png'), animations: 'disabled' })
    await page.keyboard.press('Escape')
    await page.getByTestId('sandbox-volume-gc-inspect').waitFor({ state: 'hidden' })
    await tab.locator('[data-testid="sandbox-volume-gc-raw"]:focus').waitFor()
    assert.equal(reads, scenarios.length)
    rows.push({ width, opened: true, closed: true, focusReturned: await raw.evaluate(b => b === document.activeElement) })
    // Both routes decode the same fleet. Keep the partial inventory and all
    // four SSH answers in one response while switching between the routes.
    await page.evaluate(path => { location.hash = path }, ROUTE.infraSandboxes)
    const table = page.getByTestId('sandbox-ssh-pools')
    await table.waitFor()
    const shims = []
    for (const [pool, , tone, marks] of pools) {
      const pill = table.locator('tbody tr').filter({ hasText: pool }).locator('.sbx-pill')
      await pill.waitFor()
      await pill.scrollIntoViewIfNeeded()
      const result = await pill.evaluate(el => ({
        tone: el.dataset.tone, title: el.title, text: el.textContent,
        width: el.getBoundingClientRect().width, height: el.getBoundingClientRect().height,
        pageOverflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
      }))
      shims.push({ pool, ...result })
      assert.equal(result.tone, tone)
      for (const mark of marks) assert(result.title.includes(mark))
      assert(result.width > 0 && result.height > 0)
      assert.equal(result.pageOverflow, 0)
    }
    await table.screenshot({ path: join(dir, width + '-ssh.png'), animations: 'disabled' })
    rows.push({ width, shims })
    console.log('Measured SSH shims', width, JSON.stringify(shims))
    await page.evaluate(path => { location.hash = path }, ROUTE.infraDisk)
    await card.getByTestId('sandbox-left-volumes').waitFor()
    await card.scrollIntoViewIfNeeded()
    const returned = await card.evaluate(measure)
    assert.equal(returned.tone, active.tone)
    assert.equal(Boolean(returned.failure), true)
    assert.equal(returned.pageOverflow, 0)
    assert.equal(returned.cardOverflow, 0)
    rows.push({ width, returned })
    await card.screenshot({ path: join(dir, width + '-returned.png'), animations: 'disabled' })
  } catch (err) {
    errors.push({ width, state: active.name, error: String(err) })
    await page.screenshot({ path: join(dir, width + '-error.png'), animations: 'disabled' })
  } finally {
    await context.close()
  }
}

export async function checkVolumeDisk(browser, origin, directory) {
  const dir = join(directory, 'disk')
  const rows = [], errors = []
  await mkdir(dir, { recursive: true })
  try {
    for (const [width, height] of [[320, 568], [390, 844], [1280, 900]]) {
      await exercise({ browser, origin, dir, rows, errors }, { width, height })
    }
    assert.deepEqual(errors, [])
  } finally {
    await writeFile(join(dir, 'measurements.json'), JSON.stringify({
      sha: process.env.GITHUB_SHA, input: scenarios, rows, errors,
    }, null, 2))
  }
}
