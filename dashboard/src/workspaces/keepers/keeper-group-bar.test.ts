import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  KeeperGroupBar,
  assignKeeperGroupApi,
  buildKeeperGroupSummaries,
  collapsedGroupNames,
  groupBarCollapsed,
} from './keeper-group-bar'
import type { KeeperRosterItem } from './types'

function makeKeeper(overrides: Partial<KeeperRosterItem>): KeeperRosterItem {
  return {
    name: 'keeper-a',
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    group: 'core',
    context_ratio: 0.2,
    context_tokens: 40_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 4,
    candle_balance_milli: '1000',
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
    ...overrides,
  }
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function isKeeperGroupsGraphqlUrl(url: string): boolean {
  return url.startsWith('/graphql?query=') && url.includes('operationName=DashboardShellGroupsQuery')
}

describe('KeeperGroupBar', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    groupBarCollapsed.value = false
    collapsedGroupNames.value = []
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    resetAuthStateForTests()
  })

  it('keeps named groups distinct from absence and includes configured-only members', () => {
    const keepers: KeeperRosterItem[] = [
      makeKeeper({ name: 'g', group: 'General' }),
      makeKeeper({ name: 'u', group: 'ungrouped', health: 'unhealthy' }),
      makeKeeper({ name: 'l', group: '미지정' }),
      makeKeeper({ name: 'none', group: null, last_failure: { cause: 'boom', at_unix: 1 } }),
    ]

    const summaries = buildKeeperGroupSummaries(keepers, [
      { group: 'research', keeper_count: 2, keepers: ['configured-only', 'g'] },
      { group: null, keeper_count: 1, keepers: ['none'] },
    ])
    expect(new Map(summaries.map((row) => [row.group, row.memberCount]))).toEqual(new Map([
      ['General', 1],
      ['ungrouped', 1],
      ['미지정', 1],
      ['research', 1],
      [null, 1],
    ]))
    expect(summaries.at(-1)).toMatchObject({ group: null, memberCount: 1, faultCount: 1 })
    expect(summaries.find(({ group }) => group === 'research')?.members).toEqual([])
  })

  it('filters by clicking group chips, persists collapse state, and updates keeper.group via CAS /api/v1/config/patch', async () => {
    const patchBodies: Record<string, unknown>[] = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isKeeperGroupsGraphqlUrl(url)) {
          return jsonResponse({
            data: {
              keeperGroups: {
                configuredKeeperNames: ['configured-only', 'sangsu', 'dreamer'],
                groups: [
                  { name: 'General', keepers: ['configured-only'] },
                  { name: 'ops', keepers: ['sangsu'] },
                  { name: null, keepers: ['dreamer'] },
                ],
              },
            },
          })
        }
        if (url.includes('/api/v1/config/schema')) {
          return jsonResponse({
            data: {
              target: 'keeper:sangsu',
              file_exists: true,
              file_sha256: 'sha-abc-123',
              categories: [{ id: 'keeper', title: 'Keeper', fields: [{
                table: 'keeper', key: 'group', full_key: 'keeper.group', type: 'string',
                reload_scope: 'next_turn', writable: true,
              }] }],
            },
          })
        }
        if (url.includes('/api/v1/config/patch') && init?.method === 'POST') {
          patchBodies.push(JSON.parse(String(init.body)))
          return jsonResponse({
            data: {
              applied: true,
              dry_run: false,
              target: 'keeper:sangsu',
              changed: true,
              before_sha256: 'sha-abc-123',
              new_sha256: 'sha-def-456',
              snapshot_id: 'snap-1',
              reload_scope: 'hot_reload',
              unified_diff: '',
              diff_hunks: [],
              validation_warnings: [],
            },
          })
        }
        return jsonResponse({})
      }),
    )

    const onSelectGroup = vi.fn()
    const onGroupAssigned = vi.fn()
    const keepers = [
      makeKeeper({ name: 'sangsu', group: 'ops' }),
      makeKeeper({ name: 'dreamer', group: null }),
    ]

    const view = render(
      html`
        <${KeeperGroupBar}
          keepers=${keepers}
          selectedGroup=${null}
          onSelectGroup=${onSelectGroup}
          activeKeeper=${keepers[0]!}
          onGroupAssigned=${onGroupAssigned}
        />
      `,
    )

    // Click ops group chip -> filters roster
    const opsBtn = view.getByTestId('kgb-group-ops').querySelector('.kgb-chip-btn') as HTMLButtonElement
    fireEvent.click(opsBtn)
    expect(onSelectGroup).toHaveBeenCalledWith({ group: 'ops' })
    fireEvent.click(view.getByTestId('kgb-unassigned').querySelector('.kgb-chip-btn')!)
    expect(onSelectGroup).toHaveBeenCalledWith({ group: null })
    await view.findByTestId('kgb-group-General')

    // Toggle collapse persists to localStorage
    fireEvent.click(view.getByTestId('kgb-toggle'))
    expect(window.localStorage.getItem('masc:keepers:group-bar-collapsed:v2')).toBe('true')
    fireEvent.click(view.getByTestId('kgb-toggle'))

    // Inline "그룹 지정" submits CAS POST /api/v1/config/patch
    fireEvent.click(view.getByTestId('kgb-assign-toggle'))
    const input = view.container.querySelector('#kgb-group-input') as HTMLInputElement
    fireEvent.input(input, { target: { value: ' General ' } })
    fireEvent.click(view.getByTestId('kgb-assign-save'))

    await waitFor(() => {
      expect(patchBodies).toHaveLength(1)
    })
    expect(patchBodies[0]).toMatchObject({
      target: 'keeper:sangsu',
      expected_sha256: 'sha-abc-123',
      dry_run: false,
      changes: [
        {
          op: 'set_string',
          table: 'keeper',
          key: 'group',
          full_key: 'keeper.group',
          value: 'General',
        },
      ],
    })
    expect(patchBodies[0]).not.toHaveProperty('keeper_name')
    expect(onGroupAssigned).toHaveBeenCalledTimes(1)
    await expect(assignKeeperGroupApi('sangsu', '   ')).resolves.toEqual({ ok: true })
    expect(patchBodies[1]?.changes).toEqual([
      { op: 'remove', table: 'keeper', key: 'group', full_key: 'keeper.group' },
    ])
  })

  it('refreshes configured-only members while the Shell still shows its previous snapshot', async () => {
    let groups: ReadonlyArray<{ readonly name: string | null; readonly keepers: readonly string[] }> = [
      { name: 'old', keepers: ['deleted'] },
    ]
    const staleShell = [{ group: 'old', keeper_count: 1, keepers: ['deleted'] }]
    const fetchMock = vi.fn(async (input: RequestInfo | URL) =>
      isKeeperGroupsGraphqlUrl(String(input))
        ? jsonResponse({
            data: {
              keeperGroups: {
                configuredKeeperNames: groups.flatMap((group) => group.keepers),
                groups,
              },
            },
          })
        : jsonResponse({ groups: staleShell }))
    vi.stubGlobal('fetch', fetchMock)
    const renderBar = (groupsRevision: number) => html`
      <${KeeperGroupBar}
        keepers=${[]}
        groupsRevision=${groupsRevision}
        selectedGroup=${null}
        onSelectGroup=${vi.fn()}
        activeKeeper=${null}
      />
    `
    const view = render(renderBar(0))
    await view.findByTestId('kgb-group-old')
    groups = [{ name: 'current', keepers: ['new'] }]
    view.rerender(renderBar(1))
    await view.findByTestId('kgb-group-current')
    expect(view.queryByTestId('kgb-group-old')).toBeNull()
    const calledUrls = fetchMock.mock.calls.map(([input]) => String(input))
    expect(calledUrls).toHaveLength(2)
    expect(calledUrls.every(isKeeperGroupsGraphqlUrl)).toBe(true)
  })

  it('aborts group assignment without sending patch when schema fetch fails and surfaces group load errors', async () => {
    const patchCalls = vi.fn()
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isKeeperGroupsGraphqlUrl(url)) {
          return jsonResponse({ error: 'group inventory unavailable' }, 503)
        }
        if (url.includes('/api/v1/config/schema')) {
          return jsonResponse({ error: 'schema unavailable' }, 500)
        }
        if (url.includes('/api/v1/config/patch')) {
          patchCalls()
          return jsonResponse({})
        }
        return jsonResponse({})
      }),
    )

    const keepers = [makeKeeper({ name: 'sangsu', group: 'General' })]
    const view = render(
      html`
        <${KeeperGroupBar}
          keepers=${keepers}
          selectedGroup=${null}
          onSelectGroup=${vi.fn()}
          activeKeeper=${keepers[0]!}
        />
      `,
    )

    await waitFor(() => {
      expect(view.getByTestId('kgb-groups-error')).toBeTruthy()
    })

    fireEvent.click(view.getByTestId('kgb-assign-toggle'))
    const input = view.container.querySelector('#kgb-group-input') as HTMLInputElement
    fireEvent.input(input, { target: { value: 'ops' } })
    fireEvent.click(view.getByTestId('kgb-assign-save'))

    await waitFor(() => {
      expect(view.getByTestId('kgb-assign-status').textContent).toContain('설정 스키마 조회 실패')
    })
    expect(patchCalls).not.toHaveBeenCalled()
  })

  it('hides group assignment for Admin when activeKeeper is a Person Keeper (D4)', () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => jsonResponse({ data: { keeperGroups: { groups: [], configuredKeeperNames: [] } } })),
    )
    const personKeeper = makeKeeper({
      name: 'alice-personal',
      group: null,
      ownership: { kind: 'person', ownerAccountId: 'acct-alice' },
    })
    const view = render(
      html`
        <${KeeperGroupBar}
          keepers=${[personKeeper]}
          selectedGroup=${null}
          onSelectGroup=${vi.fn()}
          activeKeeper=${personKeeper}
        />
      `,
    )
    expect(view.queryByTestId('kgb-assign-toggle')).toBeNull()
  })
})
