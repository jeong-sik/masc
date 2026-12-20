// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { resetAuthStateForTests, resetObserverStateForTests } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { MergedActivityPanel } from './merged-activity-panel'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'content-type': 'application/json' },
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
      if (!url.includes('MergedActivityRelayQuery')) return jsonResponse({})
      const parsedUrl = new URL(url, 'http://localhost')
      const queryVars = parsedUrl.searchParams.get('variables')
      const vars =
        queryVars !== null
          ? (JSON.parse(queryVars) as Record<string, unknown>)
          : ((JSON.parse(String(init?.body ?? '{}')) as { variables?: Record<string, unknown> })
              .variables ?? {})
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
                      entryId: 'wh:1',
                      source: 'PATCHBAY_ADDON',
                      severity: 'WARN',
                      observedAt: 1_760_000_050,
                      keeper: null,
                      title: '웹훅 · github-pr (webhook_rejected/rejected)',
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
              hasNextPage: !isSecondPage,
              endCursor: isSecondPage ? 'cur-2' : 'cur-1',
            },
            sourceCounts: isForkOnly
              ? [
                  { source: 'CONNECTOR', count: 0 },
                  { source: 'FORK_WALK', count: 0 },
                  { source: 'PATCHBAY_ADDON', count: 0 },
                  { source: 'HITL', count: 0 },
                  { source: 'SYSTEM_LOG', count: 0 },
                ]
              : [
                  { source: 'CONNECTOR', count: 1 },
                  { source: 'FORK_WALK', count: 0 },
                  { source: 'PATCHBAY_ADDON', count: 1 },
                  { source: 'HITL', count: 0 },
                  { source: 'SYSTEM_LOG', count: 0 },
                ],
            degradedSources: ['system_log:admin_required', 'external_activity:window_truncated'],
          },
        },
      })
    })

    const view = render(h(MergedActivityPanel, {}))

    await waitFor(() => {
      expect(view.getAllByTestId('merged-activity-row')).toHaveLength(1)
    })
    expect(view.getByTestId('merged-activity-degraded').textContent).toContain('관리자 권한 필요')
    expect(view.getByTestId('merged-activity-degraded').textContent).toContain('최근 100건 창만 표시됨')
    expect(view.getByText('discord · general (message/received)')).toBeTruthy()
    expect(view.getByTestId('merged-source-CONNECTOR').textContent).toContain('(1)')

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
})
