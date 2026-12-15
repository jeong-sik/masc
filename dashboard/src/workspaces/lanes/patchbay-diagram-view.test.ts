// @vitest-environment happy-dom
import { describe, expect, it, vi } from 'vitest'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { FlowSection } from './lanes-flows-view'
import { patchDiagram } from './patchbay-diagram'
import { PatchDiagram, RackDiagram } from './patchbay-diagram-view'
import type { PatchbayCable, PatchbayGroup, PatchbayPatch, PatchbaySnapshot } from './patchbay-model'

const cable = (id: string, fromJack: string, toJack: string, more: Partial<PatchbayCable> = {}): PatchbayCable => ({
  id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, ...more,
})

const CREW: PatchbayGroup = {
  id: 'crew',
  name: '크루',
  description: '',
  instructions: '',
  goals: [],
  members: [{ name: 'k-2', status: 'IDLE' }],
  requiredIdentities: [],
  outJacks: [],
}

/** A Keeper hands work to the crew, and the crew's rejections go back to the Keeper. */
const HANDOFF: PatchbayPatch = {
  id: 'handoff',
  name: '넘겨주기',
  description: '',
  enabled: true,
  operatorAuthority: false,
  archetype: null,
  toml: '',
  utilities: [],
  cables: [
    cable('ab', 'keeper:k-0.out.task_submitted', 'group:crew.in.dispatch_one'),
    cable('back', 'group:crew.out.verdict_rejected', 'keeper:k-0.in.inbox', { whenFilter: 'verdict:rejected' }),
  ],
  layout: {
    bays: [
      { index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address: 'keeper:k-0', kind: 'KEEPER', slotIndex: 0 }] },
      { index: 1, bayId: 'auto-1', title: '2단', pinned: false, modules: [{ address: 'group:crew', kind: 'GROUP', slotIndex: 0 }] },
    ],
    cables: [
      { cableId: 'ab', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
      { cableId: 'back', geometry: 'FEEDBACK', fromBay: 1, fromSlot: 0, toBay: 0, toSlot: 0 },
    ],
  },
}

function snapshotOf(patches: readonly PatchbayPatch[]): PatchbaySnapshot {
  return {
    groups: [CREW],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches,
    refusedPatches: [],
    templates: [],
    refusedTemplates: [],
    availableTools: [],
    availableAddons: [],
    outJacks: [],
    goalThroughput: { linkedGoalIds: [] },
    passageReadError: null,
    passageUnreadQueues: [],
    passageOldestAt: null,
    passageUnreadableLines: 0,
  }
}

const GROUP_NAMES = new Map([[CREW.id, CREW.name]])

/** The Mermaid text a canvas under `root` drew, once Pele has drawn it. */
async function drawnSource(root: HTMLElement): Promise<string> {
  await waitFor(() => expect(root.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
  return root.querySelector('.pc-src')!.textContent ?? ''
}

function expectedText(patch: PatchbayPatch): string {
  const diagram = patchDiagram(patch, patch.layout!, GROUP_NAMES)
  if (diagram.kind !== 'text') throw new Error(`fixture does not draw: ${diagram.cableId}`)
  return diagram.text
}

describe('the patch flowchart on screen', () => {
  it('draws nothing in a flow row until its fold opens, then the same picture the rack draws', async () => {
    const flows = render(h(FlowSection, {
      read: { kind: 'value', snapshot: snapshotOf([HANDOFF]), refreshError: null },
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      offOpen: false,
      onOffOpenChange: () => undefined,
      onOpenPatch: () => undefined,
      onOpenKeeper: () => undefined,
      onOpenPatchbay: () => undefined,
    }))
    const fold = flows.getByTestId('lanes-flow-diagram-handoff') as HTMLDetailsElement
    expect(fold.querySelector('[data-testid="pele-canvas"]')).toBeNull()
    // Each row's fold is told apart by the patch it draws.
    expect(fold.querySelector('summary')?.textContent).toContain(HANDOFF.name)
    fold.open = true
    fireEvent(fold, new Event('toggle'))
    const fromRow = await drawnSource(fold)
    expect(fromRow).toBe(expectedText(HANDOFF))
    // The picture's own ids name the cables in order, so state colours can find them.
    const svg = decodeURIComponent(fold.querySelector<HTMLImageElement>('[data-testid="pele-canvas"] img')!.src)
    expect(svg).toContain('data-id="c0"')
    expect(svg).toContain('data-id="c1"')

    const rack = render(h(RackDiagram, { patch: HANDOFF, edited: false, viewDraft: undefined, groupNameById: GROUP_NAMES }))
    expect(await drawnSource(rack.container)).toBe(fromRow)
  })

  it('draws an edited patch from the layout the server made of the edit', async () => {
    const edited: PatchbayPatch = { ...HANDOFF, cables: [HANDOFF.cables[0]!] }
    const answered: PatchbayPatch = { ...edited, layout: { ...HANDOFF.layout!, cables: [HANDOFF.layout!.cables[0]!] } }
    const viewDraft = vi.fn(async () => ok({ kind: 'viewed' as const, patch: answered }))
    const rack = render(h(RackDiagram, { patch: edited, edited: true, viewDraft, groupNameById: GROUP_NAMES }))
    expect(await drawnSource(rack.container)).toBe(expectedText(answered))
    expect(viewDraft).toHaveBeenCalledTimes(1)
  })

  it('says why it draws nothing instead of drawing half a picture', async () => {
    const refused = render(h(RackDiagram, {
      patch: HANDOFF,
      edited: true,
      viewDraft: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'bad jack' })),
      groupNameById: GROUP_NAMES,
    }))
    await waitFor(() => expect(refused.getByTestId('pb-diagram-refused').textContent).toContain('bad jack'))

    const unreadable = render(h(RackDiagram, { patch: HANDOFF, edited: true, viewDraft: undefined, groupNameById: GROUP_NAMES }))
    expect(unreadable.getByTestId('pb-diagram-unreadable')).not.toBeNull()

    const noLayout = render(h(PatchDiagram, { patch: HANDOFF, layout: undefined, groupNameById: GROUP_NAMES }))
    expect(noLayout.getByTestId('pb-diagram-no-layout')).not.toBeNull()

    // A layout of an older document than the cables.
    const stale = render(h(PatchDiagram, {
      patch: { ...HANDOFF, cables: [...HANDOFF.cables, cable('new', 'keeper:k-0.out.task_done', 'group:crew.in.broadcast')] },
      layout: HANDOFF.layout,
      groupNameById: GROUP_NAMES,
    }))
    expect(stale.getByTestId('pb-diagram-mismatch').textContent).toContain('new')
    expect(stale.container.querySelector('[data-testid="pele-canvas"]')).toBeNull()
  })
})
