// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isKeeperMemoryFactsGqlUrl,
  isKeeperMemoryInternalsGqlUrl,
  isKeeperMemoryJournalGqlUrl,
  keeperMemoryFactsFromLegacy,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryJournalFromLegacy,
  keeperMemoryKeeper,
} from '../../test-support/keeper-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { resourceCache } from '../../core/resource-cache'
import { FactSeen, digestHead } from './keeper-memory-fact-cells'
import { KeeperMemoryTab } from './keeper-memory-tab'

const KEEPER = 'sample-keeper'
const digest = (hex: string) => `sha256:${hex.repeat(64)}`

const ordinaryFact = (hex: string, claim: string, lastSeen: number) => ({
  memory_id: digest(hex),
  claim,
  category: 'lesson',
  first_seen: 100,
  last_seen: lastSeen,
})

const sourceBoundFact = (claim: string, path = 'docs/guides/operations.md') => ({
  claim,
  first_seen: 200,
  path,
  sha256: digest('e'),
})

const currentCompaction = {
  present: true,
  epoch_count: 1,
  archived_turns_count: 0,
  anchor_bytes: 0,
  latest_epoch_id: 1,
  observations_count: 0,
  archived_epochs_through: null,
  covers_through_turn: null,
  read_error: null,
}

/**
 * `internalsBody` replaces the answer of the internals read, for a test that needs the server to
 * answer with an error instead of the stored compaction.
 */
function serveMemory(
  ordinary: readonly unknown[],
  sourceBound: readonly unknown[] = [],
  compaction: unknown = currentCompaction,
  internalsBody?: unknown,
) {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    if (isKeeperMemoryFactsGqlUrl(url)) {
      return json(keeperMemoryFactsFromLegacy({
        ordinary: { present: true, revision: 7, snapshot_sha256: 'f'.repeat(64), updated_at: 400, facts: ordinary, support_invalidations: [] },
        source_bound: sourceBound.length > 0
          ? { present: true, revision: 2, updated_at: 400, facts: sourceBound, invalidations: [] }
          : { present: false },
        events_unreadable_lines: 0,
        events_read_error: null,
      }, keeperMemoryKeeper(url)))
    }
    if (isKeeperMemoryInternalsGqlUrl(url)) {
      if (internalsBody !== undefined) return json(internalsBody)
      return json(keeperMemoryInternalsFromLegacy({
        compaction,
        canonical_turns: { present: true, turn_count: 1, latest_turn_id: 't1', compaction_watermark_seq: 0, compaction_watermark_epoch: 1, history_resets_count: 0, read_error: null },
        memory_digest: { present: true, revision: 7, digest_sha256: 'abc', bytes: 64, fact_count: ordinary.length, derived_count: 0 },
        librarian_molt: { writer_kind: 'llm', writer_state: null, pending_molt: null, available_acts: [] },
      }, keeperMemoryKeeper(url)))
    }
    if (isKeeperMemoryJournalGqlUrl(url)) {
      return json(keeperMemoryJournalFromLegacy({ returned: 0, undecodable_lines: 0, entries: [], activity: { events: [], notes: [] } }, keeperMemoryKeeper(url)))
    }
    return json({})
  }))
}

// jsdom does no layout: every box is 0 px tall. A claim is read as running
// past its lines when its text says so.
function layOutClaims() {
  vi.spyOn(Element.prototype, 'scrollHeight', 'get').mockImplementation(function (this: Element) {
    return this.classList.contains('kp-mem-claim-text') && (this.textContent ?? '').includes('long') ? 200 : 0
  })
}

async function openTab(section: 'Ordinary Memory Facts' | 'Source-Bound Memory Facts') {
  const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} />`)
  fireEvent.click(view.getByRole('button', { name: 'Dive · 상세' }))
  const table = await waitFor(() => {
    const found = view.container.querySelector(`[aria-label="${section}"] table`)
    expect(found?.querySelector('tbody tr td[data-label="Claim"]')).toBeTruthy()
    return found as HTMLTableElement
  })
  return { view, table }
}

const cells = (table: HTMLTableElement, label: string) =>
  [...table.querySelectorAll<HTMLTableCellElement>(`tbody td[data-label="${label}"]`)]

describe('Keeper memory fact tables', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('opens with the fact seen last on top and says so in the header', async () => {
    serveMemory([ordinaryFact('a', 'seen first', 100), ordinaryFact('b', 'seen last', 300), ordinaryFact('c', 'seen between', 200)])
    const { view, table } = await openTab('Ordinary Memory Facts')

    expect(cells(table, 'Claim').map((cell) => cell.textContent?.trim())).toEqual(['seen last', 'seen between', 'seen first'])
    expect(table.querySelector('th[aria-sort="descending"]')?.textContent).toContain('Last seen')
    expect(await view.findByText('archived 0 · observations 0')).toBeTruthy()
  })

  // The schema types the count as a non-null Int, so a server that has none to give answers with a
  // GraphQL error. The tab reports that failure and never reads it as a count of 0.
  it('reports a failed internals read when the server cannot give the observations count', async () => {
    serveMemory([], [], currentCompaction, {
      data: null,
      errors: [{
        message: 'Cannot return null for non-nullable field KeeperMemoryCompaction.observationsCount',
        path: ['keeperMemoryOsInternals', 'compaction', 'observationsCount'],
      }],
    })
    const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(view.getByRole('button', { name: 'Dive · 상세' }))

    expect(await view.findByText(/Memory OS 내부 상태 조회 실패.*observationsCount/)).toBeTruthy()
    expect(view.queryByRole('region', { name: 'Memory OS 내부 상태' })).toBeNull()
  })

  it('shows the head of a digest and keeps the whole of it as the tooltip', async () => {
    serveMemory([ordinaryFact('b', 'a claim', 300)], [sourceBoundFact('a bound claim')])
    const { view, table } = await openTab('Ordinary Memory Facts')

    const id = cells(table, 'ID')[0]?.querySelector('span')
    expect(id?.textContent).toBe('b'.repeat(8))
    expect(id?.getAttribute('title')).toBe(digest('b'))

    const sha = view.container.querySelector('[aria-label="Source-Bound Memory Facts"] td[data-label="SHA256"] span')
    expect(sha?.textContent).toBe('e'.repeat(8))
    expect(sha?.getAttribute('title')).toBe(digest('e'))
  })

  it('reads the head of a digest with or without its scheme', () => {
    expect(digestHead(digest('a'))).toBe('a'.repeat(8))
    expect(digestHead('0123456789abcdef')).toBe('01234567')
  })

  it('says when a fact was seen, or that the time is not known', () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date(1_795_000_000_000 + 2 * 3_600_000))

    const seen = render(html`<${FactSeen} seenAt=${1_795_000_000} />`)
    expect(seen.container.textContent).toBe('2시간 전')
    const date = seen.container.firstElementChild?.getAttribute('title')
    expect(date).toBeTruthy()
    seen.unmount()

    const unknown = render(html`<${FactSeen} seenAt=${0} />`)
    expect(unknown.container.textContent).toBe('없음')
    const outOfRange = render(html`<${FactSeen} seenAt=${253402300800} />`)
    expect(outOfRange.container.textContent).toBe(unknown.container.textContent)
    const old = render(html`<${FactSeen} seenAt=${1_795_000_000} firstSeenAt=${1e18} />`)
    expect(old.container.firstElementChild?.getAttribute('title')).toBe(date)
  })

  it('marks the row picked for retraction', async () => {
    serveMemory([ordinaryFact('a', 'kept', 300), ordinaryFact('b', 'picked', 200)])
    const { view, table } = await openTab('Ordinary Memory Facts')
    const row = cells(table, 'Claim').find((cell) => cell.textContent?.includes('picked'))?.closest('tr')
    expect(row?.getAttribute('data-selected')).toBeNull()

    fireEvent.click(row!.querySelector('td[data-label="작업"] button')!)

    await waitFor(() => expect(row?.getAttribute('data-selected')).toBe('true'))
    expect(table.querySelectorAll('tbody tr[data-selected="true"]')).toHaveLength(1)
    expect((view.getByLabelText('철회할 memory_id') as HTMLInputElement).value).toBe(digest('b'))
  })

  it('cuts a claim that runs past its lines and opens it on request', async () => {
    layOutClaims()
    serveMemory([ordinaryFact('a', 'a long claim', 300), ordinaryFact('b', 'a brief claim', 200)])
    const { table } = await openTab('Ordinary Memory Facts')
    const [long, brief] = cells(table, 'Claim')

    expect(brief?.querySelector('button')).toBeNull()
    const more = await waitFor(() => {
      const button = long?.querySelector('button')
      expect(button?.textContent?.trim()).toBe('더 보기')
      return button as HTMLButtonElement
    })
    const longBox = long?.querySelector('.kp-mem-claim-text')
    const briefBox = brief?.querySelector('.kp-mem-claim-text')
    expect(more.getAttribute('aria-expanded')).toBe('false')
    expect(document.getElementById(more.getAttribute('aria-controls') ?? '')).toBe(longBox)

    more.focus()
    expect(document.activeElement).toBe(more)
    fireEvent.click(more)

    await waitFor(() => expect(cells(table, 'Claim')[0]?.querySelector('.kp-mem-claim')?.getAttribute('data-open')).toBe('true'))
    expect(more.isConnected).toBe(true)
    expect(document.activeElement).toBe(more)
    expect(more.textContent?.trim()).toBe('접기')
    expect(more.getAttribute('aria-expanded')).toBe('true')
    expect(cells(table, 'Claim')[0]?.querySelector('.kp-mem-claim-text')).toBe(longBox)
    expect(cells(table, 'Claim')[1]?.querySelector('.kp-mem-claim-text')).toBe(briefBox)
  })

  it('opens one source-bound claim and leaves the other cut', async () => {
    layOutClaims()
    serveMemory(
      [ordinaryFact('a', 'a claim', 300)],
      [
        sourceBoundFact('a long first claim', 'docs/guides/operations.md'),
        sourceBoundFact('a long second claim', 'docs/guides/recovery.md'),
      ],
    )
    const { table } = await openTab('Source-Bound Memory Facts')
    await waitFor(() => expect(table.querySelectorAll('td[data-label="Claim"] button')).toHaveLength(2))

    const first = cells(table, 'Claim').find((cell) => cell.textContent?.includes('first'))
    fireEvent.click(first!.querySelector('button')!)

    await waitFor(() => expect(table.querySelectorAll('.kp-mem-claim[data-open="true"]')).toHaveLength(1))
    const opened = table.querySelector('.kp-mem-claim[data-open="true"]')
    expect(opened?.textContent).toContain('first')
    expect(table.querySelector('th[aria-sort="descending"]')?.textContent).toContain('First seen')
  })

  it('keeps a row with its fact when a search leaves fewer rows', async () => {
    serveMemory(
      [ordinaryFact('a', 'a claim', 300)],
      [
        sourceBoundFact('the first claim', 'docs/guides/operations.md'),
        sourceBoundFact('the second claim', 'docs/guides/recovery.md'),
      ],
    )
    const { view, table } = await openTab('Source-Bound Memory Facts')
    const rowOf = (word: string) => cells(table, 'Claim').find((cell) => cell.textContent?.includes(word))?.closest('tr')
    const second = rowOf('second')
    expect(second).toBeTruthy()

    fireEvent.input(view.getByLabelText('메모리 검색'), { target: { value: 'second' } })

    await waitFor(() => expect(cells(table, 'Claim')).toHaveLength(1))
    expect(rowOf('second')).toBe(second)
  })

  it('shows the claims of another keeper cut, whatever was opened before', async () => {
    layOutClaims()
    serveMemory([ordinaryFact('a', 'a long claim', 300)])
    const { view, table } = await openTab('Ordinary Memory Facts')
    fireEvent.click(await waitFor(() => {
      const button = cells(table, 'Claim')[0]?.querySelector('button')
      expect(button).toBeTruthy()
      return button as HTMLButtonElement
    }))
    await waitFor(() => expect(table.querySelector('.kp-mem-claim[data-open="true"]')).toBeTruthy())

    // The other keeper holds a fact of the same content, so of the same id.
    view.rerender(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="another-keeper" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(view.getByRole('button', { name: 'Dive · 상세' }))

    await waitFor(() => {
      const claim = view.container.querySelector('[aria-label="Ordinary Memory Facts"] .kp-mem-claim')
      expect(claim).toBeTruthy()
      expect(claim?.hasAttribute('data-open')).toBe(false)
    })
  })

  it('renders live compaction observations, multi-node category/merge graph, lineage badges, and structured activity cards', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: {
            present: true,
            revision: 48,
            snapshot_sha256: 'f'.repeat(64),
            updated_at: 1_794_700_000,
            facts: [
              {
                memory_id: digest('1'),
                claim: 'Stacked PR policy',
                category: 'validated_approach',
                origin: 'authored',
                first_seen: 1_794_600_000,
                last_seen: 1_794_700_000,
                basis: { kind: 'observed' },
                merged_from: [digest('a'), digest('b')],
                events: { retrieved_count: 5, revised_from: [], retracted_count: 0 },
              },
              {
                memory_id: digest('2'),
                claim: 'Additive wire contract',
                category: 'constraint',
                origin: 'authored',
                first_seen: 1_794_650_000,
                last_seen: 1_794_700_100,
                basis: { kind: 'derived', derivations: [{ rule_id: 'compat', premise_ids: [digest('1')] }] },
                merged_from: [],
                events: { retrieved_count: 2, revised_from: [], retracted_count: 0 },
              },
            ],
            support_invalidations: [],
          },
          source_bound: { present: false },
          events_unreadable_lines: 0,
          events_read_error: null,
        }, KEEPER))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { present: true, epoch_count: 5, archived_turns_count: 88, anchor_bytes: 4096, latest_epoch_id: 5, observations_count: 27, archived_epochs_through: null, covers_through_turn: 'turn-88', read_error: null },
          canonical_turns: { present: true, turn_count: 95, latest_turn_id: 'turn-95', compaction_watermark_seq: 88, compaction_watermark_epoch: 5, history_resets_count: 0, read_error: null },
          memory_digest: { present: true, revision: 48, digest_sha256: 'abc', bytes: 512, fact_count: 2, derived_count: 1 },
          librarian_molt: { writer_kind: 'writer', writer_state: 'open', pending_molt: null, pending_molt_categories: ['constraint'], available_acts: ['resume'] },
        }, KEEPER))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({
          returned: 1,
          undecodable_lines: 0,
          entries: [],
          activity: {
            events: [
              {
                identity: 'ev-merge-1',
                recorded_at: 1_794_690_000,
                revision: 45,
                kind: 'absorbed',
                before: [{ memory_id: digest('a'), claim: 'Raw A' }, { memory_id: digest('b'), claim: 'Raw B' }],
                after: [{ memory_id: digest('1'), claim: 'Stacked PR policy' }],
                reason: 'Consolidated two raw stack notes',
              },
            ],
            notes: [],
          },
        }, KEEPER))
      }
      return json({})
    }))

    const { view } = await openTab('Ordinary Memory Facts')
    expect(view.container.textContent).toContain('observations 27')
    expect(view.container.textContent).not.toContain('verified 0')
    expect(view.container.querySelector('[data-testid="keeper-mg-shell"]')).not.toBeNull()
    expect(view.container.querySelector('[data-testid="keeper-activity-cards"]')?.textContent).toContain('병합 흡수')
    expect(view.container.querySelector('[data-testid="keeper-activity-cards"]')?.textContent).toContain('Consolidated two raw stack notes')

    // Switch graph to Merge Pipeline tab
    fireEvent.click(view.container.querySelector('[data-testid="mg-tab-merge"]')!)
    await waitFor(() => expect(view.container.textContent).toContain('기억 병합 · 변천 파이프라인'))
  })

  it('keeps absorbed and retracted facts out of Merge Pipeline retained outputs and disables retract selection for them', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: {
            present: true,
            revision: 14,
            snapshot_sha256: 'c'.repeat(64),
            updated_at: 1_794_700_000,
            facts: [
              {
                memory_id: digest('c'),
                claim: 'Consolidated C',
                category: 'validated_approach',
                origin: 'authored',
                first_seen: 1_794_680_200,
                last_seen: 1_794_680_200,
                basis: { kind: 'observed' },
                merged_from: [digest('a'), digest('b')],
                events: { retrieved_count: 1, revised_from: [], retracted_count: 0 },
              },
            ],
            support_invalidations: [],
          },
          source_bound: { present: false },
          events_unreadable_lines: 0,
          events_read_error: null,
        }, KEEPER))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { ...currentCompaction, present: false },
          canonical_turns: { present: false },
          memory_digest: { present: false },
          librarian_molt: { writer_kind: 'writer', available_acts: [] },
        }, KEEPER))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({
          returned: 5,
          undecodable_lines: 0,
          entries: [],
          activity: {
            events: [
              { identity: 'ev-1', recorded_at: 1_794_680_000, revision: 10, kind: 'created', before: [], after: [{ memory_id: digest('a'), claim: 'Created A' }] },
              { identity: 'ev-2', recorded_at: 1_794_680_100, revision: 11, kind: 'created', before: [], after: [{ memory_id: digest('b'), claim: 'Created B' }] },
              {
                identity: 'ev-3',
                recorded_at: 1_794_680_200,
                revision: 12,
                kind: 'absorbed',
                before: [{ memory_id: digest('a'), claim: 'Created A' }, { memory_id: digest('b'), claim: 'Created B' }],
                after: [{ memory_id: digest('c'), claim: 'Consolidated C' }],
                reason: 'Merged A+B into C',
              },
              { identity: 'ev-4', recorded_at: 1_794_680_300, revision: 13, kind: 'created', before: [], after: [{ memory_id: digest('d'), claim: 'Created D' }] },
              { identity: 'ev-5', recorded_at: 1_794_680_400, revision: 14, kind: 'retracted', before: [{ memory_id: digest('d'), claim: 'Created D' }], after: [], reason: 'Retracted D' },
            ],
            notes: [],
          },
        }, KEEPER))
      }
      return json({})
    }))

    const { view } = await openTab('Ordinary Memory Facts')
    fireEvent.click(view.container.querySelector('[data-testid="mg-tab-merge"]')!)
    await waitFor(() => expect(view.container.textContent).toContain('기억 병합 · 변천 파이프라인'))

    const findNodeByText = (needle: string) =>
      [...view.container.querySelectorAll<SVGGElement>('[data-testid="mg-node"]')].find((n) =>
        (n.getAttribute('aria-label') ?? '').includes(needle) || (n.textContent ?? '').includes(needle),
      )

    // Retracted D must NOT offer '철회 대상 선택'
    const retractedNode = findNodeByText('Created D')
    expect(retractedNode).toBeDefined()
    retractedNode!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await waitFor(() => expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain(digest('d')))
    expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).not.toContain('철회 대상 선택')

    // Absorbed A must NOT offer '철회 대상 선택'
    const absorbedNode = findNodeByText('Created A')
    expect(absorbedNode).toBeDefined()
    absorbedNode!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await waitFor(() => expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain(digest('a')))
    expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).not.toContain('철회 대상 선택')

    // Live output C MUST offer '철회 대상 선택'
    const liveNode = findNodeByText('Consolidated C')
    expect(liveNode).toBeDefined()
    liveNode!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await waitFor(() => expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain(digest('c')))
    expect(view.container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('철회 대상 선택')
  })
})
