import { afterEach, describe, expect, it, vi } from 'vitest'
import keeperRosterNamesArtifact from '../__generated__/KeeperRosterNamesQuery.graphql'
import keeperRosterArtifact from '../__generated__/KeeperRosterRelayQuery.graphql'
import keeperTurnsArtifact from '../__generated__/KeeperTurnsRelayQuery.graphql'
import pulseDataKeepersArtifact from '../__generated__/PulseDataKeepersQuery.graphql'
import { buildGraphqlGetPath, GRAPHQL_GET_URL_LIMIT, resetRelayEnvironmentForTest } from '../core/relay-environment'
import { mapRelayKeeperRosterPage } from '../workspaces/keepers/keeper-roster-relay'
import { mapRelayKeeperTurnsSnapshot } from '../workspaces/keepers/keeper-turns-relay'
import { mapRelayPulseKeepers } from '../workspaces/pulse/pulse-data'
import { fetchKeeperRosterRowsGql, mapRelayKeeperRosterNames } from './keeper-roster-names'

describe('Keepers & KeeperTurns Relay GraphQL contract', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    resetRelayEnvironmentForTest()
  })

  // Relay selects `id` on a Node by itself: here on Keeper, and on nothing else.
  it('keeps all 4 Keepers/Turns GET query URLs under 7,500B and selects no id but a Keeper\'s', () => {
    const queries = [
      { name: 'KeeperRosterNamesQuery', text: keeperRosterNamesArtifact.params.text ?? '', vars: { withOwnership: true }, ids: 1 },
      { name: 'PulseDataKeepersQuery', text: pulseDataKeepersArtifact.params.text ?? '', vars: {}, ids: 1 },
      {
        name: 'KeeperRosterRelayQuery',
        text: keeperRosterArtifact.params.text ?? '',
        vars: { fresh: true, name: 'code-reviewer-sister', offset: 200 },
        ids: 1,
      },
      { name: 'KeeperTurnsRelayQuery', text: keeperTurnsArtifact.params.text ?? '', vars: {}, ids: 0 },
    ]
    for (const q of queries) {
      expect(q.text.length).toBeGreaterThan(0)
      const path = buildGraphqlGetPath(q.text, q.vars, q.name)
      expect(path.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
      expect(q.text.match(/\bid\b/g) ?? [], q.name).toHaveLength(q.ids)
    }
  })

  it('reads the names of every Keeper on the page, whatever its observation', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      data: {
        keepers: {
          members: [
            { id: 'k-1', name: 'sangsu' },
            { id: 'k-2', name: 'luna' },
          ],
        },
      },
    }), { status: 200, headers: { 'Content-Type': 'application/json' } })))
    const page = await fetchKeeperRosterRowsGql()
    expect(page.ok && mapRelayKeeperRosterNames(page.value.keepers)).toEqual({ ok: true, value: ['sangsu', 'luna'] })
  })

  it('maps PREFILL open response channel to channel=none with prefill progress and fails closed on unknown unions/enums', () => {
    const okTurns = mapRelayKeeperTurnsSnapshot({
      observerInstanceId: 'obs-1',
      waitingErrors: [],
      keepers: [
        {
          __typename: 'KeeperTurnReady',
          keeperName: 'alpha',
          chatControlToken: 'ctrl-1',
          waiting: null,
          turn: {
            lane: 'AUTONOMOUS',
            turnRef: 'turn-1',
            startedAtUnix: 100,
            interruptToken: 'int-1',
            ownerKey: 'owner-1',
            previewObservedThrough: 3,
            preview: {
              statusText: 'Prefilling',
              runtimeId: 'rt-1',
              activity: 'AWAITING_RESPONSE',
              openActivities: [
                {
                  __typename: 'KeeperTurnOpenResponse',
                  channel: 'PREFILL',
                  prefill: { processedTokens: 512, totalTokens: 1024 },
                  startedAtUnix: 100,
                  sinceUnix: 101,
                },
              ],
              textTail: '',
              lastTool: null,
              lastFailure: null,
              updatedAtUnix: 102,
              revision: 2,
              preparation: null,
              workContext: null,
            },
          },
        },
      ],
    }, 1)
    expect(okTurns.ok).toBe(true)
    if (okTurns.ok) {
      const row = okTurns.value.rows.get('alpha')
      expect(row?.autonomous_interrupt_token).toBe('int-1')
      expect(row?.active?.preview?.activity).toBe('waiting')
      expect(row?.active?.preview?.open_activities).toEqual([
        {
          kind: 'response',
          channel: 'none',
          prefill: { processed_tokens: 512, total_tokens: 1024 },
          started_at_unix: 100,
          since_unix: 101,
        },
      ])
    }

    const badRoster = mapRelayKeeperRosterPage({
      observerInstanceId: 'obs-1',
      total: 1,
      limit: 200,
      truncated: false,
      offset: null,
      nextOffset: null,
      rosterRevision: null,
      candle: { __typename: '%other' },
      members: [],
    }, 2)
    expect(badRoster.ok).toBe(false)

    const badPulse = mapRelayPulseKeepers({
      members: [{ name: 'alpha', observation: { __typename: '%other' } }],
    })
    expect(badPulse.ok).toBe(false)
  })

  // The stream and the snapshot name the same server activity. Quotas read
  // the snapshot's earlier spelling as unknown and showed "활동 모름".
  it('reads a snapshot activity in the stream spelling', () => {
    const turnOf = (keeperName: string, activity: 'RECEIVING_RESPONSE' | 'TOOL_OBSERVED') => ({
      __typename: 'KeeperTurnReady' as const,
      keeperName,
      chatControlToken: `ctrl-${keeperName}`,
      waiting: null,
      turn: {
        lane: 'AUTONOMOUS' as const,
        turnRef: `turn-${keeperName}`,
        startedAtUnix: 100,
        interruptToken: `int-${keeperName}`,
        ownerKey: `owner-${keeperName}`,
        previewObservedThrough: 1,
        preview: {
          statusText: 'running', runtimeId: null, activity, openActivities: [], textTail: '',
          lastTool: null, lastFailure: null, updatedAtUnix: 101, revision: 1, preparation: null, workContext: null,
        },
      },
    })
    const chat = turnOf('chat', 'RECEIVING_RESPONSE')
    const turns = mapRelayKeeperTurnsSnapshot({
      observerInstanceId: 'obs-1',
      waitingErrors: [],
      keepers: [turnOf('talking', 'RECEIVING_RESPONSE'), turnOf('working', 'TOOL_OBSERVED'),
        { ...chat, turn: { ...chat.turn, lane: 'CHAT_OPERATION' } }],
    }, 1)
    expect(turns.ok).toBe(true)
    if (!turns.ok) return
    // Explicitly stopping a visible turn and steering an autonomous one have different targets.
    expect(turns.value.rows.get('chat')?.active?.interrupt_token).toBe('int-chat')
    expect(turns.value.rows.get('chat')?.autonomous_interrupt_token).toBeNull()
    expect(turns.value.rows.get('talking')?.active?.interrupt_token).toBe('int-talking')
    expect(turns.value.rows.get('talking')?.active?.preview?.activity).toBe('streaming')
    expect(turns.value.rows.get('working')?.active?.preview?.activity).toBe('tool')
  })
})
