import { describe, expect, it } from 'vitest'
import type { KeeperNow } from './patchbay-keeper-card'
import { keeperChipTitle, keeperDot } from './patchbay-keeper-progress'

const row = (overrides: Partial<KeeperNow>): KeeperNow => ({
  name: 'ada',
  statusKind: 'working',
  statusLabel: '작업 진행',
  tone: 'ok',
  startedAtMs: null,
  whatText: 'T-1 고치는 중',
  whyText: null,
  whereText: '로컬',
  ...overrides,
})

describe('keeperDot', () => {
  it('follows the list’s card: a running turn first, then a card that needs a look', () => {
    expect(keeperDot({ kind: 'row', row: row({ statusKind: 'running', tone: 'info' }) }, 'IDLE')).toBe('busy')
    expect(keeperDot({ kind: 'row', row: row({ statusKind: 'failing', tone: 'bad' }) }, 'BUSY')).toBe('warn')
    expect(keeperDot({ kind: 'row', row: row({ statusKind: 'awaiting_verification', tone: 'warn' }) }, null)).toBe('warn')
    expect(keeperDot({ kind: 'row', row: row({}) }, 'BUSY')).toBe('idle')
  })

  it('says a Keeper the list holds with no card runs no turn, whatever the patchbay last read', () => {
    expect(keeperDot({ kind: 'quiet' }, 'BUSY')).toBe('idle')
    expect(keeperDot({ kind: 'quiet' }, null)).toBe('idle')
  })

  it('falls back on the patchbay’s read only where the list cannot say, and says nothing without one', () => {
    for (const kind of ['unread', 'untold'] as const) {
      expect(keeperDot({ kind }, 'BUSY')).toBe('busy')
      expect(keeperDot({ kind }, 'IDLE')).toBe('idle')
      expect(keeperDot({ kind }, null)).toBe('unknown')
    }
  })
})

describe('keeperChipTitle', () => {
  it('names what the dot follows', () => {
    expect(keeperChipTitle('ada', { kind: 'row', row: row({}) }, 'BUSY')).toBe('ada · 작업 진행 · T-1 고치는 중')
    expect(keeperChipTitle('ada', { kind: 'quiet' }, 'BUSY')).toBe('ada · 실행 중인 턴 없음')
    expect(keeperChipTitle('ada', { kind: 'untold' }, 'BUSY')).toBe('ada · 현재 턴 미확인 · 패치베이 표시 · 처리 중')
    expect(keeperChipTitle('ada', { kind: 'unread' }, 'IDLE')).toBe('ada · 현재 턴 미확인 · 패치베이 표시 · 유휴')
    expect(keeperChipTitle('ada', { kind: 'unread' }, null)).toBe('ada · 현재 턴 미확인')
  })
})
