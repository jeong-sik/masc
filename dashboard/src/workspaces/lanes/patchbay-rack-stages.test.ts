import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { ok } from '../../lib/result'
import { shellToasts } from '../../shell/shell-state'
import { wakeModeText, type PatchbayPatch, type PatchbaySnapshot, type PatchbayTemplate } from '../../patchbay/patchbay-model'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { KEEPER_CARD_TEXT } from './patchbay-keeper-card'
import {
  blankRackSnapshot,
  container,
  IN_JACK,
  makeMockTransport,
  mountRack,
  OUT_JACK,
  setUpRack,
  startEditing,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('the stages and pictures of a patch', () => {
  setUpRack()

  it('shows the patch on its stages in the 신호 단 view, lays an edit out again, and returns to the shelf', async () => {
    const base = blankRackSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    const asked: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      viewDraft: vi.fn(async (id: string, toml: string) => {
        asked.push({ id, toml })
        return ok({
          kind: 'viewed' as const,
          patch: { ...snapshot.patches[0]!, cables: [], layout: { bays: [], cables: [] } },
        })
      }),
    }
    await mountRack(snapshot, { transport })
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)

    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-stage')).toBeNull()
    expect(onRack('pb-view-shelf')?.getAttribute('aria-pressed')).toBe('true')

    await act(async () => {
      fireEvent.click(onRack('pb-view-stage')!)
    })
    expect(onRack('pb-view-stage')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack('patchbay-chassis')).toBeNull()
    expect(onRack('pb-stage-card-domain:tasks')).not.toBeNull()
    expect(onRack('pb-stage-card-group:builders')).not.toBeNull()
    // The stored patch came with its layout: the server is not asked again.
    expect(asked).toEqual([])

    // A cable picked on the stages opens the same settings as on the shelf.
    const rack = within(container)
    const wire = rack.getByTestId('pb-stage-wire-c1')
    const openSettings = () => rack.getByRole('button', { name: '선택한 연결 보기' })
    await act(async () => { fireEvent.click(wire) })
    await act(async () => {
      const opener = openSettings()
      opener.focus()
      fireEvent.keyDown(opener, { key: 'Escape' })
    })
    expect(rack.queryByRole('complementary', { name: '선택한 연결' })).toBeNull()
    await waitFor(() => expect(document.activeElement).toBe(wire))

    await act(async () => { fireEvent.keyDown(wire, { key: 'Enter' }) })
    await act(async () => {
      fireEvent.click(openSettings())
    })
    const inspector = rack.getByRole('complementary', { name: '선택한 연결' })
    expect(document.activeElement).toBe(inspector)
    await act(async () => { fireEvent.keyDown(inspector, { key: 'Escape' }) })
    expect(rack.queryByRole('complementary', { name: '선택한 연결' })).toBeNull()
    await waitFor(() => expect(document.activeElement).toBe(wire))

    // Taking out the wire sends the edited document to be laid out.
    await act(async () => { fireEvent.keyDown(wire, { key: 'Enter' }) })
    await act(async () => {
      fireEvent.click(onRack('pb-cable-unplug')!)
    })
    const undo = rack.getByRole('button', { name: '해제 취소' })
    expect(document.activeElement).toBe(undo)
    await waitFor(() => {
      expect(asked).toHaveLength(1)
    })
    expect(asked[0]!.id).toBe('blank-rack')
    expect(asked[0]!.toml).not.toContain(OUT_JACK)
    await waitFor(() => {
      expect(onRack('pb-stage-empty')).not.toBeNull()
    })
    expect(onRack('pb-stage-card-domain:tasks')).toBeNull()

    // Undo brings the saved stage and its wire back without saving or
    // requesting another layout. Escape returns to the restored wire.
    await act(async () => { fireEvent.click(undo) })
    const restored = rack.getByTestId('pb-stage-wire-c1')
    const settings = rack.getByRole('complementary', { name: '선택한 연결' })
    expect(document.activeElement).toBe(settings)
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(asked).toHaveLength(1)
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.keyDown(settings, { key: 'Escape' }) })
    await waitFor(() => expect(document.activeElement).toBe(restored))

    await act(async () => {
      fireEvent.click(onRack('pb-view-shelf')!)
    })
    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-stage')).toBeNull()
  })

  it('draws the patch as a flowchart in the 그림 view, and leaves the shelf for it', async () => {
    const base = blankRackSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    await mountRack(snapshot)
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)

    await act(async () => {
      fireEvent.click(onRack('pb-view-diagram')!)
    })
    expect(onRack('pb-view-diagram')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack('patchbay-chassis')).toBeNull()
    expect(onRack('pb-stage')).toBeNull()
    await waitFor(() => expect(container.querySelector('[data-testid="pb-diagram"] [data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    const source = container.querySelector('[data-testid="pb-diagram"] .pc-src')?.textContent ?? ''
    expect(source.split('\n').filter((line) => line.includes('@--'))).toHaveLength(1)

    await act(async () => {
      fireEvent.click(onRack('pb-view-shelf')!)
    })
    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-diagram')).toBeNull()
  })

  it('folds the template picture in the preset sheet and draws it from the server layout only when opened', async () => {
    const starter = shippedPresetTemplates.find((t) => t.templateId === 'preset-starter-handoff')!
    expect(starter.patch.cables.map((c) => c.id)).toEqual(['submit-to-review', 'reject-to-builder'])
    const laidOut: PatchbayTemplate = {
      ...starter,
      patch: {
        ...starter.patch,
        layout: {
          bays: [
            { index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
            { index: 1, bayId: 'auto-1', title: '2단', pinned: false, modules: [{ address: 'group:reviewers', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [
            { cableId: 'submit-to-review', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
            { cableId: 'reject-to-builder', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 },
          ],
        },
      },
    }
    // A workspace without the template's groups: applying the preset would make them.
    await mountRack({
      ...blankRackSnapshot(),
      groups: [],
      templates: shippedPresetTemplates.map((t) => (t.templateId === starter.templateId ? laidOut : t)),
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    const fold = container.querySelector<HTMLDetailsElement>('[data-testid="pb-preset-sheet"] [data-testid="pb-preset-diagram"]')!
    expect(fold).not.toBeNull()
    expect(fold.querySelector('[data-testid="pele-canvas"]')).toBeNull()
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    await waitFor(() => expect(fold.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    // The groups are not in the workspace yet, so their names come from the template.
    const source = fold.querySelector('.pc-src')?.textContent ?? ''
    for (const group of starter.groups) expect(source).toContain(group.name)
    expect(starter.groups.map((g) => g.name)).toEqual(['구현 그룹', '리뷰 그룹'])
  })

  it('draws in the preset sheet the edited preview that 적용 would save, laid out by the server', async () => {
    const starter = shippedPresetTemplates.find((t) => t.templateId === 'preset-starter-handoff')!
    const bays = [
      { index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
      { index: 1, bayId: 'auto-1', title: '2단', pinned: false, modules: [{ address: 'group:reviewers', kind: 'GROUP' as const, slotIndex: 0 }] },
    ]
    const forward = { cableId: 'submit-to-review', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }
    const laidOut: PatchbayTemplate = {
      ...starter,
      patch: {
        ...starter.patch,
        layout: {
          bays,
          cables: [forward, { cableId: 'reject-to-builder', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 }],
        },
      },
    }
    const asked: string[] = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      viewDraft: vi.fn(async (_id: string, toml: string) => {
        asked.push(toml)
        const kept = laidOut.patch.cables.filter((c) => c.id === 'submit-to-review')
        return ok({ kind: 'viewed' as const, patch: { ...laidOut.patch, cables: kept, layout: { bays, cables: [forward] } } })
      }),
    }
    await mountRack({
      ...blankRackSnapshot(),
      groups: [],
      templates: shippedPresetTemplates.map((t) => (t.templateId === starter.templateId ? laidOut : t)),
    }, { transport })
    const click = async (selector: string) => {
      const el = container.querySelector(selector)
      expect(el).not.toBeNull()
      await act(async () => { fireEvent.click(el!) })
    }
    await click('[data-testid="pb-preset-menu-btn"]')
    await click('[data-testid="pb-preset-preset-starter-handoff"]')
    // The preview is edited before it is applied: the rejection cable comes out.
    await click('[data-testid="patchbay-cable-reject-to-builder"] .pb-cable-hit')
    await click('[data-testid="pb-cable-unplug"]')
    await click('[data-testid="pb-preset-apply"]')
    const fold = container.querySelector<HTMLDetailsElement>('[data-testid="pb-preset-diagram"]')!
    expect(asked).toEqual([])
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    await waitFor(() => expect(fold.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    expect(asked).toHaveLength(1)
    expect(asked[0]).not.toContain('reject-to-builder')
    const source = fold.querySelector('.pc-src')?.textContent ?? ''
    expect(source.split('\n').filter((line) => line.includes('@--'))).toHaveLength(1)
  })

  it('takes the patch after a cable drawn on the stages as the edited patch, without laying it out twice', async () => {
    const base = blankRackSnapshot()
    const stages = (cabled: boolean) => ({
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
      ],
      cables: cabled ? [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }] : [],
    })
    const stored: PatchbayPatch = { ...base.patches[0]!, mounted: ['domain:tasks', 'group:builders'], layout: stages(false) }
    const afterDrop: PatchbayPatch = {
      ...stored,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: stages(true),
    }
    const laidOutAgain: Array<{ id: string }> = []
    const drops: Array<{ subject: unknown; target: unknown }> = []
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(savedCalls),
      viewDraft: vi.fn(async (id: string) => {
        laidOutAgain.push({ id })
        return ok({ kind: 'viewed' as const, patch: afterDrop })
      }),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [{ takes: false as const, code: 'OUTPUT_ONLY_TARGET' as const, detail: '내보내기만 합니다' }, { takes: true as const }] })),
      dock: vi.fn(async (_draft, subject, target) => {
        drops.push({ subject, target })
        return ok({ kind: 'docked' as const, patch: afterDrop, focusModule: 'group:builders' })
      }),
    }
    await mountRack({ ...base, patches: [stored] }, { transport })
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    expect(onRack('pb-stage-wire-c1')).toBeNull()
    const connect = async () => {
      await press('pb-stage-link-domain:tasks')
      await waitFor(() => expect(onRack('pb-stage-drop-group:builders')).not.toBeNull())
      await press('pb-stage-drop-group:builders')
      await waitFor(() => expect(onRack('pb-stage-wire-c1')).not.toBeNull())
    }
    await connect()
    expect(drops).toEqual([
      { subject: { kind: 'cable_from_card', address: 'domain:tasks' }, target: { kind: 'in_card', address: 'group:builders' } },
    ])
    // The server sent the layout with the patch after the drop: it is not asked for again.
    expect(laidOutAgain).toEqual([])
    // The drop is an unsaved edit of the patch on the rack.
    expect((onRack('patchbay-save-btn') as HTMLButtonElement).disabled).toBe(false)
    await press('pb-stage-wire-c1')
    await press('pb-cable-unplug')
    expect(onRack('pb-draft-bar')).toBeNull()
    expect(onRack('patchbay-save-btn')).toHaveProperty('disabled', true)
    expect(onRack('pb-stage-wire-c1')).toBeNull()
    expect(onRack('pb-stage-failed')).toBeNull()
    expect(onRack('pb-stage-card-domain:tasks')).not.toBeNull()
    expect(onRack('pb-stage-card-group:builders')).not.toBeNull()
    expect(savedCalls).toHaveLength(0)
    await connect()
    expect(laidOutAgain).toEqual([])
    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
  })

  it('puts a Keeper the rack knows in a template\'s seat from the stages, as an unsaved edit', async () => {
    const base = blankRackSnapshot()
    const stages = (keeper: string) => ({
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: `keeper:${keeper}`, kind: 'KEEPER' as const, slotIndex: 0 }] },
      ],
      cables: [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
    })
    const seated = (keeper: string): PatchbayPatch => ({
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: `keeper:${keeper}.in.inbox`, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: stages(keeper),
    })
    const reseats: Array<{ id: string; seat: string; occupant: string }> = []
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(savedCalls),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async (draft, seat, occupant) => {
        reseats.push({ id: draft.id, seat, occupant })
        return ok({ kind: 'viewed' as const, patch: seated('alice') })
      }),
    }
    await mountRack({ ...base, patches: [seated('coordinator')], configuredKeeperNames: ['alice', 'b-1'] }, { transport })
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    // No Keeper is called coordinator: the card is a seat to fill.
    expect(onRack('pb-stage-seat-keeper:coordinator')?.textContent?.trim()).toBe('빈 자리')
    await press('pb-stage-reseat-btn-keeper:coordinator')
    const options = [...onRack('pb-stage-reseat-select-keeper:coordinator')!.querySelectorAll('option')].map((o) => o.value)
    // The Keepers the server has a profile for, and the groups.
    expect(options).toEqual(['', 'keeper:alice', 'keeper:b-1', 'group:builders', 'group:reviewers'])
    // A group is listed under the name its card carries.
    const labels = [...onRack('pb-stage-reseat-select-keeper:coordinator')!.querySelectorAll('optgroup[label="그룹"] option')].map((o) => o.textContent)
    expect(labels).toEqual(base.groups.map((g) => g.name))

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.change(onRack('pb-stage-reseat-select-keeper:coordinator')!, { target: { value: 'keeper:alice' } })
    })
    await press('pb-stage-reseat-submit-keeper:coordinator')
    await waitFor(() => {
      expect(onRack('pb-stage-card-keeper:alice')).not.toBeNull()
    })
    expect(reseats).toEqual([{ id: 'blank-rack', seat: 'keeper:coordinator', occupant: 'keeper:alice' }])
    expect(onRack('pb-stage-card-keeper:coordinator')).toBeNull()
    expect(onRack('pb-stage-seat-keeper:alice')).toBeNull()
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message)).toEqual([
      '자리를 바꿨습니다: coordinator → alice. 저장 버튼으로 반영할 수 있습니다.',
    ])

    // The change is an unsaved edit of the patch on the rack.
    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('to = "keeper:alice.in.inbox"')
  })

  it('calls no card an empty seat while the snapshot does not say which Keepers there are', async () => {
    const base = blankRackSnapshot()
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: 'keeper:coordinator.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: {
        bays: [
          { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
          { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:coordinator', kind: 'KEEPER', slotIndex: 0 }] },
        ],
        cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
      },
    }
    const { configuredKeeperNames: _unsaid, ...silent } = base
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'not asked here' })),
    }
    await mountRack({ ...silent, patches: [patch] }, { transport })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-view-stage"]')!)
    })
    expect(container.querySelector('[data-testid="pb-stage-card-keeper:coordinator"]')).not.toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-seat-"]')).toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-reseat-btn-"]')).toBeNull()
  })

  it('tells two groups of one name apart by their ids when a seat is filled', async () => {
    const base = blankRackSnapshot()
    const twin = { ...base.groups[0]!, id: 'builders-2', members: [] }
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: 'keeper:coordinator.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: {
        bays: [
          { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
          { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:coordinator', kind: 'KEEPER', slotIndex: 0 }] },
        ],
        cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
      },
    }
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'not asked here' })),
    }
    await mountRack({ ...base, groups: [base.groups[0]!, twin], patches: [patch], configuredKeeperNames: [] }, { transport })
    await startEditing(container)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-view-stage"]')!)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-stage-reseat-btn-keeper:coordinator"]')!)
    })
    const name = base.groups[0]!.name
    expect([...container.querySelectorAll('[data-testid="pb-stage-reseat-select-keeper:coordinator"] optgroup option')].map((o) => o.textContent)).toEqual([
      `${name} (${base.groups[0]!.id})`,
      `${name} (builders-2)`,
    ])
  })

  it('keeps one Keeper\'s status card open across the shelf and the stages', async () => {
    const base = makeFixtureSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        id: 'crew',
        cables: [
          { id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null },
          { id: 'c2', fromJack: OUT_JACK, toJack: 'keeper:b-2.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null },
        ],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            {
              index: 1,
              bayId: 'stage-2',
              title: '2단',
              pinned: false,
              modules: [
                { address: 'group:builders', kind: 'GROUP', slotIndex: 0 },
                { address: 'keeper:b-2', kind: 'KEEPER', slotIndex: 1 },
              ],
            },
          ],
          cables: [
            { cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
            { cableId: 'c2', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 1 },
          ],
        },
      }],
    }
    await mountRack(snapshot)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    expect(onRack('pb-stage-member-builders:b-1')).not.toBeNull()
    // A member with a card of its own on the stages is known by that card's address.
    expect(onRack('pb-stage-keeper-keeper:b-2')?.getAttribute('aria-expanded')).toBe('false')
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    expect(onRack('pb-stage-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('true')
    // The cables it lists are the ones the shelf's card lists: those that end at the group.
    expect(onRack('pb-keeper-card-b-1')?.textContent).toContain('구성원 1명')

    // The shelf shows the same card open, and closing it there closes it on the stages.
    await press('pb-view-shelf')
    expect(onRack('pb-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('true')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    await press('pb-member-builders:b-1')
    await press('pb-view-stage')
    expect(onRack('pb-keeper-card-b-1')).toBeNull()

    // Pressing the member again on the stages closes its card.
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).toBeNull()

    // The same Keeper has a group button and a title, but just one panel.
    for (const id of ['pb-stage-member-builders:b-2', 'pb-stage-keeper-keeper:b-2']) {
      const opener = onRack(id) as HTMLButtonElement
      await act(async () => { opener.focus() })
      expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
      expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
      await press(id)
      const panel = onRack('pb-keeper-card-b-2') as HTMLElement
      expect(document.getElementById(opener.getAttribute('aria-controls')!)).toBe(panel)
      const close = within(panel).getByRole('button', { name: 'b-2 상태 닫기' })
      expect(fireEvent.keyDown(close, { key: 'Enter', repeat: true })).toBe(false)
      await act(async () => {
        close.focus()
        fireEvent.keyDown(close, { key: 'Escape' })
      })
      expect(onRack('pb-keeper-card-b-2')).toBeNull()
      expect(document.activeElement).toBe(opener)
    }
  })

  it('seats a Keeper in no group on the stages with its own card, which lists the cables that end at it', async () => {
    const base = makeFixtureSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        id: 'solo-crew',
        cables: [
          { id: 'to-solo', fromJack: OUT_JACK, toJack: 'keeper:solo.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
        ],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:solo', kind: 'KEEPER', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'to-solo', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    await mountRack(snapshot)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    await act(async () => {
      fireEvent.click(onRack('pb-view-stage')!)
    })
    const title = onRack('pb-stage-keeper-keeper:solo')
    expect(title?.getAttribute('aria-label')).toContain('solo')
    await act(async () => {
      fireEvent.click(title!)
    })
    const card = onRack('pb-keeper-card-solo')?.textContent ?? ''
    expect(card).toContain(KEEPER_CARD_TEXT.inboundKeeper)
    expect(card).toContain(wakeModeText('NOW'))
  })
})
