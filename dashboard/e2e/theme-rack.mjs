// Exercises the built shelf in the same browser process as the other
// themes. The long route and the channel approval use separate contexts.
import assert from 'node:assert/strict'
import { parse } from 'smol-toml'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, parseOutJack, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { contrastOn } from './theme-legibility.mjs'
import { useGalleryPalette } from './theme-palette-check.mjs'
import { checkRecipeTrial } from './theme-patchbay-recipes.mjs'

async function checkRouteText(chip, name, channel = false) {
  const fits = await chip.evaluate((button, channel) => {
    const ends = [...button.querySelectorAll('.pb-flow-end')]
    const context = button.querySelector('.pb-flow-channels')
    if (ends.length !== 2 || (channel && !context)) return false
    const fields = [...ends, button.querySelector('.pb-flow-state'), ...(context ? [context] : [])]
    return fields.every(node => node && node.clientWidth > 0
      && node.scrollWidth <= node.clientWidth + 1 && node.scrollHeight <= node.clientHeight + 1)
  }, channel)
  assert(fits, name + ' clipped the route, filter or state')
}

// The list reads the titles before the rack opens. Its operation shares these fields
// with task planning in the Relay store.
export async function withRackGoals(page, origin) {
  const goals = [
    ['office-documents', '사무실에 도착한 문서의 처리 결과를 담당자별로 정리하고 누락된 첨부 파일을 다시 요청하기'],
    ['office-ledger', '사무실 월별 지출과 장부 잔액 확인하기'],
    ['review-chain', '제출한 작업 검토하기'],
  ].map(([goalId, title]) => ({ id: goalId, goalId, title, phase: { kind: 'EXECUTING', resumePhase: null } }))
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const op = parseGraphqlRequest(req.url(), { body: req.postData() })?.op
    if (op !== 'WorkflowsTabQuery' && op !== 'TaskSourcesPlanningQuery') return route.fallback()
    return route.fulfill({ json: { data: { planning: { __typename: 'PlanningSnapshot', goals } } } })
  })
}

async function checkBanksFit(rack) {
  const visible = await rack.evaluate(async root => {
    // Let the resize observers measure the new banks and redraw the overlay.
    await document.fonts.ready
    await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
    const viewport = root.querySelector('.pb-connected-scroll').getBoundingClientRect()
    for (const text of root.querySelectorAll('.pb-connected-title > div, .pb-port-label')) {
      const label = text.getBoundingClientRect()
      const card = text.closest('.pb-connected-card').getBoundingClientRect()
      if (!label.height || label.top < card.top - 1 || label.bottom > card.bottom + 1) {
        throw Error('Label outside card: ' + text.textContent)
      }
    }
    return [...root.querySelectorAll('.pb-connected-card, [data-pb-jack]')].every(el => {
      const box = el.getBoundingClientRect()
      return box.width > 0 && box.left >= viewport.left && box.right <= viewport.right
    })
  })
  assert(visible, 'The default spacing hid a module or socket beyond the edge of the rack')
}

// Exercise the layout on the actual sockets, including a shared output and a Keeper on both sides.
async function checkConnectedLayout(page, patch, size, capture) {
  const rack = page.getByTestId('pb-connected')
  const measure = () => rack.evaluate((root, cables) => {
    const socket = name => [...root.querySelectorAll('[data-pb-jack]')]
      .find(node => node.dataset.pbJack === name).getBoundingClientRect()
    const cards = [...root.querySelectorAll('.pb-connected-card')].map(el => el.getBoundingClientRect())
    const sockets = [...root.querySelectorAll('[data-pb-jack]')].map(el => el.getBoundingClientRect())
    for (const c of cables) {
      const wire = [...root.querySelectorAll('[data-cable-id]')].find(node => node.dataset.cableId === c.id)
      const path = wire.querySelector('.pb-cable-core')
      const marker = wire.querySelector('.pb-dir-arrow, .pb-stop-mark') ?? root.querySelector('[data-caption-for="' + c.id + '"]')
      if (!marker) throw Error(c.id + ' has no direction or stop indicator')
      const box = marker.getBoundingClientRect()
      if (sockets.some(r => box.left < r.right && box.right > r.left && box.top < r.bottom && box.bottom > r.top)) {
        throw Error(c.id + ' direction is hidden behind a socket')
      }
      const point = fraction => path.getPointAtLength(path.getTotalLength() * fraction).matrixTransform(path.getScreenCTM())
      for (const [pos, jack] of [[0, c.fromJack], [1, c.toJack]]) {
        const box = socket(jack)
        const p = point(pos)
        if (p.x < box.left || p.x > box.right || p.y < box.top || p.y > box.bottom) throw Error('Disconnected ' + c.id)
      }
      for (let i = 1; i < 20; i++) {
        const p = point(i / 20)
        if (cards.some(b => b.left < p.x && p.x < b.right && b.top < p.y && p.y < b.bottom)) {
          throw Error(c.id + ' runs through a module')
        }
      }
    }
    const first = socket(cables[0].toJack)
    return {
      across: first.left - socket(cables[0].fromJack).right,
      between: socket(cables[2].toJack).top - first.top,
      offset: socket(cables[1].toJack).left - first.left,
    }
  }, patch.cables)
  await rack.getByTestId('patchbay-cable-submit').waitFor({ state: 'attached' })
  await checkBanksFit(rack)
  const initial = await measure()
  const spacing = rack.getByRole('button', { name: '간격', exact: true })
  await spacing.click()
  await rack.getByRole('button', { name: '곡선', exact: true }).click()
  await measure()
  await rack.getByRole('button', { name: '직각', exact: true }).click()
  await rack.getByRole('slider', { name: /좌우 간격/ }).press('ArrowRight')
  await rack.getByRole('slider', { name: /모듈 사이/ }).press('ArrowRight')
  const changed = await measure()
  assert(changed.across > initial.across && changed.between > initial.between, 'Spacing did not move both banks')
  await rack.getByRole('button', { name: '기본 간격' }).click()
  await spacing.click()
  await rack.getByRole('button', { name: 'dawn 위치 이동' }).press('ArrowLeft')
  const moved = await measure()
  assert(moved.offset < initial.offset, 'The receiver did not move')

  // The same draft on the full shelf includes moon, an unused receiver.
  const unused = page.getByTestId('pb-jack-' + inJack(moduleAddrKey({ kind: 'keeper', name: 'moon' }), 'inbox'))
  await page.getByTestId('pb-all-modules').click()
  await unused.waitFor()
  await page.getByTestId('patchbay-cable-submit').waitFor({ state: 'attached' })
  await unused.evaluate(el => el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' }))
  await page.mouse.move(0, 0)
  await capture(page, size + '-rack-all-modules')
  await page.getByTestId('pb-connected-only').click()
  await rack.getByTestId('patchbay-cable-submit').waitFor({ state: 'attached' })
  assert.equal(await unused.count(), 0)
  assert.equal((await measure()).offset, moved.offset, 'Visiting the full shelf lost the position of dawn')
  await rack.getByRole('button', { name: '자동 정렬' }).click()
  assert.equal((await measure()).offset, initial.offset)
  await checkBanksFit(rack)
  assert(await page.getByTestId('patchbay-save-btn').isDisabled(), 'Moving modules edited the patch')
  await rack.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-connected')

  // Resize this same edit session at maximum text size, without a trip to account settings.
  const viewport = page.viewportSize()
  const scale = await page.evaluate(() => {
    const style = document.documentElement.style
    const old = style.getPropertyValue('--ui-scale')
    style.setProperty('--ui-scale', '1.35')
    return old
  })
  try {
    await checkBanksFit(rack)
    const large = await measure()
    assert(large.between > initial.between, 'The module rows did not grow with the text')
    await rack.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await capture(page, size + '-rack-large-text')
    await resizeDashboard(page, { ...viewport, width: size === 'phone' ? 412 : 1140 })
    await checkBanksFit(rack)
    const resized = await measure()
    assert.notEqual(resized.across, large.across, 'Automatic spacing did not follow the rack width')
    console.info('Patchbay rack', size, { initial, moved, large, resized })
  } finally {
    await page.evaluate(value => document.documentElement.style.setProperty('--ui-scale', value), scale)
    await resizeDashboard(page, viewport)
  }
  await checkBanksFit(rack)
  assert.deepEqual(await measure(), initial, 'Restoring the viewport changed the wiring layout')
}

// Inspect actual hit targets before Playwright has a chance to scroll them
// into view. The phone navigation and the sticky inspector each need space.
async function checkDraftBar(bar, size, point) {
  const result = await bar.evaluate(async el => {
    await document.fonts.ready
    await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
    const screen = el.closest('.pb-root[data-fullscreen="true"], .ap-main').getBoundingClientRect()
    const box = el.getBoundingClientRect()
    const controls = [...el.querySelectorAll('.pb-draft-actions > button')]
    const obscured = controls.filter(button => {
      const r = button.getBoundingClientRect()
      return !r.width || !r.height || r.left < box.left || r.right > box.right
        || r.top < box.top || r.bottom > box.bottom || button.scrollWidth > button.clientWidth + 1
        || !button.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
    })
    return { top: box.top, bottom: box.bottom, space: screen.bottom - box.bottom, height: box.height,
      inside: box.top >= screen.top && box.bottom <= screen.bottom + 1,
      overflow: el.scrollWidth - el.clientWidth, actions: controls.length, obscured: obscured.map(b => b.textContent) }
  })
  console.info('Patchbay draft bar', size, point, result)
  assert.ok(result.inside && result.overflow <= 1 && result.actions === 2)
  assert.deepEqual(result.obscured, [])
  return result
}

// Exercise the selected wire in the connected rack. A label can be fully
// inside the viewport and still cover both jacks or the module titles.
async function checkWireCaption(page, size, capture, preview = false) {
  const rack = page.getByTestId('pb-connected')
  await checkBanksFit(rack)
  const result = await rack.evaluate((root, stopped) => {
    const caption = stopped
      ? root.querySelector('[data-stop-for="docs"]') ?? root.querySelector('[data-preview-for="docs"] .pb-cable-label')
      : root.querySelector('[data-caption-for="docs"]')
    if (!caption) throw Error('Missing caption for the selected cable')
    const tag = caption.closest('button') ?? caption
    const bounds = node => node.getBoundingClientRect()
    const viewport = bounds(root.querySelector('.pb-connected-scroll'))
    const box = bounds(tag)
    const obstacles = [...root.querySelectorAll('.pb-connected-card, [data-pb-jack]')].map(bounds)
    const touches = b => obstacles.some(r => b.left < r.right && b.right > r.left && b.top < r.bottom && b.bottom > r.top)
    const mark = root.querySelector(stopped
      ? '[data-preview-for="docs"] .pb-cable-label'
      : '[data-cable-id="docs"] .pb-dir-arrow')
    const text = caption.querySelector('text') ?? caption
    const range = document.createRange()
    range.selectNodeContents(text)
    const rows = [...range.getClientRects()].filter(r => r.width > 0)
    const fits = rows.length > 0 && rows.every(r => r.left >= box.left - 1 && r.right <= box.right + 1)
    const clear = box.left >= viewport.left && box.right <= viewport.right && !touches(box) && fits
      && (!mark || !touches(bounds(mark)))
    const above = box.bottom <= bounds(root.querySelector('.pb-connected-card')).top
    return { clear, above, width: box.width, stopped, rows: rows.length }
  }, preview)
  console.info('Patchbay wire caption', size, result)
  assert.ok(result.clear, 'Cable caption is clipped or covers a card or socket')
  if (!preview) assert.equal(result.above, size === 'phone', 'Keep the delivery label between the banks when it fits')
  if (result.above) {
    const open = rack.getByRole('button', { name: /연결 보기/ })
    await open.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
    if (size === 'phone') {
      const target = await open.evaluate(node => parseFloat(getComputedStyle(node).getPropertyValue('--mobile-touch-target-min')))
      assert.ok((await open.boundingBox()).height >= target)
      await open.tap()
    } else await open.press('Enter')
    const panel = page.getByRole('complementary', { name: '선택한 연결' })
    assert.ok(await panel.evaluate(node => node === document.activeElement && node.getBoundingClientRect().top < innerHeight))
    assert.equal(await rack.locator('[data-pb-wire="docs"]').getAttribute('aria-pressed'), 'true')
  }
  if (preview) {
    await rack.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
    await capture(page, size + '-rack-wire-stop')
  }
}

// A horizontal SVG path has zero geometric height. Check its painted stroke
// and the name above the banks without asking Playwright to scroll either one.
export async function checkConnectedWireFocus(wire, shot) {
  const across = await wire.evaluate(el => el.closest('.pb-connected-scroll').scrollLeft)
  for (const selected of [true, false]) {
    await wire.press('Enter')
    const state = await wire.evaluate(async el => {
      // The name adds a row above the banks. Let the socket observer remeasure.
      await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
      const point = el.getPointAtLength(el.getTotalLength() / 2).matrixTransform(el.getScreenCTM())
      const tag = el.closest('.pb-chassis').querySelector('.pb-connected-caption [data-caption-for]')
      const bounds = tag?.getBoundingClientRect()
      const hit = bounds && document.elementFromPoint(bounds.left + bounds.width / 2, bounds.top + bounds.height / 2)
      return {
        selected: el.getAttribute('aria-pressed') === 'true',
        focused: document.activeElement === el,
        stroke: document.elementFromPoint(point.x, point.y) === el,
        name: !!tag && tag.dataset.captionFor === el.dataset.pbWire && tag.closest('button').contains(hit),
        across: el.closest('.pb-connected-scroll').scrollLeft,
      }
    })
    assert.deepEqual(state, { selected, focused: true, stroke: true, name: selected, across },
      'Keep the focused wire and its name reachable as the run guide folds and reopens')
    if (selected && shot) await shot()
  }
}

// A real Add-on output has four choices. Check the panel's edges, not just the viewport:
// the last choice used to extend over the margin without making the page itself scroll.
async function checkOfficeSettings(page, size, capture, origin, office) {
  const inspector = page.getByRole('complementary', { name: '선택한 연결' })
  const timing = inspector.getByRole('group', { name: '전달 시점' })
  const checkFit = async () => {
    const layout = await inspector.evaluate(async panel => {
      await document.fonts.ready
      await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
      const edge = panel.getBoundingClientRect()
      const outside = [...panel.querySelectorAll('button, select, dd')].filter(el => {
        const r = el.getBoundingClientRect()
        return !r.width || r.left < edge.left - 1 || r.right > edge.right + 1
          || (el.tagName !== 'SELECT' && (el.scrollWidth > el.clientWidth + 1 || el.scrollHeight > el.clientHeight + 1))
      })
      return { width: panel.clientWidth, overflow: panel.scrollWidth - panel.clientWidth,
        outside: outside.map(el => {
          const r = el.getBoundingClientRect()
          return {
            label: el.dataset.testid ?? el.getAttribute('aria-label') ?? el.tagName,
            card: [edge.left, edge.right], extent: [r.left, r.right],
            client: [el.clientWidth, el.clientHeight], contents: [el.scrollWidth, el.scrollHeight],
          }
        }) }
    })
    console.info('Patchbay connection settings', size, JSON.stringify(layout))
    assert.ok(layout.width > 0 && layout.overflow <= 1)
    assert.deepEqual(layout.outside, [])
  }
  const viewport = page.viewportSize()
  if (size === 'phone') await resizeDashboard(page, { width: 320, height: 568 })
  await page.getByTestId('pb-flow-chip-1').filter({ hasText: 'office-docs' }).click()
  const jump = page.getByRole('button', { name: '선택한 연결 보기' })
  const exposed = el => {
    const r = el.getBoundingClientRect()
    return [r.top + 1, r.top + r.height / 2, r.bottom - 1]
      .every(y => el.contains(document.elementFromPoint(r.left + r.width / 2, y)))
  }
  assert.ok(await jump.evaluate(exposed), 'A route press should reveal the settings jump without scrolling the list')
  await capture(page, size + '-rack-route-jump')
  await jump.click()
  const edit = inspector.getByRole('button', { name: '이 연결 편집' })
  assert.ok(await edit.evaluate(exposed), 'Jumping to a connection must reveal its edit button')
  await edit.click()
  await page.getByTestId('pb-connected').getByTestId('patchbay-cable-docs').waitFor({ state: 'attached' })
  assert.ok(await inspector.evaluate(el => document.activeElement === el))
  const save = inspector.getByRole('button', { name: '패치 저장' })
  assert.ok(await save.isDisabled())
  if (size === 'phone') await resizeDashboard(page, viewport)
  await checkFit()
  if (size === 'desktop') {
    await page.getByTestId('pb-connected').evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
    assert.ok(await inspector.evaluate(el => {
      const main = el.closest('.ap-main').getBoundingClientRect()
      const box = el.getBoundingClientRect()
      return box.top >= main.top - 1 && box.bottom <= main.bottom + 1
    }), 'The connection settings scrolled behind the top bar')
  }
  await capture(page, size + '-rack-connection-settings')
  const others = inspector.getByTestId('pb-other-inputs')
  await others.locator('summary').click()
  const neighbour = others.getByRole('link')
  assert.equal(await neighbour.getAttribute('target'), '_blank')
  assert.ok((await neighbour.getAttribute('href')).includes('inbound-docs'))
  await checkFit()
  await others.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-other-inputs')
  await others.locator('summary').click()
  if (size === 'phone') {
    for (const mode of ['NOW', 'STEER']) {
      const option = timing.getByTestId('pb-wake-' + mode)
      const target = await option.evaluate(node => parseFloat(getComputedStyle(node).getPropertyValue('--mobile-touch-target-min')))
      const box = await option.boundingBox()
      assert.ok(target >= 44 && box && box.height >= target, `Mobile pb-wake-${mode} height must be >= ${target}px`)
    }
  }
  const bar = page.getByTestId('pb-draft-bar')
  const preview = async expected => {
    const trigger = inspector.getByTestId('pb-cable-pulse')
    await trigger.click()
    const result = inspector.locator(`[data-result="${expected}"]`)
    await result.waitFor()
    // Check before scrolling or asking Playwright to bring another control into view.
    const visible = await result.evaluate(node => {
      const preview = node.parentElement.querySelector('[data-testid="pb-cable-pulse"]')
      const save = node.parentElement.querySelector('[data-testid="pb-cable-save-patch"]')
      const scope = document.getElementById(save.getAttribute('aria-describedby'))
      if (!scope || !scope.textContent.trim()) return false
      return [node, preview, scope].every(part => {
        const r = part.getBoundingClientRect()
        return [r.top + 1, (r.top + r.bottom) / 2, r.bottom - 1]
          .every(y => part.contains(document.elementFromPoint(r.left + r.width / 2, y)))
      })
    })
    assert.ok(visible, 'The preview, its button and the patch save scope must be readable above the save bar')
  }
  assert.equal(await bar.count(), 0)
  await preview('open')
  await timing.getByTestId('pb-wake-STEER').click()
  await bar.waitFor()
  await preview('open')
  await capture(page, size + '-rack-preview-over-draft')
  await checkWireCaption(page, size, capture)
  await checkDraftBar(bar, size, 'edit')
  const readableChange = el => el.scrollWidth <= el.clientWidth + 1 && el.scrollHeight <= el.clientHeight + 1
  assert.ok(await bar.locator('.pb-draft-detail').evaluate(readableChange),
    'A single timing change should name both the old and the new timing')
  // At the very end of the rack a sticky footer rests above the page
  // padding. Check the sticky position during a real scroll first.
  const scrollTo = fraction => bar.evaluate((el, ratio) => {
    const frame = el.closest('.ap-main')
    frame.scrollTo({ top: (frame.scrollHeight - frame.clientHeight) * ratio, behavior: 'instant' })
    return frame.scrollTop
  }, fraction)
  const start = await scrollTo(0)
  const initial = await checkDraftBar(bar, size, 'start')
  const checkPanel = async (position, state) => {
    if (size !== 'desktop') return
    const panel = await inspector.boundingBox()
    assert.ok(panel && panel.height > 0 && panel.y + panel.height <= position.top + 1,
      'The settings panel must fit above the save bar at ' + state + ' ' + JSON.stringify({ panel, position }))
  }
  await checkPanel(initial, 'page top')
  if (size === 'desktop') {
    for (const button of [inspector.getByTestId('pb-cable-pulse'), save]) {
      assert.ok(await button.evaluate(exposed), 'The whole preview and save buttons should be reachable at the top of the office rack')
    }
  }
  await capture(page, size + '-rack-draft-start')
  assert.ok(await scrollTo(0.5) > start, 'The rack did not scroll')
  const middle = await checkDraftBar(bar, size, 'middle')
  assert.ok(Math.abs(initial.bottom - middle.bottom) <= 1, 'The draft actions moved while scrolling')
  await checkPanel(middle, 'page middle')
  const bank = page.getByTestId('pb-connected')
  await bank.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  const scrolled = await checkDraftBar(bar, size, 'scroll')
  await checkPanel(scrolled, 'connected rack')
  await capture(page, size + '-rack-draft-bar')
  const fullscreen = page.getByTestId('pb-fullscreen-toggle')
  await fullscreen.click()
  await bank.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await checkPanel(await checkDraftBar(bar, size, 'fullscreen'), 'fullscreen')
  const review = bar.getByRole('button', { name: '변경 검토' })
  await review.click()
  const comparison = page.getByRole('dialog', { name: '패치 버전 비교' })
  await comparison.locator('[data-change="modify"]').waitFor()
  assert.equal(await comparison.locator('[data-change="add"], [data-change="remove"]').count(), 0)
  await capture(page, size + '-rack-draft-review')
  const received = []
  const endpoint = url => url.origin === origin && url.pathname === '/api/v1/auth/patch-plans/rehearse'
  await page.route(endpoint, async route => {
    const req = route.request()
    const body = req.postDataJSON()
    received.push({ req, body })
    const sample = { ...body.sample, effects: [{ kind: 'wake', cables: ['docs'] }] }
    await route.fulfill({ json: { kind: 'compared', sample, before: sample } })
  }, { times: 1 })
  await comparison.getByTestId('pb-version-compare').click()
  const from = office.cables[0].fromJack
  await comparison.getByTestId('pb-version-source').selectOption(from)
  const runTrial = comparison.getByTestId('recipe-trial-run')
  await runTrial.focus()
  await page.keyboard.press('Enter')
  const result = comparison.getByTestId('pb-version-results')
  await result.waitFor()
  assert.ok(await runTrial.evaluate(el => document.activeElement === el))
  assert.equal(received.length, 1)
  const [{ req, body }] = received
  assert.equal(req.headers()['x-masc-expected-user-id'], 'example')
  assert.equal(body.patch_id, office.id)
  assert.equal(body.expected_revision, office.revision)
  assert.equal(body.compare_saved, true)
  assert.deepEqual(body.sample, { from, actor: null, goal_id: null })
  assert.equal(parse(body.draft_toml).cables.find(c => c.id === 'docs').wake, 'steer')
  const rows = await result.locator('[data-cable="docs"]').allTextContents()
  assert.equal(rows.length, 2)
  assert.notEqual(rows[0], rows[1], 'The same cable must resolve to the timing of its own version')
  assert.ok(await result.evaluate(el => [el, el.closest('.pb-version-trial'), el.closest('dialog')].every(
    box => box.scrollWidth <= box.clientWidth + 1)))
  await result.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-draft-trial')
  // Reproduce a key aimed at the body, e.g. when a focused control disappears.
  await runTrial.evaluate(el => el.blur())
  await page.keyboard.press('Escape')
  await comparison.waitFor({ state: 'detached' })
  assert.ok(await review.evaluate(el => document.activeElement === el))
  assert.equal(await fullscreen.getAttribute('aria-pressed'), 'true')
  assert.ok(await timing.getByTestId('pb-wake-STEER').isVisible())
  assert.equal(await timing.getByTestId('pb-wake-STEER').getAttribute('aria-pressed'), 'true')
  await fullscreen.click()
  // Exercise the width where the inspector changes columns, and a short
  // phone. Keep the same open draft through every resize.
  try {
    const sizes = size === 'phone' ? [[320, 568], [390, 844]] : [[1280, 720], [1366, 768]]
    for (const [width, height] of sizes) {
      await resizeDashboard(page, { width, height })
      await checkFit()
      await preview('open')
      await checkDraftBar(bar, size, width + 'x' + height)
      await capture(page, size + '-rack-preview-' + width + '-' + height)
    }
  } finally {
    await resizeDashboard(page, viewport)
  }
  const scale = await page.evaluate(() => {
    const style = document.documentElement.style
    const prior = style.getPropertyValue('--ui-scale')
    style.setProperty('--ui-scale', '1.35')
    return prior
  })
  try {
    for (const mode of ['AT_TICK', 'CARRY']) {
      const option = timing.getByTestId('pb-wake-' + mode)
      await option.click()
      assert.equal(await option.getAttribute('aria-pressed'), 'true')
    }
    assert.ok(await save.isEnabled())
    assert.ok(await bar.locator('.pb-draft-detail').evaluate(readableChange),
      'Large text should keep the new timing readable')
    const when = inspector.getByTestId('pb-cable-when-kind')
    const gate = inspector.getByTestId('pb-cable-gate-kind')
    // An Add-on output carries no Goal pointer. A phase gate checks the
    // current Goal itself, independently of the event's references.
    assert.equal(await when.locator('option[value="goal:office-documents"]:enabled').count(), 0)
    await when.selectOption('has_ref:addon_output')
    const goals = inspector.getByLabel('선택한 목표').locator('dd')
    await gate.selectOption('goal_phase:office-ledger')
    assert.deepEqual(await goals.evaluateAll(nodes => nodes.map(node => node.title)), ['office-ledger'])
    await gate.selectOption('goal_phase:office-documents')
    assert.equal(await goals.count(), 1)
    assert.ok(await goals.evaluate(el => {
      const range = document.createRange()
      range.selectNodeContents(el)
      return range.getClientRects().length > 1 && el.scrollHeight <= el.clientHeight + 1
    }), 'The selected goal must wrap before saving')
    await checkFit()
    await inspector.getByRole('button', { name: '설정 닫기', exact: true }).click({ trial: true })
    await timing.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await capture(page, size + '-rack-connection-large')
    await gate.selectOption('always_closed')
    await preview('blocked')
    await capture(page, size + '-rack-preview-blocked')
    await checkWireCaption(page, size, capture, true)
    await checkFit()
    await save.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await save.click({ trial: true })
    await checkDraftBar(bar, size, 'large')
    await capture(page, size + '-rack-connection-confirm')
    if (size === 'phone') {
      const selected = bank.locator('[data-pb-wire="ledger"]')
      await selected.press('Enter')
      await bank.locator('[data-caption-for="ledger"]').tap()
      assert.equal(await selected.getAttribute('aria-pressed'), 'true')
      assert.ok(await inspector.evaluate(node => node === document.activeElement))
      await bank.locator('[data-stop-for="docs"]').tap()
      assert.equal(await bank.locator('[data-pb-wire="docs"]').getAttribute('aria-pressed'), 'true')
      assert.ok(await inspector.evaluate(node => node === document.activeElement))
    }
    await gate.selectOption('always_open')
    await when.selectOption('any')
    assert.equal(await goals.count(), 0)
    await timing.getByTestId('pb-wake-NOW').click()
    await bar.waitFor({ state: 'detached' })
    assert.ok(await save.isDisabled(), 'Restoring all options must clear the pending save')
    await inspector.locator('[data-result="blocked"]').waitFor({ state: 'detached' })
  } finally {
    await page.evaluate(value => document.documentElement.style.setProperty('--ui-scale', value), scale)
  }
  // Changes must describe the edited receiver, even while inspecting a
  // different one. Undo affects only the last explicit disconnection.
  await timing.getByTestId('pb-wake-CARRY').click()
  const receivers = bar.getByTestId('pb-draft-receivers')
  await page.getByTestId('pb-flow-chip-2').filter({ hasText: 'office-ledger' }).click()
  assert.match(await receivers.innerText(), /office-docs/)
  assert.doesNotMatch(await receivers.innerText(), /office-ledger/)
  await jump.click()
  await timing.getByTestId('pb-wake-AT_TICK').click()
  await inspector.getByTestId('pb-cable-unplug').click()
  const undo = bar.getByTestId('pb-undo-unplug')
  await undo.waitFor()
  assert.ok(await undo.evaluate(el => document.activeElement === el))
  assert.ok(await undo.evaluate(exposed), 'Undo should be reachable at the moment of disconnect')
  assert.match(await receivers.innerText(), /office-ledger/)
  await checkDraftBar(bar, size, 'undo')
  await capture(page, size + '-rack-undo-unplug')
  await undo.press('Enter')
  await undo.waitFor({ state: 'detached' })
  assert.equal(await timing.getByTestId('pb-wake-AT_TICK').getAttribute('aria-pressed'), 'true')
  await timing.getByTestId('pb-wake-NOW').click()
  assert.doesNotMatch(await receivers.innerText(), /office-ledger/)
  await page.getByTestId('pb-flow-chip-1').click()
  assert.equal(await timing.getByTestId('pb-wake-CARRY').getAttribute('aria-pressed'), 'true')
  await timing.getByTestId('pb-wake-NOW').click()
  await bar.waitFor({ state: 'detached' })
  await inspector.getByRole('button', { name: '설정 닫기' }).click()
  await inspector.waitFor({ state: 'detached' })

  // Restoring the current saved patch removes the review trigger itself.
  // Keyboard navigation must resume at the rack rather than at the page top.
  const power = page.getByTestId('patchbay-toggle-enabled')
  const enabled = await power.getAttribute('aria-checked')
  await power.click()
  assert.notEqual(await power.getAttribute('aria-checked'), enabled)
  const route = page.getByTestId('pb-flow-chip-1')
  await route.click()
  await inspector.waitFor()
  await review.press('Enter')
  await comparison.getByRole('button', { name: '저장본으로 되돌리기' }).press('Enter')
  await bar.waitFor({ state: 'detached' })
  assert.equal(await power.getAttribute('aria-checked'), enabled)
  const heading = page.getByRole('heading', { name: '배선 랙' })
  await heading.and(page.locator(':focus')).waitFor()
  assert.ok(await heading.evaluate(node => {
    const rect = node.getBoundingClientRect()
    return node.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
  }), 'After restoring the saved version, the focused heading should be visible')
  await route.click()
  await inspector.waitFor()
  assert.equal(await timing.getByTestId('pb-wake-NOW').getAttribute('aria-pressed'), 'true')
  await inspector.getByRole('button', { name: '설정 닫기' }).click()
}

async function showShelves(page, patch) {
  await page.getByTestId('patchbay-patch-select').selectOption(patch.id)
  await page.getByTestId('patchbay-cable-' + patch.cables[0].id).waitFor({ state: 'attached' })
  if (await page.getByTestId('pb-connected').count()) {
    await page.getByTestId('pb-view-horizontal').or(page.getByTestId('pb-all-modules')).click()
  }
  const rack = page.getByTestId('patchbay-chassis')
  const corridor = rack.locator('[data-pb-corridor]')
  await corridor.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await page.mouse.move(0, 0)
  return { rack, corridor }
}

async function checkShelfBranches(page, size, capture, fan) {
  // Observe the very first frame with all the paths. Waiting for the wires
  // to line up would miss stale endpoints during a corridor height change.
  const first = await page.evaluateHandle(cables => {
    const state = { ends: null }
    function sample() {
      const root = document.querySelector('[data-testid="patchbay-chassis"]')
      const paths = cables.map(c => root?.querySelector('[data-pb-wire="' + c.id + '"]'))
      if (!root?.querySelector('[data-pb-corridor]') || paths.some(p => !p)) {
        requestAnimationFrame(sample)
        return
      }
      const jacks = new Map([...root.querySelectorAll('[data-pb-jack]')].map(el => [el.dataset.pbJack, el]))
      state.ends = cables.flatMap(({ fromJack, toJack }, i) => [fromJack, toJack].map((jack, end) => {
        const path = paths[i]
        const point = path.getPointAtLength(end * path.getTotalLength()).matrixTransform(path.getScreenCTM())
        const box = jacks.get(jack).getBoundingClientRect()
        return { jack, distance: Math.hypot(point.x - box.x - box.width / 2, point.y - box.y - box.height / 2) }
      }))
    }
    requestAnimationFrame(sample)
    return state
  }, fan.cables)
  const { rack: shelf } = await showShelves(page, fan)
  await page.waitForFunction(state => state.ends !== null, first)
  const { ends } = await first.jsonValue()
  await first.dispose()
  console.info('Patchbay first frame', size, ends.length, 'ends, max offset', Math.max(...ends.map(e => e.distance)))
  for (const { jack, distance } of ends) assert.ok(distance < 1, jack + ' missed its wire by ' + distance + 'px')

  // Each wire needs a real hit target inside the visible corridor, with
  // no neighbouring pointer stroke at that point.
  const targets = await shelf.evaluate(root => {
    const paths = [...root.querySelectorAll('.pb-cable-hit')]
    const { top, bottom } = root.querySelector('[data-pb-corridor]').getBoundingClientRect()
    return paths.map(path => {
      const length = path.getTotalLength()
      const matrix = path.getScreenCTM()
      const radius = parseFloat(getComputedStyle(path).strokeWidth) / 2
      if (!(radius > 0)) throw Error('Wire has no pointer stroke')
      for (let d = 0; d < length; d += radius) {
        const p = path.getPointAtLength(d)
        const { x, y } = p.matrixTransform(matrix)
        if (y > top + radius && y < bottom - radius && document.elementFromPoint(x, y) === path
          && !paths.some(other => other !== path && other.isPointInStroke(p))) {
          return { id: path.dataset.pbWire, x, y }
        }
      }
      throw Error('Cannot pick branch ' + path.dataset.pbWire)
    })
  })
  assert.deepEqual(targets.map(t => t.id).sort(), fan.cables.map(c => c.id).sort())
  await capture(page, size + '-rack-fan-out')
  const { x, y, id } = targets[0]
  await page.mouse.click(x, y)
  await shelf.locator('[data-pb-wire="' + id + '"][aria-pressed="true"]').waitFor({ state: 'attached' })
}

// Start with independent senders and receivers. Scrolling just one shelf
// brings the parallel runs into the same part of the visible corridor.
async function checkScrolledWires(page, patch, capture) {
  const { rack, corridor } = await showShelves(page, patch)
  const before = await rack.evaluate(root => {
    const shelf = root.querySelector('[data-pb-shelf-scroll="bot"]')
    const height = root.querySelector('[data-pb-corridor]').getBoundingClientRect().height
    shelf.scrollTo({ left: shelf.scrollWidth, behavior: 'instant' })
    return { height, travel: shelf.scrollLeft }
  })
  assert.ok(before.travel > 0)
  await page.waitForFunction(({ id, toJack }) => {
    const path = document.querySelector('[data-pb-wire="' + id + '"]')
    const socket = [...document.querySelectorAll('[data-pb-jack]')].find(el => el.dataset.pbJack === toJack)
    const end = path.getPointAtLength(path.getTotalLength()).matrixTransform(path.getScreenCTM())
    const r = socket.getBoundingClientRect()
    return Math.abs(end.x - r.left - r.width / 2) < 1
  }, patch.cables[0])
  // A wire turning down to its jack has to cross the level runs below it,
  // and the sizes of the cards decide where. Look for room along the visible
  // level run of each wire instead of at one fixed point.
  const { height, stroke, wires, uneven } = await corridor.evaluate(el => {
    const box = el.getBoundingClientRect()
    const centre = box.left + box.width / 2
    const paths = [...el.closest('.pb-chassis').querySelectorAll('.pb-cable-hit')]
    // The checks below leave these out, so the log has to name them.
    const uneven = []
    const wires = paths.flatMap(path => {
      const length = path.getTotalLength()
      const matrix = path.getScreenCTM()
      const point = d => path.getPointAtLength(d).matrixTransform(matrix)
      const { y } = point(length / 2)
      if (Math.abs(point(length / 3).y - point(2 * length / 3).y) > 0.1) {
        uneven.push(path.dataset.pbWire)
        return []
      }
      const level = []
      for (let d = 0; d < length; d++) {
        const p = point(d)
        if (p.x > box.left && p.x < box.right && Math.abs(p.y - y) <= 0.1) level.push(p.x)
      }
      if (!level.length) return []
      let free = []
      let run = []
      for (const x of level) {
        if (document.elementFromPoint(x, y) === path) run.push(x)
        else run = []
        if (run.length > free.length) free = [...run]
      }
      const left = Math.min(...level)
      const right = Math.max(...level)
      return [{ id: path.dataset.pbWire, y, left, right, central: left <= centre && centre <= right,
        free: free.length, x: free[free.length >> 1] }]
    })
    return { height: box.height, stroke: parseFloat(getComputedStyle(paths[0]).strokeWidth), wires, uneven }
  })
  console.info('Patchbay shelf travel', before.travel, 'height', height, 'pointer stroke', stroke, 'level runs', wires, 'left out', uneven)
  await capture(page, 'phone-rack-scrolled')
  assert.equal(height, before.height)
  assert.ok(stroke > 0, 'Wire has no pointer stroke')
  for (const [i, a] of wires.entries()) {
    for (const b of wires.slice(i + 1)) {
      if (Math.min(a.right, b.right) < Math.max(a.left, b.left)) continue
      assert.ok(Math.abs(a.y - b.y) >= stroke, 'The pointer strokes of ' + a.id + ' and ' + b.id + ' overlap along their level runs')
    }
  }
  const central = wires.filter(w => w.central)
  assert.ok(central.length >= 2, 'Need parallel runs across the centre of the rack')
  // Crossings may interrupt a run, but one stretch has to fit a finger.
  for (const { id, free } of central) assert.ok(free >= 44, id + ' has only ' + free + 'px without another wire on top')
  const { id, x, y } = central[0]
  await page.mouse.click(x, y)
  await rack.locator('[data-pb-wire="' + id + '"][aria-pressed="true"]').waitFor({ state: 'attached' })
}

// The long Keeper sends one signal and receives another. A short name
// should stay on one line while the other end wraps on the narrow rack.
export async function checkRackNames({ page, origin, size, capture, choose }) {
  const longName = 'notification-service-channel-review-coordinator'
  const keeper = name => moduleAddrKey({ kind: 'keeper', name })
  const cable = (id, fromJack, toJack, gate = null) => ({
    id, fromJack, fromJackProduced: true, toJack,
    wake: 'NOW', whenFilter: 'any', excludeActor: false, gate, judge: null, review: null,
    lastSubjectKey: null, lastFiredAt: null, passage: { waiting: null, undelivered: [], recentDeliveries: [] },
  })
  const wire = (id, fromJack, receiver, gate) => cable(id, fromJack, inJack(keeper(receiver), 'inbox'), gate)
  const patch = {
    ...createEmptyPatch('review-chain', '제출한 작업을 검토해 전달하기'),
    enabled: true, operatorAuthority: true, outsideText: [], judges: [], walks: [],
    mounted: [], bays: [], layout: null, selfRunningLoop: null, revision: 'b'.repeat(64),
    authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
    cables: [
      wire('submit', outJack('domain:tasks', 'task_submitted'), longName, 'approval_clear'),
      wire('handoff', outJack(keeper(longName), 'verdict_approved'), 'dawn'),
      wire('hold', outJack('domain:tasks', 'task_submitted'), 'mist', 'false'),
    ],
  }
  for (const cable of patch.cables) assert.ok(parseOutJack(cable.fromJack), 'Unknown output ' + cable.fromJack)
  const source = moduleAddrKey({ kind: 'addon', runId: 'compute', installationId: 'office-ready' })
  const office = {
    ...patch, id: 'work-receipts', name: '사무실 처리 결과 전달',
    cables: ['docs', 'ledger', 'machine', 'mail', 'secretary'].map(name =>
      wire(name, outJack(source, 'office-' + name), 'office-' + name)),
  }
  const fan = {
    ...patch, id: 'announce-work', name: '팀에 작업 전달',
    cables: ['dawn', 'mist', 'noon', 'rain', 'sunset', 'tide', 'moon']
      .map(name => wire('fan-' + name, patch.cables[0].fromJack, name)),
  }
  const addon = installationId => moduleAddrKey({ kind: 'addon', runId: 'compute', installationId })
  const parallel = {
    ...patch, id: 'receipts-by-team', name: '팀별 처리 결과',
    cables: Array.from({ length: 12 }, (_, i) => cable('pair-' + i,
      outJack(addon('source-' + i), 'ready'), inJack(addon('receiver-' + i), 'refresh'))),
  }
  const saves = []
  const newer = { ...office, name: '서버에서 바꾼 결과 전달', revision: 'e'.repeat(64) }
  // The setup wizard first exercises a workspace with no groups. Add
  // one through a real refresh while an operator has a cable draft open.
  let readerGoals = null
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    if (op === 'PatchbayRelaySavePatchMutation') {
      saves.push(vars)
      return route.fulfill({ json: { data: { savePatch: { __typename: 'PatchRevisionConflict', id: office.id } } } })
    }
    if (op !== 'PatchbayRelayQuery') return route.fallback()
    const response = await route.fetch()
    const json = await response.json()
    const neighbour = {
      ...patch, id: 'inbound-docs', name: '작업 기록 보관',
      cables: [wire('archive', patch.cables[0].fromJack, 'office-docs', 'approval_clear')],
    }
    json.data.patchbay.patches = [patch, saves.length ? newer : office, neighbour, fan, parallel].map(p => ({ ...p, toml: renderPatchToml(p) }))
    const offer = (jack, exampleInput, ...signalCases) => ({ jack, produced: true, exampleInput, signalCases })
    const submission = { canNameActor: true, filters: ['GOAL_ID'], references: ['TASK', 'GOAL', 'VERIFICATION'] }
    const accepted = { ...submission, canNameActor: false, filters: ['GOAL_ID', 'VERDICT_APPROVED'] }
    const rejected = { ...submission, canNameActor: false, filters: ['GOAL_ID', 'VERDICT_REJECTED'] }
    const toolName = 'masc_transition'
    const tool = moduleAddrKey({ kind: 'tool', name: toolName })
    // The Relay query carries complete jack addresses, prior to mapRelaySnapshot.
    json.data.patchbay.availableTools = [
      { toolName, category: 'task', outPorts: ['all', 'called', 'succeeded', 'failed'].map(port => outJack(tool, port)) },
      ...json.data.patchbay.availableTools.filter(t => t.toolName !== toolName),
    ]
    json.data.patchbay.outJacks = [
      offer(outJack(keeper('dawn'), 'approval_requested'), 'APPROVAL',
        { canNameActor: true, filters: ['GOAL_ID', 'TOOL_NAME'], references: ['TASK', 'GOAL'] }),
      offer(patch.cables[0].fromJack, 'TASK', submission),
      offer(patch.cables[1].fromJack, 'WORK', accepted),
      offer(outJack('goal:review-chain', 'executing'), 'FIXED', { canNameActor: true, filters: ['GOAL_ID'], references: ['GOAL'] }),
      ...office.cables.map(c => offer(c.fromJack, 'FIXED', { canNameActor: false, filters: [], references: ['ADDON_OUTPUT'] })),
      ...json.data.patchbay.configuredKeeperNames.map(name => offer(outJack(keeper(name), 'task_submitted'), 'WORK', submission)),
      offer(outJack('domain:verifier', 'all'), null, accepted, rejected),
      offer(outJack('domain:verifier', 'verdict_approved'), 'VERDICT', accepted),
      offer(outJack('domain:verifier', 'verdict_rejected'), 'VERDICT', rejected),
      offer(outJack('domain:verifier', 'verdict_stopped'), 'VERDICT', rejected),
    ]
    json.data.patchbay.goalThroughput.linkedGoalIds = ['office-ledger', 'office-documents', 'review-chain']
    if (readerGoals !== null) json.data.patchbay.groups.push({
      id: 'readers', name: '문서 검토팀', description: '', instructions: '',
      goals: readerGoals, requiredIdentities: [], members: [], outJacks: [], checks: [],
      checkRuns: { __typename: 'PatchbayCheckRunsListing', unreadableRows: 0, endVerified: true, runs: [] },
    })
    return route.fulfill({ response, json })
  })
  if (size === 'phone') await resizeDashboard(page, { width: 320, height: 720 })
  await page.getByTestId('lanes-view-patchbay').click()
  const route = index => page.getByTestId('pb-flow-chip-' + index).filter({ hasText: longName })
  await route(2).waitFor()
  await choose('ink')
  const recipes = page.getByTestId('pb-recipes-open')
  await recipes.click()
  const sheet = page.getByRole('dialog', { name: '업무 조합' })
  await sheet.getByTestId('recipe-search').fill('그룹사 분할')
  await sheet.getByTestId('recipe-99').click()
  await sheet.getByRole('heading', { name: '그룹사 분할과 독립 운영' }).waitFor()
  await capture(page, size + '-rack-recipes')
  await page.keyboard.press('Escape')
  await sheet.waitFor({ state: 'detached' })
  await recipes.and(page.locator(':focus')).waitFor()
  await checkRecipeTrial({ page, origin, sheet, size, capture })
  await recipes.and(page.locator(':focus')).waitFor()
  assert.equal(await page.getByTestId('patchbay-patch-select').inputValue(), patch.id)
  assert.equal(await page.getByTestId('patchbay-unsaved-tag').count(), 0, 'Browsing left unsaved changes')
  await page.mouse.move(0, 0)
  await page.evaluate(() => document.fonts.ready)
  await checkRouteText(route(1), 'long receiver')
  await checkRouteText(route(2), 'long sender')
  const short = route(2).locator('.pb-flow-end').filter({ hasText: 'dawn' })
  const lines = await short.evaluate(node => {
    const range = document.createRange()
    range.selectNodeContents(node)
    return range.getClientRects().length
  })
  assert.equal(lines, 1, 'The sender crowded out a short receiver')
  await page.locator('.pb-deck-head').evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await capture(page, size + '-rack-names')
  // Use the same saved patch and theme for both layouts. On a narrow screen
  // the summary at the top fills the viewport before the wires begin.
  const shelf = page.getByTestId('patchbay-chassis')
  await shelf.getByTestId('patchbay-cable-hold').waitFor({ state: 'attached' })
  await shelf.locator('[data-pb-corridor]').evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-shelves')
  // Saved patches open in view mode. Only editable jacks accept Shift+click.
  const mode = page.getByTestId('pb-mode-toggle')
  assert.equal(await mode.getAttribute('data-mode'), 'view')
  await mode.click()
  await mode.and(page.locator('[data-mode="edit"]')).waitFor()
  assert(await page.getByTestId('patchbay-save-btn').isDisabled(), 'Browsing changed the saved patch')
  await checkConnectedLayout(page, patch, size, capture)
  const output = page.getByTestId('pb-jack-' + patch.cables[0].fromJack)
  await output.scrollIntoViewIfNeeded()
  // Observe the actual animation where motion is enabled. Inspect the final
  // instant before the packet disappears, without a sleep or a screenshot match.
  const landing = size === 'phone' ? null : await page.getByTestId('patchbay-chassis').evaluateHandle(root => {
    const sample = { distance: null }
    function measure(event) {
      const packet = event.target
      if (!packet.matches('.pb-pulse-packet[data-preview-stop]')) return
      const travel = packet.getAnimations().find(a => a.animationName === event.animationName)
      const id = packet.closest('[data-cable-id]').dataset.cableId
      const pin = root.querySelector('[data-preview-for="' + id + '"] .pb-preview-stop-pin')
      travel.currentTime = travel.effect.getComputedTiming().endTime - 0.1
      const a = packet.querySelector('.pb-bead').getBoundingClientRect()
      const b = pin.getBoundingClientRect()
      sample.distance = Math.hypot((a.left + a.right - b.left - b.right) / 2, (a.top + a.bottom - b.top - b.bottom) / 2)
      root.removeEventListener('animationstart', measure)
    }
    root.addEventListener('animationstart', measure)
    return sample
  })
  await output.click({ modifiers: ['Shift'] })
  if (landing) {
    await page.waitForFunction(event => event.distance !== null, landing)
    const distance = await landing.evaluate(event => event.distance)
    await landing.dispose()
    assert(distance <= 2, 'Stopped packet missed its pin by ' + distance + 'px')
    console.info('Patchbay stop distance', distance)
  }
  const stops = page.getByRole('group', { name: '미리보기에서 멈춘 연결' })
  const blocked = stops.getByRole('button', { name: /조건 차단.*mist/ })
  const conditional = stops.getByRole('button', { name: /사건 확인 필요/ }).filter({ hasText: longName })
  await blocked.click()
  assert.equal(await page.getByTestId('patchbay-cable-hold').getByRole('button').getAttribute('aria-pressed'), 'true')
  await conditional.press('Enter')
  assert.equal(await blocked.getAttribute('aria-pressed'), 'false')
  assert.equal(await page.getByTestId('patchbay-cable-submit').getByRole('button').getAttribute('aria-pressed'), 'true')
  assert.ok(await stops.evaluate(el => el.scrollWidth <= el.clientWidth))
  await stops.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-branches')
  await page.getByRole('button', { name: '미리보기 표시 지우기' }).click()
  await stops.waitFor({ state: 'detached' })

  // The same job passes from submission to a verdict. The reviewer can
  // skip the submitter on the first wire, not on the decision after it.
  const settings = page.getByRole('complementary', { name: '선택한 연결' })
  const filter = settings.getByTestId('pb-cable-when-kind')
  await route(2).click()
  await filter.waitFor()
  assert.equal(await settings.getByTestId('pb-cable-excl').count(), 0)
  assert.equal(await filter.locator('option[value="verdict:rejected"]:enabled').count(), 0)
  await filter.selectOption('verdict:approved')
  await filter.selectOption('any')
  await settings.getByRole('button', { name: '설정 닫기', exact: true }).click()
  await route(1).click()
  await settings.getByTestId('pb-cable-excl').waitFor()
  await filter.selectOption('has_ref:verification')
  assert.equal(await filter.inputValue(), 'has_ref:verification')
  const refresh = page.locator('.ln-hero-actions').getByRole('button', { name: '새로고침', exact: true })
  const refreshReaders = async goals => {
    readerGoals = goals
    const kept = page.getByTestId('pb-draft-refreshed')
    assert.equal(await kept.count(), 0, 'Another edit must clear the previous refresh receipt')
    await refresh.click()
    await kept.waitFor()
  }
  await refreshReaders(['office-documents', 'review-chain'])
  await filter.selectOption('group_goals:readers')
  assert.equal(await filter.inputValue(), 'group_goals:readers')
  const selection = settings.getByLabel('선택한 목표')
  const selectedIds = () => selection.locator('dd').evaluateAll(nodes => nodes.map(node => node.title))
  assert.deepEqual(await selectedIds(), readerGoals)
  await selection.scrollIntoViewIfNeeded()
  assert.ok(await selection.evaluate(el => el.scrollWidth <= el.clientWidth), 'Group goals must wrap inside the inspector')
  await capture(page, size + '-rack-follow-group-goals')
  await refreshReaders(['office-ledger'])
  await selection.getByTitle('office-ledger', { exact: true }).waitFor()
  assert.deepEqual(await selectedIds(), readerGoals)
  // A second read without an intervening edit must still update the live region.
  const bar = page.getByTestId('pb-draft-bar')
  const notice = bar.getByRole('status').filter({ has: page.getByTestId('pb-draft-refreshed') })
  const firstNotice = await notice.innerText()
  readerGoals = ['review-chain']
  await refresh.click()
  await selection.getByTitle('review-chain', { exact: true }).waitFor()
  assert.deepEqual(await selectedIds(), readerGoals)
  assert.notEqual(await notice.innerText(), firstNotice)
  assert.equal(await filter.inputValue(), 'group_goals:readers')
  await filter.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await checkDraftBar(bar, size, 'refreshed goals')
  await capture(page, size + '-rack-refreshed-group-goals')
  // A shared sender (hold) or recipient (handoff) must not spread the
  // draft's Goal to an unrelated wire. Clearing focus restores both.
  await settings.getByRole('button', { name: '설정 닫기', exact: true }).click()
  const handoff = page.getByTestId('patchbay-cable-handoff')
  const hold = page.getByTestId('patchbay-cable-hold')
  await handoff.waitFor({ state: 'attached' })
  await hold.waitFor({ state: 'attached' })
  await page.getByTestId('pb-filter-menu-btn').click()
  const reviewGoal = page.getByTestId('pb-goal-chip-review-chain')
  await reviewGoal.click()
  await handoff.waitFor({ state: 'detached' })
  await hold.waitFor({ state: 'detached' })
  await reviewGoal.press('Escape')
  await reviewGoal.waitFor({ state: 'detached' })
  const focusedCable = page.getByTestId('patchbay-cable-submit')
  await focusedCable.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-rack-focused-group-goal')
  await page.getByTestId('pb-filter-menu-btn').click()
  const allGoals = page.getByRole('button', { name: '모든 목표', exact: true })
  await allGoals.click()
  await allGoals.press('Escape')
  await handoff.waitFor({ state: 'attached' })
  await hold.waitFor({ state: 'attached' })
  await route(1).click()
  assert.equal(await filter.inputValue(), 'group_goals:readers')
  await filter.selectOption('any')
  await settings.getByRole('button', { name: '설정 닫기', exact: true }).click()
  assert.ok(await page.getByTestId('patchbay-save-btn').isDisabled(), 'Restoring the two filters should restore the saved draft')
  assert.deepEqual(saves, [])

  await choose('glass')
  await checkShelfBranches(page, size, capture, fan)
  if (size === 'phone') await checkScrolledWires(page, parallel, capture)
  // Each output has its own row and its own destination, so none should cross another.
  await page.getByTestId('patchbay-patch-select').selectOption(office.id)
  await mode.and(page.locator('[data-mode="view"]')).waitFor()
  await checkOfficeSettings(page, size, capture, origin, office)
  const connected = page.getByTestId('pb-connected')
  await connected.getByTestId('patchbay-cable-docs').waitFor({ state: 'attached' })
  await checkBanksFit(connected)
  await connected.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await page.mouse.move(0, 0)
  await capture(page, size + '-rack-office')
  for (const cable of office.cables) {
    const from = await connected.getByTestId('pb-jack-' + cable.fromJack).boundingBox()
    const to = await connected.getByTestId('pb-jack-' + cable.toJack).boundingBox()
    assert(from && to && from.x < to.x && Math.abs(from.y - to.y) < from.height / 2, 'Crossed office route ' + cable.id)
  }
  await page.getByTestId('pb-filter-menu-btn').click()
  const search = page.getByRole('searchbox', { name: '목표 이름 또는 ID 검색' })
  await search.fill('office')
  await page.getByTestId('pb-goal-chip-office-ledger').waitFor()
  assert.equal(await page.getByTestId('pb-goal-chip-review-chain').count(), 0)
  await search.fill('사무실')
  const longGoal = page.getByTestId('pb-goal-chip-office-documents')
  await longGoal.waitFor()
  assert(await longGoal.evaluate(button =>
    ['left', 'start'].includes(getComputedStyle(button).textAlign)
    && button.scrollWidth <= button.clientWidth + 1 && button.scrollHeight <= button.clientHeight + 1),
  'Long goal title was centred or clipped')
  await capture(page, size + '-rack-goals')
  await search.press('Escape')
  const addWire = page.getByTestId('pb-connect-search')
  const focused = locator => locator.and(page.locator(':focus')).waitFor()
  await addWire.press('Enter')
  await focused(page.getByRole('searchbox', { name: '내보낼 잭 검색' }))
  await page.getByTestId('pb-wire-option-' + office.cables[0].fromJack).click()
  const receiver = page.getByRole('searchbox', { name: '받는 잭 검색' })
  await focused(receiver)
  await receiver.fill('office-')
  assert(await page.getByTestId('pb-wire-option-' + office.cables[0].toJack).isDisabled())
  await capture(page, size + '-rack-receivers')
  await page.getByTestId('pb-wire-option-' + office.cables[1].toJack).press('Enter')
  await focused(addWire)
  const wires = connected.locator('[data-pb-wire]')
  await wires.nth(office.cables.length).waitFor({ state: 'attached' })
  assert.equal(await wires.count(), office.cables.length + 1)
  const selectedRoute = page.getByTestId('pb-flow-chip-' + (office.cables.length + 1))
  assert.equal(await selectedRoute.getAttribute('aria-current'), 'true')
  const currentJump = page.getByRole('button', { name: '선택한 연결 보기' })
  assert.ok(await currentJump.evaluate(button => button.previousElementSibling?.getAttribute('aria-current') === 'true'),
    'A collapsed list must keep the settings jump with the selected route')
  await checkDraftBar(bar, size, 'added connection')
  const save = page.getByTestId('patchbay-save-btn')
  assert(await save.isEnabled(), 'Connecting the receiver did not edit the draft')
  await save.click()
  const compare = bar.getByRole('button', { name: '저장본 비교' })
  await compare.waitFor()
  assert.equal(saves.length, 1)
  assert.equal(saves[0].id, office.id)
  assert.equal(saves[0].expectedRevision, office.revision)
  assert.equal(parse(saves[0].toml).cables.length, office.cables.length + 1)
  const reachable = el => {
    const controls = [...el.querySelectorAll('button')]
    return controls.length === 3 && el.scrollWidth <= el.clientWidth + 1 && controls.every(button => {
      const r = button.getBoundingClientRect()
      return button.scrollWidth <= button.clientWidth + 1
        && button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2))
    })
  }
  assert.ok(await bar.evaluate(reachable), 'Compare, copy and discard should stay in reach after a conflict')
  await capture(page, size + '-rack-revision-conflict')
  await compare.click()
  const comparison = page.getByRole('dialog', { name: '패치 버전 비교' })
  await comparison.locator('[data-change="add"]').waitFor()
  assert.ok((await comparison.textContent()).includes(newer.name))
  assert.equal(await comparison.getByRole('button', { name: /되돌리기|복원|시험/ }).count(), 0)
  await page.keyboard.press('Escape')
  await comparison.waitFor({ state: 'detached' })
  await bar.getByRole('button', { name: '초안 버리기…' }).click()
  const cancel = bar.getByTestId('patchbay-unsaved-cancel')
  assert.ok(await cancel.evaluate(button => button === document.activeElement))
  assert.ok(await bar.evaluate(reachable), 'Confirmation should not overflow a small screen')
  await cancel.press('Enter')
  await compare.waitFor()
  assert.ok(await bar.getByRole('button', { name: '초안 버리기…' }).evaluate(el => el === document.activeElement))
  assert.equal(await wires.count(), office.cables.length + 1)
  await bar.getByRole('button', { name: '초안 버리기…' }).click()
  await bar.getByTestId('patchbay-unsaved-discard').click()
  await bar.waitFor({ state: 'detached' })
  await connected.getByTestId('patchbay-cable-docs').waitFor({ state: 'attached' })
  assert.equal(await wires.count(), office.cables.length)
  assert.equal(saves.length, 1, 'Only the explicit save should have issued a write')
}

export async function wireContrast(rack, name, state) {
  const ink = await contrastOn(rack, { selector: '.pb-cable--' + state + ' .pb-cable-core', property: 'stroke' })
  assert(ink.opaque && ink.ratio >= 3, name + ' ' + state + ' wire contrast ' + ink.ratio)
  return ink.ratio
}

// Switch themes with a connection selected. Its two ends have to land inside
// the actual jack buttons after the heading font and the rack frame change.
export async function checkRackThemes({ page, size, choose, capture, wire, fromJack, toJack }) {
  const rack = page.getByTestId('patchbay-chassis')
  const head = page.locator('.pb-deck-head')
  const selected = await wire.elementHandle()
  const check = async (name, shot) => {
    await page.mouse.move(0, 0)
    await page.evaluate(() => document.fonts.ready)
    await head.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
    await waitForColours(rack)
    const plugged = await wire.evaluate((target, { selected, fromJack, toJack }) => {
      if (target !== selected || target.getAttribute('aria-pressed') !== 'true') return false
      const path = target.parentElement.querySelector('.pb-cable-core')
      const sockets = target.closest('.pb-chassis').querySelectorAll('[data-pb-jack]')
      const meets = (jack, distance) => {
        const socket = [...sockets].find(node => node.dataset.pbJack === jack)
        const box = socket.getBoundingClientRect()
        const point = path.getPointAtLength(distance).matrixTransform(path.getScreenCTM())
        return point.x >= box.left && point.x <= box.right && point.y >= box.top && point.y <= box.bottom
      }
      return meets(fromJack, 0) && meets(toJack, path.getTotalLength())
    }, { selected, fromJack, toJack })
    assert(plugged, name + ' lost the selected connection or moved its ends off the jacks')
    const current = page.getByTestId('pb-flow-summary').locator('[aria-current="true"]')
    assert.equal(await current.getAttribute('data-testid'), 'pb-flow-chip-1', name + ' lost the route of the picked wire')
    for (const action of ['한 가닥 잇기', '신호 추적']) {
      const reachable = await head.getByRole('button', { name: action, exact: true }).evaluate(button => {
        const box = button.getBoundingClientRect()
        const picture = button.closest('.pb-deck-head').querySelector('.pb-deck-picture').getBoundingClientRect()
        const overlaps = box.left < picture.right && box.right > picture.left
          && box.top < picture.bottom && box.bottom > picture.top
        return !overlaps && button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
      })
      assert(reachable, name + ' covered ' + action)
    }
    const picked = await wireContrast(rack, name, 'selected')
    if (size === 'phone') await checkRouteText(page.getByTestId('pb-flow-chip-1'), name, true)
    if (shot) await capture(page, size + '-rack-' + shot)
    // Release the selection so the other lines return to their normal opacity.
    await wire.press('Enter')
    assert.equal(await current.count(), 0, name + ' kept the old route selected')
    await waitForColours(rack.locator('.pb-cable--silent'))
    const waiting = await wireContrast(rack, name, 'standby')
    const silent = await wireContrast(rack, name, 'silent')
    console.info('Patchbay connection', size, name, JSON.stringify({ picked, waiting, silent }))
    await wire.press('Enter')
  }
  await useGalleryPalette(page)
  await check('local palette', 'palette')
  for (const theme of THEME_PRESETS) {
    await choose(theme)
    await check(theme, isPictureTheme(theme) ? theme : null)
  }
  await setContrast(page, 'more')
  await page.locator('html[data-dashboard-look]').waitFor({ state: 'detached' })
  await check('high contrast', 'contrast')
  await setContrast(page, 'no-preference')
  await page.locator('html[data-dashboard-look]').waitFor({ state: 'attached' })
  await selected.dispose()
  if (size === 'desktop') {
    // Hover a different cord crossing the picked one's caption. Inspect
    // actual paint order without making the label intercept clicks.
    await rack.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
    const other = page.getByTestId('patchbay-cable-last-reply').getByRole('button')
    const point = await other.evaluate(path => {
      for (const fraction of [0.06, 0.94, 0.12, 0.88, 0.5]) {
        const pt = path.getPointAtLength(path.getTotalLength() * fraction).matrixTransform(path.getScreenCTM())
        if (document.elementFromPoint(pt.x, pt.y) === path) return { x: pt.x, y: pt.y }
      }
      throw new Error('The reply cable is unreachable')
    })
    await page.mouse.move(point.x, point.y)
    await rack.locator('[data-cable-id="last-reply"].pb-cable--hovered').waitFor()
    const caption = rack.locator('[data-caption-for="called"]')
    assert.ok(await caption.evaluate(tag => {
      const box = tag.getBoundingClientRect()
      const x = box.left + box.width / 2
      const y = box.top + box.height / 2
      const cords = [...tag.ownerSVGElement.querySelectorAll('.pb-cable-core')]
      return document.elementFromPoint(x, y)?.matches('.pb-cable-hit')
        && cords.every(cord => cord.compareDocumentPosition(tag) & Node.DOCUMENT_POSITION_FOLLOWING)
    }), 'A crossing cable painted over the picked caption or the caption intercepted clicks')
    await capture(page, size + '-rack-hover')
    await page.mouse.move(0, 0)
  }
}
