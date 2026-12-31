// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, waitFor } from '@testing-library/react'
import { renderInShell } from '../../test-support/relay-shell'
import { h } from '../../lib/html'
import { resetAuthStateForTests, resetObserverStateForTests } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { MergedActivityPanel } from './merged-activity-panel'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'content-type': 'application/json' },
  })
}

function variablesOf(input: RequestInfo | URL, init?: RequestInit): Record<string, unknown> {
  const queryVars = new URL(String(input), 'http://localhost').searchParams.get('variables')
  return queryVars !== null
    ? JSON.parse(queryVars) as Record<string, unknown>
    : (JSON.parse(String(init?.body ?? '{}')) as { variables?: Record<string, unknown> }).variables ?? {}
}

function activityPage(name: string, {
  next = true,
  fieldsJson = '{}',
  cursor = name,
  total = 2,
  degradedSources = ['external_activity:window_truncated'],
}: {
  next?: boolean
  fieldsJson?: string
  cursor?: string
  total?: number
  degradedSources?: readonly string[]
} = {}): Response {
  return jsonResponse({
    data: {
      mergedActivityConnection: {
        generatedAt: 1_760_000_100, totalLoaded: total,
        edges: [{
          cursor,
          node: {
            __typename: 'MergedActivityEntry',
            entryId: cursor, source: 'CONNECTOR', severity: 'INFO', observedAt: 1_760_000_090,
            keeper: null, title: 'row ' + name, detailCode: null, correlationId: null, routeHref: null,
            fieldsJson,
          },
        }],
        pageInfo: { hasNextPage: next, endCursor: cursor },
        sourceCounts: [{ source: 'CONNECTOR', count: total }],
        degradedSources,
      },
    },
  })
}

describe('MergedActivityPanel', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('renders unified entries, degraded-source notices, source filters, and Relay cursor pagination', async () => {
    const requests: Record<string, unknown>[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = String(input)
      if (!url.includes('MergedActivityRelay')) return jsonResponse({})
      const vars = variablesOf(input, init)
      requests.push(vars)
      const isForkOnly = Array.isArray(vars.sources) && vars.sources[0] === 'FORK_WALK'
      const isSecondPage = vars.after === 'cur-1'
      return jsonResponse({
        data: {
          mergedActivityConnection: {
            generatedAt: 1_760_000_100,
            totalLoaded: isForkOnly ? 0 : 2,
            edges: isForkOnly
              ? []
              : isSecondPage
              ? [
                  {
                    cursor: 'cur-2',
                    node: {
                      __typename: 'MergedActivityEntry',
                      entryId: 'wh:1',
                      source: 'PATCHBAY_ADDON',
                      severity: 'WARN',
                      observedAt: 1_760_000_050,
                      keeper: null,
                      title: 'github-pr (webhook_rejected/rejected)',
                      detailCode: 'signature_invalid',
                      correlationId: 'webhook:abc123',
                      routeHref: '#/lanes/addons/github-pr',
                      fieldsJson: JSON.stringify({ service: 'webhook', state: 'rejected' }),
                    },
                  },
                ]
              : [
                  {
                    cursor: 'cur-1',
                    node: {
                      __typename: 'MergedActivityEntry',
                      entryId: 'conn:1',
                      source: 'CONNECTOR',
                      severity: 'INFO',
                      observedAt: 1_760_000_090,
                      keeper: 'sangsu',
                      title: 'discord · general (message/received)',
                      detailCode: null,
                      correlationId: null,
                      routeHref: '#/keepers/sangsu',
                      fieldsJson: JSON.stringify({ service: 'discord', state: 'received' }),
                    },
                  },
                ],
            pageInfo: {
              hasNextPage: !isSecondPage && !isForkOnly,
              endCursor: isForkOnly ? null : isSecondPage ? 'cur-2' : 'cur-1',
            },
            sourceCounts: isForkOnly
              ? [
                  { source: 'CONNECTOR', count: 0 },
                  { source: 'FORK_WALK', count: 0 },
                  { source: 'PATCHBAY_ADDON', count: 0 },
                  { source: 'HITL', count: 0 },
                ]
              : [
                  { source: 'CONNECTOR', count: 1 },
                  { source: 'FORK_WALK', count: 0 },
                  { source: 'PATCHBAY_ADDON', count: 1 },
                  { source: 'HITL', count: 0 },
                ],
            degradedSources: ['fork_walk:admin_required', 'external_activity:window_truncated'],
          },
        },
      })
    })

    const view = renderInShell(h(MergedActivityPanel, {}))

    await waitFor(() => {
      expect(view.getAllByTestId('merged-activity-row')).toHaveLength(1)
      expect(view.getByTestId('merged-source-CONNECTOR').textContent).toContain('(1)')
    })
    expect(view.getByTestId('merged-activity-degraded').textContent).toContain('Fork·Walk는 운영자만 볼 수 있습니다')
    expect(view.getByTestId('merged-activity-degraded').textContent).toContain('최근 100건까지 보입니다')
    expect(view.getByText('discord · general (message/received)')).toBeTruthy()

    await act(async () => {
      fireEvent.click(view.getByTestId('merged-activity-load-more'))
    })
    await waitFor(() => {
      expect(view.getAllByTestId('merged-activity-row')).toHaveLength(2)
    })
    expect(requests.at(-1)?.after).toBe('cur-1')

    await act(async () => {
      fireEvent.click(view.getByTestId('merged-source-FORK_WALK'))
    })
    await waitFor(() => {
      expect(requests.at(-1)?.sources).toEqual(['FORK_WALK'])
      expect(view.getByTestId('merged-activity-empty')).toBeTruthy()
    })
    // Unfiltered counts from the ALL view must stay intact while a source tab is selected.
    expect(view.getByTestId('merged-source-ALL').textContent).toContain('(2)')
    expect(view.getByTestId('merged-source-CONNECTOR').textContent).toContain('(1)')
  })

  it('never labels rows from a previous filter as the answer to a failed read', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const vars = variablesOf(input, init)
      return vars.sources
        ? jsonResponse({ errors: [{ message: 'source unavailable' }], data: null })
        : activityPage('old')
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    await view.findByText('row old')
    fireEvent.click(view.getByTestId('merged-source-FORK_WALK'))
    await view.findByTestId('merged-activity-error')
    expect(view.queryByTestId('merged-activity-row')).toBeNull()
    expect(view.queryByTestId('merged-activity-load-more')).toBeNull()
    expect(view.queryByTestId('merged-activity-empty')).toBeNull()
    expect(view.queryByTestId('merged-activity-degraded')).toBeNull()
  })

  it.each([
    { sourceCounts: null },
    { degradedSources: null },
    { edges: null },
    { edges: [null] },
    { edges: [{ node: null, cursor: 'broken' }] },
    ...['keeper', 'detailCode', 'correlationId', 'routeHref'].map(field => ({ field })),
  ])('keeps malformed data inside the feed and can retry (%j)', async invalid => {
    let broken = true
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      if (!broken) return activityPage('recovered', { next: false })
      const body = await activityPage('broken').json()
      const connection = body.data.mergedActivityConnection
      if ('field' in invalid) connection.edges[0].node[invalid.field] = { bad: true }
      else Object.assign(connection, invalid)
      return jsonResponse(body)
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    await view.findByTestId('merged-activity-error')
    expect(view.queryByTestId('merged-activity-row')).toBeNull()
    expect(view.queryByTestId('merged-activity-empty')).toBeNull()
    broken = false
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await view.findByText('row recovered')
    expect(view.queryByTestId('merged-activity-error')).toBeNull()
  })

  it('shows invalid detail only on the affected row', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => activityPage('detail', { next: false, fieldsJson: '{' }))
    const view = renderInShell(h(MergedActivityPanel, {}))
    await view.findByText('row detail')
    expect(view.queryByRole('alert')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '세부' }))
    expect(view.getByRole('alert')).toBeTruthy()
    expect(view.getByText('row detail')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '접기' }))
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('hides earlier rows, counts and detail on a same-session authorization refusal', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const vars = variablesOf(input, init)
      return vars.after
        ? jsonResponse({ data: null, errors: [{ message: 'access changed', extensions: { code: 'FORBIDDEN' } }] })
        : activityPage('visible')
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    fireEvent.click(await view.findByRole('button', { name: '세부' }))
    expect(view.getByTestId('merged-activity-detail-payload')).toBeTruthy()
    fireEvent.click(view.getByTestId('merged-activity-load-more'))
    await view.findByTestId('merged-activity-error')
    await waitFor(() => expect(view.getByTestId('merged-source-ALL').textContent).not.toContain('(2)'))
    expect(view.queryByTestId('merged-activity-detail-payload')).toBeNull()
    expect(view.queryByTestId('merged-activity-row')).toBeNull()
    expect(view.queryByTestId('merged-activity-load-more')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await view.findByText('row visible')
  })

  it('keeps earlier edges on a later error, then retries that cursor once', async () => {
    const pages: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const vars = variablesOf(input, init)
      if (!vars.after) return activityPage('first')
      pages.push(vars.after)
      return pages.length === 1
        ? jsonResponse({ errors: [{ message: 'more unavailable' }], data: null })
        : activityPage('second', { next: false })
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    fireEvent.click(await view.findByTestId('merged-activity-load-more'))
    await view.findByTestId('merged-activity-error')
    expect(view.getByText('row first')).toBeTruthy()
    fireEvent.click(view.getByTestId('merged-activity-load-more'))
    await view.findByText('row second')
    expect(view.getByText('row first')).toBeTruthy()
    expect(pages).toEqual(['first', 'first'])
    expect(view.queryByTestId('merged-activity-error')).toBeNull()
    expect(view.queryByTestId('merged-activity-load-more')).toBeNull()
  })

  it.each(['same', 'changed'])('cancels late pages on refresh with a %s cursor', async mode => {
    let reads = 0
    const pending: ((r: Response) => void)[] = []
    const signals: (AbortSignal | null | undefined)[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const vars = variablesOf(input, init)
      if (vars.after) {
        signals.push(init?.signal)
        return new Promise<Response>(resolve => { pending.push(resolve) })
      }
      reads += 1
      return activityPage('first-' + reads, {
        cursor: mode === 'same' ? 'common' : String(reads),
        total: 12,
        degradedSources: [],
      })
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    fireEvent.click(await view.findByTestId('merged-activity-load-more'))
    await waitFor(() => expect(pending).toHaveLength(1))
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await view.findByText('row first-2')
    await act(async () => { pending[0]!(activityPage('late', { next: false, total: 9 })) })
    expect(view.getByTestId('merged-source-ALL').textContent).toContain('(12)')
    expect(view.queryByTestId('merged-activity-degraded')).toBeNull()
    expect(view.queryByText('row first-1')).toBeNull()
    expect(view.queryByText('row late')).toBeNull()
    expect(view.getAllByTestId('merged-activity-row')).toHaveLength(1)
    expect(view.getByTestId('merged-activity-load-more')).toBeTruthy()
    expect(signals[0]?.aborted).toBe(true)
  })

  it('scopes pagination and counts to the submitted search, Keeper and session', async () => {
    const pages: Record<string, unknown>[] = []
    let phase = 'start'
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const vars = variablesOf(input, init)
      pages.push(vars)
      if (vars.after) return activityPage('tail', { next: false })
      return activityPage(phase)
    })
    const view = renderInShell(h(MergedActivityPanel, {}))
    await view.findByText('row start')
    phase = 'filtered'
    fireEvent.input(view.getByLabelText('Keeper 필터'), { target: { value: ' atlas ' } })
    fireEvent.input(view.getByLabelText('활동 기록 검색'), { target: { value: ' Case ' } })
    fireEvent.click(view.getByRole('button', { name: '찾기' }))
    await view.findByText('row filtered')
    expect(view.queryByText('row start')).toBeNull()
    fireEvent.click(view.getByTestId('merged-activity-load-more'))
    await view.findByText('row tail')
    expect(pages.at(-1)).toMatchObject({ keeper: 'atlas', search: 'Case', after: 'filtered', sources: null })
    phase = 'new-session'
    await act(async () => { bumpSessionEpoch() })
    await view.findByText('row new-session')
    expect(view.queryByText('row filtered')).toBeNull()
    expect(view.queryByText('row tail')).toBeNull()
    expect(view.getAllByTestId('merged-activity-row')).toHaveLength(1)
  })

  it('virtualizes a 500-entry activity feed to visible rows plus overscan while preserving detail expansion and scrolling', async () => {
    const total = 500
    const edges = Array.from({ length: total }, (_, index) => ({
      cursor: `cur-${index}`,
      node: {
        __typename: 'MergedActivityEntry',
        entryId: `entry-${index}`,
        source: 'CONNECTOR',
        severity: 'INFO',
        observedAt: 1_760_000_000 - index,
        keeper: 'sangsu',
        title: `Activity row ${index}`,
        detailCode: null,
        correlationId: null,
        routeHref: null,
        fieldsJson: JSON.stringify({ index, state: 'ok' }),
      },
    }))

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = String(input)
      if (!url.includes('MergedActivityRelay')) return jsonResponse({})
      return jsonResponse({
        data: {
          mergedActivityConnection: {
            generatedAt: 1_760_000_100,
            totalLoaded: total,
            edges,
            pageInfo: { hasNextPage: false, endCursor: `cur-${total - 1}` },
            sourceCounts: [{ source: 'CONNECTOR', count: total }],
            degradedSources: [],
          },
        },
      })
    })

    const view = renderInShell(
      h('div', { className: 'ap-main' }, h(MergedActivityPanel, {})),
    )
    await view.findByText('Activity row 0')

    const scroller = view.getByTestId('merged-activity-list').querySelector<HTMLElement>('.vlist')!
    const outerMain = view.container.querySelector<HTMLElement>('.ap-main')!
    expect(scroller.getAttribute('data-scroll-parent')).toBe('true')
    expect(scroller.style.height).toBe('')
    expect(scroller.querySelector('.vlist-inner')?.getAttribute('role')).toBe('presentation')

    const initialRows = view.getAllByTestId('merged-activity-row')
    expect(initialRows.length).toBeGreaterThan(0)
    expect(initialRows.length).toBeLessThan(40)
    expect(view.queryByText('Activity row 300')).toBeNull()
    const firstListItem = scroller.querySelector<HTMLElement>('[role="listitem"][data-index="0"]')!
    expect(firstListItem.getAttribute('aria-setsize')).toBe('500')
    expect(firstListItem.getAttribute('aria-posinset')).toBe('1')

    // Focus row 0's button and expand row 1, then scroll deep via outer `.ap-main` (no nested scroll).
    const row0Btn = firstListItem.querySelector<HTMLButtonElement>('button')!
    row0Btn.focus()
    fireEvent.focus(row0Btn)
    const row1Btn = scroller.querySelector<HTMLButtonElement>('[role="listitem"][data-index="1"] button')!
    fireEvent.click(row1Btn)
    expect(view.getByTestId('merged-activity-detail-payload')).toBeTruthy()

    Object.defineProperty(outerMain, 'clientHeight', { value: 480, configurable: true })
    Object.defineProperty(outerMain, 'scrollHeight', { value: total * 52, configurable: true })
    outerMain.scrollTop = 300 * 52
    fireEvent.scroll(outerMain)

    await waitFor(() => {
      expect(view.queryByText('Activity row 300')).toBeTruthy()
    })
    const scrolledRows = view.getAllByTestId('merged-activity-row')
    expect(scrolledRows.length).toBeLessThan(40)
    const row300 = scroller.querySelector<HTMLElement>('[role="listitem"][data-index="300"]')!
    expect(row300.getAttribute('aria-setsize')).toBe('500')
    expect(row300.getAttribute('aria-posinset')).toBe('301')
    // Focused row 0 and expanded row 1 stay mounted via VirtualList rangeExtractor while scrolled away.
    expect(scroller.querySelector('[role="listitem"][data-index="0"]')).not.toBeNull()
    expect(view.getByTestId('merged-activity-detail-payload')).toBeTruthy()
  })

  it('uses outer scrollParent with natural non-clipping height for short and expanded activity lists', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => activityPage('single', { next: false, total: 1 }))
    const view = renderInShell(h('div', { className: 'ap-main' }, h(MergedActivityPanel, {})))
    await view.findByText('row single')

    const scroller = view.getByTestId('merged-activity-list').querySelector<HTMLElement>('.vlist')!
    expect(scroller.getAttribute('data-scroll-parent')).toBe('true')
    expect(scroller.style.height).toBe('')

    // Expanding detail never clips inside a fixed inner height box.
    fireEvent.click(view.getByRole('button', { name: '세부' }))
    expect(scroller.style.height).toBe('')
    expect(view.getByTestId('merged-activity-detail-payload')).toBeTruthy()
  })
})
