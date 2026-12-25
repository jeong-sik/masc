import { describe, expect, it } from 'vitest'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'
import {
  groupAccountsByStanding,
  latestFailureAt,
} from './standing-view'
import type { RuntimeStanding, StandingCause } from './types'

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
