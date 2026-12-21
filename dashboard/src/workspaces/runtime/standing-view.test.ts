import { describe, expect, it } from 'vitest'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import {
  exactLanesWithoutVerifiedAccount,
  groupAccountsByStanding,
  keepersWithoutVerifiedAccount,
  latestFailureAt,
} from './standing-view'
import type { ProviderUsageScope, RuntimeAssignment, RuntimeLaneSnapshot, RuntimeStanding, StandingCause } from './types'

function account(scopeId: string, runtimeIds: readonly string[], standing: RuntimeStanding | null): ProviderUsageScope {
  return {
    scope: scopeId,
    scope_id: scopeId,
    credential_source: { kind: 'provider_row', provider: scopeId },
    runtime_ids: runtimeIds,
    credential_state: 'configured',
    providers: [{ id: scopeId, display_name: scopeId }],
    state: 'not_reported_since_start',
    windows: [],
    standing,
    account_fact_noted_at: null,
  }
}

function assigned(keeper: string, laneId: string | null): RuntimeAssignment {
  return {
    keeper,
    assignment_source: 'explicit',
    resolved: { kind: laneId === null ? 'missing' : 'lane', id: laneId },
  }
}

describe('groupAccountsByStanding', () => {
  const row = (name: string, standing: RuntimeStanding | null, inLane = true) => ({ name, standing, inLane })
  const names = (rows: readonly { readonly name: string }[]) => rows.map((r) => r.name)

  it('keeps each account in the one group its standing names, and folds the deferred ones under their earliest end', () => {
    const groups = groupAccountsByStanding([
      row('ok', standingOf('verified')),
      row('key', standingOf('blocked_account', 'key_missing')),
      row('failing', standingOf('blocked', 'connection')),
      row('later', standingOf('deferred', 'window', 2_000)),
      row('sooner', standingOf('deferred', 'rate', 1_500, 'masc')),
      row('fresh', UNVERIFIED),
    ], (r) => r)
    expect(names(groups.verified)).toEqual(['ok'])
    expect(names(groups.blocked)).toEqual(['key', 'failing'])
    expect(names(groups.deferred)).toEqual(['later', 'sooner'])
    expect(groups.deferredSoonestUntil).toBe(1_500)
    expect(names(groups.unverified)).toEqual(['fresh'])
    expect(names(groups.noLane)).toEqual([])
  })

  it('puts an account no lane uses, or one with no runtime to judge, on the last line whatever its standing', () => {
    const groups = groupAccountsByStanding([
      row('spare', standingOf('verified'), false),
      row('recorded', null, false),
    ], (r) => r)
    expect(names(groups.noLane)).toEqual(['spare', 'recorded'])
    expect(groups.verified).toEqual([])
  })

  it('names no earliest end when no deferred account states one', () => {
    expect(groupAccountsByStanding([row('later', standingOf('deferred', 'window'))], (r) => r).deferredSoonestUntil)
      .toBeNull()
  })
})

describe('latestFailureAt', () => {
  it('dates a block by the cause it names, not by a newer failure of another kind', () => {
    const failed = (cause: StandingCause, noted_at: number) =>
      ({ standing: standingOf('blocked', cause), failed_attempt: { noted_at } })
    const runtimes = [failed('connection', 100), failed('provider', 300), failed('connection', 200)]
    expect(latestFailureAt('connection', runtimes)).toBe(200)
    expect(latestFailureAt('provider', runtimes)).toBe(300)
    // A runtime that a rest holds is not held by its older failure.
    expect(latestFailureAt('connection', [
      ...runtimes,
      { standing: standingOf('deferred', 'rate', 1_000), failed_attempt: { noted_at: 400 } },
    ])).toBe(200)
  })
})

describe('keepersWithoutVerifiedAccount', () => {
  const lanes: readonly RuntimeLaneSnapshot[] = [
    { id: 'lane-a', declared: true, runtime_ids: ['a.one', 'b.one'], order: 'fixed' },
    { id: 'lane-c', declared: true, runtime_ids: ['c.one'], order: 'fixed' },
  ]

  it('counts a Keeper whose lane has a verified account as covered, through any runtime of that account', () => {
    const accounts = [
      // The verified runtime of account a is not in the lane; the account is.
      account('a', ['a.one', 'a.two'], standingOf('verified')),
      account('b', ['b.one'], standingOf('deferred', 'rate', 1_000)),
      account('c', ['c.one'], standingOf('blocked_account', 'credential')),
    ]
    expect(keepersWithoutVerifiedAccount(
      [assigned('zeta', 'lane-c'), assigned('alpha', 'lane-a'), assigned('beta', 'lane-c')],
      lanes,
      accounts,
    )).toEqual(['beta', 'zeta'])
  })

  it('counts a Keeper whose assignment names no lane', () => {
    expect(keepersWithoutVerifiedAccount([assigned('lost', null)], lanes, [account('a', ['a.one'], standingOf('verified'))]))
      .toEqual(['lost'])
  })

  it('counts a Keeper whose lane only has unverified accounts', () => {
    expect(keepersWithoutVerifiedAccount([assigned('new', 'lane-c')], lanes, [account('c', ['c.one'], UNVERIFIED)]))
      .toEqual(['new'])
  })
})

describe('exactLanesWithoutVerifiedAccount', () => {
  it('holds an Exact lane to the Keeper line rule: any runtime of a verified account covers it, none does not', () => {
    const accounts = [
      // The lane walks b.one; account b is verified through its other runtime.
      account('b', ['b.one', 'b.two'], standingOf('verified')),
      account('c', ['c.one'], standingOf('deferred', 'rate', 1_000)),
    ]
    expect(exactLanesWithoutVerifiedAccount(
      [
        { id: 'verifier_exact', runtime_ids: ['b.one'] },
        { id: 'librarian_exact', runtime_ids: ['c.one'] },
        { id: 'board_attention_exact', runtime_ids: [] },
      ],
      accounts,
    )).toEqual(['board_attention_exact', 'librarian_exact'])
  })
})
