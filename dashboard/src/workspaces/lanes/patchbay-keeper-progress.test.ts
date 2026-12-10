import { describe, expect, it } from 'vitest'
import type { KeeperNow } from './patchbay-keeper-card'
import { keeperChipTitle, keeperDot } from './patchbay-keeper-progress'

const row = (overrides: Partial<KeeperNow>): KeeperNow => ({
  name: 'ada',
  laneId: 'l1',
  laneTitle: '흐름',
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
  it('follows the list’s rows: a running turn first, then a row that needs a look', () => {
    expect(keeperDot({ kind: 'rows', rows: [row({ statusKind: 'running', tone: 'info' })] }, 'IDLE')).toBe('busy')
    expect(keeperDot({ kind: 'rows', rows: [row({ statusKind: 'failing', tone: 'bad' })] }, 'BUSY')).toBe('warn')
    expect(keeperDot({ kind: 'rows', rows: [row({ statusKind: 'awaiting_verification', tone: 'warn' })] }, null)).toBe('warn')
    expect(keeperDot({ kind: 'rows', rows: [row({})] }, 'BUSY')).toBe('idle')
  })

  it('says a Keeper the list holds with no row runs no turn, whatever the patchbay last read', () => {
    expect(keeperDot({ kind: 'quiet' }, 'BUSY')).toBe('idle')
    expect(keeperDot({ kind: 'quiet' }, null)).toBe('idle')
  })

  it('falls back on the patchbay’s read only where the list cannot say, and says nothing without one', () => {
    for (const kind of ['unread', 'unlisted'] as const) {
      expect(keeperDot({ kind }, 'BUSY')).toBe('busy')
      expect(keeperDot({ kind }, 'IDLE')).toBe('idle')
      expect(keeperDot({ kind }, null)).toBe('unknown')
    }
  })
})

describe('keeperChipTitle', () => {
  it('names what the dot follows', () => {
    expect(keeperChipTitle('ada', { kind: 'rows', rows: [row({})] }, 'BUSY')).toBe('ada · 작업 진행 · T-1 고치는 중 · 눌러서 자세히 봐요')
    expect(keeperChipTitle('ada', { kind: 'quiet' }, 'BUSY')).toBe('ada · 진행 중인 턴이 없어요 · 눌러서 자세히 봐요')
    expect(keeperChipTitle('ada', { kind: 'unlisted' }, 'BUSY')).toBe('ada · 턴이 진행 중이에요 · 눌러서 자세히 봐요')
    expect(keeperChipTitle('ada', { kind: 'unread' }, null)).toBe('ada · 지금 하는 일을 알 수 없어요 · 눌러서 자세히 봐요')
  })
})
