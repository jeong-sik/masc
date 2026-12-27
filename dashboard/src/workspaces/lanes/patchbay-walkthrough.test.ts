import { readdirSync, readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parse as parseToml } from 'smol-toml'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import {
  canConnectJacks,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import {
  missingWalkthroughGroupIds,
  PATCHBAY_WALKTHROUGH_TRACKS,
  WALKTHROUGH_AI_COVER_NOTE,
  walkthroughKeepBlockedCopy,
} from './patchbay-walkthrough'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

// A patch left unsaved outlives the rack for the signed-in session. Each test starts a new one.
beforeEach(() => {
  bumpSessionEpoch()
})

describe('patchbay interactive walkthrough', () => {
  function makeWalkthroughTransport(
    saved: Array<{ id: string; toml: string }>,
    snapshot: PatchbaySnapshot = makeFixtureSnapshot(),
  ): PatchbayTransport {
    return {
      loadSnapshot: vi.fn(async () => ok(snapshot)),
      savePatch: vi.fn(async (id: string, toml: string) => {
        saved.push({ id, toml })
        const base = makeFixtureSnapshot().patches[0]!
        return ok({ kind: 'saved' as const, patch: { ...base, id, toml } })
      }),
      deletePatch: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      saveGroup: vi.fn(async (input) => ok({
        kind: 'saved' as const,
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      })),
      deleteGroup: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      setKeeperGroup: vi.fn(async (keeperName: string, groupId: string | null) =>
        ok({ kind: 'updated' as const, keeperName, groupId }),
      ),
    }
  }

  // The workspace's groups, each with one voice, replacing the fixture's groups.
  function withGroups(snapshot: PatchbaySnapshot, groupIds: readonly string[]): PatchbaySnapshot {
    return {
      ...snapshot,
      groups: groupIds.map((id) => ({
        id,
        name: id,
        description: '',
        instructions: '',
        goals: [],
        members: [{ name: `${id}-voice`, status: 'IDLE' as const }],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      })),
    }
  }

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('completes track-basic-handoff interactively (incl. pb-cable-excl check) and restores prior dirty draft on exit', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeWalkthroughTransport(saved)
    const snap = makeFixtureSnapshot()
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: true,
        initialSnapshot: snap,
        transport,
      }),
    )

    // Mutate initial patch draft so `dirty === true` before entering walkthrough.
    const toggleBtn = container.querySelector('[data-testid="patchbay-toggle-enabled"]') as HTMLButtonElement
    expect(toggleBtn.getAttribute('aria-checked')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('켜짐')
    await act(async () => {
      fireEvent.click(toggleBtn)
    })
    expect(toggleBtn.getAttribute('aria-checked')).toBe('false')
    const saveBtn = container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement
    expect(saveBtn.textContent?.trim()).toBe('저장 *')

    // Start Track 1 via `따라해보기 ▾`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-walkthrough-deck"]')).not.toBeNull()
    expect(PATCHBAY_WALKTHROUGH_TRACKS).toHaveLength(2)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.getAttribute('data-track-id')).toBe('track-basic-handoff')
    expect(coach()?.getAttribute('data-done')).toBe('false')
    expect(coach()?.textContent).toContain('0/4')
    expect((container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement).disabled).toBe(true)
    expect(container.querySelector('[data-testid="patchbay-new-patch-btn"]')).toBeNull()

    const src1 = container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_created"]') as HTMLButtonElement
    expect(src1.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 1: a new Task starts work. A builder submission should go only to review.
    await act(async () => {
      fireEvent.click(src1)
    })
    expect(coach()?.textContent).toContain('1/4')
    const dst1 = container.querySelector('[data-testid="pb-jack-group:builders.in.dispatch_one"]') as HTMLButtonElement
    expect(dst1.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 2: connect to `group:builders.in.dispatch_one`.
    await act(async () => {
      fireEvent.click(dst1)
    })
    expect(coach()?.textContent).toContain('2/4')
    const src2 = container.querySelector('[data-testid="pb-jack-group:builders.out.task_submitted"]') as HTMLButtonElement
    expect(src2).not.toBeNull()
    expect(src2.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 3: connect `builders -> reviewers` (`excludeActor` defaults to true -> 3/4),
    // verify toggling `pb-cable-excl` off reverts step 3 & targets `pb-cable-excl`, then toggle back on.
    await act(async () => {
      fireEvent.click(src2)
    })
    const dst2 = container.querySelector('[data-testid="pb-jack-group:reviewers.in.dispatch_one"]') as HTMLButtonElement
    expect(dst2.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(dst2)
    })
    expect(coach()?.textContent).toContain('3/4')

    const exclBtn = container.querySelector('[data-testid="pb-cable-excl"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(exclBtn)
    })
    expect(coach()?.textContent).toContain('2/4')
    expect(exclBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(exclBtn)
    })
    expect(coach()?.textContent).toContain('3/4')

    // Step 4: pulse selected cable.
    const pulseBtn = container.querySelector('[data-testid="pb-cable-pulse"]') as HTMLButtonElement
    expect(pulseBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(pulseBtn)
    })
    expect(coach()?.getAttribute('data-done')).toBe('true')
    expect(coach()?.textContent).toContain('4/4')
    // Both groups of the course (`builders`, `reviewers`) are in the workspace, so keeping is on.
    const keepBtn = container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement | null
    expect(keepBtn).not.toBeNull()
    expect(keepBtn?.disabled).toBe(false)
    expect(container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')).toBeNull()

    // Exit restores prior dirty draft without touching server savePatch.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    expect(coach()).toBeNull()
    expect((container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement).value).toBe(
      snap.patches[0]!.id,
    )
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('꺼짐')
    expect((container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement).textContent?.trim()).toBe('저장 *')
    expect(saved).toHaveLength(0)
  })

  it('shows only the ringing tool ports in track-tools-tapout even when the server lists called', async () => {
    const transport = makeWalkthroughTransport([])
    const snap = makeFixtureSnapshot()
    // The server lists every port of a tool, `called` included, though no producer rings it yet.
    expect(snap.availableTools.find((tool) => tool.toolName === 'masc_lane_act')?.outPorts).toContain('called')
    const { container } = render(
      h(PatchbayRack, { isAdmin: false, canWrite: false, initialSnapshot: snap, transport }),
    )
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-tools-tapout"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement)
    })
    const jack = (id: string) => container.querySelector(`[data-testid="pb-jack-${id}"]`)
    for (const tool of ['masc_lane_act', 'masc_transition']) {
      expect(jack(`tool:${tool}.out.succeeded`)).not.toBeNull()
      expect(jack(`tool:${tool}.out.failed`)).not.toBeNull()
      expect(jack(`tool:${tool}.out.called`)).toBeNull()
    }
  })

  it('completes track-tools-tapout interactively on empty availableTools in read-only mode without offering keep/save', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeWalkthroughTransport(saved)
    const emptyToolsSnap: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      availableTools: [],
    }
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: false,
        initialSnapshot: emptyToolsSnap,
        transport,
      }),
    )

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-tools-tapout"]') as HTMLButtonElement)
    })

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.textContent).toContain('0/4')

    // Step 1: expand collapsed `도구 실행` strip (`+3 잭`). The sandbox tools offer only ports that
    // ring: 성공 and 실패.
    const expandBtn = container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement
    expect(expandBtn).not.toBeNull()
    expect(expandBtn.textContent?.trim()).toBe('+3 잭')
    expect(expandBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(expandBtn)
    })
    expect(coach()?.textContent).toContain('1/4')

    // Step 2: wire `tool:masc_lane_act.out.failed -> group:incident-group.in.dispatch_one`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:incident-group.in.dispatch_one"]') as HTMLButtonElement)
    })
    expect(coach()?.textContent).toContain('2/4')

    // Step 3: wire `tool:masc_transition.out.succeeded -> group:ops-chronicle.in.broadcast` with `CARRY`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_transition.out.succeeded"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:ops-chronicle.in.broadcast"]') as HTMLButtonElement)
    })
    const carryBtn = container.querySelector('[data-testid="pb-wake-CARRY"]') as HTMLButtonElement
    expect(carryBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(carryBtn)
    })
    expect(coach()?.textContent).toContain('3/4')

    // Step 4: pulse wave -> completed; read-only viewer does NOT see `pb-walkthrough-keep`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-cable-pulse"]') as HTMLButtonElement)
    })
    expect(coach()?.getAttribute('data-done')).toBe('true')
    expect(coach()?.textContent).toContain('4/4')
    expect(container.querySelector('[data-testid="pb-walkthrough-keep"]')).toBeNull()
    expect(saved).toHaveLength(0)
  })

  it('names the groups a practice patch wires that the workspace does not have, once each, in the order the cables name them', () => {
    const base = makeFixtureSnapshot().patches[0]!
    const cable = (id: string, fromJack: string, toJack: string): PatchbayCable => ({
      id,
      fromJack,
      toJack,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    })
    const wired: PatchbayPatch = {
      ...base,
      // `builders` is first named as a target, `reviewers` only as a source, and `builders` is named again.
      cables: [
        cable('c1', 'domain:tasks.out.task_submitted', 'group:builders.in.dispatch_one'),
        cable('c2', 'group:reviewers.out.verdict_rejected', 'utility:review-gate.in.trigger'),
        cable('c3', 'tool:masc_lane_act.out.failed', 'utility:review-gate.in.trigger'),
        cable('c4', 'group:builders.out.task_submitted', 'utility:review-gate.in.trigger'),
      ],
    }
    const group = (id: string) => withGroups(makeFixtureSnapshot(), [id]).groups[0]!

    expect(missingWalkthroughGroupIds(null, [])).toEqual([])
    expect(missingWalkthroughGroupIds({ ...wired, cables: [] }, [])).toEqual([])
    expect(missingWalkthroughGroupIds(wired, [])).toEqual(['builders', 'reviewers'])
    expect(missingWalkthroughGroupIds(wired, [group('builders')])).toEqual(['reviewers'])
    // A group the workspace has counts as present even with no voice: the rack draws it.
    expect(missingWalkthroughGroupIds(wired, [{ ...group('builders'), members: [] }, group('reviewers')])).toEqual([])
  })

  it('tells who can make the missing groups', () => {
    expect(walkthroughKeepBlockedCopy(['builders', 'reviewers'], true)).toContain('builders, reviewers')
    expect(walkthroughKeepBlockedCopy(['release-group'], true)).toContain('「새 그룹」')
    const member = walkthroughKeepBlockedCopy(['release-group'], false)
    expect(member).toContain('관리자')
    expect(member).not.toContain('「새 그룹」')
  })

  async function finishWalkthrough(container: HTMLElement, trackTestId: string, autofillClicks: number): Promise<void> {
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector(`[data-testid="${trackTestId}"]`) as HTMLButtonElement)
    })
    for (let step = 0; step < autofillClicks; step += 1) {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-autofill"]') as HTMLButtonElement)
      })
    }
  }

  it('does not offer 연습 패치 남기기 in a workspace without the course groups, and says which groups are missing', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot: PatchbaySnapshot = { ...makeFixtureSnapshot(), groups: [], patches: [] }
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: true,
        initialSnapshot: snapshot,
        transport: makeWalkthroughTransport(saved, snapshot),
      }),
    )
    await finishWalkthrough(container, 'pb-walkthrough-track-basic-handoff', 4)

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.getAttribute('data-done')).toBe('true')
    const keep = container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement
    expect(keep.disabled).toBe(true)
    expect(container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')?.textContent).toBe(
      walkthroughKeepBlockedCopy(['builders', 'reviewers'], false),
    )

    // The practice goes on: nothing is saved, and the course can still be left.
    await act(async () => {
      fireEvent.click(keep)
    })
    expect(coach()).not.toBeNull()
    expect(saved).toHaveLength(0)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    expect(coach()).toBeNull()
  })

  it('names only the missing group when the workspace has some of the course groups', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    // The workspace has `builders`; the course wires `builders` and `reviewers`.
    const snapshot = withGroups(makeFixtureSnapshot(), ['builders'])
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: true,
        canWrite: true,
        initialSnapshot: snapshot,
        transport: makeWalkthroughTransport(saved, snapshot),
      }),
    )
    await finishWalkthrough(container, 'pb-walkthrough-track-basic-handoff', 4)

    expect((container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement).disabled).toBe(true)
    const why = container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')?.textContent ?? ''
    expect(why).toBe(walkthroughKeepBlockedCopy(['reviewers'], true))
    expect(why).not.toContain('builders')
    expect(saved).toHaveLength(0)
  })

  it('does not offer the AI cover request while the practice sandbox is open, and offers it again after', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot: PatchbaySnapshot = { ...makeFixtureSnapshot(), aiCoverAvailable: true }
    const generateLaneCover = vi.fn(async () =>
      ok({ kind: 'generated' as const, coverUrl: `/api/v1/attachments/att_${'a'.repeat(64)}`, runtimeId: 'gemini-image' }),
    )
    const transport: PatchbayTransport = { ...makeWalkthroughTransport(saved, snapshot), generateLaneCover }
    const { container } = render(
      h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport }),
    )
    const toggleCoverPicker = async () => {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
    }
    const aiButton = () => container.querySelector('[data-testid="lane-head-ai-generate"]')

    // Outside the sandbox the request is offered.
    await toggleCoverPicker()
    expect(aiButton()).not.toBeNull()
    await toggleCoverPicker()

    // Inside it, the picker says why there is none and the transport is not called.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })
    await toggleCoverPicker()
    expect(aiButton()).toBeNull()
    expect(container.querySelector('[data-testid="lane-head-ai-note"]')?.textContent).toBe(WALKTHROUGH_AI_COVER_NOTE)
    expect(generateLaneCover).not.toHaveBeenCalled()
    await toggleCoverPicker()

    // Leaving the practice gives the request back.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    await toggleCoverPicker()
    expect(aiButton()).not.toBeNull()
  })

  // The server reads the same files in test_patchbay_example_patches.ml.
  it('lets a reader draw every cable of docs/examples/patches', () => {
    const dir = resolve(dirname(fileURLToPath(import.meta.url)), '../../../../docs/examples/patches')
    const files = readdirSync(dir).filter((name) => name.endsWith('.toml'))
    expect(files).not.toEqual([])
    for (const file of files) {
      const { patch, cables } = parseToml(readFileSync(resolve(dir, file), 'utf8')) as {
        patch: { operator_authority: boolean }
        cables: Array<{ from: string; to: string }>
      }
      for (const { from, to } of cables) {
        expect(canConnectJacks(from, to, [], [], { isAdmin: patch.operator_authority }), `${file}: ${from}`)
          .toEqual({ ok: true })
      }
    }
  })
})
