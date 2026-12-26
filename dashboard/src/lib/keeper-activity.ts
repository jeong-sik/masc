export type KeeperActivity = 'turning' | 'idle' | 'resting' | 'down' | 'unobserved'

/** The list, rack, cards and drawings speak about the same observation. */
export const ACTIVITY_WORD: Readonly<Record<KeeperActivity, string>> = {
  turning: '턴 도는 중',
  idle: '턴 없음',
  resting: '모델 휴식',
  down: '멈춤',
  unobserved: '턴 안 보임',
}

function coverage(running: number, unread: number): 'exact' | 'minimum' | 'unknown' {
  if (unread === 0) return 'exact'
  return running > 0 ? 'minimum' : 'unknown'
}

/** Paused Keepers are known to be down even when the reader cannot see their turns. */
export function countActivity(states: Iterable<KeeperActivity>) {
  let running = 0, unread = 0
  for (const state of states) {
    if (state === 'turning') running++
    if (state === 'unobserved') unread++
  }
  return { running, unread, kind: coverage(running, unread) }
}

export function runningCount(running: number, unread: number, format: (n: number) => string = String): string {
  switch (coverage(running, unread)) {
    case 'exact': return format(running)
    case 'minimum': return `${format(running)}+`
    case 'unknown': return '—'
  }
}
