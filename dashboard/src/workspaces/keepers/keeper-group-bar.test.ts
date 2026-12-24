import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import type { ConfigSchemaData } from '../../api/config-schema'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  KeeperGroupBar,
  assignKeeperGroupApi,
  buildKeeperGroupSummaries,
  collapsedGroupNames,
  groupBarCollapsed,
  type GroupAssignmentTransport,
} from './keeper-group-bar'
import type { GroupSettingsTransport } from './keeper-group-settings'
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
    attention: { state: 'clear' },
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
  return url.startsWith('/graphql?query=') && graphqlOperation(url) === 'DashboardShellGroupsQuery'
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
      makeKeeper({
        name: 'none',
        group: null,
        attention: { state: 'blocked', summary: 'boom' },
        last_failure: { cause: 'boom', at_unix: 1 },
      }),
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

  it('filters by clicking group chips, persists collapse state, and assigns the group through setKeeperGroup', async () => {
    const setKeeperGroup = vi.fn(async (_keeperName: string, groupId: string | null) =>
      ok({ kind: 'updated' as const, keeperName: 'sangsu', groupId }))
    const saveGroup = vi.fn()
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) =>
        isKeeperGroupsGraphqlUrl(String(input))
          ? jsonResponse({
            data: {
              keeperGroups: {
                __typename: 'KeeperGroupsSnapshot',
                configuredKeeperNames: ['configured-only', 'sangsu', 'dreamer'],
                groups: [
                  { name: 'General', keepers: ['configured-only'] },
                  { name: 'ops', keepers: ['sangsu'] },
                  { name: null, keepers: ['dreamer'] },
                ],
              },
            },
          })
          : jsonResponse({})),
    )

    const onSelectGroup = vi.fn()
    const onGroupAssigned = vi.fn()
    const keepers = [
      makeKeeper({ name: 'sangsu', group: 'ops' }),
      makeKeeper({ name: 'dreamer', group: null }),
    ]
    const assignTransport: GroupAssignmentTransport = { setKeeperGroup, saveGroup }

    const view = render(
      html`
        <${KeeperGroupBar}
          keepers=${keepers}
          selectedGroup=${null}
          onSelectGroup=${onSelectGroup}
          activeKeeper=${keepers[0]!}
          onGroupAssigned=${onGroupAssigned}
          assignTransport=${assignTransport}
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

    // Inline "그룹 지정" goes through the server's setKeeperGroup path with the trimmed id
    fireEvent.click(view.getByTestId('kgb-assign-toggle'))
    const input = view.container.querySelector('#kgb-group-input') as HTMLInputElement
    fireEvent.input(input, { target: { value: ' general ' } })
    fireEvent.click(view.getByTestId('kgb-assign-save'))

    await waitFor(() => {
      expect(setKeeperGroup).toHaveBeenCalledTimes(1)
    })
    expect(setKeeperGroup).toHaveBeenCalledWith('sangsu', 'general')
    expect(saveGroup).not.toHaveBeenCalled()
    expect(view.getByTestId('kgb-assign-status').textContent).toBe('sangsu → general 저장됨')
    expect(onGroupAssigned).toHaveBeenCalledTimes(1)

    // A blank input removes the Keeper from its group
    await expect(assignKeeperGroupApi('sangsu', '   ', assignTransport)).resolves.toEqual({
      ok: true,
      createdGroupId: null,
    })
    expect(setKeeperGroup).toHaveBeenLastCalledWith('sangsu', null)
    expect(saveGroup).not.toHaveBeenCalled()
  })

  it('creates the group when the server says it is missing, then assigns the Keeper to it', async () => {
    const setKeeperGroup = vi.fn<NonNullable<GroupAssignmentTransport['setKeeperGroup']>>()
      .mockResolvedValueOnce(ok({ kind: 'group_not_found' as const, reason: 'group review not found' }))
      .mockResolvedValueOnce(ok({ kind: 'updated' as const, keeperName: 'sangsu', groupId: 'review' }))
    const saveGroup = vi.fn(async () =>
      ok({
        kind: 'saved' as const,
        group: {
          id: 'review',
          name: 'review',
          description: '',
          instructions: '',
          goals: [],
          members: [],
          requiredIdentities: [],
          outJacks: [],
          checks: [],
          checkRuns: null,
        },
      }))

    await expect(assignKeeperGroupApi('sangsu', ' review ', { setKeeperGroup, saveGroup })).resolves.toEqual({
      ok: true,
      createdGroupId: 'review',
    })
    expect(setKeeperGroup.mock.calls).toEqual([['sangsu', 'review'], ['sangsu', 'review']])
    expect(saveGroup).toHaveBeenCalledTimes(1)
    expect(saveGroup).toHaveBeenCalledWith({
      id: 'review',
      createOnly: true,
      name: 'review',
      description: '',
      instructions: '',
      goals: [],
    })
  })

  it('reports why the group could not be created and does not assign the Keeper', async () => {
    const setKeeperGroup = vi.fn(async () =>
      ok({ kind: 'group_not_found' as const, reason: 'group review not found' }))
    const saveGroup = vi.fn(async () => ok({ kind: 'authority_denied' as const, reason: 'admin only' }))

    await expect(assignKeeperGroupApi('sangsu', 'review', { setKeeperGroup, saveGroup })).resolves.toEqual({
      ok: false,
      message: '그룹 review 생성 실패: admin only',
    })
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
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
                __typename: 'KeeperGroupsSnapshot',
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

  it("shows the server's refusal for an invalid id, creates no group, and surfaces group load errors", async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) =>
        isKeeperGroupsGraphqlUrl(String(input))
          ? jsonResponse({ error: 'group inventory unavailable' }, 503)
          : jsonResponse({})),
    )
    const setKeeperGroup = vi.fn(async () =>
      ok({ kind: 'validation_failure' as const, reason: 'groupId must be a slug' }))
    const saveGroup = vi.fn()

    const keepers = [makeKeeper({ name: 'sangsu', group: 'General' })]
    const view = render(
      html`
        <${KeeperGroupBar}
          keepers=${keepers}
          selectedGroup=${null}
          onSelectGroup=${vi.fn()}
          activeKeeper=${keepers[0]!}
          assignTransport=${{ setKeeperGroup, saveGroup }}
        />
      `,
    )

    await waitFor(() => {
      expect(view.getByTestId('kgb-groups-error')).toBeTruthy()
    })

    fireEvent.click(view.getByTestId('kgb-assign-toggle'))
    const input = view.container.querySelector('#kgb-group-input') as HTMLInputElement
    fireEvent.input(input, { target: { value: 'Not A Slug' } })
    fireEvent.click(view.getByTestId('kgb-assign-save'))

    await waitFor(() => {
      expect(view.getByTestId('kgb-assign-status').textContent).toContain('그룹 지정 실패: groupId must be a slug')
    })
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
    expect(saveGroup).not.toHaveBeenCalled()
  })

  it('hides group assignment for Admin when activeKeeper is a Person Keeper (D4)', () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => jsonResponse({ data: { keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: [] } } })),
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

  it('opens a named group settings from its chip and closes them again', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) =>
        isKeeperGroupsGraphqlUrl(String(input))
          ? jsonResponse({
            data: {
              keeperGroups: {
                configuredKeeperNames: ['dreamer', 'sangsu'],
                groups: [
                  { name: 'ops', keepers: ['sangsu'] },
                  { name: null, keepers: ['dreamer'] },
                ],
              },
            },
          })
          : jsonResponse({})),
    )
    const schema: ConfigSchemaData = {
      target: 'group:ops',
      keeper: null,
      file_exists: true,
      file_sha256: 'sha-1',
      categories: [
        {
          id: 'keepers_autonomy',
          title: 'Keepers & Autonomy',
          field_count: 1,
          fields: [
            {
              table: 'group',
              key: 'name',
              full_key: 'group.name',
              env: null,
              entity: null,
              current_value: 'Operations',
              default_value: null,
              provenance: 'project',
              value_state: 'written_unshipped',
              shipped_value: null,
              reload_scope: 'next_turn',
              secret: false,
              writable: true,
              description: '',
              kind: { type: 'string' },
            },
          ],
        },
      ],
    }
    const loadSchema: GroupSettingsTransport['loadSchema'] = vi.fn(async () => ok(schema))
    const view = render(html`
      <${KeeperGroupBar}
        keepers=${[makeKeeper({ name: 'sangsu', group: 'ops' }), makeKeeper({ name: 'dreamer', group: null })]}
        selectedGroup=${null}
        onSelectGroup=${vi.fn()}
        activeKeeper=${null}
        settingsTransport=${{ loadSchema, patch: vi.fn() }}
      />
    `)
    await view.findByTestId('kgb-group-ops')

    // A group without an id has no file to edit.
    expect(view.queryByTestId('kgb-settings-toggle-unassigned')).toBeNull()
    fireEvent.click(view.getByTestId('kgb-settings-toggle-ops'))
    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement
    expect(name.value).toBe('Operations')
    expect(loadSchema).toHaveBeenCalledWith('group:ops', expect.any(AbortSignal))

    fireEvent.click(view.getByTestId('kgb-settings-toggle-ops'))
    expect(view.queryByTestId('kgb-settings')).toBeNull()
  })
})
