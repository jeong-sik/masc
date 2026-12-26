export type KeeperActivity = 'turning' | 'idle' | 'resting' | 'down' | 'unobserved'

/** The list, rack, cards and drawings speak about the same observation. */
export const ACTIVITY_WORD: Readonly<Record<KeeperActivity, string>> = {
  turning: '턴 도는 중',
  idle: '턴 없음',
  resting: '모델 휴식',
  down: '멈춤',
  unobserved: '턴 안 보임',
}

/** Some running turns may be missing. With none observed the count is unknown. */
export function runningCount(running: number, unread: number): string {
  if (unread === 0) return String(running)
  return running === 0 ? '—' : `${running}+`
}
