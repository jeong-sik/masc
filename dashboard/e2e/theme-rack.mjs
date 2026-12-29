// Exercises the built shelf in the same browser process as the other
// themes. The long route and the channel approval use separate contexts.
import assert from 'node:assert/strict'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, parseOutJack, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { contrastOn } from './theme-legibility.mjs'
import { useGalleryPalette } from './theme-palette-check.mjs'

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

// The long Keeper sends one signal and receives another. A short name
// should stay on one line while the other end wraps on the narrow rack.
export async function checkRackNames({ page, origin, size, capture, choose }) {
  const longName = 'notification-service-channel-review-coordinator'
  const keeper = name => moduleAddrKey({ kind: 'keeper', name })
  const wire = (id, fromJack, receiver) => ({
    id, fromJack, fromJackProduced: true, toJack: inJack(keeper(receiver), 'inbox'),
    wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, judge: null, review: null,
    lastSubjectKey: null, lastFiredAt: null, passage: { waiting: null, undelivered: [], recentDeliveries: [] },
  })
  const patch = {
    ...createEmptyPatch('review-chain', '제출한 작업을 검토해 전달하기'),
    enabled: true, operatorAuthority: true, outsideText: [], judges: [], walks: [],
    mounted: [], bays: [], layout: null, selfRunningLoop: null, revision: 'b'.repeat(64),
    authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
    cables: [
      wire('submit', outJack('domain:tasks', 'task_submitted'), longName),
      wire('handoff', outJack(keeper(longName), 'verdict_approved'), 'dawn'),
    ],
  }
  for (const cable of patch.cables) assert.ok(parseOutJack(cable.fromJack), 'Unknown output ' + cable.fromJack)
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    if (parseGraphqlRequest(req.url(), { body: req.postData() })?.op !== 'PatchbayRelayQuery') return route.fallback()
    const response = await route.fetch()
    const json = await response.json()
    json.data.patchbay.patches = [{ ...patch, toml: renderPatchToml(patch) }]
    return route.fulfill({ response, json })
  })
  if (size === 'phone') await resizeDashboard(page, { width: 320, height: 720 })
  await page.getByTestId('lanes-view-patchbay').click()
  const route = index => page.getByTestId('pb-flow-chip-' + index).filter({ hasText: longName })
  await route(2).waitFor()
  await choose('ink')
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
