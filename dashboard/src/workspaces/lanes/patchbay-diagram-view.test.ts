// @vitest-environment happy-dom
import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { describe, expect, it, vi } from 'vitest'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { FlowSection } from './lanes-flows-view'
import { patchDiagram } from './patchbay-diagram'
import { diagramInk, FLOW_STATE_INK, PatchDiagram, RackDiagram } from './patchbay-diagram-view'
import type { CableFlowState, PatchbayCable, PatchbayGroup, PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'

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
  checks: [],
  checkRuns: null,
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
  walks: [],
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
    shutGuestPaths: [],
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

  it('downloads the exact diagram being drawn, keeping the return path and individual ports available', async () => {
    const multiple = {
      ...HANDOFF,
      cables: [...HANDOFF.cables, cable('more', 'keeper:k-0.out.task_claimed', 'group:crew.in.dispatch_one')],
      layout: {
        ...HANDOFF.layout!,
        cables: [...HANDOFF.layout!.cables, { ...HANDOFF.layout!.cables[0]!, cableId: 'more' }],
      },
    }
    const diagram = patchDiagram(multiple, multiple.layout, GROUP_NAMES)
    if (diagram.kind !== 'text' || !diagram.overview) throw new Error('Expected a bundle for the parallel cables')
    const props = { patch: multiple, layout: multiple.layout, groupNameById: GROUP_NAMES }
    const view = render(h(PatchDiagram, props))
    function exported() {
      const anchor = view.container.querySelector<HTMLAnchorElement>('a[download]')!
      return { filename: anchor.download, source: decodeURIComponent(anchor.href.slice(anchor.href.indexOf(',') + 1)) }
    }
    expect(await drawnSource(view.container)).toBe(diagram.overview.text)
    expect(exported()).toEqual({ filename: 'masc-patch-handoff-overview.mmd', source: diagram.overview.text })
    fireEvent.click(view.getByRole('button', { name: /개별 케이블/ }))
    expect(await drawnSource(view.container)).toBe(diagram.text)
    expect(exported()).toEqual({ filename: 'masc-patch-handoff.mmd', source: diagram.text })
    view.rerender(h(PatchDiagram, { ...props, patch: HANDOFF, layout: HANDOFF.layout }))
    expect(view.container.querySelector('[aria-pressed]')).toBeNull()
    expect(exported().source).toBe(expectedText(HANDOFF))
    view.rerender(h(PatchDiagram, { ...props, layout: undefined }))
    expect(view.container.querySelector('a[download]')).toBeNull()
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

  it('gives each known state its own colour, defined by the rack in both themes, and none to an unread record', () => {
    const inks = Object.values(FLOW_STATE_INK)
    expect(FLOW_STATE_INK.unknown).toBeNull()
    const named = inks.filter((ink): ink is string => ink !== null)
    expect(named).toHaveLength(inks.length - 1)
    expect(new Set(named).size).toBe(named.length)
    // A name the page does not define would leave its line uncoloured without a word.
    const css = readFileSync(resolve(dirname(fileURLToPath(import.meta.url)), 'patchbay-theme.css'), 'utf8')
    const block = (selector: string) => {
      const start = css.indexOf(`${selector} {`)
      expect(start).toBeGreaterThanOrEqual(0)
      return css.slice(start, css.indexOf('\n}', start))
    }
    for (const theme of [block('.pb-root'), block('[data-theme="light"] .pb-root')]) {
      expect(named.filter((ink) => !theme.includes(`${ink}:`))).toEqual([])
    }
  })

  it('colours the line the layout draws for a cable, whatever order the patch lists its cables in', () => {
    // The layout draws `back` first, so it is c0 although the patch lists `ab` first.
    const layout = { cables: [...HANDOFF.layout!.cables].reverse() }
    const ink = diagramInk(layout, new Map<string, CableFlowState>([['ab', 'live'], ['back', 'unknown'], ['gone', 'warm']]))
    expect(ink.edgeColors).toEqual(new Map([['c1', '--pb-orange']]))
    expect(ink.cables).toEqual(new Map([['unknown', ['back']], ['live', ['ab']]]))
  })

  it('colours an overview by its routed bundles without hiding mixed or missing states', () => {
    const layout = { cables: ['ask', 'return', 'edit', 'more'].map((cableId) => ({ ...HANDOFF.layout!.cables[0]!, cableId })) }
    const states = new Map<string, CableFlowState>([['ask', 'live'], ['return', 'blocked'], ['edit', 'warm']])
    const overview = { cableIds: [['ask', 'edit'], ['return'], ['more']] }
    const mixed = diagramInk(layout, states, overview)
    expect(mixed.edgeColors).toEqual(new Map([['c1', '--pb-closed']]))
    expect(mixed.mixed).toBe(1)
    expect(mixed.cables).toEqual(diagramInk(layout, states).cables)
    states.delete('edit')
    expect(diagramInk(layout, states, overview).edgeColors.has('c0')).toBe(false)
    states.set('edit', 'live')
    const live = diagramInk(layout, states, overview)
    expect(live.edgeColors).toEqual(new Map([['c0', '--pb-orange'], ['c1', '--pb-closed']]))
    expect(live.mixed).toBe(0)
  })

  it('paints the rack picture with the cables\' states, and a change of state repaints it without Pele', async () => {
    // The page defines the rack's colours on the rack; here they sit on the canvas itself, which the test DOM
    // reads without inheritance.
    const style = document.createElement('style')
    style.textContent = '.pc-panel { --pb-orange: #ff5a26; --pb-blue: #4a8eff; }'
    document.head.appendChild(style)
    const props = { patch: HANDOFF, edited: false, viewDraft: vi.fn(), groupNameById: GROUP_NAMES }
    const view = render(h(RackDiagram, { ...props, states: new Map<string, CableFlowState>([['ab', 'live'], ['back', 'unknown']]) }))
    await drawnSource(view.container)
    const svgOf = () => decodeURIComponent(view.container.querySelector<HTMLImageElement>('.pc-img')!.src.replace(/^data:image\/svg\+xml;charset=utf-8,/u, ''))
    const edgeStyle = (svg: string, id: string) =>
      new DOMParser().parseFromString(svg, 'image/svg+xml').querySelector(`g.pele-edge[data-id="${id}"]`)!.getAttribute('style')
    expect(edgeStyle(svgOf(), 'c0')).toBe('--_l:#ff5a26;stroke:#ff5a26')
    expect(edgeStyle(svgOf(), 'c1')).toBeNull()
    const legend = view.getByTestId('pb-diagram-legend')
    expect([...legend.querySelectorAll('li')].map((li) => [li.dataset.state, li.textContent?.replace(/\s+/gu, ' ').trim()])).toEqual([
      ['live', '최근 활동 1줄: ab'],
      ['unknown', '통과 기록 모름 1줄: back'],
    ])

    // A state changes while the reader drags the picture: the repaint must not let go of the drag.
    const stage = view.container.querySelector<HTMLDivElement>('.pc-stage')!
    Object.defineProperties(stage, { clientWidth: { value: 200 }, clientHeight: { value: 200 } })
    const img = view.container.querySelector<HTMLImageElement>('.pc-img')!
    Object.defineProperties(img, { offsetWidth: { value: 600 }, offsetHeight: { value: 600 } })
    fireEvent.pointerDown(stage, { button: 0, clientX: 100, clientY: 100, pointerId: 1 })
    view.rerender(h(RackDiagram, { ...props, states: new Map<string, CableFlowState>([['ab', 'warm'], ['back', 'unknown']]) }))
    // Pele draws out of turn; the repaint is in the same render, so the picture never goes away.
    expect(view.container.querySelector('.pc-img')).not.toBeNull()
    expect(edgeStyle(svgOf(), 'c0')).toBe('--_l:#4a8eff;stroke:#4a8eff')
    fireEvent.pointerMove(stage, { clientX: 70, clientY: 80, pointerId: 1 })
    expect(view.container.querySelector<HTMLElement>('.pc-transform')!.style.transform).toContain('translate3d(-30px, -20px, 0)')
    style.remove()
  })

  it('draws a preview or a list row without states and without a legend', async () => {
    const view = render(h(PatchDiagram, { patch: HANDOFF, layout: HANDOFF.layout, groupNameById: GROUP_NAMES }))
    await drawnSource(view.container)
    expect(view.queryByTestId('pb-diagram-legend')).toBeNull()
  })
})
