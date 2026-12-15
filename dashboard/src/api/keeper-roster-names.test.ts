import { afterEach, describe, expect, it, vi } from 'vitest'
import keeperRosterNamesArtifact from '../__generated__/KeeperRosterNamesQuery.graphql'
import keepersApiRosterArtifact from '../__generated__/KeepersApiRosterQuery.graphql'
import keepersApiTurnsArtifact from '../__generated__/KeepersApiTurnsQuery.graphql'
import pulseDataKeepersArtifact from '../__generated__/PulseDataKeepersQuery.graphql'
import { buildGraphqlGetPath, GRAPHQL_GET_URL_LIMIT, resetRelayEnvironmentForTest } from '../core/relay-environment'
import { mapRelayKeeperRosterPage, mapRelayKeeperTurnsSnapshot } from '../workspaces/keepers/keepers-api'
import { mapRelayPulseKeepers } from '../workspaces/pulse/pulse-data'
import { fetchKeeperRosterNamesGql, mapRelayKeeperRosterNames } from './keeper-roster-names'

describe('Keepers & KeeperTurns Relay GraphQL contract', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    resetRelayEnvironmentForTest()
  })

  it('keeps all 4 Keepers/Turns GET query URLs under 7,500B with zero bare id selections', () => {
    const queries = [
      { name: 'KeeperRosterNamesQuery', text: keeperRosterNamesArtifact.params.text ?? '', vars: { withOwnership: true } },
      { name: 'PulseDataKeepersQuery', text: pulseDataKeepersArtifact.params.text ?? '', vars: {} },
      {
        name: 'KeepersApiRosterQuery',
        text: keepersApiRosterArtifact.params.text ?? '',
        vars: { fresh: true, name: 'code-reviewer-sister', offset: 200 },
      },
      { name: 'KeepersApiTurnsQuery', text: keepersApiTurnsArtifact.params.text ?? '', vars: {} },
    ]
    for (const q of queries) {
      expect(q.text.length).toBeGreaterThan(0)
      const path = buildGraphqlGetPath(q.text, q.vars, q.name)
      expect(path.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
      expect(q.text).not.toMatch(/\bid\b/)
    }
  })

  it('deduplicates and trims keeper names across all KeeperRosterRow variants and fails closed on %other', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      data: {
        keepers: {
          keepers: [
            { __typename: 'KeeperRosterReady', name: ' sangsu ' },
            { __typename: 'KeeperRosterDeclared', name: 'luna' },
            { __typename: 'KeeperRosterUnreadable', name: 'sangsu' },
          ],
        },
      },
    }), { status: 200, headers: { 'Content-Type': 'application/json' } })))

    const okRes = await fetchKeeperRosterNamesGql()
    expect(okRes).toEqual({ ok: true, value: ['sangsu', 'luna'] })

    const unknownRes = mapRelayKeeperRosterNames({
      keepers: [{ __typename: '%other' }],
    })
    expect(unknownRes.ok).toBe(false)
    if (!unknownRes.ok) expect(unknownRes.error.kind).toBe('decode')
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
      keepers: [],
    }, 2)
    expect(badRoster.ok).toBe(false)

    const badPulse = mapRelayPulseKeepers({
      keepers: [{ __typename: '%other' }],
    })
    expect(badPulse.ok).toBe(false)
  })
})
