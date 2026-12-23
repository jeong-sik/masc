// @vitest-environment happy-dom
import { graphqlOperation } from '../../test-support/graphql-request'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { resetAuthStateForTests, resetObserverStateForTests } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { KeeperForksFleetStrip } from './keeper-forks-fleet-strip'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'content-type': 'application/json' },
  })
}

describe('KeeperForksFleetStrip', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('reads when it is opened, renders fleet totals, degraded keepers and jump links, and switches view mode', async () => {
    const requests: Record<string, unknown>[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = String(input)
      if (graphqlOperation(url, init) !== 'KeeperForksFleetRelayQuery') return jsonResponse({})
      const parsedUrl = new URL(url, 'http://localhost')
      const queryVars = parsedUrl.searchParams.get('variables')
      const vars =
        queryVars !== null
          ? (JSON.parse(queryVars) as Record<string, unknown>)
          : ((JSON.parse(String(init?.body ?? '{}')) as { variables?: Record<string, unknown> })
              .variables ?? {})
      requests.push(vars)
      return jsonResponse({
        data: {
          keeperForksFleet: {
            sampledAt: 1_760_000_200,
            totalOccupied: 2,
            totalWaiting: 1,
            totalAwaitingHandoff: 1,
            totalHeldDestinations: 1,
            keepers: [
              {
                keeper: 'sangsu',
                journal: 'present',
                occupied: 2,
                waiting: 1,
                awaitingSnapshot: 0,
                awaitingHandoff: 1,
                heldDestinations: 1,
                totalOutstanding: 3,
                firstWaitingAt: 1_760_000_120,
                rows: [
                  {
                    forkId: 'fork-1',
                    ticket: '101',
                    sequence: null,
                    kind: 'thought',
                    phase: 'running',
                    result: null,
                    taskId: 'task-1',
                    installation: null,
                    held: true,
                    createdAt: 1_760_000_100,
                    settledAt: null,
                    joinedAt: null,
                    claimCount: 1,
                  },
                ],
              },
            ],
            degradedKeepers: ['journal_unavailable:ghost'],
          },
        },
      })
    })

    const view = render(h(KeeperForksFleetStrip, {}))
    expect(requests).toEqual([])
    fireEvent.click(view.getByRole('button', { name: 'Fork·Walk 현황' }))

    await waitFor(() => {
      expect(view.getAllByTestId('keeper-forks-fleet-card')).toHaveLength(1)
    })
    expect(view.container.querySelector('[style]')).toBeNull()
    expect(view.getByTestId('forks-fleet-stat-occupied').textContent).toContain('2')
    expect(view.getByTestId('forks-fleet-stat-waiting').textContent).toContain('1')
    expect(view.getByTestId('forks-fleet-stat-handoff').textContent).toContain('1')
    expect(view.getByTestId('forks-fleet-stat-held').textContent).toContain('1')
    expect(view.getByTestId('keeper-forks-fleet-degraded').textContent).toContain('journal_unavailable:ghost')
    expect(view.getByTestId('forks-fleet-link-sangsu').getAttribute('href')).toBe('#/keepers/sangsu')

    await act(async () => {
      fireEvent.click(view.getByTestId('forks-fleet-view-OUTSTANDING'))
    })
    await waitFor(() => {
      expect(requests.at(-1)?.view).toBe('OUTSTANDING')
    })
  })

  it('shows an explicit error alert when the GraphQL query fails', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      return new Response(JSON.stringify({ errors: [{ message: 'Cannot query field keeperForksFleet' }] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    })

    const view = render(h(KeeperForksFleetStrip, {}))
    fireEvent.click(view.getByRole('button', { name: 'Fork·Walk 현황' }))
    await waitFor(() => {
      expect(view.getByTestId('keeper-forks-fleet-error').textContent).toContain('Cannot query field keeperForksFleet')
    })
  })
})
