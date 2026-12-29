import { describe, expect, it } from 'vitest'
import {
  decodeSandboxFleetResult,
  type KeeperCleanup,
  type SandboxFleet,
  type SandboxFleetRelayResult,
} from './sandboxes-model'
import {
  bindingWord,
  guestSpecWord,
  microVmSegments,
  networkWord,
  poolShimWord,
  presenceWord,
  reachabilityWord,
  scopeWord,
  shimNeedsAction,
  leftVolumesWord,
  volumeGcWord,
} from './sandboxes-words'

type FleetSnapshot = Extract<SandboxFleetRelayResult, { readonly __typename: 'SandboxFleetSnapshot' }>

const NO_CLEANUP: KeeperCleanup = { pass: null, results: [] }

const BASE_SNAPSHOT: FleetSnapshot = {
  __typename: 'SandboxFleetSnapshot',
  probeState: { kind: 'FRESH', measuredAtUnix: 1_700_000_000, error: null },
  shimParity: { __typename: 'SandboxShimMatched', buildIdentity: 'sha-1' },
  microvmGuests: [],
  sshPools: [],
  sshShimsNotPlaced: [],
  sshUnboundKeepers: [],
  dockerKeepers: [],
  volumeGcReportJson: null,
  hostStorageJson: null,
  unobservedReasons: [],
}

function makeGuest(overrides: Partial<FleetSnapshot['microvmGuests'][number]> = {}): FleetSnapshot['microvmGuests'][number] {
  return {
    keeper: 'alpha',
    guestName: 'vm-alpha',
    presence: 'PRESENT',
    backend: 'apple_container',
    networkMode: 'INHERIT',
    guestSize: { cpus: 2, memoryMib: 2048 },
    agentSocket: { __typename: 'SandboxSocketPresent', pathBasename: 'agent.sock' },
    shimParity: { __typename: 'SandboxShimMatched', buildIdentity: 'sha-1' },
    ...overrides,
  }
}

function makePool(overrides: Partial<FleetSnapshot['sshPools'][number]> = {}): FleetSnapshot['sshPools'][number] {
  return {
    poolName: 'p',
    channel: 'SHELL',
    host: 'host',
    port: 22,
    unixUser: 'masc',
    remoteRoot: '/srv/masc',
    note: null,
    maxSessions: 4,
    reachability: { __typename: 'SandboxSshProbePending', pending: true },
    shimProbe: { __typename: 'SandboxShimProbeNotAsked', notAsked: true },
    keeperSessions: [],
    ...overrides,
  }
}

function fleetOf(overrides: Partial<FleetSnapshot>): SandboxFleet {
  const outcome = decodeSandboxFleetResult({ ...BASE_SNAPSHOT, ...overrides }, NO_CLEANUP)
  if (outcome.kind !== 'ok' || 'observation' in outcome.data) {
    throw new Error(`expected a measured fleet, got ${outcome.kind}`)
  }
  return outcome.data
}

describe('decodeSandboxFleetResult', () => {
  it('reads the codes the server writes into words, keeping each code for the tooltip', () => {
    const fleet = fleetOf({
      microvmGuests: [makeGuest()],
    })
    const [guest] = fleet.guests
    expect(guest).toBeDefined()
    expect(presenceWord(guest!)).toEqual({ text: '게스트 있음', tone: 'muted', raw: 'present' })
    expect(guestSpecWord(guest!)).toEqual({
      text: 'Apple 컨테이너 · 2코어 · 2048MiB · 네트워크 제한 없음',
      tone: 'muted',
      raw: 'backend=apple_container · network_mode=inherit',
    })
  })

  it('distinguishes an unreadable endpoint catalog from an absent assignment or missing name', () => {
    const fleet = fleetOf({
      sshUnboundKeepers: [
        { keeper: 'a', bindingState: 'UNBOUND', remoteEndpoint: null },
        { keeper: 'b', bindingState: 'ENDPOINT_UNKNOWN', remoteEndpoint: 'build' },
        { keeper: 'c', bindingState: 'CATALOG_UNAVAILABLE', remoteEndpoint: 'build' },
      ],
    })
    expect(fleet.unbound.map(u => [u.binding, u.endpoint])).toEqual([
      [{ kind: 'known', code: 'unbound' }, null],
      [{ kind: 'known', code: 'endpoint_unknown' }, 'build'],
      [{ kind: 'known', code: 'catalog_unavailable' }, 'build'],
    ])
    expect(bindingWord(fleet.unbound[2]!)).toMatchObject({ tone: 'warn', raw: 'catalog_unavailable' })
  })

  it('shows unknown enum/backend/scope codes in warning tone, never coerced to a known state', () => {
    const fleet = fleetOf({
      microvmGuests: [
        makeGuest({
          presence: '%future added value',
          backend: 'future_backend',
          networkMode: '%future added value',
          guestSize: { cpus: null, memoryMib: null },
        }),
      ],
      dockerKeepers: [{ keeper: 'dock', networkMode: '%future added value' }],
      unobservedReasons: [{ scope: 'keeper:alpha', reason: 'TOML parse error' }],
    })
    const [guest] = fleet.guests
    expect(guest!.backend).toEqual({ kind: 'unknown', raw: 'future_backend' })
    expect(presenceWord(guest!)).toEqual({ text: '%future added value', tone: 'warn', raw: '%future added value' })
    expect(guestSpecWord(guest!).tone).toBe('warn')
    expect(networkWord(fleet.docker[0]!.network)).toEqual({ text: '%future added value', tone: 'warn', raw: '%future added value' })
    const [item] = fleet.unobserved
    expect(scopeWord(item!)).toEqual({ text: 'keeper:alpha', tone: 'warn', raw: 'keeper:alpha' })
  })

  it('names each Keeper of a pool once and drops blank names', () => {
    const fleet = fleetOf({
      sshPools: [
        makePool({
          keeperSessions: [' a ', 'a', '  ', 'b'].map(keeper => ({ keeper, lastDispatch: null })),
        }),
      ],
    })
    expect(fleet.pools[0]!.keepers).toEqual(['a', 'b'])
  })

  it('withholds the latest command if an observation cannot be ordered or decoded', () => {
    for (const lastDispatch of [
      { __typename: '%other' },
      { __typename: 'SandboxDispatchFailed', atUnix: 0, failure: 'TRANSPORT_FAILED' },
    ] as const) {
      const pool = makePool({ keeperSessions: [
        { keeper: 'known', lastDispatch: {
          __typename: 'SandboxPayloadFinished', atUnix: 1_760_000_222, processStatus: 'EXITED', code: 0,
        } },
        { keeper: 'uncertain', lastDispatch },
      ] })
      const fleet = fleetOf({ sshPools: [pool] })
      expect(fleet.pools[0]!.lastDispatch.kind).toBe('unknown')
    }
  })

  it('fails closed on invalid volumeGcReportJson / hostStorageJson or %other result union', () => {
    expect(decodeSandboxFleetResult({ ...BASE_SNAPSHOT, volumeGcReportJson: '{bad' }, NO_CLEANUP).kind).toBe('decode_error')
    expect(decodeSandboxFleetResult({ ...BASE_SNAPSHOT, hostStorageJson: '[]' }, NO_CLEANUP).kind).toBe('decode_error')
    expect(decodeSandboxFleetResult({ __typename: '%other' }, NO_CLEANUP).kind).toBe('decode_error')
  })

  it('reads pending and unavailable answers', () => {
    expect(decodeSandboxFleetResult({ __typename: 'SandboxFleetPending', pending: true }, NO_CLEANUP)).toEqual({
      kind: 'ok',
      data: { observation: 'pending' },
    })
    expect(decodeSandboxFleetResult({ __typename: 'SandboxFleetUnavailable', message: 'probe down' }, NO_CLEANUP)).toEqual({
      kind: 'unavailable',
      message: 'probe down',
    })
  })
})

describe('microVmSegments', () => {
  it('counts the guests by state, running first, and keeps an unknown state apart', () => {
    const fleet = fleetOf({
      microvmGuests: [
        makeGuest({ keeper: 'a', presence: 'ABSENT' }),
        makeGuest({ keeper: 'b', presence: 'RUNNING' }),
        makeGuest({ keeper: 'c', presence: 'RUNNING', backend: 'firecracker' }),
        makeGuest({ keeper: 'd', presence: '%future added value' }),
        makeGuest({ keeper: 'e', presence: 'STOPPED' }),
        makeGuest({ keeper: 'f', presence: 'PRESENT' }),
      ],
    })
    const firecracker = fleet.guests.find(guest => guest.keeper === 'c')
    expect(firecracker?.backend).toEqual({ kind: 'known', code: 'firecracker' })
    expect(microVmSegments(fleet.guests).map(({ word, count }) => [word.raw, count])).toEqual([
      ['running', 2],
      ['stopped', 1],
      ['present', 1],
      ['absent', 1],
      ['%future added value', 1],
    ])
  })
})

describe('reachabilityWord', () => {
  it('reads the round trip, or why the pool did not answer', () => {
    const fleet = fleetOf({
      sshPools: [
        makePool({ poolName: 'a', reachability: { __typename: 'SandboxSshReachable', rttMs: 1.44 } }),
        makePool({ poolName: 'b', reachability: { __typename: 'SandboxSshReachable', rttMs: 31.6 } }),
        makePool({ poolName: 'c', reachability: { __typename: 'SandboxSshUnreachable', detail: 'Connection refused' } }),
      ],
    })
    expect(fleet.pools.map((pool) => reachabilityWord(pool).text)).toEqual(['1.4ms', '32ms', '연결 불가'])
    expect(reachabilityWord(fleet.pools[2]!).raw).toBe('Connection refused')
  })
})

describe('poolShimWord', () => {
  type ShimProbe = FleetSnapshot['sshPools'][number]['shimProbe']
  const wordOf = (shimProbe: ShimProbe) => poolShimWord(fleetOf({ sshPools: [makePool({ shimProbe })] }).pools[0]!)
  const answered = (shimParity: FleetSnapshot['shimParity']): ShimProbe =>
    ({ __typename: 'SandboxShimProbeAnswered', shimParity, observedAtUnix: 1_760_000_001 })

  it('warns of a shim that is not the server\'s own, and names both builds', () => {
    const other = wordOf(answered({ __typename: 'SandboxShimMismatch', shimIdentity: 'old/clean', serverIdentity: 'new/clean' }))
    expect(other.tone).toBe('warn')
    expect(other.raw).toContain('old/clean')
    expect(other.raw).toContain('new/clean')
    expect(wordOf(answered({ __typename: 'SandboxShimUndeclared', undeclared: true })).tone).toBe('warn')
    expect(wordOf(answered({ __typename: 'SandboxShimMatched', buildIdentity: 'new/clean' })).tone).toBe('ok')
  })

  it('tells a server that was not asked from one that did not answer', () => {
    const notAsked = wordOf({ __typename: 'SandboxShimProbeNotAsked', notAsked: true })
    const failed = wordOf({ __typename: 'SandboxShimProbeFailed', detail: 'Permission denied' })
    expect(notAsked.tone).toBe('muted')
    expect(failed).toMatchObject({ tone: 'warn', raw: 'Permission denied' })
    expect(failed.text).not.toBe(notAsked.text)
    expect(wordOf({ __typename: '%other' })).toEqual({ text: '%other', tone: 'warn', raw: '%other' })
  })
})

describe('shimNeedsAction', () => {
  it('asks for a hand when the shim differs, could not be checked, or says something unknown', () => {
    const needs = (shimParity: FleetSnapshot['shimParity']) => shimNeedsAction(fleetOf({ shimParity }).shim)
    expect(needs({ __typename: 'SandboxShimMismatch', shimIdentity: 'a', serverIdentity: 'b' })).toBe(true)
    expect(needs({ __typename: 'SandboxShimUnavailable', detail: 'no shim dir' })).toBe(true)
    expect(needs({ __typename: '%other' })).toBe(true)
    expect(needs({ __typename: 'SandboxShimMatched', buildIdentity: 'a' })).toBe(false)
    expect(needs({ __typename: 'SandboxShimUndeclared', undeclared: true })).toBe(false)
  })
})

describe('volumeGcWord', () => {
  it('says what a reported pass counted, or why a pass did not report', () => {
    const report = (volumeGc: unknown) =>
      volumeGcWord(fleetOf({ volumeGcReportJson: volumeGc == null ? null : JSON.stringify(volumeGc) }).volumeGc)
    expect(report({
      observed_at: 1_700_000_000,
      outcome: 'reported',
      answer: { summary: { kept: 5, reclaim_candidates: 2, reclaimed: 0, reclaim_failed: 1 } },
    })).toMatchObject({ tone: 'bad', raw: 'reported' })
    expect(report({ observed_at: 1_700_000_000, outcome: 'skipped', reason: 'apple container not running' }).text)
      .toContain('apple container not running')
    expect(report(null).raw).toBeNull()
  })

  it('keeps an observed subtotal separate from a complete inventory', () => {
    const left = (left_volumes: unknown) => {
      const report = fleetOf({
        volumeGcReportJson: JSON.stringify({ observed_at: 1, outcome: 'failed', reason: 'no image', left_volumes }),
      }).volumeGc
      return { state: report?.leftVolumes, tone: leftVolumesWord(report)?.tone }
    }
    const counted = (count: number, size_bytes: number, size_unknown = 0, records_not_read = 0) =>
      left({ count, size_bytes, size_unknown, records_not_read })
    const observed = { count: 3, sizeBytes: 1024 ** 3, sizeUnknown: 1 }
    expect(counted(3, observed.sizeBytes, 1)).toEqual({ state: { kind: 'counted', observed }, tone: 'muted' })
    expect(counted(2, 0, 2)).toEqual({
      state: { kind: 'counted', observed: { count: 2, sizeBytes: 0, sizeUnknown: 2 } }, tone: 'muted',
    })
    expect(counted(0, 0, 0, 1)).toEqual({
      state: { kind: 'partial', recordsNotRead: 1, observed: null }, tone: 'warn',
    })
    expect(counted(3, observed.sizeBytes, 1, 2)).toEqual({
      state: { kind: 'partial', recordsNotRead: 2, observed }, tone: 'warn',
    })
    expect(counted(0, 0)).toEqual({ state: null, tone: undefined })
    expect(left({ error: 'no answer' })).toEqual({ state: { kind: 'not_read', reason: 'no answer' }, tone: 'warn' })
    expect(left(undefined)).toEqual({ state: null, tone: undefined })
  })
})
