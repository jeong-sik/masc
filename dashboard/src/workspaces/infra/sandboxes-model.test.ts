import { describe, expect, it } from 'vitest'
import { decodeSandboxFleet, type SandboxFleet } from './sandboxes-model'
import {
  guestSpecWord,
  microVmSegments,
  networkWord,
  presenceWord,
  reachabilityWord,
  runningCountKnown,
  runningGuests,
  scopeWord,
  shimNeedsAction,
  volumeGcWord,
} from './sandboxes-words'

const BASE = {
  probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_000 },
  summary: { ssh_keepers: 3 },
  shim_parity: { status: 'matched', build_identity: 'sha-1' },
}

function fleetOf(data: Record<string, unknown>): SandboxFleet {
  const read = decodeSandboxFleet({ ...BASE, ...data })
  if ('observation' in read) throw new Error('expected a measured fleet')
  return read
}

describe('decodeSandboxFleet', () => {
  it('reads the codes the server writes into words, keeping each code for the tooltip', () => {
    const fleet = fleetOf({
      microvm_guests: [{ keeper: 'alpha', presence: 'present', backend: 'apple_container', network_mode: 'inherit', guest_size: { cpus: 2, memory_mib: 2048 } }],
    })
    const [guest] = fleet.guests
    expect(guest).toBeDefined()
    expect(presenceWord(guest!)).toEqual({ text: '컨테이너 있음', tone: 'muted', raw: 'present' })
    expect(guestSpecWord(guest!)).toEqual({
      text: 'Apple 컨테이너 · 2코어 · 2048MiB · 호스트 네트워크',
      tone: 'muted',
      raw: 'backend=apple_container · network_mode=inherit',
    })
    expect(fleet.sshKeepers).toBe(3)
  })

  it('shows a code it does not know as written, in the warning tone, never as a known state', () => {
    const fleet = fleetOf({
      microvm_guests: [{ keeper: 'alpha', presence: 'paused', backend: 'firecracker', network_mode: 'bridge' }],
      docker_keepers: [{ keeper: 'dock', network_mode: 'bridge' }],
      unobserved_reasons: [{ scope: 'keeper:alpha', reason: 'TOML parse error' }],
    })
    const [guest] = fleet.guests
    expect(presenceWord(guest!)).toEqual({ text: 'paused', tone: 'warn', raw: 'paused' })
    expect(runningGuests(fleet.guests)).toBe(0)
    expect(guestSpecWord(guest!).text).toBe('firecracker · bridge')
    expect(guestSpecWord(guest!).tone).toBe('warn')
    expect(networkWord(fleet.docker[0]!.network)).toEqual({ text: 'bridge', tone: 'warn', raw: 'bridge' })
    const [item] = fleet.unobserved
    expect(scopeWord(item!)).toEqual({ text: 'keeper:alpha', tone: 'warn', raw: 'keeper:alpha' })
  })

  it('reads a field the row leaves out as not reported', () => {
    const fleet = fleetOf({ microvm_guests: [{ keeper: 'alpha' }], ssh_pools: [{ pool_name: 'p' }] })
    expect(presenceWord(fleet.guests[0]!)).toEqual({ text: '미보고', tone: 'muted', raw: null })
    expect(fleet.pools[0]!.keepers).toBeNull()
    expect(reachabilityWord(fleet.pools[0]!)).toEqual({ text: '미보고', tone: 'muted', raw: null })
  })

  it('names each Keeper of a pool once', () => {
    const fleet = fleetOf({
      ssh_pools: [{ pool_name: 'p', keeper_sessions: [{ keeper: ' a ' }, { keeper: 'a' }, { keeper: '  ' }, { keeper: 'b' }] }],
    })
    expect(fleet.pools[0]!.keepers).toEqual(['a', 'b'])
  })

  it('fails the read and names the list when a row is not an object', () => {
    expect(() => decodeSandboxFleet({ ...BASE, microvm_guests: [null] })).toThrow('microvm_guests[0]')
    expect(() => decodeSandboxFleet({ ...BASE, ssh_pools: 'oops' })).toThrow('ssh_pools')
  })

  it('reads the pending answer before the first probe', () => {
    expect(decodeSandboxFleet({ observation: 'pending' })).toEqual({ observation: 'pending' })
  })
})

describe('microVmSegments', () => {
  it('counts the guests by state, running first, and keeps an unknown state apart', () => {
    const fleet = fleetOf({
      microvm_guests: [
        { keeper: 'a', presence: 'absent' },
        { keeper: 'b', presence: 'running' },
        { keeper: 'c', presence: 'running' },
        { keeper: 'd', presence: 'booting' },
        { keeper: 'e', presence: 'stopped' },
        { keeper: 'f', presence: 'present' },
      ],
    })
    expect(microVmSegments(fleet.guests).map(({ word, count }) => [word.text, count])).toEqual([
      ['실행 중', 2],
      ['멈춤', 1],
      ['컨테이너 있음', 1],
      ['컨테이너 없음', 1],
      ['booting', 1],
    ])
    // A stopped guest and one listed without a state are not running.
    expect(runningGuests(fleet.guests)).toBe(2)
    // `booting` is a code this build does not know: the count is not known.
    expect(runningCountKnown(fleet.guests)).toBe(false)
  })

  it('knows the running count only once the container list was read for every guest', () => {
    const read = fleetOf({ microvm_guests: [{ keeper: 'a', presence: 'running' }, { keeper: 'b', presence: 'absent' }] })
    expect(runningCountKnown(read.guests)).toBe(true)
    const waiting = fleetOf({ microvm_guests: [{ keeper: 'a', presence: 'running' }, { keeper: 'b', presence: 'probe_pending' }] })
    expect(runningCountKnown(waiting.guests)).toBe(false)
    const failed = fleetOf({ microvm_guests: [{ keeper: 'a', presence: 'unavailable' }] })
    expect(runningCountKnown(failed.guests)).toBe(false)
  })
})

describe('reachabilityWord', () => {
  it('reads the round trip, or why the pool did not answer', () => {
    const fleet = fleetOf({
      ssh_pools: [
        { pool_name: 'a', reachability: { status: 'reachable', rtt_ms: 1.44 } },
        { pool_name: 'b', reachability: { status: 'reachable', rtt_ms: 31.6 } },
        { pool_name: 'c', reachability: { status: 'unreachable', detail: 'Connection refused' } },
      ],
    })
    expect(fleet.pools.map((pool) => reachabilityWord(pool).text)).toEqual(['1.4ms', '32ms', '연결 불가'])
    expect(reachabilityWord(fleet.pools[2]!).raw).toBe('Connection refused')
  })
})

describe('shimNeedsAction', () => {
  it('asks for a hand when the shim differs, could not be checked, or says something unknown', () => {
    const needs = (shim_parity: Record<string, unknown>) => shimNeedsAction(fleetOf({ shim_parity }).shim)
    expect(needs({ status: 'mismatch', shim_identity: 'a', server_identity: 'b' })).toBe(true)
    expect(needs({ status: 'unavailable', detail: 'no shim dir' })).toBe(true)
    expect(needs({ status: 'drifted' })).toBe(true)
    expect(needs({ status: 'matched', build_identity: 'a' })).toBe(false)
    expect(needs({ status: 'undeclared' })).toBe(false)
  })
})

describe('volumeGcWord', () => {
  it('says what a reported pass counted, or why a pass did not report', () => {
    const report = (volume_gc_report: unknown) => volumeGcWord(fleetOf({ volume_gc_report }).volumeGc)
    expect(report({
      observed_at: 1_700_000_000,
      outcome: 'reported',
      answer: { summary: { kept: 5, reclaim_candidates: 2, reclaimed: 0, reclaim_failed: 1 } },
    })).toEqual({ text: '회수 후보 2 · 유지 5 · 회수 실패 1', tone: 'bad', raw: 'reported' })
    expect(report({ observed_at: 1_700_000_000, outcome: 'skipped', reason: 'apple container not running' }).text)
      .toBe('건너뜀 · apple container not running')
    expect(report(null).text).toBe('서버가 켜진 뒤 아직 점검하지 않았습니다')
  })
})
