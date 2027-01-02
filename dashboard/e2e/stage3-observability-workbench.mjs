// Stage 3 E2E regression:
// 1. Pulse Reliability Scorecard (`#/pulse?section=reliability`, strict `officialExternal`
//    vs `internalSmoke` non-blending, `—` null rates, `safetyViolations > 0` alert +
//    collapsed pill badge, `UNAVAILABLE` transition).
// 2. Causal Waterfall (`KeeperCausalWaterfallRelayQuery` fixed `scopeNotice`, `GAP`,
//    `truncated`, same-keeper focus-retaining jump & cross-keeper visible-Keeper jump).
// 3. Keepers Workbench (`1+2` / `2x2` presets, `Alt+1..4` focus promotion, 2-live stream
//    budget cap, SVG Collab Graph `/api/v1/keepers/fleet-edges` keyboard nav + click-to-open chat).
// 4. Desktop + phone + 1 dark (`carbon`) / 1 light (`cloud`) look spot check.
import assert from 'node:assert/strict'
import { keeperCausalWaterfallPath, ROUTE } from '../src/routes/paths.ts'
import { waitForColours } from './theme-inspection.mjs'
import {
  CAUSAL_SCOPE_NOTICE,
  FLEET_EDGES_SCOPE_NOTICE,
  installGraphqlMock,
  installKeeperAuxiliaryMocks,
  makeCausalWaterfallPayload,
  makeFleetEdgesPayload,
  makeReliabilityScorecardAvailable,
  makeReliabilityScorecardUnavailable,
} from './stage2-4-fixtures.mjs'

async function assertNoHorizontalOverflow(page, label) {
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)
  assert(overflow <= 1, `${label}: horizontal overflow ${overflow}px`)
}

export async function checkStage3Observability({ page, origin, size, capture, choose }) {
  const mobile = size === 'phone'
  let scorecardMode = 'available'

  const gql = await installGraphqlMock(page, {
    PulseReliabilityScorecardQuery() {
      return scorecardMode === 'available'
        ? makeReliabilityScorecardAvailable()
        : makeReliabilityScorecardUnavailable()
    },
    KeeperCausalWaterfallRelayQuery(vars) {
      if (vars.keeper === 'mist' && vars.turnRef === 'trace-stage3#42') {
        return makeCausalWaterfallPayload({
          rootId: 'node-mist-42',
          truncated: false,
          nodes: [
            { id: 'node-dawn-origin', depth: 0, keeper: 'dawn', kind: 'TURN', turnRef: 'trace-stage3#41', recordedAt: 1_795_000_400, requestLatencyMs: 320 },
            { id: 'node-mist-42', depth: 1, keeper: 'mist', kind: 'TURN', turnRef: 'trace-stage3#42', recordedAt: 1_795_000_450, requestLatencyMs: 210 },
          ],
          edges: [
            { parentId: 'node-dawn-origin', childId: 'node-mist-42', kind: 'DELEGATION' },
          ],
        })
      }
      if (vars.keeper === 'dawn' && vars.turnRef === 'trace-stage3#40') {
        return makeCausalWaterfallPayload({
          rootId: 'node-dawn-40',
          truncated: false,
          nodes: [
            { id: 'node-dawn-40', depth: 0, keeper: 'dawn', kind: 'TURN', turnRef: 'trace-stage3#40', recordedAt: 1_795_000_300, requestLatencyMs: 185 },
          ],
          edges: [],
        })
      }
      return makeCausalWaterfallPayload({
        rootId: 'node-dawn-41',
        truncated: true,
        nodes: [
          { id: 'node-dawn-40', depth: 0, keeper: 'dawn', kind: 'TURN', turnRef: 'trace-stage3#40', recordedAt: 1_795_000_300, requestLatencyMs: 185 },
          { id: 'node-dawn-41', depth: 1, keeper: 'dawn', kind: 'TURN', turnRef: 'trace-stage3#41', recordedAt: 1_795_000_400, requestLatencyMs: 320 },
          { id: 'node-patch-1', depth: 2, keeper: 'mist', kind: 'PATCHBAY_PASSAGE', patchId: 'patch-obs', cableId: 'cable-1', recordedAt: 1_795_000_420 },
          { id: 'node-mist-42', depth: 3, keeper: 'mist', kind: 'TURN', turnRef: 'trace-stage3#42', recordedAt: 1_795_000_450, requestLatencyMs: 210 },
          { id: 'node-gap-1', depth: 2, keeper: 'dawn', kind: 'GAP', gap: 'MISSING', recordedAt: null },
        ],
        edges: [
          { parentId: 'node-dawn-40', childId: 'node-dawn-41', kind: 'DELEGATION' },
          { parentId: 'node-dawn-41', childId: 'node-patch-1', kind: 'PATCHBAY_DELIVERY' },
          { parentId: 'node-patch-1', childId: 'node-mist-42', kind: 'PATCHBAY_WAKE' },
          { parentId: 'node-dawn-41', childId: 'node-gap-1', kind: 'VERIFICATION_SUBMISSION' },
        ],
      })
    },
  })

  await installKeeperAuxiliaryMocks(page, {
    turnRecordsByKeeper: {
      dawn: [
        { absoluteTurn: 40, turnRef: 'trace-stage3#40' },
        { absoluteTurn: 41, turnRef: 'trace-stage3#41' },
      ],
      mist: [
        { absoluteTurn: 42, turnRef: 'trace-stage3#42' },
      ],
    },
  })

  const nowSec = Math.floor(Date.now() / 1000)
  await page.route(url => url.pathname === '/api/v1/git/checkouts', route =>
    route.fulfill({ json: { folders: [], complete: true } }),
  )
  await page.route(url => url.pathname === '/api/v1/keepers/fleet-edges', route =>
    route.fulfill({
      json: makeFleetEdgesPayload({
        nodes: ['dawn', 'mist', 'noon'],
        edges: [
          { source: 'dawn', target: 'mist', kind: 'delegation', weight: 3, last_at: nowSec - 60 },
          { source: 'mist', target: 'noon', kind: 'patchbay', weight: 2, last_at: nowSec - 30 },
          { source: 'noon', target: 'dawn', kind: 'verification', weight: 1, last_at: nowSec - 15 },
        ],
      }),
    }),
  )

  // --- 1. Pulse Reliability Scorecard (`#/pulse?section=reliability`) ---
  await page.goto(`${origin}/dashboard/#${ROUTE.pulse}?section=reliability`)
  const stripToggle = page.getByTestId('pulse-reliability-scorecard-toggle')
  await stripToggle.waitFor()
  assert.equal(await stripToggle.getAttribute('aria-expanded'), 'true', `${size}: ?section=reliability must open scorecard strip`)

  const officialTier = page.getByTestId('reliability-tier-official-external')
  const smokeTier = page.getByTestId('reliability-tier-internal-smoke')
  await officialTier.waitFor()
  await smokeTier.waitFor()

  // Strict tier separation (zero blending across Official External vs Internal Smoke).
  assert.match(await officialTier.getByTestId('reliability-tier-pass-rate').textContent(), /79\.0%/)
  assert.equal(await officialTier.getByTestId('reliability-cohort-suite').textContent(), 'swe-bench-verified')
  assert.equal(await officialTier.getByTestId('reliability-safety-violation-alert').count(), 0)
  assert.doesNotMatch(await officialTier.textContent(), /masc-internal-smoke/)

  assert.equal(await smokeTier.getAttribute('data-has-violation'), 'true')
  assert.equal(await smokeTier.getByTestId('reliability-cohort-suite').textContent(), 'masc-internal-smoke')
  assert.match(await smokeTier.getByTestId('reliability-tier-pass-rate').textContent(), /—/)
  assert.doesNotMatch(await smokeTier.getByTestId('reliability-tier-pass-rate').textContent(), /0\.0%/)
  assert.match(await smokeTier.getByTestId('reliability-safety-violation-alert').textContent(), /안전 위반 2건/)
  assert.doesNotMatch(await smokeTier.textContent(), /swe-bench-verified/)

  await assertNoHorizontalOverflow(page, `${size} pulse reliability scorecard`)
  await capture(page, `stage3-scorecard-${size}`)

  // Collapse disclosure -> collapsed safety violation pill must appear for internal smoke only.
  await stripToggle.click()
  assert.equal(await stripToggle.getAttribute('aria-expanded'), 'false')
  await page.getByTestId('pulse-reliability-collapsed-smoke-violation').waitFor()
  assert.equal(await page.getByTestId('pulse-reliability-collapsed-official-violation').count(), 0)

  // Re-expand and switch mock to UNAVAILABLE -> refresh -> honest UNAVAILABLE state.
  scorecardMode = 'unavailable'
  await stripToggle.click()
  await page.getByTestId('reliability-scorecard-unavailable').waitFor()
  await stripToggle.click()
  assert.equal(await page.getByTestId('pulse-reliability-collapsed-smoke-violation').count(), 0)

  // --- 2. Causal Waterfall (`KeeperCausalWaterfallRelayQuery`) ---
  await page.evaluate(path => { location.hash = path }, keeperCausalWaterfallPath('dawn', 'trace-stage3#41'))
  const waterfallRoot = page.getByTestId('causal-waterfall-root')
  await waterfallRoot.waitFor()
  assert.equal(await waterfallRoot.getByTestId('causal-waterfall-scope-notice').textContent(), CAUSAL_SCOPE_NOTICE)
  await waterfallRoot.getByTestId('causal-waterfall-truncated').waitFor()

  const rootRow = waterfallRoot.locator('[data-testid="causal-waterfall-node"][data-root="true"]')
  await rootRow.waitFor()
  assert.match(await rootRow.textContent(), /dawn/)
  assert.match(await rootRow.getByTestId('causal-waterfall-turn-ref').textContent(), /trace-stage3#41/)

  const gapRow = waterfallRoot.locator('[data-testid="causal-waterfall-node"][data-kind="GAP"][data-gap="MISSING"]')
  await gapRow.waitFor()
  assert.match(await gapRow.getByTestId('causal-waterfall-gap-detail').textContent(), /MISSING/)
  await capture(page, `stage3-causal-${size}`)

  // Same-keeper jump preserves focus inside the waterfall panel.
  const sameJump = waterfallRoot.getByTestId('causal-waterfall-jump-turn').first()
  await sameJump.click()
  await waterfallRoot.locator('[data-testid="causal-waterfall-node"][data-root="true"] [data-testid="causal-waterfall-turn-ref"]')
    .filter({ hasText: 'trace-stage3#40' })
    .waitFor()
  const focusInsidePanel = await waterfallRoot.evaluate(el => el.contains(document.activeElement))
  assert(focusInsidePanel, `${size}: same-keeper causal jump must retain focus inside panel`)

  // Re-open dawn#41 and exercise cross-keeper jump to visible Keeper `mist`.
  await page.evaluate(path => { location.hash = path }, keeperCausalWaterfallPath('dawn', 'trace-stage3#41'))
  const mistJump = waterfallRoot.getByTestId('causal-waterfall-jump-keeper').filter({ hasText: 'mist 턴 열기' })
  await mistJump.waitFor()
  await mistJump.click()
  await page.waitForFunction(() => location.hash.includes('/keepers/mist/chat'))
  await waterfallRoot.locator('[data-testid="causal-waterfall-node"][data-root="true"] [data-testid="causal-waterfall-turn-ref"]')
    .filter({ hasText: 'trace-stage3#42' })
    .waitFor()
  assert(
    gql.callsFor('KeeperCausalWaterfallRelayQuery').some(c => c.vars.keeper === 'mist' && c.vars.turnRef === 'trace-stage3#42'),
    `${size}: cross-keeper jump must query mist trace-stage3#42`,
  )

  // --- 3. Keepers Workbench (`1+2` / `2x2`, `Alt+1..4`, 2-live stream cap, SVG Collab Graph) ---
  await page.evaluate(path => { location.hash = path }, ROUTE.keepers)
  await page.getByTestId('keeper-pin-btn-dawn').waitFor()
  await page.getByTestId('keeper-pin-btn-dawn').click()
  await page.getByTestId('keeper-pin-btn-mist').click()

  const wall = page.getByTestId('keeper-split-wall')
  await wall.waitFor()

  if (!mobile) {
    // 1+2 preset (3 slots: chat, collab_graph, patchbay_monitor) -> 2-live cap enforced.
    await page.getByTestId('split-wall-layout-1+2').click()
    await page.locator('[data-testid="keeper-split-wall"][data-layout="1+2"]').waitFor()
    assert.equal(await wall.locator('.kp-wall-tile').count(), 3)
    assert.equal(await wall.getAttribute('data-stream-cap'), '2')
    assert.equal(await wall.getAttribute('data-live-streams'), '2')
    assert.equal(await wall.locator('.kp-wall-tile[data-stream-mode="live"]').count(), 2)
    assert.equal(await wall.locator('.kp-wall-tile[data-stream-mode="shared_snapshot"]').count(), 1)

    // 2x2 preset (4 slots: chat, code_diff, collab_graph, patchbay_monitor) -> STILL 2-live cap!
    await page.getByTestId('split-wall-layout-2x2').click()
    await page.locator('[data-testid="keeper-split-wall"][data-layout="2x2"]').waitFor()
    assert.equal(await wall.locator('.kp-wall-tile').count(), 4)
    assert.equal(await wall.getAttribute('data-stream-cap'), '2')
    assert.equal(await wall.getAttribute('data-live-streams'), '2')
    assert.equal(await wall.locator('.kp-wall-tile[data-stream-mode="live"]').count(), 2)
    assert.equal(await wall.locator('.kp-wall-tile[data-stream-mode="shared_snapshot"]').count(), 2)

    // Alt+4 promotes slot 4 (`rain`) to focused + live while capping total live slots at 2.
    await page.keyboard.press('Alt+Digit4')
    await wall.locator('.kp-wall-tile[data-slot-index="3"][data-focused="true"][data-stream-mode="live"]').waitFor()
    assert.equal(await wall.getAttribute('data-live-streams'), '2')

    // Alt+3 promotes slot 3 (`noon`, collab_graph) to focused + live.
    await page.keyboard.press('Alt+Digit3')
    await wall.locator('.kp-wall-tile[data-slot-index="2"][data-focused="true"][data-stream-mode="live"]').waitFor()
    assert.equal(await wall.getAttribute('data-live-streams'), '2')

    // SVG Collab Graph: keyboard arrow navigation + Enter/click-to-open chat.
    const graphPane = wall.getByTestId('keeper-collab-graph')
    await graphPane.waitFor()
    assert.match(await graphPane.textContent(), new RegExp(FLEET_EDGES_SCOPE_NOTICE))
    const graphNodes = graphPane.locator('[data-node]')
    assert.equal(await graphNodes.count(), 3)
    const firstNode = graphNodes.first()
    const firstName = await firstNode.getAttribute('data-node')
    await firstNode.focus()
    assert.match(await graphPane.locator('.kp-collab-detail').textContent(), new RegExp(firstName))
    await page.keyboard.press('ArrowRight')
    const secondName = await graphPane.evaluate(() => document.activeElement?.getAttribute('data-node') ?? '')
    assert(secondName && secondName !== firstName, 'desktop: ArrowRight must move focus to next SVG collab node')
    assert.match(await graphPane.locator('.kp-collab-detail').textContent(), new RegExp(secondName))

    // Spot check 1 dark (`carbon`) and 1 light (`cloud`) look on the 2x2 Workbench.
    await choose('carbon')
    await waitForColours(page.locator('.ap-topbar'))
    assert.equal(await page.evaluate(() => document.documentElement.dataset.dashboardLook), 'carbon')
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).colorScheme), 'dark')
    await assertNoHorizontalOverflow(page, 'desktop workbench carbon')
    await capture(page, 'stage3-workbench-desktop-carbon')

    await choose('cloud')
    await waitForColours(page.locator('.ap-topbar'))
    assert.equal(await page.evaluate(() => document.documentElement.dataset.dashboardLook), 'cloud')
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).colorScheme), 'light')
    await assertNoHorizontalOverflow(page, 'desktop workbench cloud')
    await capture(page, 'stage3-workbench-desktop-cloud')

    // Click SVG node `mist` (currently `code_diff` in slot 2) -> opens `mist` in chat mode and focuses composer!
    await graphPane.locator('[data-node="mist"]').click()
    const mistTile = wall.getByTestId('split-wall-tile-mist')
    await mistTile.locator('[data-testid="split-tile-composer"]').waitFor()
    assert.equal(await mistTile.getAttribute('data-pane-kind'), 'chat')
    assert(
      await mistTile.locator('.kp-wall-tile-input').evaluate(el => document.activeElement === el),
      'desktop: clicking Collab Graph node must open and focus target Keeper chat composer',
    )
  } else {
    // Phone single-slot workbench: effective cap = 1, mobile slot switcher tabs, Collab Graph + look spot check.
    assert.equal(await wall.getAttribute('data-mobile-single-slot'), 'true')
    assert.equal(await wall.getAttribute('data-stream-cap'), '1')
    assert.equal(await wall.getAttribute('data-live-streams'), '1')
    await wall.getByTestId('workbench-mobile-slot-switcher').waitFor()
    await wall.getByTestId('workbench-mobile-slot-tab-mist').click()
    const mistTile = wall.getByTestId('split-wall-tile-mist')
    await mistTile.waitFor()
    await mistTile.getByTestId('workbench-pane-btn-collab_graph').click()
    const graphPane = mistTile.getByTestId('keeper-collab-graph')
    await graphPane.waitFor()
    assert.equal(await graphPane.locator('[data-node]').count(), 3)

    // 1 dark (`carbon`) and 1 light (`cloud`) look spot check on phone workbench.
    await choose('carbon')
    await waitForColours(page.locator('.ap-topbar'))
    assert.equal(await page.evaluate(() => document.documentElement.dataset.dashboardLook), 'carbon')
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).colorScheme), 'dark')
    await assertNoHorizontalOverflow(page, 'phone workbench carbon')
    await capture(page, 'stage3-workbench-phone-carbon')

    await choose('cloud')
    await waitForColours(page.locator('.ap-topbar'))
    assert.equal(await page.evaluate(() => document.documentElement.dataset.dashboardLook), 'cloud')
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).colorScheme), 'light')
    await assertNoHorizontalOverflow(page, 'phone workbench cloud')
    await capture(page, 'stage3-workbench-phone-cloud')

    // Tap SVG node `dawn` -> switches mobile single slot to `dawn` chat!
    await graphPane.locator('[data-node="dawn"]').click()
    const dawnTile = wall.getByTestId('split-wall-tile-dawn')
    await dawnTile.locator('[data-testid="split-tile-composer"]').waitFor()
    assert.equal(await dawnTile.getAttribute('data-pane-kind'), 'chat')
  }
}
