import { describe, expect, it } from 'vitest'
import { readCode } from './wire-decode'

const KNOWN = ['matched', 'mismatch'] as const

describe('readCode', () => {
  it('reads a code this build knows', () => {
    expect(readCode('matched', KNOWN)).toEqual({ kind: 'known', code: 'matched' })
    expect(readCode('  mismatch ', KNOWN)).toEqual({ kind: 'known', code: 'mismatch' })
  })

  it('keeps a code it does not know as written, instead of a known one', () => {
    expect(readCode('bridge', KNOWN)).toEqual({ kind: 'unknown', raw: 'bridge' })
    expect(readCode('Matched', KNOWN)).toEqual({ kind: 'unknown', raw: 'Matched' })
  })

  it('keeps a value that is not text as its JSON', () => {
    expect(readCode(3, KNOWN)).toEqual({ kind: 'unknown', raw: '3' })
    expect(readCode({ status: 'matched' }, KNOWN)).toEqual({ kind: 'unknown', raw: '{"status":"matched"}' })
  })

  it('reads a missing, null or blank value as absent', () => {
    expect(readCode(undefined, KNOWN)).toEqual({ kind: 'absent' })
    expect(readCode(null, KNOWN)).toEqual({ kind: 'absent' })
    expect(readCode('   ', KNOWN)).toEqual({ kind: 'absent' })
  })
})
