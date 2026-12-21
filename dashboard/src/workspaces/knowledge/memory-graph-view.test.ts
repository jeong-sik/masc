// @vitest-environment jsdom

import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import {
  buildKeeperCategoryGraphLayout,
  buildKeeperMergePipelineLayout,
  buildWorldRelationGraphLayout,
  type KeeperGraphEvent,
  type KeeperGraphFact,
  type WorldMemoryEdge,
} from './memory-graph-model'
import {
  MemoryGraphView,
} from './memory-graph-view'

vi.mock('pele/lazy', () => ({
  renderAsync: vi.fn(async (src: string) => ({
    svg: `<svg xmlns="http://www.w3.org/2000/svg" style="max-width:100%;height:auto;background:transparent" data-src-len="${src.length}"><text>ok</text></svg>`,
    type: 'flowchart',
  })),
}))

const FACTS: readonly KeeperGraphFact[] = [
  {
    memoryId: 'sha256:1111aaaa',
    claim: 'Use gh stack rebase with force-with-lease',
    category: 'validated_approach',
    origin: 'librarian',
    firstSeen: 1_794_600_000,
    lastSeen: 1_794_700_000,
    retrievedCount: 4,
    basis: { kind: 'observed' },
    revisedFrom: [],
    mergedFrom: ['sha256:0000raw1'],
  },
  {
    memoryId: 'sha256:2222bbbb',
    claim: 'Never use git merge into a stack branch',
    category: 'constraint',
    origin: 'authored',
    firstSeen: 1_794_650_000,
    lastSeen: 1_794_700_100,
    retrievedCount: 2,
    basis: {
      kind: 'derived',
      derivations: [{ ruleId: 'stack_rule', premiseIds: ['sha256:1111aaaa'] }],
    },
    revisedFrom: [],
    mergedFrom: [],
  },
]

const EVENTS: readonly KeeperGraphEvent[] = [
  {
    identity: 'ev-absorb',
    recordedAt: 1_794_680_000,
    revision: 45,
    kind: 'absorbed',
    before: [{ memoryId: 'sha256:0000raw1', claim: 'Raw rebase reminder' }],
    after: [{ memoryId: 'sha256:1111aaaa', claim: FACTS[0]!.claim }],
    reason: 'Merged duplicate rebase note',
  },
]

describe('MemoryGraphView', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it.each(['focused', 'selected', 'outside'])('keeps a usable tab when the merge view disappears (%s)', (mode) => {
    const primaryLayout = buildKeeperCategoryGraphLayout({ keeper: 'atlas', revision: 48, facts: FACTS })
    const mergeLayout = buildKeeperMergePipelineLayout({ keeper: 'atlas', events: EVENTS })
    const show = (visible: boolean) => render(html`
      <div>
        <input aria-label="Search" />
        <${MemoryGraphView} primaryLayout=${primaryLayout} mergeLayout=${visible ? mergeLayout : null} />
      </div>
    `, { container })
    const view = show(true)
    const merge = view.getByTestId('mg-tab-merge')
    const main = view.getByTestId('mg-tab-categories')
    const search = view.getByLabelText('Search')
    act(() => { merge.focus() })
    if (mode !== 'focused') act(() => { merge.click() })
    if (mode === 'outside') act(() => { search.focus() })
    show(false)
    expect(view.queryByTestId('mg-tab-merge')).toBeNull()
    expect(view.getByRole('tab', { selected: true })).toBe(main)
    expect(view.getAllByRole('tab').filter(tab => tab.tabIndex === 0)).toEqual([main])
    expect(view.getByRole('tabpanel').getAttribute('aria-labelledby')).toBe(main.id)
    expect(document.activeElement).toBe(mode === 'outside' ? search : main)
    show(true)
    expect(view.getByRole('tab', { selected: true })).toBe(main)
    expect(view.getByTestId('mg-tab-merge').tabIndex).toBe(-1)
  })

  it('cancels stale World warm-up and skips incompatible geometry in a narrow pane', async () => {
    let sequence = 0
    const pending = new Map<number, IdleRequestCallback>()
    vi.stubGlobal('innerWidth', 1200)
    vi.stubGlobal('requestIdleCallback', (callback: IdleRequestCallback) => {
      pending.set(++sequence, callback)
      return sequence
    })
    vi.stubGlobal('cancelIdleCallback', (id: number) => pending.delete(id))
    const layout = (claimId: string) => buildWorldRelationGraphLayout({
      claims: [{ claimId, claim: `Recorded ${claimId}`, stage: 'canonical', category: 'fact',
        scope: 'workspace', supportingKeepers: [], supportCount: 1, hasSourceBound: false, facets: [], revision: 1 }],
      edges: [], activeConflicts: [],
    })
    const chronologyPane = html`<p>Time record</p>`
    const mount = (claimId: string, prewarmWorldBundles: () => void) => render(html`
      <${MemoryGraphView} primaryLayout=${layout(claimId)} chronologyPane=${chronologyPane}
        prewarmWorldBundles=${prewarmWorldBundles} />`, { container })
    const runNextIdle = () => {
      const [id, run] = [...pending.entries()][0]!
      pending.delete(id)
      run({ didTimeout: false, timeRemaining: () => 50 })
    }
    const oldSnapshot = vi.fn()
    const newSnapshot = vi.fn()
    try {
      mount('old', oldSnapshot)
      const shell = container.querySelector('[data-testid="mg-shell"]')!
      Object.defineProperty(shell, 'clientWidth', { value: 500 })
      await vi.waitFor(() => expect(pending.size).toBe(1))
      const stale = [...pending.keys()][0]!
      mount('new', newSnapshot)
      expect(pending.has(stale)).toBe(false)
      await vi.waitFor(() => expect(pending.size).toBe(1))
      runNextIdle()
      expect(newSnapshot).toHaveBeenCalledOnce()
      expect(oldSnapshot).not.toHaveBeenCalled()
      runNextIdle()
      expect(pending.size).toBe(0)
      const graphTab = container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!
      act(() => graphTab.click())
      expect(container.querySelector('[data-testid="mg-svg-canvas"]')).not.toBeNull()
    } finally {
      render(null, { container })
      vi.unstubAllGlobals()
    }
  })

  it('keeps a manually positioned World map on a passive return and honors a new chronology focus', async () => {
    const layout = buildWorldRelationGraphLayout({
      claims: ['anchor', 'destination'].map((claimId) => ({
        claimId, claim: `Recorded ${claimId}`, stage: 'canonical', category: 'fact',
        scope: 'workspace', supportingKeepers: [], supportCount: 1, hasSourceBound: false,
        facets: [], revision: 1,
      })),
      edges: [{
        fromFactId: 'destination', toFactId: 'anchor', kind: 'refines',
        reason: 'Recorded refinement', createdSeq: 1, createdAt: null, actor: null,
      }],
      activeConflicts: [],
    })
    const chronologyPane = html`<p>Time record</p>`
    const mount = (focusRequest: { rawId: string; seq: number } | null, snapshot = layout) => render(html`
      <${MemoryGraphView} primaryLayout=${snapshot} defaultTab="categories"
        chronologyPane=${chronologyPane} focusRequest=${focusRequest} />`, { container })
    const tab = (name: string) => container.querySelector<HTMLButtonElement>(`[data-testid="mg-tab-${name}"]`)!
    const canvas = () => container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')!
    const camera = () => canvas().querySelector('g[transform]')?.getAttribute('transform')
    mount({ rawId: 'anchor', seq: 1 })
    await vi.waitFor(() => expect(container.querySelector('.mg-inspector-claim')?.textContent).toBe('Recorded anchor'))
    const centered = camera()
    canvas().dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }))
    await vi.waitFor(() => expect(camera()).not.toBe(centered))
    const manual = camera()

    tab('chronology').click()
    await vi.waitFor(() => expect(canvas()).toBeNull())
    const refreshed = { ...layout, nodes: layout.nodes.map((node) => ({ ...node })) }
    mount({ rawId: 'anchor', seq: 1 }, refreshed)
    tab('categories').click()
    await vi.waitFor(() => expect(camera()).toBe(manual))

    tab('chronology').click()
    await vi.waitFor(() => expect(canvas()).toBeNull())
    mount({ rawId: 'destination', seq: 2 }, refreshed)
    await vi.waitFor(() => expect(container.querySelector('.mg-inspector-claim')?.textContent).toBe('Recorded destination'))
    expect(camera()).not.toBe(manual)
  })

  it('returns focus from a removed World map to its active tab and preserves focus outside the map', async () => {
    const populated = buildWorldRelationGraphLayout({
      claims: [{
        claimId: 'anchor', claim: 'Recorded memory', stage: 'canonical', category: 'fact',
        scope: 'workspace', supportingKeepers: [], supportCount: 1, hasSourceBound: false,
        facets: [], revision: 1,
      }],
      edges: [],
      activeConflicts: [],
    })
    const empty = buildWorldRelationGraphLayout({ claims: [], edges: [], activeConflicts: [] })
    const mount = (layout: typeof populated) => render(html`
      <${MemoryGraphView} primaryLayout=${layout} defaultTab="categories"
        chronologyPane=${html`<p>Recorded time</p>`} />`, { container })
    const canvas = () => container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')
    const mapTab = () => container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!

    mount(populated)
    await vi.waitFor(() => expect(canvas()).not.toBeNull())
    const previousCanvas = canvas()!
    previousCanvas.focus()
    expect(document.activeElement).toBe(previousCanvas)

    mount(empty)
    expect(canvas()).toBeNull()
    expect(document.activeElement).toBe(mapTab())

    mount(populated)
    await vi.waitFor(() => expect(canvas()).not.toBeNull())
    const chronology = container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!
    chronology.focus()
    mount(empty)
    expect(document.activeElement).toBe(chronology)
  })

  it('keeps distant directed relationships and their recorded reasons reachable from a selected hub', async () => {
    const root = 'root'
    const prior = Array.from({ length: 10 }, (_, index) => `prior-${index}`)
    const next = Array.from({ length: 10 }, (_, index) => `next-${index}`)
    const claims = [root, ...prior, ...next, 'counterclaim'].map((claimId) => ({
      claimId, claim: `Claim ${claimId}`, stage: 'canonical', category: 'fact', scope: 'workspace',
      supportingKeepers: [], supportCount: 1, hasSourceBound: false, facets: [], revision: 1,
    }))
    const edge = (fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind']): WorldMemoryEdge => ({
      fromFactId, toFactId, kind, reason: `Recorded reason for ${fromFactId} and ${toFactId}`,
      createdSeq: null, createdAt: null, actor: null,
    })
    const edges = [
      ...prior.map((id) => edge(root, id, 'refines')),
      ...next.map((id) => edge(id, root, 'refines')),
      edge('counterclaim', root, 'contradicts'),
    ]
    const layout = buildWorldRelationGraphLayout({ claims, edges, activeConflicts: [] })
    const onChange = vi.fn()
    const mount = (claimId: string, snapshot = layout) => render(html`
      <${MemoryGraphView} primaryLayout=${snapshot} defaultTab="tree"
        worldSelection=${{ claimId, onChange, onReveal: vi.fn() }} />`, { container })
    const lane = (name: string) => container.querySelector(`[data-testid="mg-inspector"] section[aria-label="${name}"]`)!
    const relation = (scope: Element, id: string) => [...scope.querySelectorAll<HTMLButtonElement>('.mg-relation')]
      .find((button) => button.textContent?.includes(`Claim ${id}`))

    mount(root)
    const incoming = lane('선행 기억')
    const outgoing = lane('후속 기억')
    expect(incoming.querySelectorAll('.mg-relation')).toHaveLength(4)
    expect(outgoing.querySelectorAll('.mg-relation')).toHaveLength(4)
    expect(relation(incoming, 'prior-0')).toBeDefined()
    expect(relation(outgoing, 'next-0')).toBeDefined()
    expect(relation(lane('충돌'), 'counterclaim')).toBeDefined()
    expect(relation(outgoing, 'next-9')).toBeUndefined()

    const firstOutgoing = relation(outgoing, 'next-0')
    firstOutgoing?.focus()
    const refreshed = buildWorldRelationGraphLayout({
      claims, edges: [...edges.slice(0, 10), edges[11]!, edges[10]!, ...edges.slice(12)], activeConflicts: [],
    })
    mount(root, refreshed)
    expect(relation(outgoing, 'next-0')).toBe(firstOutgoing)
    expect(document.activeElement).toBe(firstOutgoing)

    const last = [...outgoing.querySelectorAll<HTMLButtonElement>('nav button')].find((button) => button.textContent === '마지막')!
    last.click()
    await vi.waitFor(() => expect(relation(outgoing, 'next-9')).toBeDefined())
    expect(outgoing.textContent).toContain('Recorded reason for next-9 and root')
    expect(incoming.textContent).toContain('Claim prior-0')
    relation(outgoing, 'next-9')!.click()
    expect(onChange).toHaveBeenLastCalledWith('next-9')
    mount('next-9')
    expect(document.activeElement?.textContent).toBe('Claim next-9')
    relation(lane('선행 기억'), root)!.click()
    mount(root)
    expect(relation(lane('후속 기억'), 'next-0')).toBeDefined()

    const focusedPage = lane('후속 기억').querySelector<HTMLButtonElement>('nav button:last-of-type')!
    focusedPage.focus()
    expect(document.activeElement).toBe(focusedPage)
    mount(root, buildWorldRelationGraphLayout({ claims, edges: [], activeConflicts: [] }))
    expect(lane('후속 기억')).toBeNull()
    expect(document.activeElement === container.querySelector('[data-testid="mg-inspector"] .mg-inspector-claim')).toBe(true)
  })

  it('pages the Formation Tree while keeping selected claims and recorded relationships reachable', async () => {
    const claims = Array.from({ length: 60 }, (_, index) => ({
      claimId: `fact-${index}`,
      claim: `Recorded claim ${index}`,
      stage: 'canonical',
      supportingKeepers: [],
      supportCount: 1,
      hasSourceBound: false,
      category: 'fact',
      scope: 'workspace',
      facets: [],
      revision: index + 1,
    }))
    const edges: WorldMemoryEdge[] = claims.slice(1).map(({ claimId }) => ({
      fromFactId: claimId,
      toFactId: claims[0]!.claimId,
      kind: 'refines',
      reason: `Recorded relation to ${claimId}`,
      createdSeq: null,
      createdAt: null,
      actor: null,
    }))
    const layout = buildWorldRelationGraphLayout({ claims, edges, activeConflicts: [] })
    const refreshed = buildWorldRelationGraphLayout({
      claims: claims.map((claim) => ({ ...claim })),
      edges: edges.map((edge) => ({ ...edge })),
      activeConflicts: [],
    })
    const onChange = vi.fn()
    const onReveal = vi.fn()
    const mount = (claimId: string | null, snapshot = layout) => {
      render(html`<${MemoryGraphView} primaryLayout=${snapshot} defaultTab="tree"
        worldSelection=${{ claimId, onChange, onReveal }} />`, { container })
    }
    const button = (region: Element, text: string) => {
      const control = [...region.querySelectorAll<HTMLButtonElement>('button')]
        .find((item) => item.textContent?.trim() === text)
      expect(control).toBeDefined()
      return control!
    }
    mount('fact-0')
    const tree = container.querySelector('[data-testid="mg-tree-pane"]')!
    const treeRows = () => [...tree.querySelectorAll('.mg-tree-item')]
    const pager = container.querySelector('[aria-label="포메이션 트리 페이지"]')!

    expect(treeRows()).toHaveLength(24)
    expect(tree.textContent).not.toContain('Recorded claim 59')
    const hub = treeRows()[0]!
    expect(hub.querySelectorAll('.mg-tree-edge')).toHaveLength(12)
    expect(hub.textContent).not.toContain('(fact-59)')
    button(hub, '마지막').click()
    await vi.waitFor(() => expect(hub.textContent).toContain('(fact-59)'))

    const relationsPager = hub.querySelector('[aria-label="기억 fact-0의 관계 페이지"]')!
    const lastRelationPage = button(relationsPager, '마지막')
    const hubDetails = button(hub, '선택됨')
    const withoutRelations = buildWorldRelationGraphLayout({ claims, edges: [], activeConflicts: [] })
    lastRelationPage.focus()
    mount('fact-0', withoutRelations)
    expect(treeRows()[0]).toBe(hub)
    expect(relationsPager.isConnected).toBe(false)
    expect(document.activeElement === hubDetails).toBe(true)

    mount('fact-0', refreshed)
    expect(document.activeElement === hubDetails).toBe(true)
    pager.querySelector<HTMLButtonElement>('button')!.focus()
    const focusedBeforeRefresh = document.activeElement
    mount('fact-0', withoutRelations)
    expect(document.activeElement === focusedBeforeRefresh).toBe(true)
    mount('fact-0', refreshed)

    const regrouped = buildWorldRelationGraphLayout({
      claims: claims.map((claim) => claim.claimId === 'fact-0' ? { ...claim, category: 'decision' } : claim),
      edges: [],
      activeConflicts: [],
    })
    button(hub.querySelector('[aria-label="기억 fact-0의 관계 페이지"]')!, '마지막').focus()
    mount('fact-0', regrouped)
    const movedHub = treeRows()[0]!
    expect(movedHub).not.toBe(hub)
    expect(movedHub.querySelector('p')?.textContent).toBe('Recorded claim 0')
    expect(document.activeElement === button(movedHub, '선택됨')).toBe(true)
    mount('fact-0', refreshed)

    button(pager, '마지막').click()
    await vi.waitFor(() => expect(treeRows()).toHaveLength(12))
    const lastRow = treeRows().at(-1)!
    expect(lastRow.querySelector('p')?.textContent).toBe('Recorded claim 59')
    const focusedDetails = button(lastRow, '상세')
    focusedDetails.focus()
    mount('fact-0', refreshed)
    expect(treeRows().at(-1)).toBe(lastRow)
    expect(document.activeElement).toBe(focusedDetails)

    focusedDetails.click()
    expect(onChange).toHaveBeenLastCalledWith('fact-59')
    mount('fact-59', refreshed)
    const predecessor = container.querySelector<HTMLButtonElement>('[aria-label="선행 기억"] button')!
    predecessor.click()
    expect(onChange).toHaveBeenLastCalledWith('fact-0')
    mount('fact-0', refreshed)
    expect(treeRows()[0]!.querySelector('p')?.textContent).toBe('Recorded claim 0')
    expect(treeRows()[0]!.querySelector('[aria-pressed="true"]')).not.toBeNull()

    button(pager, '마지막').click()
    await vi.waitFor(() => expect(treeRows().at(-1)?.querySelector('p')?.textContent).toBe('Recorded claim 59'))
    const trimmed = buildWorldRelationGraphLayout({ claims: claims.slice(0, 47), edges, activeConflicts: [] })
    mount('fact-0', trimmed)
    expect(treeRows().at(-1)?.querySelector('p')?.textContent).toBe('Recorded claim 46')
    mount('fact-0', refreshed)
    expect(treeRows()[0]!.querySelector('p')?.textContent).toBe('Recorded claim 24')

    mount('fact-28', refreshed)
    await vi.waitFor(() => {
      const row = treeRows().find((record) => record.querySelector('p')?.textContent === 'Recorded claim 28')
      expect(row?.querySelector('[aria-pressed="true"]')).toBeTruthy()
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('Recorded claim 28')
    })

    const last = button(pager, '마지막')
    last.focus()
    const singlePage = buildWorldRelationGraphLayout({ claims: claims.slice(0, 20), edges: [], activeConflicts: [] })
    mount('fact-0', singlePage)
    expect(document.activeElement).toBe(last)
    expect(last.getAttribute('aria-disabled')).toBe('true')
    const details = button(treeRows()[1]!, '상세')
    details.focus()
    await vi.waitFor(() => expect(pager.isConnected).toBe(false))
    expect(document.activeElement).toBe(details)
  })

  it('renders interactive SVG nodes, minimap, inspector, merge pipeline, Pele/Mermaid, and Formation Tree', async () => {
    const primaryLayout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: FACTS,
      pendingMoltCategories: ['constraint'],
    })
    const mergeLayout = buildKeeperMergePipelineLayout({
      keeper: 'atlas',
      events: EVENTS,
    })
    const onSelectForRetract = vi.fn()

    render(
      html`
        <${MemoryGraphView}
          primaryLayout=${primaryLayout}
          mergeLayout=${mergeLayout}
          onSelectForRetract=${onSelectForRetract}
        />
      `,
      { container },
    )

    expect(container.querySelector('[data-testid="mg-svg-canvas"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="mg-minimap"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-testid="mg-cluster"]').length).toBeGreaterThanOrEqual(2)
    expect(container.querySelectorAll('[data-testid="mg-node"]').length).toBeGreaterThanOrEqual(3)

    // Clicking a node opens inspector and offers retract selection
    container.querySelector<SVGGElement>('[data-testid="mg-node"]')!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')).not.toBeNull())

    // Switch to Merge Pipeline tab
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-merge"]')!.click()
    await vi.waitFor(() => expect(container.textContent).toContain('기억 병합 · 변천 파이프라인'))

    // Switch to Pele / Mermaid tab — verify merged single style attribute (valid XML SVG)
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-mermaid"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull())
    const mermaidImg = container.querySelector<HTMLImageElement>('[data-testid="pele-canvas"] img')!
    const decodedSvg = decodeURIComponent(mermaidImg.src.replace(/^data:image\/svg\+xml;charset=utf-8,/, ''))
    const openTag = decodedSvg.match(/^<svg\b[^>]*>/)?.[0] ?? ''
    expect(openTag.match(/\bstyle=/g)).toHaveLength(1)
    expect(openTag).toContain('--pele-fg:')
    expect(openTag).toContain('max-width:100%')
    const root = new DOMParser().parseFromString(decodedSvg, 'image/svg+xml').documentElement
    expect(root.localName).toBe('svg')
    expect(root.getAttribute('style')).toContain('background:transparent')

    // The image is taller than its viewport even when zoomed out.
    const mermaidStage = container.querySelector<HTMLDivElement>('.pc-stage')!
    Object.defineProperties(mermaidStage, {
      clientWidth: { value: 320 },
      clientHeight: { value: 460 },
    })
    Object.defineProperties(mermaidImg, {
      offsetWidth: { value: 300 },
      offsetHeight: { value: 1200 },
    })
    mermaidStage.focus()
    expect(document.activeElement).toBe(mermaidStage)
    const arrowDown = new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true })
    mermaidStage.dispatchEvent(arrowDown)
    expect(arrowDown.defaultPrevented).toBe(true)
    await vi.waitFor(() => expect(mermaidImg.parentElement?.style.transform).toContain('translate3d(0px, -48px, 0)'))

    // Switch to Formation Tree tab
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-tree"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-tree-pane"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="mg-tree-pane"]')?.textContent).toContain('Merged duplicate rebase note')
  })

  it('handles versioned focusRequest without hijacking zoom, close, or subsequent node selection', async () => {
    const primaryLayout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: FACTS,
    })
    const mergeLayout = buildKeeperMergePipelineLayout({
      keeper: 'atlas',
      events: EVENTS,
    })

    render(
      html`
        <${MemoryGraphView}
          primaryLayout=${primaryLayout}
          mergeLayout=${mergeLayout}
          defaultTab="merge"
          focusRequest=${{ rawId: 'sha256:2222bbbb', seq: 1 }}
        />
      `,
      { container },
    )

    // Focus request switches back to categories tab and opens inspector for requested fact
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:2222bbbb'))
    expect(container.querySelector('[data-testid="mg-tab-categories"]')?.getAttribute('aria-selected')).toBe('true')

    // Closing the inspector and zooming MUST NOT re-open the stale focusRequest
    const closeBtn = [...container.querySelectorAll<HTMLButtonElement>('[data-testid="mg-inspector"] button')]
      .find((b) => b.textContent?.trim() === '닫기')!
    closeBtn.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')).toBeNull())

    container.querySelector<HTMLButtonElement>('[aria-label="확대"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')).toBeNull())

    // Re-issuing a new seq for the SAME rawId re-selects the node cleanly
    render(
      html`
        <${MemoryGraphView}
          primaryLayout=${primaryLayout}
          mergeLayout=${mergeLayout}
          focusRequest=${{ rawId: 'sha256:2222bbbb', seq: 2 }}
        />
      `,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:2222bbbb'))
  })

  it('keeps a selected memory centered when filtering moves it within unchanged graph bounds', async () => {
    const rootId = 'wf-root'
    const anchorIds = Array.from({ length: 7 }, (_, index) => `wf-anchor-${index}`)
    const retainedIds = [...anchorIds, rootId, 'wf-successor']
    const edge = (result: string, source: string): WorldMemoryEdge => ({
      fromFactId: result, toFactId: source, kind: 'refines', reason: '',
      createdAt: null, createdSeq: null, actor: null,
    })
    const input = {
      claims: [...retainedIds, 'wf-before', 'wf-peer'].map((claimId) => ({
        claimId, claim: claimId === rootId ? 'Shared foundation' : claimId, category: 'fact',
        supportingKeepers: ['atlas'], stage: 'canonical', supportCount: 1, hasSourceBound: false,
        scope: 'workspace', facets: [], revision: 1,
      })),
      edges: [
        ...anchorIds.slice(1).map((id, index) => edge(id, anchorIds[index]!)),
        edge('wf-successor', rootId),
        edge('wf-peer', 'wf-before'),
      ],
      activeConflicts: [],
    }
    const initialLayout = buildWorldRelationGraphLayout(input)
    const filteredLayout = buildWorldRelationGraphLayout({ ...input, claimIds: new Set(retainedIds) })
    const before = layoutMemoryDependencies(initialLayout)
    const after = layoutMemoryDependencies(filteredLayout)
    expect([after.width, after.height]).toEqual([before.width, before.height])
    const beforeRoot = before.nodes.find((node) => node.rawId === rootId)!
    const afterRoot = after.nodes.find((node) => node.rawId === rootId)!
    expect(afterRoot.x).toBeLessThan(beforeRoot.x)

    const focusRequest = { rawId: rootId, seq: 1 }
    const selectedNode = () => container.querySelector<SVGGElement>('[data-testid="mg-node"][aria-pressed="true"]')
    const screenX = (graphX: number) => {
      const transform = selectedNode()?.parentElement?.getAttribute('transform') ?? ''
      const camera = /^translate\(([^,]+), [^)]+\) scale\(([^)]+)\)$/.exec(transform)
      return Number(camera?.[1]) + graphX * Number(camera?.[2])
    }
    render(html`<${MemoryGraphView} primaryLayout=${initialLayout} focusRequest=${focusRequest} />`, { container })
    const viewBox = container.querySelector('[data-testid="mg-svg-canvas"]')?.getAttribute('viewBox')
    const viewportCenterX = Number(viewBox?.split(' ')[2]) / 2
    await vi.waitFor(() => {
      expect(selectedNode()?.getAttribute('aria-label')).toContain('Shared foundation')
      expect(screenX(beforeRoot.x + beforeRoot.w / 2)).toBeCloseTo(viewportCenterX)
    })

    render(html`<${MemoryGraphView} primaryLayout=${filteredLayout} focusRequest=${focusRequest} />`, { container })
    await vi.waitFor(() => {
      expect(selectedNode()?.getAttribute('aria-label')).toContain('Shared foundation')
      expect(screenX(afterRoot.x + afterRoot.w / 2)).toBeCloseTo(viewportCenterX)
    })
  })

  it('hides a map label that overlaps a memory and keeps the relation in the inspector', async () => {
    const relation = (fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind']): WorldMemoryEdge => ({
      fromFactId, toFactId, kind, reason: '', createdAt: null, createdSeq: null, actor: null,
    })
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: ['first', 'middle', 'last'].map((claimId) => ({
        claimId, claim: claimId, category: 'fact', supportingKeepers: ['atlas'], stage: 'canonical', supportCount: 1,
        hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      })),
      edges: [
        relation('middle', 'first', 'refines'),
        relation('last', 'middle', 'refines'),
        relation('last', 'first', 'supersedes'),
      ],
      activeConflicts: [],
    })

    const clientWidth = vi.spyOn(Element.prototype, 'clientWidth', 'get').mockReturnValue(1600)
    const clientHeight = vi.spyOn(Element.prototype, 'clientHeight', 'get').mockReturnValue(460)
    try {
      render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} focusRequest=${{ rawId: 'last', seq: 1 }} />`, { container })

      // Keep both endpoint cards on screen so the label can only be hidden by the middle card.
      await vi.waitFor(() => {
        const canvas = container.querySelector('[data-testid="mg-svg-canvas"]')
        expect(canvas?.querySelectorAll('.mg-edge-path.is-active')).toHaveLength(2)
        expect(Array.from(canvas!.querySelectorAll('.mg-atlas-edge-label'), (label) => label.textContent?.trim()))
          .toEqual(['구체화'])
        expect(container.querySelector('[data-testid="mg-inspector"] .mg-relations')?.textContent).toContain('대체')
      })
    } finally {
      clientWidth.mockRestore()
      clientHeight.mockRestore()
    }
  })

  it('drills into a searched territory and exposes recorded shared contributors on its cards', async () => {
    const chains = Array.from({ length: 3 }, (_, chain) =>
      Array.from({ length: 5 }, (_, rank) => `wf-${chain}-${rank}`))
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: chains.flat().map((claimId) => ({
        claimId, claim: `Recorded ${claimId}`, category: 'fact', supportingKeepers: ['atlas'],
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      })),
      edges: chains.flatMap((chain) => chain.slice(1).map((fromFactId, rank): WorldMemoryEdge => ({
        fromFactId, toFactId: chain[rank]!, kind: 'refines', reason: '', createdAt: null, createdSeq: null, actor: null,
      }))),
      activeConflicts: [],
    })
    const worldParticipants = new Map([['wf-1-0', new Set(['atlas', 'support'])]])
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} worldParticipants=${worldParticipants} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-atlas-overview"]')).not.toBeNull())
    const toolbar = [...container.querySelectorAll<HTMLButtonElement>('button')]
    const openDirectory = toolbar.find(({ textContent }) => textContent?.trim() === '묶음 목록')!
    openDirectory.click()
    await vi.waitFor(() => expect(container.querySelector('input[type="search"]')).not.toBeNull())
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    expect(document.activeElement).toBe(search)
    search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await vi.waitFor(() => expect(document.activeElement?.textContent?.trim()).toBe('묶음 목록'))
    const restoredToggle = document.activeElement as HTMLButtonElement
    restoredToggle.click()
    await vi.waitFor(() => expect(container.querySelector('input[type="search"]')).not.toBeNull())
    const reopened = container.querySelector<HTMLInputElement>('input[type="search"]')!
    reopened.value = 'WF-1'
    reopened.dispatchEvent(new Event('input', { bubbles: true }))
    const directory = container.querySelector('[data-testid="mg-atlas-index"]')!
    await vi.waitFor(() => expect(directory.querySelectorAll('.mg-atlas-index-item')).toHaveLength(1))
    directory.querySelector<HTMLButtonElement>('.mg-atlas-index-item')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-atlas-overview"]')).toBeNull()
      expect(document.activeElement).toBe(container.querySelector('[data-testid="mg-svg-canvas"]'))
      const card = container.querySelector<SVGGElement>('[data-testid="mg-node"][aria-label*="Recorded wf-1-0"]')
      expect(card?.getAttribute('aria-label')).toContain('Keeper 2명 공동 기여')
      expect(card?.querySelector('.mg-atlas-contributors')).not.toBeNull()
    })
  })

  it('ignores IME-composing Escape on the Atlas Index search input and closes on plain Escape', async () => {
    const chains = Array.from({ length: 3 }, (_, chain) =>
      Array.from({ length: 5 }, (_, rank) => `wf-ime-${chain}-${rank}`))
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: chains.flat().map((claimId) => ({
        claimId, claim: `Recorded ${claimId}`, category: 'fact', supportingKeepers: ['atlas'],
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      })),
      edges: chains.flatMap((chain) => chain.slice(1).map((fromFactId, rank): WorldMemoryEdge => ({
        fromFactId, toFactId: chain[rank]!, kind: 'refines', reason: '', createdAt: null, createdSeq: null, actor: null,
      }))),
      activeConflicts: [],
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-atlas-overview"]')).not.toBeNull())
    const openDirectory = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find(({ textContent }) => textContent?.trim() === '묶음 목록')!
    openDirectory.click()
    await vi.waitFor(() => expect(container.querySelector('input[type="search"]')).not.toBeNull())
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    expect(document.activeElement).toBe(search)
    search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true }))
    search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', keyCode: 229, bubbles: true }))
    expect(container.querySelector('[data-testid="mg-atlas-index"]')).not.toBeNull()
    expect(document.activeElement).toBe(search)
    search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await vi.waitFor(() => expect(document.activeElement?.textContent?.trim()).toBe('묶음 목록'))
    expect(container.querySelector('[data-testid="mg-atlas-index"]')).toBeNull()
  })

  it('starts on a readable surface and retains focused map and catalogue through resize', async () => {
    const claims = Array.from({ length: 80 }, (_, index) => ({
      claimId: `claim-${index}`, claim: `Recorded claim ${index}`, category: 'fact', supportingKeepers: ['atlas'],
      stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
    }))
    const primaryLayout = buildWorldRelationGraphLayout({
      claims,
      edges: Array.from({ length: 40 }, (_, index): WorldMemoryEdge => ({
        fromFactId: claims[2 * index + 1]!.claimId, toFactId: claims[2 * index]!.claimId,
        kind: 'refines', reason: '', createdAt: null, createdSeq: null, actor: null,
      })),
      activeConflicts: [],
    })
    const graph = layoutMemoryDependencies(primaryLayout)
    const width = Math.ceil(graph.width * 0.48) + 24
    const tall = Math.ceil(graph.height * 0.48) + 24
    const short = Math.ceil(graph.height * 0.28) + 24
    let height = tall
    let measure = () => {}
    const clientWidth = vi.spyOn(Element.prototype, 'clientWidth', 'get').mockReturnValue(width)
    const clientHeight = vi.spyOn(Element.prototype, 'clientHeight', 'get').mockImplementation(() => height)
    vi.stubGlobal('ResizeObserver', class {
      constructor(onResize: () => void) { measure = onResize }
      observe() {}
      disconnect() {}
    })
    const canvas = () => container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')
    const searchbox = () => container.querySelector<HTMLInputElement>('input[type="search"]')
    const show = () => render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })

    try {
      show()
      await vi.waitFor(() => expect(container.querySelectorAll('.mg-atlas-territory-title')).toHaveLength(40))
      const focusedMap = canvas()!
      focusedMap.focus()
      height = short
      act(measure)
      await vi.waitFor(() => expect(canvas()?.getAttribute('viewBox')).toBe(`0 0 ${width} ${height}`))
      expect(document.activeElement).toBe(focusedMap)
      expect(searchbox()).toBeNull()

      render(null, { container })
      show()
      await vi.waitFor(() => expect(searchbox()).not.toBeNull())
      const focusedSearch = searchbox()!
      focusedSearch.focus()
      focusedSearch.value = 'Recorded claim 78'
      focusedSearch.dispatchEvent(new Event('input', { bubbles: true }))
      await vi.waitFor(() => expect(container.querySelectorAll('.mg-atlas-index-item')).toHaveLength(1))
      height = tall
      act(measure)
      expect(document.activeElement).toBe(focusedSearch)
      expect(canvas()).toBeNull()
      expect(searchbox()?.value).toBe('Recorded claim 78')
    } finally {
      clientWidth.mockRestore()
      clientHeight.mockRestore()
      vi.unstubAllGlobals()
    }
  })

  it('fits catalogue and tree requests to the measured map width', async () => {
    const ids = ['first', 'second', 'third', 'fourth', 'fifth']
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: ids.map((claimId) => ({
        claimId, claim: claimId, category: 'fact', supportingKeepers: ['atlas'], stage: 'canonical',
        supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      })),
      edges: ids.slice(1).map((fromFactId, index): WorldMemoryEdge => ({
        fromFactId, toFactId: ids[index]!, kind: 'refines', reason: '', createdAt: null, createdSeq: null, actor: null,
      })),
      activeConflicts: [],
    })
    let measure = () => {}
    const clientWidth = vi.spyOn(Element.prototype, 'clientWidth', 'get').mockImplementation(function(this: Element) {
      return this.matches('.mg-stage-wrap:not(.mg-stage-wrap--index)') ? 900 : 1250
    })
    const clientHeight = vi.spyOn(Element.prototype, 'clientHeight', 'get').mockReturnValue(600)
    vi.stubGlobal('ResizeObserver', class {
      constructor(onResize: () => void) { measure = onResize }
      observe() {}
      disconnect() {}
    })
    try {
      render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })
      const button = (text: string) => [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((candidate) => candidate.textContent?.trim() === text)!
      const canvas = () => container.querySelector('[data-testid="mg-svg-canvas"]')
      await vi.waitFor(() => expect(canvas()?.getAttribute('viewBox')).toBe('0 0 900 600'))
      button('묶음 목록').click()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-atlas-index"]')).not.toBeNull())
      act(measure)
      button('전체 관계도').click()
      await vi.waitFor(() => expect(canvas()).not.toBeNull())
      act(measure)
      const { width } = layoutMemoryDependencies(primaryLayout)
      await vi.waitFor(() => {
        expect(canvas()?.getAttribute('viewBox')).toBe('0 0 900 600')
        const pose = canvas()?.querySelector(':scope > g')?.getAttribute('transform') ?? ''
        const scale = Number(/scale\(([^)]+)\)/.exec(pose)?.[1])
        expect(scale * width).toBeCloseTo(876)
      })

      render(html`<${MemoryGraphView} primaryLayout=${primaryLayout}
        focusRequest=${{ rawId: 'third', seq: 1 }} />`, { container })
      const pose = () => canvas()?.querySelector(':scope > g')?.getAttribute('transform')
      await vi.waitFor(() => expect(canvas()?.querySelector('[data-testid="mg-node"][aria-pressed="true"]')
        ?.getAttribute('aria-label')).toContain('third'))
      const centered = pose()
      button('묶음 목록').click()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-atlas-index"]')).not.toBeNull())
      act(measure)
      button('포메이션 트리').click()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-tree-pane"]')).not.toBeNull())
      button('선택됨').click()
      container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
      await vi.waitFor(() => expect(canvas()).not.toBeNull())
      act(measure)
      await vi.waitFor(() => expect(pose()).toBe(centered))
    } finally {
      clientWidth.mockRestore()
      clientHeight.mockRestore()
      vi.unstubAllGlobals()
    }
  })

  it('opens a territory from keyboard focus in the World Memory overview', async () => {
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: [{
        claimId: 'wf-focus', claim: 'Keyboard-accessible memory', category: 'fact', supportingKeepers: ['atlas'],
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      }],
      edges: [],
      activeConflicts: [],
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })
    const canvas = container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')!
    act(() => {
      for (let step = 0; step < 2; step++)
        canvas.dispatchEvent(new KeyboardEvent('keydown', { key: '-', bubbles: true }))
    })
    const territory = canvas.querySelector<SVGGElement>('[data-territory-id][role="button"]')!
    expect(territory.tabIndex).toBe(0)
    territory.focus()
    expect(document.activeElement).toBe(territory)
    act(() => {
      territory.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    })
    expect(document.activeElement).toBe(canvas)
    const node = canvas.querySelector('[data-testid="mg-node"][aria-label*="Keyboard-accessible memory"]')!
    expect(node).not.toBeNull()
    act(() => {
      node.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    })
    expect(canvas.querySelector('.mg-atlas-context-light')).not.toBeNull()
    act(() => {
      for (let step = 0; step < 2; step++)
        canvas.dispatchEvent(new KeyboardEvent('keydown', { key: '-', bubbles: true }))
    })
    expect(canvas.querySelector('.mg-atlas-overview-selection')).not.toBeNull()
    expect(canvas.querySelector('.mg-atlas-context-light')).toBeNull()
    expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('Keyboard-accessible memory')
  })

  it('continues a touch drag after transferring capture from a territory to the canvas', async () => {
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: [{
        claimId: 'wf-touch', claim: 'Touch territory', category: 'fact', supportingKeepers: ['atlas'],
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      }],
      edges: [],
      activeConflicts: [],
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })
    const canvas = container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')!
    const territory = canvas.querySelector('.mg-atlas-territory-hitbox')!
    const setPointerCapture = vi.fn()
    canvas.setPointerCapture = setPointerCapture
    const pan = () => {
      const transform = canvas.querySelector(':scope > g')?.getAttribute('transform') ?? ''
      const match = /^translate\(([^,]+), ([^)]+)\)/.exec(transform)
      return { x: Number(match?.[1]), y: Number(match?.[2]) }
    }
    const touch = (target: Element, type: string, clientX: number, clientY: number) => {
      const event = new MouseEvent(type, { bubbles: true, clientX, clientY })
      Object.defineProperty(event, 'pointerId', { value: 1 })
      target.dispatchEvent(event)
    }

    await vi.waitFor(() => expect(pan().x).toBeGreaterThan(0))
    const start = pan()
    touch(territory, 'pointerdown', 10, 10)
    touch(territory, 'pointermove', 17, 14)
    expect(setPointerCapture).toHaveBeenCalledWith(1)
    touch(territory, 'lostpointercapture', 17, 14)
    touch(canvas, 'pointermove', 38, 26)
    touch(canvas, 'pointerup', 80, 50)
    await vi.waitFor(() => expect(pan()).toEqual({ x: start.x + 70, y: start.y + 40 }))
  })

  it('keeps the pinch midpoint anchored and lets the remaining contact pan without jumping', async () => {
    const primaryLayout = buildWorldRelationGraphLayout({
      claims: [{
        claimId: 'wf-pinch', claim: 'Pinch target', category: 'fact', supportingKeepers: ['atlas'],
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
      }],
      edges: [],
      activeConflicts: [],
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })
    const canvas = container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')!
    const node = canvas.querySelector('[data-testid="mg-node"]')!
    const capture = vi.fn()
    canvas.setPointerCapture = capture
    const pose = () => {
      const transform = canvas.querySelector(':scope > g')?.getAttribute('transform') ?? ''
      const match = /^translate\(([^,]+), ([^)]+)\) scale\(([^)]+)\)$/.exec(transform)!
      return { x: Number(match[1]), y: Number(match[2]), zoom: Number(match[3]) }
    }
    const touch = (target: Element, type: string, id: number, clientX: number, clientY: number) => {
      const event = new MouseEvent(type, { bubbles: true, clientX, clientY })
      Object.defineProperties(event, { pointerId: { value: id }, pointerType: { value: 'touch' } })
      target.dispatchEvent(event)
    }
    await vi.waitFor(() => expect(pose().x).toBeGreaterThan(0))
    const before = pose()
    act(() => {
      touch(node, 'pointerdown', 1, 400, 200)
      touch(canvas, 'pointerdown', 2, 500, 200)
      touch(canvas, 'pointermove', 1, 395, 220)
      touch(canvas, 'pointermove', 2, 545, 220)
    })
    expect(capture.mock.calls.slice(0, 2)).toEqual([[1], [2]])
    await vi.waitFor(() => {
      const current = pose()
      expect(current.zoom).toBeCloseTo(1.5)
      expect((470 - current.x) / current.zoom).toBeCloseTo((450 - before.x) / before.zoom)
      expect((220 - current.y) / current.zoom).toBeCloseTo((200 - before.y) / before.zoom)
    })
    const spread = pose()
    act(() => touch(canvas, 'pointerup', 2, 545, 220))
    expect(pose()).toEqual(spread)
    act(() => {
      touch(canvas, 'pointermove', 1, 415, 210)
      touch(canvas, 'pointerup', 1, 415, 210)
    })
    expect(pose()).toEqual({ x: spread.x + 20, y: spread.y - 10, zoom: spread.zoom })
    node.dispatchEvent(new MouseEvent('click', { bubbles: true, detail: 1 }))
    expect(container.querySelector('[data-testid="mg-inspector"]')).toBeNull()
  })

  it('shows the brush filter banner ONLY when the active graph source is filtered and hides retract button on consumed facts', async () => {
    const primaryLayout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: FACTS,
    })
    const mergeLayout = buildKeeperMergePipelineLayout({
      keeper: 'atlas',
      events: [
        {
          identity: 'ev-create-raw',
          recordedAt: 1_794_670_000,
          revision: 44,
          kind: 'created',
          before: [],
          after: [{ memoryId: 'sha256:0000raw1', claim: 'Raw rebase reminder' }],
          reason: null,
        },
        ...EVENTS,
      ],
    })
    const brushRange = { fromSec: 1_794_665_000, toSec: 1_794_685_000 }
    const onSelectForRetract = vi.fn()

    render(
      html`
        <${MemoryGraphView}
          primaryLayout=${primaryLayout}
          mergeLayout=${mergeLayout}
          brushRange=${brushRange}
          brushAppliesTo="merge"
          onClearBrush=${vi.fn()}
          onSelectForRetract=${onSelectForRetract}
        />
      `,
      { container },
    )

    // Primary Category graph is NOT time-filtered -> brush banner MUST NOT appear
    expect(container.querySelector('[data-testid="mg-brush-banner"]')).toBeNull()

    // Switch to Merge Pipeline (genuinely filtered by brushRange) -> banner appears
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-merge"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-brush-banner"]')).not.toBeNull())

    // Clicking the consumed fact (created then absorbed) must NOT offer '철회 대상 선택'
    const findNodeByText = (needle: string) =>
      [...container.querySelectorAll<SVGGElement>('[data-testid="mg-node"]')].find((n) =>
        (n.getAttribute('aria-label') ?? '').includes(needle) || (n.textContent ?? '').includes(needle),
      )!
    const consumedNode = findNodeByText('Raw rebase reminder')
    expect(consumedNode).toBeDefined()
    consumedNode.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:0000raw1'))
    expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).not.toContain('철회 대상 선택')

    // Clicking the retained output fact MUST offer '철회 대상 선택'
    const retainedNode = findNodeByText('Use gh stack rebase')
    expect(retainedNode).toBeDefined()
    retainedNode.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('철회 대상 선택'))

    // Returning to Category graph hides the banner again
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-brush-banner"]')).toBeNull())

    // Fail-closed: omitting brushAppliesTo never renders the banner even if brushRange is passed
    render(
      html`
        <${MemoryGraphView}
          primaryLayout=${primaryLayout}
          brushRange=${brushRange}
        />
      `,
      { container },
    )
    expect(container.querySelector('[data-testid="mg-brush-banner"]')).toBeNull()
  })

  it('supports inline node search with match counting, first-Enter selection on match #1, and stepping across multiple matches', async () => {
    const primaryLayout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: FACTS,
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })

    const searchInput = container.querySelector<HTMLInputElement>('[data-testid="mg-node-search"]')!
    expect(searchInput).not.toBeNull()
    searchInput.value = 'stack'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))

    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-search-count"]')?.textContent?.trim()).toBe('2건'))
    // First Enter MUST jump to match #1 (constraint F1, not skip straight to #2)
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-search-count"]')?.textContent?.trim()).toBe('1/2')
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:2222bbbb')
    })

    // Second Enter advances to match #2 (validated_approach F2)
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-search-count"]')?.textContent?.trim()).toBe('2/2')
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:1111aaaa')
    })

    // External focusRequest clears active inline search so the requested node is never dimmed
    searchInput.value = 'git merge'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-search-count"]')?.textContent?.trim()).toBe('1건'))
    render(
      html`<${MemoryGraphView} primaryLayout=${primaryLayout} focusRequest=${{ rawId: 'sha256:1111aaaa', seq: 7 }} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(searchInput.value).toBe('')
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:1111aaaa')
      const focusedNode = [...container.querySelectorAll<SVGGElement>('[data-testid="mg-node"]')]
        .find((el) => (el.getAttribute('aria-label') ?? '').includes('Use gh stack rebase'))!
      expect(focusedNode.classList.contains('is-dimmed')).toBe(false)
    })
  })

  it('leaves wheel scrolling to the offscreen relation list without changing canvas panning', async () => {
    const root = 'root'
    const neighbors = Array.from({ length: 40 }, (_, index) => `memory-${index}`)
    const layout = buildWorldRelationGraphLayout({
      claims: [root, ...neighbors].map((claimId) => ({
        claimId, claim: `Recorded ${claimId}`, stage: 'canonical', category: 'fact', scope: 'workspace',
        supportingKeepers: [], supportCount: 1, hasSourceBound: false, facets: [], revision: 1,
      })),
      edges: neighbors.map((fromFactId, index) => ({
        fromFactId, toFactId: root, kind: 'refines',
        reason: 'Recorded relationship', createdSeq: index + 1, createdAt: null, actor: null,
      })),
      activeConflicts: [],
    })
    const focus = { rawId: root, seq: 1 }
    render(html`<${MemoryGraphView} primaryLayout=${layout} defaultTab="categories" focusRequest=${focus}
      chronologyPane=${html`<p>Chronology</p>`} />`, { container })
    const trigger = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('.mg-atlas-offscreen-trigger')
      expect(button).not.toBeNull()
      return button!
    })
    const canvas = container.querySelector<SVGSVGElement>('[data-testid="mg-svg-canvas"]')!
    vi.spyOn(canvas, 'getBoundingClientRect').mockReturnValue({
      x: 0, y: 0, left: 0, top: 0, right: 840, bottom: 280, width: 840, height: 280,
      toJSON: () => ({}),
    })
    trigger.click()
    const item = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('.mg-atlas-offscreen-item')
      expect(button).not.toBeNull()
      return button!
    })
    const wheel = () => new WheelEvent('wheel', { deltaY: 80, bubbles: true, cancelable: true })
    const listWheel = wheel()
    item.dispatchEvent(listWheel)
    expect(listWheel.defaultPrevented).toBe(false)

    const canvasWheel = wheel()
    canvas.dispatchEvent(canvasWheel)
    expect(canvasWheel.defaultPrevented).toBe(true)
  })

  it('lets normal vertical page wheel scroll pass through when graph fits vertically', () => {
    const primaryLayout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: FACTS,
    })
    render(html`<${MemoryGraphView} primaryLayout=${primaryLayout} />`, { container })

    const stage = container.querySelector<HTMLDivElement>('.mg-stage-wrap')!
    expect(stage).not.toBeNull()
    vi.spyOn(stage, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: 1200,
      bottom: 800,
      width: 1200,
      height: 800,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    })

    const verticalWheel = new WheelEvent('wheel', {
      deltaX: 0,
      deltaY: 80,
      deltaMode: 0,
      bubbles: true,
      cancelable: true,
    })
    stage.dispatchEvent(verticalWheel)
    expect(verticalWheel.defaultPrevented).toBe(false)
  })
})
