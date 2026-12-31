import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  armedStrip,
  blankRackSnapshot,
  cableCount,
  container,
  jackEl,
  makeMockTransport,
  mountListening,
  mountRack,
  patchbayChanged,
  q,
  saveButton,
  setUpRack,
  startEditing,
  storedWithCable,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('the rack of a patch', () => {
  setUpRack()

  it('renders 2-bar header, unified bidirectional plugin card, A2 IN/OUT sockets, honest 4-state flow, dropdown DSL, click-to-patch, and PULSE', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const nowSec = 1_700_000_000
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      availableAddons: base.availableAddons.map((addon) => ({ ...addon, actions: [...addon.actions, 'private_export'] })),
      patches: [{
        ...base.patches[0]!,
        cables: base.patches[0]!.cables.map((c) =>
          c.id === 'submit-to-gate'
            ? { ...c, lastSubjectKey: 'task-99', lastFiredAt: nowSec - 12 }
            : c.id === 'tool-to-refresh'
              ? { ...c, lastSubjectKey: 'task-70', lastFiredAt: nowSec - 300 }
              : c,
        ),
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          nowSec,
        }),
        { container },
      )
    })
    await startEditing(container, 'all')

    // Zero nested buttons & strictly 2 compact header bars (Bar 1 + Bar 2).
    expect(container.querySelectorAll('button button')).toHaveLength(0)
    expect(container.querySelectorAll('.pb-header')).toHaveLength(1)
    expect(container.querySelectorAll('.pb-bar2')).toHaveLength(1)

    // Unified bidirectional Plugin card: `wkbl` renders EXACTLY ONCE (zero duplicate Row-1/Row-2 cards!).
    expect(container.querySelectorAll('[data-testid="pb-mod-addon-run1-wkbl"]')).toHaveLength(1)
    expect(container.querySelectorAll('.pb-sock--in').length).toBeGreaterThan(0)
    expect(container.querySelectorAll('.pb-sock--out').length).toBeGreaterThan(0)

    // Zero raw code DSL text inputs on Gate card (uses structured Korean <select> dropdowns).
    const gateKindSelect = container.querySelector('[data-testid="pb-gate-review-gate-kind"]') as HTMLSelectElement
    expect(gateKindSelect).not.toBeNull()
    expect(gateKindSelect.value).toBe('group_has_idle:reviewers')

    // Unwired secondary tool jack is hidden initially, then revealed via `+N 잭`.
    expect(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]')).toBeNull()

    // Honest 4-state temporal flow assertions:
    // 1. `submit-to-gate` fired 12s ago -> recent, with no animated replay on entry
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')?.getAttribute('data-flow-state')).toBe('live')
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"] .pb-pulse-packet')).toBeNull()
    // 2. `tool-to-refresh` fired 300s ago -> `warm` static colored line with ZERO moving beads!
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.getAttribute('data-flow-state')).toBe('warm')
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"] .pb-pulse-packet')).toBeNull()
    // 3. `reject-to-builders` never fired -> `standby`
    expect(container.querySelector('[data-testid="patchbay-cable-reject-to-builders"]')?.getAttribute('data-flow-state')).toBe('standby')
    expect(container.querySelector('[data-testid="patchbay-cable-reject-to-builders"] .pb-pulse-packet')).toBeNull()
    // The 상태 row says the same in words, and each chip names its state.
    expect(container.querySelector('[data-testid="pb-flow-legend"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent?.replace(/\s+/g, ' ').trim()).toBe(
      '켜짐 · 마지막 통과 12초 전 · 최근 활동 1',
    )
    // ① submit → gate → review holds the cable that fired 12s ago, so its chip reads 최근 활동.
    expect([...container.querySelectorAll('.pb-flow-state')].map((el) => el.textContent?.trim())).toEqual([
      '최근 활동',
      '첫 신호 대기',
      '통과 이력',
      '첫 신호 대기',
    ])
    const chipState = (n: number) => container.querySelector(`[data-testid="pb-flow-chip-${n}"]`)?.getAttribute('data-state')
    const drawnState = (id: string) => container.querySelector(`[data-testid="patchbay-cable-${id}"]`)?.getAttribute('data-flow-state')
    expect(chipState(1)).toBe(drawnState('submit-to-gate'))
    expect(chipState(3)).toBe(drawnState('tool-to-refresh'))
    expect(container.querySelectorAll('.pb-cable[data-flow-state="live"]')).toHaveLength(1)

    // The flow remains reachable while the inspector shows its first cable.
    const firstChip = container.querySelector('[data-testid="pb-flow-chip-1"]') as HTMLButtonElement
    expect(firstChip).not.toBeNull()
    firstChip.focus()
    await act(async () => {
      fireEvent.click(firstChip)
    })
    expect(firstChip.getAttribute('aria-pressed')).toBe('true')
    expect(document.activeElement).toBe(firstChip)
    expect(container.querySelector('[data-testid="pb-cable-activity"]')?.textContent).toContain('마지막 통과: task-99 · 12초 전')
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')?.classList.contains('pb-cable--dimmed')).toBe(false)
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.classList.contains('pb-cable--dimmed')).toBe(true)
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    })

    // Expand Tools strip to access unwired tool:masc_lane_act.out.failed.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement)
    })
    const outJack = container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement
    expect(outJack).not.toBeNull()

    // Arming an Out jack automatically reveals compatible target In jacks!
    await act(async () => {
      fireEvent.click(outJack)
    })
    expect(outJack.dataset.armed).toBe('true')
    const info = container.querySelector<HTMLDetailsElement>('[data-testid="pb-mod-tools"] details')!
    await act(async () => { fireEvent.click(info.querySelector('summary')!) })
    expect(info.open).toBe(true)
    expect(outJack.dataset.armed).toBe('true')
    const inActJack = container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]') as HTMLButtonElement
    expect(inActJack).not.toBeNull()
    expect(inActJack.dataset.compat).toBe('yes')
    expect(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:private_export"]')).toBeNull()
    expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()

    // Verify duplicate jack gets dimmed as incompatible.
    const outTrans = container.querySelector('[data-testid="pb-jack-tool:masc_transition.out.succeeded"]') as HTMLButtonElement
    const inRefresh = container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.refresh"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(outTrans)
    })
    expect(inRefresh.dataset.compat).toBe('no')

    // Now plug tool:masc_lane_act.out.failed -> addon:run1/wkbl.in.act:publish_card.
    await act(async () => {
      fireEvent.click(outJack)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]') as HTMLButtonElement)
    })

    // New unsaved cable renders with dashed unsaved marker until saved.
    expect(container.querySelector('[data-testid="patchbay-cable-cable-1"]')?.getAttribute('data-unsaved')).toBe('true')

    // An Add-on action does not schedule a Keeper wake or exclude an actor.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="pb-wake-AT_TICK"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-excl"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-when-kind"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('build-review-loop')
    expect(savedCalls[0]!.toml).toContain('operator_authority = true')
    expect(savedCalls[0]!.toml).toContain('from = "tool:masc_lane_act.out.failed"')
    expect(savedCalls[0]!.toml).toContain('to = "addon:run1/wkbl.in.act:publish_card"')

    // Trigger PULSE via Shift+click on group:builders.out.task_submitted -> pulsing classes cascade across cables & sockets.
    const buildersSub = container.querySelector('[data-testid="pb-jack-group:builders.out.task_submitted"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(buildersSub, { shiftKey: true })
    })

    const cable0 = container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')
    const cable1 = container.querySelector('[data-testid="patchbay-cable-gate-to-review"]')
    expect(cable0?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable0?.getAttribute('data-pulsing')).toBe('true')
    expect(cable0?.getAttribute('data-activity')).toBe('preview')
    expect(container.querySelector('[data-testid="pb-activity"]')?.textContent).toContain('배선 미리보기')
    expect(cable0?.getAttribute('data-hop')).toBe('0')
    expect(cable1?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable1?.getAttribute('data-hop')).toBe('1')
    expect(
      container.querySelector('[data-testid="pb-jack-group:reviewers.in.dispatch_one"]')?.getAttribute('data-flashing'),
    ).toBe('true')
  })

  it('keeps an operator patch in view mode for a member while allowing a cable preview', async () => {
    const transport = makeMockTransport([])
    const snapshot = makeFixtureSnapshot({ operatorAuthority: true })
    const access = { editable: false, deletable: false, owner: null }
    await mountRack({ ...snapshot, patches: [{ ...snapshot.patches[0]!, access }] }, { isAdmin: false, transport })
    expect(q('pb-mode-toggle')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    const outJack = q('pb-jack-tool:masc_transition.out.succeeded')!
    expect(outJack.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(outJack) })
    expect(armedStrip()).toBeNull()

    // Read the preview before its own timer clears it, even on a busy host.
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => { fireEvent.doubleClick(outJack) })
      const cable = q('patchbay-cable-tool-to-refresh')!
      expect(cable.getAttribute('data-pulsing')).toBe('true')
      expect(cable.getAttribute('data-flow-state')).toBe('standby')
      await act(async () => { vi.runOnlyPendingTimers() })
      expect(q('patchbay-cable-tool-to-refresh')!.getAttribute('data-pulsing')).toBe('false')
    } finally {
      vi.useRealTimers()
    }
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('locks a local Add-on action for a member even without the operator flag', async () => {
    const snapshot = blankRackSnapshot()
    const patch = { ...snapshot.patches[0]!, cables: [{
      id: 'act-cable',
      fromJack: 'tool:masc_transition.out.failed',
      toJack: 'addon:run1/wkbl.in.act:publish_card',
      wake: 'NOW' as const,
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }] }
    await mountRack({ ...snapshot, patches: [patch] }, { isAdmin: false })
    await startEditing(container)
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    expect(saveButton().disabled).toBe(true)
  })

  it('preserves dirty draft and renders role="alert" when savePatch returns authority_denied, and requires 2-click confirmation to delete', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: vi.fn(async () => ok({ kind: 'authority_denied' as const, reason: 'operator_authority_required' })),
    }
    const snap = makeFixtureSnapshot()

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // Toggle enabled to mark draft dirty, then attempt Save.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-toggle-enabled"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert).not.toBeNull()
      expect(alert?.textContent).toContain('operator_authority_required')
    })
    // Dirty draft toggle state is preserved after server refusal!
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('꺼짐')
    expect(container.querySelector('[data-testid="patchbay-save-btn"]')?.textContent?.trim()).toBe('저장 *')

    // The switch and the save above ran in 보기. Deleting is a 편집 step.
    await startEditing(container)
    // 2-click delete guard: first click asks confirmation, cancel aborts without calling deletePatch.
    const delBtn = container.querySelector('[data-testid="patchbay-delete-btn"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(delBtn)
    })
    expect(transport.deletePatch).not.toHaveBeenCalled()
    expect(delBtn.textContent?.trim()).toBe('삭제 확인')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-delete-cancel"]') as HTMLButtonElement)
    })
    expect(delBtn.textContent?.trim()).toBe('삭제')
    expect(transport.deletePatch).not.toHaveBeenCalled()

    // Two consecutive clicks invoke deletePatch.
    await act(async () => {
      fireEvent.click(delBtn)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-delete-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(transport.deletePatch).toHaveBeenCalledWith('build-review-loop', snap.patches[0]!.revision)
    })
  })

  it('adds utilities, updates cable filter, unplugs cables, and renders real faceplates on empty patch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const emptyPatchSnap: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      patches: [{
        id: 'blank-rack',
        name: 'blank-rack',
        description: '',
        enabled: true,
        operatorAuthority: false,
        toml: '',
        walks: [],
        utilities: [],
        cables: [],
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: emptyPatchSnap,
          transport,
        }),
        { container },
      )
    })

    // Empty patch renders real hardware faceplates immediately without prose walls.
    expect(container.querySelector('[data-testid="pb-mod-domain"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-mod-tools"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-mod-tools"]')?.textContent).toContain('도구 선택은 Keeper 자율')
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-util-blank"]')).not.toBeNull()

    // Open `+ 추가 ▾` popover, add a gate, and wire domain:tasks.out.task_submitted -> utility:gate-1.in.trigger.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-add-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-add-gate"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-mod-util-gate-1"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_submitted"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-utility:gate-1.in.trigger"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(1)

    // Unplug removes the cable immediately.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-cable-unplug"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(0)
  })

  it('renders wired secondary .out.all / group / keeper ports without dropping cables and says no signal has passed yet', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [
          {
            id: 'c-tool-all',
            fromJack: 'tool:masc_transition.out.all',
            toJack: 'keeper:b-1.in.inbox',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-addon-all',
            fromJack: 'addon:run1/wkbl.out.all',
            toJack: 'keeper:b-2.in.inbox',
            wake: 'CARRY',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-dom-ver-all',
            fromJack: 'domain:verifier.out.all',
            toJack: 'group:reviewers.in.broadcast',
            wake: 'AT_TICK',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-grp-closed',
            fromJack: 'group:builders.out.turn_closed',
            toJack: 'addon:run1/wkbl.in.refresh',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-kpr-submitted',
            fromJack: 'keeper:b-1.out.task_submitted',
            toJack: 'group:reviewers.in.dispatch_one',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
        ],
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // No cable has activity yet, so the 상태 row says so instead of a count.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent?.replace(/\s+/g, ' ').trim()).toBe(
      '켜짐 · 마지막 통과 아직 없음',
    )
    // All 5 secondary-port cables render with sockets present.
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelector('[data-testid="patchbay-cable-c-tool-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-addon-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-dom-ver-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-grp-closed"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-kpr-submitted"]')).not.toBeNull()
    // Zero audio-gear skeuomorphism props survive in DOM; A2 sockets rendered cleanly.
    expect(container.querySelectorAll('.pb-bolt, .pb-screw-svg, .pb-rail, .pb-jack-nut, .pb-out-pad, .pb-pulse-btn, .pb-cable-braid, .pb-plug-knurl')).toHaveLength(0)
    expect(container.querySelectorAll('.pb-sock').length).toBeGreaterThan(0)
    expect(container.querySelectorAll('[data-pb-corridor="true"]')).toHaveLength(1)
    // Zero HTML entities or banned cryptic abbreviations appear as visible labels.
    const visibleText = container.textContent ?? ''
    expect(visibleText).not.toContain('&amp;')
    for (const banned of ['DISP_1', 'BCAST', 'ARTF', 'APPR', 'REJ', 'SUB', 'VCA', 'MUX', 'STEAL Q', 'TPL', 'EXCL', 'UNPLUG', 'SEND/RET', 'PLG', 'GRP', 'DOM', 'TICK', 'CARRY']) {
      expect(visibleText).not.toMatch(new RegExp(`\\b${banned}\\b`))
    }
  })

  it('draws a walkthrough group the server lacks empty, with no delete button, and says its cables have passed nothing', async () => {
    const snap = makeFixtureSnapshot()
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...snap, groups: [] },
          transport: makeMockTransport([]),
        }),
        { container },
      )
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })
    for (const id of ['builders', 'reviewers']) {
      const card = container.querySelector(`[data-testid="pb-mod-group-${id}"]`)!
      expect(card.textContent).toContain('배정된 Keeper 없음')
      expect(card.querySelector('.pb-member')).toBeNull()
    }
    expect(container.querySelectorAll('button[title="그룹 삭제"]')).toHaveLength(0)
    // The 상태 sentence reads the sandbox's own cables, which no signal has passed yet.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).toContain('마지막 통과 아직 없음')
  })

  it('reads a gate over a group the preview does not have as unknown, not closed', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: makeMockTransport(savedCalls),
        }),
        { container },
      )
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-tool-tapout-rescue"]') as HTMLButtonElement)
    })
    // `group_has_idle:incident-group` asks who is idle in a group no one has been assigned to yet.
    const states = [...container.querySelectorAll('.pb-gate-status')].map((el) => el.getAttribute('data-state'))
    expect(states).toEqual(['dynamic'])
    // The 상태 sentence does not count a gate it cannot read as a stop.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).not.toContain('차단')
    // A signal sent from the tool jack passes the gate: it is not read as closed.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement, { shiftKey: true })
    })
    expect(container.querySelector('[data-testid="patchbay-cable-act-fail-gate"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-cable-gate-to-incident"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(savedCalls).toHaveLength(0)
  })

  it('remeasures a saved cable when only its source jack changes inside the same module', async () => {
    const first = storedWithCable()
    const patch = first.patches[0]!
    const fromJack = 'domain:tasks.out.task_created'
    const changed = { ...patch, cables: [{ ...patch.cables[0]!, fromJack }] }
    const { send } = await mountListening(first, { current: { ...first, patches: [changed] } })
    await waitFor(() => expect(cableCount()).toBe(1))
    await send(patchbayChanged())
    await waitFor(() => {
      expect(jackEl(fromJack)).not.toBeNull()
      expect(cableCount()).toBe(1)
    })
  })

  describe('전체화면', () => {
    const rootEl = () => container.querySelector('[data-testid="patchbay-rack-root"]') as HTMLElement
    const toggleEl = () => container.querySelector('[data-testid="pb-fullscreen-toggle"]') as HTMLButtonElement
    const pressEscape = async () => {
      await act(async () => {
        fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
      })
    }

    it('shows the rack alone in the window from the header button and leaves with Esc', async () => {
      await mountRack(makeFixtureSnapshot())
      expect(rootEl().dataset.fullscreen).toBe('false')
      expect(toggleEl().getAttribute('aria-pressed')).toBe('false')
      expect(toggleEl().textContent?.trim()).toBe('전체화면')

      await act(async () => {
        fireEvent.click(toggleEl())
      })
      expect(rootEl().dataset.fullscreen).toBe('true')
      expect(toggleEl().getAttribute('aria-pressed')).toBe('true')
      expect(toggleEl().textContent?.trim()).toBe('전체화면 닫기')

      await pressEscape()
      expect(rootEl().dataset.fullscreen).toBe('false')
    })

    it('closes an open popover with Esc before it leaves fullscreen', async () => {
      await mountRack(makeFixtureSnapshot())
      await act(async () => {
        fireEvent.click(toggleEl())
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      expect(container.querySelector('[aria-expanded="true"][data-testid="pb-lane-head-btn"]')).not.toBeNull()

      await pressEscape()
      expect(container.querySelector('[aria-expanded="true"][data-testid="pb-lane-head-btn"]')).toBeNull()
      expect(rootEl().dataset.fullscreen).toBe('true')

      await pressEscape()
      expect(rootEl().dataset.fullscreen).toBe('false')
    })
  })

  it('exposes full title tooltips on truncated strip headings and addon subtitles', async () => {
    const base = makeFixtureSnapshot()
    const basePatch = base.patches[0]!
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...basePatch,
        utilities: [
          ...basePatch.utilities,
          { id: 'council-in', kind: 'PANEL_INPUT', panelPreset: 'council-long-panel', gate: null, branches: [] },
        ],
        walks: [{
          id: 'walk-long-review-loop',
          keeper: 'b-1',
          tools: [],
          memory: 'none',
          review: null,
          sites: [],
          runtime: null,
          instructions: '',
        }],
        cables: [
          ...basePatch.cables,
          {
            id: 'panel-to-reviewers',
            fromJack: 'panel:council-long-panel.out.settled',
            toJack: 'group:reviewers.in.dispatch_one',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'schedule-to-builders',
            fromJack: 'schedule:nightly-digest-schedule.out.tick',
            toJack: 'group:builders.in.route_owner',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'walk-to-gate',
            fromJack: 'walk:walk-long-review-loop.out.done',
            toJack: 'utility:review-gate.in.trigger',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
        ],
      }],
    }

    await mountRack(snap)
    await startEditing(container, 'all')

    const titleOf = (testId: string) =>
      container.querySelector(`[data-testid="${testId}"] .pb-strip-title`)?.getAttribute('title')
    const subTitleOf = (testId: string) =>
      container.querySelector(`[data-testid="${testId}"] .pb-strip-sub`)?.getAttribute('title')

    expect(titleOf('pb-mod-panel:council-long-panel')).toBe('council-long-panel')
    expect(titleOf('pb-mod-schedule:nightly-digest-schedule')).toBe('nightly-digest-schedule')
    expect(titleOf('pb-mod-group-builders')).toBe('builders')
    expect(titleOf('pb-mod-walk:walk-long-review-loop')).toBe('walk-long-review-loop')
    expect(titleOf('pb-mod-util-review-gate')).toBe('review-gate')
    expect(titleOf('pb-mod-addon-run1-wkbl')).toBe('wkbl (run1)')
    expect(subTitleOf('pb-mod-addon-run1-wkbl')).toBe('run1')
  })
})
