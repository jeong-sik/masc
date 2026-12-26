import { describe, expect, it } from 'vitest'
import { countedSpan } from './look-parts'
import { DAY_SLOTS, HALF_HOUR_SEC } from '../../../flow-views/scene'

/** A day whose last half hour begins at 16:00 where the test runs. */
const startsAt = new Date(2026, 11, 25, 16, 0).getTime() / 1000 - (DAY_SLOTS - 1) * HALF_HOUR_SEC
const counted = (from: number, to: number) => Array.from({ length: DAY_SLOTS }, (_, i) => (i >= from && i <= to ? 1 : null))
const last = DAY_SLOTS - 1

describe('the part of a day that was counted', () => {
  it('is told from its first to its last half hour, with the day before named', () => {
    expect(countedSpan(counted(0, last), startsAt, null)).toBe('지난 24시간')
    expect(countedSpan(counted(last - 3, last), startsAt, null)).toBe('14:30부터')
    expect(countedSpan(counted(1, last), startsAt, null)).toBe('어제 17:00부터')
    expect(countedSpan(counted(0, last - 2), startsAt, null)).toBe('15:30까지')
    expect(countedSpan(counted(1, last - 2), startsAt, null)).toBe('어제 17:00부터 15:30까지')
    expect(countedSpan(counted(1, 0), startsAt, null)).toBeNull()
  })

  it('ends when the last answer came, and not with the half hour around it', () => {
    expect(countedSpan(counted(0, last - 2), startsAt, startsAt + (last - 2) * HALF_HOUR_SEC + 1500)).toBe('15:25까지')
    expect(countedSpan(counted(0, last), startsAt, startsAt + last * HALF_HOUR_SEC + 60)).toBe('16:01까지')
  })
})
