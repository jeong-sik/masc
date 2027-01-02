// @vitest-environment jsdom

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { resolveRoute } from '../../routes/router'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import {
  applyWorkbenchPreset,
  canActivateSplitWall,
  clearSplitWallPins,
  EMPTY_SPLIT_WALL_STATE,
  openGraphKeeper,
  paneKindOf,
  parseSplitWallLayout,
  parseSplitWallState,
  parseWorkbenchPaneKind,
  pruneSplitWallState,
  readSplitWallState,
  setSlotPaneKind,
  setSplitWallActive,
  setSplitWallLayout,
  SPLIT_WALL_MAX_PINS,
  SPLIT_WALL_MIN_PINS,
  splitWallPath,
  splitWallStorageKey,
  togglePinnedKeeper,
  unpinKeeper,
  useSplitWallState,
  WORKBENCH_GRID_PRESETS,
  WORKBENCH_PANE_KINDS,
  writeSplitWallState,
  type SplitWallController,
} from './keeper-split-wall-state'

describe('keeper-split-wall-state (4-preset workbench & PaneKind persistence)', () => {
  beforeEach(() => {
    sessionStorage.clear()
  })

  afterEach(() => {
    cleanup()
    sessionStorage.clear()
  })

  it('exposes exactly the 4 fixed-grid presets and all implemented Workbench PaneKinds (including sandbox_pty)', () => {
    expect(WORKBENCH_GRID_PRESETS).toEqual(['1+1', '2-col', '1+2', '2x2'])
    expect(WORKBENCH_PANE_KINDS).toEqual(['chat', 'code_diff', 'patchbay_monitor', 'collab_graph', 'sandbox_pty'])

    for (const preset of WORKBENCH_GRID_PRESETS) {
      expect(parseSplitWallLayout(preset)).toBe(preset)
      const resolved = resolveRoute(splitWallPath(preset))
      expect(resolved.query.view).toBe('wall')
      expect(parseSplitWallLayout(resolved.query.preset)).toBe(preset)
    }
    expect(splitWallPath()).toBe('/keepers?view=wall')
    // Legacy '2-pane' aliases cleanly to '2-col'; unknown values remain strictly rejected
    expect(parseSplitWallLayout('2-pane')).toBe('2-col')
    expect(parseSplitWallLayout('3x3')).toBeNull()

    for (const kind of WORKBENCH_PANE_KINDS) {
      expect(parseWorkbenchPaneKind(kind)).toBe(kind)
    }
    expect(parseWorkbenchPaneKind('sandbox_pty')).toBe('sandbox_pty')
    expect(parseWorkbenchPaneKind('unknown')).toBeNull()
  })

  it('applies pane layouts in pin order, fills vacancies and persists a graph without losing other pins', () => {
    const key = splitWallStorageKey(makeSignedInSession(), 'operator')
    const start = { ...EMPTY_SPLIT_WALL_STATE, active: true, pinned: ['b', 'a'] }
    const monitor = applyWorkbenchPreset(start, '1+2', ['a', 'b', 'c', 'd'])
    expect(monitor).toEqual({
      pinned: ['b', 'a', 'c'], active: true, layout: '1+2',
      paneKinds: { a: 'collab_graph', c: 'patchbay_monitor' },
    })
    writeSplitWallState(key, monitor)
    expect(readSplitWallState(key)).toEqual(monitor)
    const four = applyWorkbenchPreset(monitor, '2x2', ['c', 'd', 'e'])
    expect(four.pinned).toEqual(['b', 'a', 'c', 'd'])
    expect(four.paneKinds).toEqual({ a: 'code_diff', c: 'collab_graph', d: 'patchbay_monitor' })
    const code = applyWorkbenchPreset(four, '1+1', [])
    expect(code.pinned).toEqual(four.pinned)
    expect(code.paneKinds).toEqual({ a: 'code_diff' })
    expect(applyWorkbenchPreset(code, '2-col', []).paneKinds).toEqual({})
    expect(applyWorkbenchPreset(start, '1+2', []).pinned).toEqual(start.pinned)
  })

  it('keeps legal Keeper names distinct from inherited object properties', () => {
    const graph = applyWorkbenchPreset({
      ...EMPTY_SPLIT_WALL_STATE, active: true, pinned: ['constructor', '__proto__', 'beta'],
    }, '1+2', [])
    const saved = parseSplitWallState(JSON.stringify(graph))
    expect(paneKindOf(saved.paneKinds, 'constructor')).toBe('chat')
    expect(paneKindOf(saved.paneKinds, '__proto__')).toBe('collab_graph')
    expect(openGraphKeeper(saved, '__proto__', '__proto__').paneKinds).toEqual({ beta: 'patchbay_monitor' })
  })

  it('opens a graph peer once, uses a free slot, then reuses only the graph slot on a full wall', () => {
    const graph = applyWorkbenchPreset({
      ...EMPTY_SPLIT_WALL_STATE, active: true, pinned: ['a', 'b', 'c'],
    }, '1+2', [])
    expect(openGraphKeeper(graph, 'b', 'a')).toBe(graph)
    expect(openGraphKeeper(graph, 'b', 'c').paneKinds).toEqual({ b: 'collab_graph' })
    const four = openGraphKeeper(graph, 'b', 'd')
    expect(four.pinned).toEqual(['a', 'b', 'c', 'd'])
    expect(four.layout).toBe('2x2')
    const replaced = openGraphKeeper(four, 'b', 'e')
    expect(replaced.pinned).toEqual(['a', 'e', 'c', 'd'])
    expect(replaced.paneKinds).toEqual({ c: 'patchbay_monitor' })
    expect(openGraphKeeper(replaced, 'b', 'other')).toBe(replaced)
  })

  it('enforces bounded 2..4 pin invariants, auto-activation, 4-preset layout transitions, paneKinds, and refusal at limit', () => {
    expect(SPLIT_WALL_MIN_PINS).toBe(2)
    expect(SPLIT_WALL_MAX_PINS).toBe(4)

    const blank = togglePinnedKeeper(EMPTY_SPLIT_WALL_STATE, '   ')
    expect(blank.outcome).toBe('invalid')
    expect(blank.state).toBe(EMPTY_SPLIT_WALL_STATE)

    // Pin 1 -> inactive until threshold (2) is reached
    const p1 = togglePinnedKeeper(EMPTY_SPLIT_WALL_STATE, 'alpha')
    expect(p1.outcome).toBe('pinned')
    expect(p1.state).toEqual({ pinned: ['alpha'], active: false, layout: '2-col', paneKinds: {} })
    expect(canActivateSplitWall(p1.state)).toBe(false)
    expect(setSplitWallActive(p1.state, true)).toBe(p1.state)

    // Pin 2 -> auto-activates in 2-col layout
    const p2 = togglePinnedKeeper(p1.state, 'beta')
    expect(p2.outcome).toBe('pinned')
    expect(p2.state).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-col', paneKinds: {} })
    expect(canActivateSplitWall(p2.state)).toBe(true)

    // Pin 3 -> upgrades layout to 1+2
    const p3 = togglePinnedKeeper(p2.state, 'gamma')
    expect(p3.outcome).toBe('pinned')
    expect(p3.state).toEqual({ pinned: ['alpha', 'beta', 'gamma'], active: true, layout: '1+2', paneKinds: {} })

    // Pin 4 -> upgrades layout to 2x2
    const p4 = togglePinnedKeeper(p3.state, 'delta')
    expect(p4.outcome).toBe('pinned')
    expect(p4.state).toEqual({ pinned: ['alpha', 'beta', 'gamma', 'delta'], active: true, layout: '2x2', paneKinds: {} })

    // Pin 5 -> rejected without evicting existing pins
    const p5 = togglePinnedKeeper(p4.state, 'epsilon')
    expect(p5.outcome).toBe('limit_reached')
    expect(p5.state).toBe(p4.state)

    // All 4 manual preset switches stay respected
    const manual1Plus1 = setSplitWallLayout(p4.state, '1+1')
    expect(manual1Plus1.layout).toBe('1+1')
    expect(setSplitWallLayout(manual1Plus1, '1+1')).toBe(manual1Plus1)
    expect(setSplitWallLayout(manual1Plus1, '2-col').layout).toBe('2-col')
    expect(setSplitWallLayout(manual1Plus1, '1+2').layout).toBe('1+2')
    expect(setSplitWallLayout(manual1Plus1, '2x2').layout).toBe('2x2')

    // Per-slot PaneKind mutations & cleanup on unpin
    const withCode = setSlotPaneKind(p4.state, 'beta', 'code_diff')
    const withPatchbay = setSlotPaneKind(withCode, 'gamma', 'patchbay_monitor')
    expect(paneKindOf(withPatchbay.paneKinds, 'alpha')).toBe('chat')
    expect(paneKindOf(withPatchbay.paneKinds, 'beta')).toBe('code_diff')
    expect(paneKindOf(withPatchbay.paneKinds, 'gamma')).toBe('patchbay_monitor')
    expect(setSlotPaneKind(withPatchbay, 'not-pinned', 'code_diff')).toBe(withPatchbay)
    expect(setSlotPaneKind(withPatchbay, 'beta', 'code_diff')).toBe(withPatchbay)

    // Switching back to default 'chat' removes redundant override key
    const backToChat = setSlotPaneKind(withPatchbay, 'beta', 'chat')
    expect(backToChat.paneKinds).toEqual({ gamma: 'patchbay_monitor' })

    // Unpinning cleans that slot's paneKind and shrinks 2x2 -> 2-col at <= 2 pins
    const u3 = unpinKeeper(withPatchbay, 'delta')
    expect(u3.pinned).toEqual(['alpha', 'beta', 'gamma'])
    const u2 = unpinKeeper(u3, 'gamma')
    expect(u2).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-col', paneKinds: { beta: 'code_diff' } })

    // Explicit 1+1 preset is preserved when shrinking down to 2 pins
    const shrunkFrom1Plus1 = unpinKeeper(setSplitWallLayout(u3, '1+1'), 'gamma')
    expect(shrunkFrom1Plus1.layout).toBe('1+1')

    const u1 = togglePinnedKeeper(u2, 'beta')
    expect(u1.outcome).toBe('unpinned')
    expect(u1.state).toEqual({ pinned: ['alpha'], active: false, layout: '2-col', paneKinds: {} })
    expect(unpinKeeper(u1.state, 'absent')).toBe(u1.state)

    // Clear resets to empty
    expect(clearSplitWallPins(withPatchbay)).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(clearSplitWallPins(EMPTY_SPLIT_WALL_STATE)).toBe(EMPTY_SPLIT_WALL_STATE)
  })

  it('scopes sessionStorage keys by workspace, reportedWorkspace, account, and scope (fail-closed for non-members)', () => {
    const adminA = makeSignedInSession({ accountId: 'acct-a', workspaceId: 'ws-1', role: 'admin' })
    const adminAReported = {
      ...makeSignedInSession({
        accountId: 'acct-a',
        workspaceId: 'ws-1',
        role: 'admin',
      }),
      reportedWorkspaceId: 'rep-2',
    }
    const workerB = makeSignedInSession({ accountId: 'acct-b', workspaceId: 'ws-1', role: 'worker' })
    const adminWs2 = makeSignedInSession({ accountId: 'acct-a', workspaceId: 'ws-2', role: 'admin' })

    expect(splitWallStorageKey({ kind: 'probing' }, 'operator')).toBeNull()
    expect(splitWallStorageKey(makeSignedOutSession(), 'operator')).toBeNull()
    expect(splitWallStorageKey(makePlayerSession(), 'operator')).toBeNull()

    const k1 = splitWallStorageKey(adminA, 'operator')
    const k1Personal = splitWallStorageKey(adminA, 'personal')
    const k1Reported = splitWallStorageKey(adminAReported, 'operator')
    const kWorkerB = splitWallStorageKey(workerB, 'operator')
    const kWs2 = splitWallStorageKey(adminWs2, 'operator')

    const all = [k1, k1Personal, k1Reported, kWorkerB, kWs2]
    expect(all.every((key) => typeof key === 'string' && key.length > 0)).toBe(true)
    expect(new Set(all).size).toBe(all.length)
  })

  it('strictly decodes sessionStorage payloads (strict_parse_no_default) and cleans empty entries on write', () => {
    const key = splitWallStorageKey(makeSignedInSession({ role: 'admin' }), 'operator')
    expect(key).not.toBeNull()

    // Corrupt, unknown preset, or unknown/stub pane kind payloads fail closed to EMPTY_SPLIT_WALL_STATE
    expect(parseSplitWallState(null)).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState('{broken')).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState('[]')).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({ pinned: ['a', 'b'], active: true, layout: '3x3' }))).toEqual(EMPTY_SPLIT_WALL_STATE)
    // Legacy '2-pane' persisted under the same sessionStorage key migrates cleanly to '2-col' without wiping pins
    expect(parseSplitWallState(JSON.stringify({ pinned: ['a', 'b'], active: true, layout: '2-pane' }))).toEqual({
      pinned: ['a', 'b'],
      active: true,
      layout: '2-col',
      paneKinds: {},
    })
    expect(parseSplitWallState(JSON.stringify({ pinned: [123], active: false, layout: '2-col' }))).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({ pinned: ['a', 'b'], active: 'yes', layout: '2-col' }))).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({
      pinned: ['a', 'b'],
      active: true,
      layout: '2-col',
      paneKinds: { a: 'unknown_pane' },
    }))).toEqual(EMPTY_SPLIT_WALL_STATE)

    // Deduplicates and caps at 4; retains valid paneKinds (including sandbox_pty) for pinned Keepers; forces active=false when < 2 pins
    expect(parseSplitWallState(JSON.stringify({
      pinned: ['a', 'b', 'a', 'c', 'd', 'e'],
      active: true,
      layout: '1+2',
      paneKinds: { b: 'code_diff', c: 'patchbay_monitor', d: 'sandbox_pty', e: 'code_diff', a: 'chat' },
    }))).toEqual({
      pinned: ['a', 'b', 'c', 'd'],
      active: true,
      layout: '1+2',
      paneKinds: { b: 'code_diff', c: 'patchbay_monitor', d: 'sandbox_pty' },
    })

    expect(parseSplitWallState(JSON.stringify({
      pinned: ['only-one'],
      active: true,
      layout: '1+1',
    }))).toEqual({ pinned: ['only-one'], active: false, layout: '1+1', paneKinds: {} })

    // Round-trip write & read (including sandbox_pty), then removal on empty
    const saved = {
      pinned: ['alpha', 'beta'],
      active: true,
      layout: '1+1' as const,
      paneKinds: { beta: 'sandbox_pty' as const },
    }
    writeSplitWallState(key, saved)
    expect(readSplitWallState(key)).toEqual(saved)

    writeSplitWallState(key, EMPTY_SPLIT_WALL_STATE)
    expect(sessionStorage.getItem(key!)).toBeNull()
    expect(readSplitWallState(key)).toEqual(EMPTY_SPLIT_WALL_STATE)
  })

  it('prunes absent Keepers and their paneKinds on roster updates while preserving identity when intact', () => {
    const state = {
      pinned: ['alpha', 'beta', 'gamma'],
      active: true,
      layout: '1+2' as const,
      paneKinds: { beta: 'code_diff' as const, gamma: 'patchbay_monitor' as const },
    }
    expect(pruneSplitWallState(state, new Set(['alpha', 'beta', 'gamma', 'delta']))).toBe(state)

    const prunedToTwo = pruneSplitWallState(state, new Set(['alpha', 'gamma']))
    expect(prunedToTwo).toEqual({
      pinned: ['alpha', 'gamma'],
      active: true,
      layout: '2-col',
      paneKinds: { gamma: 'patchbay_monitor' },
    })

    const prunedToOne = pruneSplitWallState(prunedToTwo, new Set(['alpha']))
    expect(prunedToOne).toEqual({ pinned: ['alpha'], active: false, layout: '2-col', paneKinds: {} })
  })

  it('isolates hook state across workspace/account/scope changes, handles same-tick rapid pins, and auto-prunes', () => {
    const keyScope1 = splitWallStorageKey(makeSignedInSession({ accountId: 'acct-1', role: 'admin' }), 'operator')
    const keyScope2 = splitWallStorageKey(makeSignedInSession({ accountId: 'acct-2', role: 'admin' }), 'operator')
    let latest!: SplitWallController

    function Harness({ storageKey, present }: {
      readonly storageKey: string | null
      readonly present: ReadonlySet<string> | null
    }) {
      latest = useSplitWallState(storageKey, present)
      return html`<div data-active=${String(latest.state.active)}>${latest.state.pinned.join(',')}</div>`
    }

    const view = render(html`<${Harness} storageKey=${keyScope1} present=${null} />`)

    // Two synchronous pins + paneKind change in one tick must land cleanly
    let firstOutcome = ''
    let secondOutcome = ''
    act(() => {
      firstOutcome = latest.togglePin('alpha')
      secondOutcome = latest.togglePin('beta')
      latest.setLayout('1+1')
      latest.setPaneKind('beta', 'code_diff')
    })
    expect(firstOutcome).toBe('pinned')
    expect(secondOutcome).toBe('pinned')
    expect(latest.state).toEqual({
      pinned: ['alpha', 'beta'],
      active: true,
      layout: '1+1',
      paneKinds: { beta: 'code_diff' },
    })
    expect(readSplitWallState(keyScope1)).toEqual(latest.state)

    // Authoritative roster drops 'beta' -> auto-pruned + exits active wall + clears beta paneKind
    view.rerender(html`<${Harness} storageKey=${keyScope1} present=${new Set(['alpha', 'gamma'])} />`)
    expect(latest.state).toEqual({ pinned: ['alpha'], active: false, layout: '1+1', paneKinds: {} })
    expect(readSplitWallState(keyScope1)).toEqual({ pinned: ['alpha'], active: false, layout: '1+1', paneKinds: {} })

    // Switching account immediately isolates state with ZERO cross-account bleed
    view.rerender(html`<${Harness} storageKey=${keyScope2} present=${new Set(['alpha', 'gamma'])} />`)
    expect(latest.state).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(sessionStorage.getItem(keyScope2!)).toBeNull()
    expect(readSplitWallState(keyScope1)).toEqual({ pinned: ['alpha'], active: false, layout: '1+1', paneKinds: {} })
  })
})
