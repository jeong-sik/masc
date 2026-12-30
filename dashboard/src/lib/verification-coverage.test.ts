import { describe, expect, it } from 'vitest'
import {
  formatVerificationCoverageDetails,
  readVerificationCoverage,
} from './verification-coverage'

describe('lib/verification-coverage', () => {
  it('coerces non-negative safe integers, trims error/recovery text, and rejects negative/float/NaN counts', () => {
    expect(readVerificationCoverage({
      backlogError: '  backlog offline  ',
      backlogRecovery: '   ',
      unreadableTotal: 4,
      awaitingUnresolvedTotal: 0,
      total: 12,
      truncated: true,
    })).toEqual({
      backlogError: 'backlog offline',
      backlogRecovery: null,
      unreadableTotal: 4,
      unresolvedTotal: 0,
      total: 12,
      truncated: true,
    })

    expect(readVerificationCoverage({
      backlogError: null,
      backlogRecovery: '  replayed snapshot ',
      unreadableTotal: -1,
      awaitingUnresolvedTotal: 1.5,
      total: Number.NaN,
      truncated: 'true',
    })).toEqual({
      backlogError: null,
      backlogRecovery: 'replayed snapshot',
      unreadableTotal: null,
      unresolvedTotal: null,
      total: null,
      truncated: false,
    })

    expect(readVerificationCoverage({
      unreadableTotal: Number.POSITIVE_INFINITY,
      awaitingUnresolvedTotal: Number.MAX_SAFE_INTEGER + 1,
    })).toEqual({
      backlogError: null,
      backlogRecovery: null,
      unreadableTotal: null,
      unresolvedTotal: null,
      total: null,
      truncated: false,
    })
  })

  it('formats partial, recovery, and truncation clauses only when counts are positive or truncated', () => {
    expect(formatVerificationCoverageDetails(readVerificationCoverage({
      unreadableTotal: 0,
      awaitingUnresolvedTotal: 0,
      truncated: false,
    }))).toEqual([])

    expect(formatVerificationCoverageDetails(readVerificationCoverage({
      backlogRecovery: 'recovered',
      awaitingUnresolvedTotal: 2,
      unreadableTotal: 3,
      truncated: true,
    }))).toEqual([
      '대기 기록 누락 2건',
      '읽기 불가 3건',
      '일부 항목만 표시',
    ])

    expect(formatVerificationCoverageDetails(readVerificationCoverage({
      awaitingUnresolvedTotal: -2,
      unreadableTotal: 1,
      truncated: false,
    }))).toEqual(['읽기 불가 1건'])
  })
})
