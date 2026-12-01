// @vitest-environment jsdom

import { html } from 'htm/preact'
import { render } from 'preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { MemoryTab } from './memory-tab'

vi.mock('pele/lazy', () => ({
  renderAsync: vi.fn(async () => ({
    svg: '<svg xmlns="http://www.w3.org/2000/svg"><text>world</text></svg>',
    type: 'flowchart',
  })),
}))

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('knowledge/memory-tab multi-node graph and structured diffs', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetTimeWindowForTests()
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      canTokenRead: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'ws-default',
    }
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('renders World synthesis/conflict graph from additive edges and structured Before/After diff cards', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString()
      if (url.includes('/api/v1/memory/world')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            source: 'world_memory_db',
            ledger_state: 'available',
            inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 2, facts_count: 2, conflicts_count: 0, excluded_count: 0 },
            world_mvcc: { digest_revision: 8, digest_sha256: 'dig-1', edges_count: 1, index_count: 0, canonical_count: 1, wiki_count: 0, artifact_count: 0, resource_count: 0 },
            claims: [
              {
                claim_id: 'wf-1',
                claim: 'Use strict OKLCH tokens across Dashboard CSS',
                stage: 'canonical',
                supporting_keepers: ['atlas'],
                support_count: 1,
                has_source_bound: true,
                category: 'constraint',
                scope: 'workspace',
                facets: ['css'],
                revision: 3,
              },
              {
                claim_id: 'wf-2',
                claim: 'Synthesized multi-node memory visualization contract',
                stage: 'consolidated',
                supporting_keepers: ['atlas', 'ocaml-dev'],
                support_count: 2,
                has_source_bound: false,
                category: 'validated_approach',
                scope: 'workspace',
                facets: ['graph'],
                revision: 4,
              },
            ],
            edges: [
              {
                from_fact_id: 'wf-2',
                to_fact_id: 'wf-1',
                kind: 'synthesizes_from',
                reason: 'Derived UI spec from OKLCH policy',
              },
            ],
            active_conflicts: [],
            briefing: { status: 'current', text: 'World synced', source_ids_count: 2, error: null, building_pass: null },
            recent_batches: { status: 'available', error: null, last_committed_seq: 17, committed_changes_count: 1, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
            librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
          },
        })
      }
      if (url.includes('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            scope: { kind: 'world' },
            range: { window: '24h', from_rev: 1, to_rev: 8, from_unix: null, to_unix: null },
            counts: { total_claims_now: 2, added: 0, updated: 1, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 1, cold: 0, never_retrieved: 0, total_events: 2, unreadable_event_lines: 0 },
            revisions: [],
            added: [],
            updated: [
              {
                seq: 17,
                fact_id: 'wf-1',
                before_text: 'Raw hex permitted',
                claim_text: 'Use strict OKLCH tokens across Dashboard CSS',
                author_keeper: 'atlas',
                recorded_at: '2026-12-01T08:00:00Z',
                summary: 'Hardened OKLCH SSOT constraint',
              },
            ],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, container)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="world-mg-shell"]')).not.toBeNull())
    expect(container.querySelectorAll('[data-testid="mg-node"]').length).toBe(2)
    expect(container.querySelectorAll('[data-testid="mg-edge"]').length).toBe(1)

    // Switch to Temporal Diff -> Updated and verify structured Before/After card
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('Temporal Diff'))!
    diffTab.click()
    await vi.waitFor(() => expect(container.querySelector('[aria-label="Temporal Memory Diff"]')).not.toBeNull())

    const updatedBtn = [...container.querySelectorAll<HTMLButtonElement>('[aria-label="Diff 유형"] button')]
      .find((b) => b.textContent?.includes('Updated'))!
    updatedBtn.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="memory-diff-entry"]')).not.toBeNull())

    const entry = container.querySelector('[data-testid="memory-diff-entry"]')!
    expect(entry.textContent).toContain('Raw hex permitted')
    expect(entry.textContent).toContain('Use strict OKLCH tokens across Dashboard CSS')
    expect(entry.textContent).toContain('Before')
    expect(entry.textContent).toContain('After')
  })

  it('aligns World flow chart brushing by bucket key for Temporal Diff and does NOT show filter banner on the unfiltered World graph', async () => {
    const blankCtx = (): CanvasRenderingContext2D =>
      new Proxy({ measureText: (t: string) => ({ width: t.length * 7 }) } as Record<string | symbol, unknown>, {
        get: (target, key) => target[key] ?? (() => undefined),
        set: (target, key, value) => { target[key] = value; return true },
      }) as unknown as CanvasRenderingContext2D
    class StubPath2D {
      moveTo() {}
      lineTo() {}
      rect() {}
      arc() {}
      closePath() {}
      addPath() {}
    }
    vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
    vi.stubGlobal('Path2D', StubPath2D)
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => blankCtx())

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString()
      if (url.includes('/api/v1/memory/world')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            source: 'world_memory_db',
            ledger_state: 'available',
            inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 2, facts_count: 2, conflicts_count: 0, excluded_count: 0 },
            claims: [
              { claim_id: 'wf-1', claim: 'Claim A', stage: 'canonical', supporting_keepers: ['atlas'], support_count: 1, has_source_bound: false, category: 'constraint', scope: 'workspace', facets: [], revision: 1 },
              { claim_id: 'wf-2', claim: 'Claim B', stage: 'consolidated', supporting_keepers: ['atlas'], support_count: 1, has_source_bound: false, category: 'fact', scope: 'workspace', facets: [], revision: 2 },
            ],
            edges: [],
            active_conflicts: [],
            briefing: { status: 'current', text: 'Synced', source_ids_count: 2, error: null, building_pass: null },
            recent_batches: { status: 'available', error: null, last_committed_seq: 3, committed_changes_count: 3, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
            librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
          },
        })
      }
      if (url.includes('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            scope: { kind: 'world' },
            range: { window: '24h', from_rev: 1, to_rev: 3, from_unix: null, to_unix: null },
            counts: { total_claims_now: 3, added: 3, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: {
              status: 'incomplete', inventory_unavailable: false,
              failed_event_sources: 1, failed_snapshots: 0, unreadable_event_lines: 0,
            },
            revisions: [
              { rev: 1, op: 'added', recorded_at: '2026-12-01T09:10:00Z' },
              { rev: 2, op: 'added', recorded_at: '2026-12-01T10:20:00Z' },
              { rev: 3, op: 'added', recorded_at: '2026-12-01T11:45:00Z' },
            ],
            added: [
              { seq: 1, fact_id: 'wf-09', claim_text: 'Item at 09:10', recorded_at: '2026-12-01T09:10:00Z' },
              { seq: 2, fact_id: 'wf-10', claim_text: 'Item at 10:20', recorded_at: '2026-12-01T10:20:00Z' },
              { seq: 3, fact_id: 'wf-11', claim_text: 'Item at 11:45', recorded_at: '2026-12-01T11:45:00Z' },
            ],
            updated: [],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, container)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="world-mg-shell"]')).not.toBeNull())
    await vi.waitFor(() => expect(container.querySelector('.u-over')).not.toBeNull())

    // Open Temporal Diff tab (Added subtab active by default)
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('Temporal Diff'))!
    diffTab.click()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(3))
    expect(container.textContent).toContain('Retrieval history unavailable')

    const over = container.querySelector<HTMLElement>('.u-over')!
    const width = Number.parseFloat(over.style.width) || 400
    vi.spyOn(over, 'getBoundingClientRect').mockReturnValue({
      left: 0, top: 0, right: width, bottom: 160, width, height: 160, x: 0, y: 0, toJSON() { return {} },
    })

    const dragFraction = (startFrac: number, endFrac: number) => {
      const x1 = Math.round(width * startFrac)
      const x2 = Math.round(width * endFrac)
      over.dispatchEvent(new MouseEvent('mouseenter', { clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousedown', { button: 0, clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousemove', { clientX: x2, clientY: 20, movementX: x2 - x1, movementY: 0, bubbles: true }))
      document.dispatchEvent(new MouseEvent('mouseup', { button: 0, clientX: x2, clientY: 20, bubbles: true }))
    }

    // 1) Full-chart drag across [09:00, 11:00] retains ALL 3 items (including 11:45 in the last bucket)
    dragFraction(0, 1)
    await vi.waitFor(() => expect(container.querySelector('[data-testid="uplot-brush-active"]')).not.toBeNull())
    expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(3)
    // Unfiltered World Graph MUST NOT show '차트 시간 범위 필터 적용 중' banner
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()

    // 2) Tight drag around the middle 10:00 point (~09:50..10:10) keeps ONLY the 10:20 item
    dragFraction(0.42, 0.58)
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(1))
    expect(container.querySelector('[data-testid="memory-diff-entry"]')?.textContent).toContain('Item at 10:20')
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()
  })
})
