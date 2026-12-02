// @vitest-environment jsdom

import { html } from 'htm/preact'
import { render } from 'preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import {
  buildKeeperCategoryGraphLayout,
  buildKeeperMergePipelineLayout,
  buildWorldSynthesisGraphLayout,
  type KeeperGraphEvent,
  type KeeperGraphFact,
  type WorldMemoryEdge,
} from './memory-graph-model'
import { MemoryGraphView } from './memory-graph-view'

vi.mock('pele/lazy', () => ({
  renderAsync: vi.fn(async (src: string) => ({
    svg: `<svg xmlns="http://www.w3.org/2000/svg" style="background:transparent" data-src-len="${src.length}"><text>ok</text></svg>`,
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
    render(null, container)
    container.remove()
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
      container,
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

    // Switch to Pele / Mermaid tab
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-mermaid"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-mermaid-pane"] img')).not.toBeNull())
    const img = container.querySelector<HTMLImageElement>('[data-testid="mg-mermaid-pane"] img')!
    const svg = decodeURIComponent(img.src.slice(img.src.indexOf(',') + 1))
    const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement
    expect(root.localName).toBe('svg')
    expect(root.getAttribute('style')).toContain('background:transparent')
    expect(root.getAttribute('style')).toContain('--pele-fg:')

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
      container,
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
      container,
    )
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('sha256:2222bbbb'))
  })

  it('keeps a selected memory centered when filtering moves it within unchanged graph bounds', async () => {
    const rootId = 'wf-root'
    const conflictIds = Array.from({ length: 20 }, (_, index) => `wf-conflict-${index}`)
    const successorIds = Array.from({ length: 30 }, (_, index) => `wf-successor-${index}`)
    const claimIds = [rootId, ...successorIds]
    const edge = (fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind']): WorldMemoryEdge => ({
      fromFactId, toFactId, kind, reason: '', createdAt: null, createdSeq: null, actor: null,
    })
    const input = {
      claims: [...conflictIds, ...claimIds].map((claimId) => ({
        claimId, claim: claimId === rootId ? 'Shared foundation' : claimId, category: 'fact',
        supportingKeepers: ['atlas'], stage: 'canonical', supportCount: 1, hasSourceBound: false,
        scope: 'workspace', facets: [], revision: 1,
      })),
      edges: [
        ...conflictIds.slice(1).map((id, index) => edge(conflictIds[index]!, id, 'contradicts')),
        ...successorIds.map((id) => edge(id, rootId, 'refines')),
      ],
      activeConflicts: [],
    }
    const initialLayout = buildWorldSynthesisGraphLayout(input)
    const filteredLayout = buildWorldSynthesisGraphLayout({ ...input, claimIds: new Set(claimIds) })
    const before = layoutMemoryDependencies(initialLayout)
    const after = layoutMemoryDependencies(filteredLayout)
    expect([after.width, after.height]).toEqual([before.width, before.height])
    const beforeRoot = before.nodes.find((node) => node.rawId === rootId)!
    const afterRoot = after.nodes.find((node) => node.rawId === rootId)!
    expect(afterRoot.y).toBeLessThan(beforeRoot.y)

    const focusRequest = { rawId: rootId, seq: 1 }
    const selectedNode = () => container.querySelector<SVGGElement>('[data-testid="mg-node"][aria-pressed="true"]')
    const screenY = (graphY: number) => {
      const transform = selectedNode()?.parentElement?.getAttribute('transform') ?? ''
      const camera = /^translate\([^,]+, ([^)]+)\) scale\(([^)]+)\)$/.exec(transform)
      return Number(camera?.[1]) + graphY * Number(camera?.[2])
    }
    render(html`<${MemoryGraphView} primaryLayout=${initialLayout} focusRequest=${focusRequest} />`, container)
    const viewBox = container.querySelector('[data-testid="mg-svg-canvas"]')?.getAttribute('viewBox')
    const viewportCenterY = Number(viewBox?.split(' ').at(-1)) / 2
    await vi.waitFor(() => {
      expect(selectedNode()?.getAttribute('aria-label')).toContain('Shared foundation')
      expect(screenY(beforeRoot.y + beforeRoot.h / 2)).toBeCloseTo(viewportCenterY)
    })

    render(html`<${MemoryGraphView} primaryLayout=${filteredLayout} focusRequest=${focusRequest} />`, container)
    await vi.waitFor(() => {
      expect(selectedNode()?.getAttribute('aria-label')).toContain('Shared foundation')
      expect(screenY(afterRoot.y + afterRoot.h / 2)).toBeCloseTo(viewportCenterY)
    })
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
      container,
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
      container,
    )
    expect(container.querySelector('[data-testid="mg-brush-banner"]')).toBeNull()
  })
})
