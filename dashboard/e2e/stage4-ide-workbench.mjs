// Stage 4 E2E regression:
// 1. Files tab & Code Side Panel `(C-1)` single-line `+` & Shift+click batch steer +
//    non-jumping sticky confirmation bar (`채팅으로 이동`).
// 2. Lazy Symbol/Grep Drawer (`symbol-lookup` ready + 503 `workspace_sandbox_not_running`
//    zero-boot honesty + `workspace/search` `path:line` jump + `Escape` focus return).
// 3. Docked `sandbox_pty` SSE -> `shared_snapshot` promote -> `watch -> review -> shell`
//    `page.routeWebSocket` PTY + terminal shortcut isolation (`Alt+1..4` / `⌘K`) +
//    immediate WebSocket teardown on pane switch & unpin.
// 4. Infra Repos (`#/settings/repositories`, `repository-activity`) -> `인과 흐름 ↗`
//    deep-link into Causal Waterfall (inline & diff Inspector Drawer).
import assert from 'node:assert/strict'
import { keeperCausalWaterfallPath, keeperPath, ROUTE } from '../src/routes/paths.ts'
import {
  installDockedTerminalMocks,
  installGraphqlMock,
  installKeeperAuxiliaryMocks,
  installKeeperWorkspaceMocks,
  installRepoActivityMocks,
  makeCausalWaterfallPayload,
  makeFleetEdgesPayload,
  waitUntil,
} from './stage2-4-fixtures.mjs'

async function assertNoHorizontalOverflow(page, label) {
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)
  assert(overflow <= 1, `${label}: horizontal overflow ${overflow}px`)
}

async function openCodeSidePanel(page, mobile) {
  const panel = page.getByTestId('keeper-code-side-panel')
  if (await panel.isVisible().catch(() => false)) return panel
  if (!mobile) {
    await page.getByTestId('chat-toggle-code').click()
  } else {
    await page.getByTestId('chat-display-menu').click()
    await page.getByRole('menuitem', { name: '코드 · 변경 열기' }).click()
  }
  await panel.waitFor()
  return panel
}

export async function checkStage4IdeWorkbench({ page, origin, size, capture }) {
  const mobile = size === 'phone'

  const gql = await installGraphqlMock(page, {
    KeeperSharedStorageSummaryQuery() {
      return { data: { sharedStorage: [] } }
    },
    KeeperCausalWaterfallRelayQuery(vars) {
      return makeCausalWaterfallPayload({
        rootId: 'node-repo-77',
        truncated: false,
        nodes: [
          {
            id: 'node-repo-77',
            depth: 0,
            keeper: vars.keeper,
            kind: 'TURN',
            turnRef: vars.turnRef,
            recordedAt: 1_795_001_000,
            requestLatencyMs: 280,
          },
        ],
        edges: [],
      })
    },
  })

  await installKeeperAuxiliaryMocks(page, {
    turnRecordsByKeeper: {
      dawn: [{ absoluteTurn: 77, turnRef: 'trace-repo#77' }],
      mist: [{ absoluteTurn: 12, turnRef: 'trace-mist#12' }],
      noon: [{ absoluteTurn: 15, turnRef: 'trace-noon#15' }],
    },
  })

  // The 1+2 workbench preset mounts a Collab Graph pane on slot 2 (`mist`); serve a clean mock so
  // `theme-fixtures.mjs` never records an unhandled `/api/v1/keepers/fleet-edges` read.
  const nowSec = Math.floor(Date.now() / 1000)
  await page.route(url => url.pathname === '/api/v1/keepers/fleet-edges', route =>
    route.fulfill({
      json: makeFleetEdgesPayload({
        nodes: ['dawn', 'mist'],
        edges: [{ source: 'dawn', target: 'mist', kind: 'delegation', weight: 1, last_at: nowSec - 30 }],
      }),
    }),
  )

  const engineSource = [
    'export function dispatch_turn(keeper: string) {',
    '  const budget = resolve_stream_cap(keeper)',
    '  const retries = retry_budget(keeper)',
    '  if (budget <= 0) return { ok: false, retries }',
    '  return { ok: true, budget, retries }',
    '}',
  ].join('\n')

  const targetSource = [
    '// target module for grep jump',
    'export const retry_budget = (keeper: string) => keeper.length + 2',
    'export const max_hops = 6',
  ].join('\n')

  await installKeeperWorkspaceMocks(page, {
    treeByDir: {
      '': [{ path: 'repo', label: 'repo', hasChildren: true }],
      'repo': [{ path: 'repo/src', label: 'src', hasChildren: true }],
      'repo/src': [
        { path: 'repo/src/engine.ts', label: 'engine.ts', hasChildren: false },
        { path: 'repo/src/target.ts', label: 'target.ts', hasChildren: false },
      ],
    },
    filesByPath: {
      'repo/src/engine.ts': { content: engineSource, revision: 'rev-engine-1' },
      'repo/src/target.ts': { content: targetSource, revision: 'rev-target-1' },
    },
    checkouts: [
      { path: 'repo', state: 'branch', branch: 'feat/stage4', worked_at_ms: 1_795_000_000_000 },
    ],
    changesByFolder: {
      'repo': {
        root: 'repo',
        uncommitted: {
          files: [{ path: 'repo/src/engine.ts', change: 'modified' }],
          total: 1,
          withheld: 0,
        },
        committed: { kind: 'since_unknown' },
      },
    },
    logsByPath: {
      'repo/src/engine.ts': [
        { hash: 'abc1234', timestamp_ms: 1_795_000_000_000, author: 'dawn', subject: 'Add stream cap guard' },
      ],
    },
    diffsByPath: {
      'repo/src/engine.ts': {
        has_changes: true,
        anchor: { kind: 'uncommitted', file_revision: 'rev-engine-1' },
        unified: [
          { kind: 'hunk', oldStart: 1, oldCount: 3, newStart: 1, newCount: 4, section: 'dispatch_turn' },
          { kind: 'context', text: 'export function dispatch_turn(keeper: string) {' },
          { kind: 'delete', text: '  const budget = 1' },
          { kind: 'add', text: '  const budget = resolve_stream_cap(keeper)' },
          { kind: 'add', text: '  const retries = retry_budget(keeper)' },
        ],
      },
    },
    symbolLookupHandler({ symbol }) {
      if (symbol === 'stopped_vm_symbol') {
        return {
          status: 503,
          body: { ok: false, code: 'workspace_sandbox_not_running', error: 'sandbox guest is stopped' },
        }
      }
      return {
        status: 200,
        body: {
          ok: true,
          data: {
            symbol,
            path: null,
            definitions: [
              {
                path: 'repo/src/engine.ts',
                line: 1,
                declaration: 'export function dispatch_turn(keeper: string)',
                comment: 'Dispatches one bounded turn',
              },
            ],
            other_places: [
              { path: 'repo/src/target.ts', lines: [2] },
            ],
            truncated: false,
            definitions_complete: true,
            notes: [],
          },
        },
      }
    },
    workspaceSearchHandler({ path, q, ignoreCase }) {
      return {
        status: 200,
        body: {
          root: path || 'repo',
          query: q,
          ignore_case: ignoreCase,
          matches: [
            { path: 'repo/src/target.ts', line: 2, text: 'export const retry_budget = (keeper: string) => keeper.length + 2' },
          ],
          truncated: false,
        },
      }
    },
  })

  const terminal = await installDockedTerminalMocks(page, {
    keepers: ['dawn', 'mist', 'noon', 'rain', 'moon'],
    sseLinesByKeeper: {
      dawn: [
        { seq: 1, stream: 'cmd', text: 'dune build' },
        { seq: 2, stream: 'stdout', text: 'sandbox sse ready (dawn)' },
      ],
      noon: [
        { seq: 1, stream: 'cmd', text: 'pytest -q' },
        { seq: 2, stream: 'stdout', text: 'sandbox sse ready (noon)' },
      ],
    },
  })

  await installRepoActivityMocks(page, gql, {
    repoId: 'masc-demo',
    repoName: 'masc-demo',
    changes: [
      {
        at: 1_795_001_000,
        keeper: 'dawn',
        turn: 77,
        turn_ref: 'trace-repo#77',
        task_id: 'task-repo-77',
        location: { kind: 'repo', repo_id: 'masc-demo', path: 'lib/causal_demo.ml' },
        change: { kind: 'edit', before: 'let hops = 2\n', after: 'let hops = 6\n' },
        succeeded: true,
      },
    ],
  })

  // --- 1. Files tab `(C-1)` single-line `+` & Shift+click batch steer + non-jumping sticky bar ---
  await page.goto(origin + '/dashboard/#' + keeperPath('dawn', 'files'))
  await page.locator('.kp-files-node[data-path="repo"]').waitFor()
  await page.locator('.kp-files-node[data-path="repo"]').click()
  await page.locator('.kp-files-node[data-path="repo/src"]').click()
  await page.locator('.kp-files-node[data-path="repo/src/engine.ts"]').click()
  await page.getByTestId('files-open-path').filter({ hasText: 'repo/src/engine.ts' }).waitFor()

  // Single-line `+` steer stays on Files tab (non-jumping) and reveals sticky confirmation bar.
  const line2Btn = page.locator('[data-testid="code-line-steer-btn"][data-line="2"]')
  await line2Btn.click()
  assert(
    await page.evaluate(() => location.hash.endsWith('/keepers/dawn/files')),
    `${size}: single-line steer on Files tab must not jump away from Files tab`,
  )
  const stickyBar = page.getByTestId('files-draft-sticky-bar')
  await stickyBar.waitFor()
  assert.match(await page.getByTestId('files-draft-added-notice').textContent(), /repo\/src\/engine\.ts:2/)

  // Shift+click batch steer across lines 3..5.
  await page.locator('[data-testid="code-line-select-btn"][data-line="3"]').click()
  await page.locator('[data-testid="code-line-select-btn"][data-line="5"]').click({ modifiers: ['Shift'] })
  const batchBar = page.getByTestId('code-line-batch-bar')
  await batchBar.waitFor()
  assert.match(await batchBar.textContent(), /선택 3줄/)
  await page.getByTestId('code-line-batch-steer-btn').click()
  await batchBar.waitFor({ state: 'detached' })
  assert(
    await page.evaluate(() => location.hash.endsWith('/keepers/dawn/files')),
    `${size}: batch steer on Files tab must not jump away from Files tab`,
  )
  assert.match(await page.getByTestId('files-draft-added-notice').textContent(), /repo\/src\/engine\.ts 3줄/)
  await capture(page, `stage4-files-sticky-${size}`)

  // Sticky confirmation bar `채팅으로 이동` lands on Chat with both snippets in the composer draft.
  await page.getByTestId('files-draft-go-chat').click()
  await page.waitForFunction(() => location.hash.includes('/keepers/dawn/chat'))
  const composer = page.locator('.kp-composer textarea.kp-textarea')
  await composer.waitFor()
  const draftAfterFiles = await composer.inputValue()
  assert.match(draftAfterFiles, /repo\/src\/engine\.ts:2/, `${size}: composer must include line 2 steer`)
  assert.match(draftAfterFiles, /retry_budget/, `${size}: composer must include lines 3..5 batch steer`)

  // --- 2. Code Side Panel + Lazy Symbol/Grep Drawer ---
  const codePanel = await openCodeSidePanel(page, mobile)
  const changedRow = codePanel.locator('[data-changed-path="repo/src/engine.ts"]')
  await changedRow.waitFor()
  await changedRow.click()
  await codePanel.getByTestId('diff-line-steer-btn').first().waitFor()
  await codePanel.getByTestId('diff-line-steer-btn').first().click()
  const draftAfterDiff = await composer.inputValue()
  assert(draftAfterDiff.length > draftAfterFiles.length, `${size}: Code Side Panel diff steer must append to composer`)

  // Reopen Code Side Panel on phone (focusing composer closes companion overlay on mobile).
  const activeCodePanel = await openCodeSidePanel(page, mobile)
  const symgrepToggle = activeCodePanel.getByTestId('code-panel-symbol-grep-toggle')
  await symgrepToggle.click()
  const drawer = activeCodePanel.getByTestId('keeper-symbol-grep-drawer')
  await drawer.waitFor()

  // (a) symbol-lookup ready
  const queryInput = drawer.getByTestId('symgrep-query-input')
  await queryInput.fill('dispatch_turn')
  await drawer.getByTestId('symgrep-submit-btn').click()
  await drawer.getByTestId('symgrep-symbol-results').waitFor()
  assert.match(await drawer.getByTestId('symbol-def-item').first().textContent(), /repo\/src\/engine\.ts:1/)
  assert.equal(await drawer.getByTestId('symbol-ref-line').first().textContent(), ':2')

  // (b) 503 workspace_sandbox_not_running zero-boot honesty (never empty-results!)
  await queryInput.fill('stopped_vm_symbol')
  await drawer.getByTestId('symgrep-submit-btn').click()
  const symError = drawer.locator('[data-testid="symgrep-error"][data-error-code="workspace_sandbox_not_running"]')
  await symError.waitFor()
  assert.match(await symError.textContent(), /꺼진 VM을 부팅하지 않으므로/)
  assert.equal(await drawer.getByTestId('symgrep-empty').count(), 0)
  await capture(page, `stage4-symgrep-503-${size}`)

  // (c) workspace/search `path:line` jump -> opens target file in source mode at highlighted line 2
  await drawer.getByTestId('symgrep-mode-grep').click()
  await drawer.getByTestId('symgrep-query-input').fill('retry_budget')
  await drawer.getByTestId('symgrep-submit-btn').click()
  const grepMatch = drawer.getByTestId('grep-match-item').first()
  await grepMatch.waitFor()
  assert.equal(await grepMatch.textContent(), 'repo/src/target.ts:2')
  await grepMatch.click()
  await activeCodePanel.getByTestId('code-panel-open-path').filter({ hasText: 'repo/src/target.ts' }).waitFor()
  assert.equal(await activeCodePanel.getByTestId('code-panel-mode-source').getAttribute('aria-pressed'), 'true')
  await activeCodePanel.locator('.rich-code-row[data-row="1"].is-marked').waitFor()

  // (d) Escape inside Symbol/Grep Drawer closes drawer and returns focus to its toggle button.
  await drawer.getByTestId('symgrep-query-input').focus()
  await page.keyboard.press('Escape')
  await drawer.waitFor({ state: 'detached' })
  assert(
    await symgrepToggle.evaluate(el => document.activeElement === el),
    `${size}: Escape in Symbol/Grep drawer must restore focus to toggle button`,
  )

  // --- 3. Docked `sandbox_pty` SSE -> `shared_snapshot` promote -> `watch -> review -> shell` PTY ---
  await page.evaluate(path => { location.hash = path }, ROUTE.keepers)
  await page.getByTestId('keeper-pin-btn-dawn').waitFor()
  await page.getByTestId('keeper-pin-btn-dawn').click()
  await page.getByTestId('keeper-pin-btn-mist').click()

  const wall = page.getByTestId('keeper-split-wall')
  await wall.waitFor()

  const targetKeeper = mobile ? 'dawn' : 'noon'
  let targetTile

  if (!mobile) {
    // Expand to 1+2 (3 slots: dawn, mist, noon). Switch `noon` (slot 3) to `sandbox_pty`,
    // then promote slots 1 & 2 (`Alt+1`, `Alt+2`) so `noon` enters `shared_snapshot`.
    await page.getByTestId('split-wall-layout-1+2').click()
    await page.locator('[data-testid="keeper-split-wall"][data-layout="1+2"]').waitFor()
    targetTile = wall.getByTestId('split-wall-tile-noon')
    await targetTile.getByTestId('workbench-pane-btn-sandbox_pty').click()
    await targetTile.getByTestId('workbench-terminal-pane').waitFor()

    await page.keyboard.press('Alt+Digit1')
    await page.keyboard.press('Alt+Digit2')
    const pausedBanner = targetTile.getByTestId('workbench-terminal-stream-paused')
    await pausedBanner.waitFor()
    assert.equal(await targetTile.getByTestId('workbench-terminal-pane').getAttribute('data-sse-active'), 'false')
    assert.equal(await targetTile.getByTestId('workbench-terminal-pane').getAttribute('data-stream-mode'), 'shared_snapshot')
    await page.waitForFunction(() => window.__stage4SseStats?.aborts?.includes('noon'))

    // Click promote button -> `noon` becomes live and SSE reconnects + renders output!
    await targetTile.getByTestId('workbench-terminal-promote-btn').click()
    await targetTile.locator('[data-testid="workbench-terminal-pane"][data-sse-active="true"]').waitFor()
    await targetTile.getByText('sandbox sse ready (noon)').waitFor()
    assert(
      await page.evaluate(() => window.__stage4SseStats.connects.filter(k => k === 'noon').length >= 2),
      'desktop: promoting shared_snapshot sandbox_pty must reconnect SSE',
    )
  } else {
    targetTile = wall.getByTestId('split-wall-tile-dawn')
    await targetTile.getByTestId('workbench-pane-btn-sandbox_pty').click()
    await targetTile.locator('[data-testid="workbench-terminal-pane"][data-sse-active="true"]').waitFor()
    await targetTile.getByText('sandbox sse ready (dawn)').waitFor()
  }

  // `watch -> review -> cancel -> review -> shell` with strict zero-WS-before-confirm check.
  const openPtyBtn = targetTile.getByTestId('workbench-pty-open-btn')
  await openPtyBtn.waitFor()
  await page.waitForFunction(
    keeper => !document.querySelector(`[data-testid="split-wall-tile-${keeper}"] [data-testid="workbench-pty-open-btn"]`)?.disabled,
    targetKeeper,
  )
  assert.equal(terminal.ws.totalOpens, 0, `${size}: zero PTY WebSocket opens allowed before confirmation`)

  await openPtyBtn.click()
  await targetTile.getByTestId('workbench-pty-review').waitFor()
  assert.equal(terminal.ws.totalOpens, 0, `${size}: review screen must not open PTY WebSocket`)
  await targetTile.getByTestId('workbench-pty-cancel-btn').click()
  await targetTile.locator('[data-testid="workbench-terminal-pane"][data-screen="watch"]').waitFor()
  assert.equal(terminal.ws.totalOpens, 0)

  await openPtyBtn.click()
  await targetTile.getByTestId('workbench-pty-confirm-btn').click()
  await targetTile.getByTestId('workbench-pty-shell').waitFor()
  await targetTile.getByTestId('workbench-pty-shell-status').filter({ hasText: '직접 입력 중' }).waitFor()
  await targetTile.locator('.xterm-rows').filter({ hasText: 'guest shell ready' }).waitFor()
  assert.equal(terminal.ws.connections, 1, `${size}: confirmed shell must open exactly 1 WebSocket`)
  assert.equal(terminal.ws.totalOpens, 1)

  // Type `pwd` + Enter inside xterm and verify echoed output.
  await targetTile.locator('.xterm-helper-textarea').focus()
  await page.keyboard.type('pwd')
  await targetTile.getByRole('button', { name: 'Enter', exact: true }).click()
  await targetTile.locator('.xterm-rows').filter({ hasText: '/masc-work/stage4' }).waitFor()
  assert.equal(terminal.ws.keys, 'pwd\r')
  await capture(page, `stage4-pty-shell-${size}`)

  // Terminal shortcut isolation: `Alt+1` (desktop) and `Ctrl+K` must NOT escape xterm PTY!
  await targetTile.locator('.xterm-helper-textarea').focus()
  if (!mobile) {
    await page.keyboard.press('Alt+Digit1')
    assert.equal(
      await targetTile.getAttribute('data-focused'),
      'true',
      'desktop: Alt+1 inside xterm PTY must not steal focus to slot 1',
    )
  }
  await page.keyboard.press('Control+k')
  assert.equal(
    await page.getByRole('dialog', { name: '명령 팔레트' }).count(),
    0,
    `${size}: Ctrl+K inside xterm PTY must not open Command Palette`,
  )

  // `Shift+Escape` moves focus to the leave button (`연결 종료`).
  await page.keyboard.press('Shift+Escape')
  const leaveBtn = targetTile.getByTestId('workbench-pty-leave-btn')
  assert(
    await leaveBtn.evaluate(el => document.activeElement === el),
    `${size}: Shift+Escape must move focus to workbench-pty-leave-btn`,
  )

  // Immediate WS teardown on pane switch (`sandbox_pty` -> `chat`).
  assert.equal(terminal.ws.connections, 1)
  await targetTile.getByTestId('workbench-pane-btn-chat').click()
  await targetTile.locator('[data-testid="split-tile-composer"]').waitFor()
  await waitUntil(() => terminal.ws.connections === 0, {
    message: `${size}: switching pane off sandbox_pty must close WebSocket immediately`,
  })
  assert(terminal.ws.closedCount >= 1)

  // Reopen shell, then verify immediate WS teardown on unpin!
  await targetTile.getByTestId('workbench-pane-btn-sandbox_pty').click()
  await targetTile.getByTestId('workbench-pty-open-btn').waitFor()
  await page.waitForFunction(
    keeper => !document.querySelector(`[data-testid="split-wall-tile-${keeper}"] [data-testid="workbench-pty-open-btn"]`)?.disabled,
    targetKeeper,
  )
  await targetTile.getByTestId('workbench-pty-open-btn').click()
  await targetTile.getByTestId('workbench-pty-confirm-btn').click()
  await targetTile.locator('.xterm-rows').filter({ hasText: 'guest shell ready' }).waitFor()
  assert.equal(terminal.ws.connections, 1)
  assert.equal(terminal.ws.totalOpens, 2)

  await targetTile.getByTestId('split-tile-unpin').click()
  await waitUntil(() => terminal.ws.connections === 0, {
    message: `${size}: unpinning a live sandbox_pty tile must close WebSocket immediately`,
  })
  assert(terminal.ws.closedCount >= 2)

  // --- 4. Infra Repos (`#/settings/repositories`, `repository-activity`) -> `인과 흐름 ↗` deep-link ---
  await page.evaluate(path => { location.hash = path }, ROUTE.settingsRepositories)
  const fileToggle = page.locator('.rp-file-toggle').filter({ hasText: 'causal_demo.ml' })
  await fileToggle.waitFor()
  await fileToggle.click()

  const inlineLink = page.locator('.rp-write [data-testid="repo-write-causal-link"]').first()
  await inlineLink.waitFor()
  assert.equal(
    await inlineLink.getAttribute('href'),
    `#${keeperCausalWaterfallPath('dawn', 'trace-repo#77')}`,
    `${size}: inline repo write causal link must target dawn trace-repo#77`,
  )

  // Open diff Inspector Drawer (`전체 Diff`) and follow `인과 흐름 ↗` from inside the drawer!
  // On 1440px desktop `QuickPeekDrawer` mounts in `push` mode (`role="complementary"`);
  // on 390px phone it mounts in `overlay` mode (`role="dialog"`). Match `aside.qpeek` for both.
  await page.locator('.rp-write').getByRole('button', { name: '전체 Diff' }).click()
  const inspectDrawer = page.locator('aside.qpeek[aria-label="lib/causal_demo.ml"]')
  await inspectDrawer.waitFor()
  const drawerLink = inspectDrawer.getByTestId('repo-write-causal-link')
  await drawerLink.waitFor()
  await assertNoHorizontalOverflow(page, `${size} stage4 repo inspect drawer`)
  await capture(page, `stage4-repo-causal-link-${size}`)

  await drawerLink.click()
  await page.waitForFunction(() => location.hash.includes('/keepers/dawn/chat'))
  const waterfallRoot = page.getByTestId('causal-waterfall-root')
  await waterfallRoot.waitFor()
  await waterfallRoot.locator('[data-testid="causal-waterfall-turn-ref"]').filter({ hasText: 'trace-repo#77' }).waitFor()
  assert(
    gql.callsFor('KeeperCausalWaterfallRelayQuery').some(c => c.vars.keeper === 'dawn' && c.vars.turnRef === 'trace-repo#77'),
    `${size}: deep-link from Infra Repos must load Causal Waterfall for dawn trace-repo#77`,
  )
  await assertNoHorizontalOverflow(page, `${size} stage4 final`)
}
