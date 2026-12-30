export type KeeperActivity = 'turning' | 'idle' | 'resting' | 'down' | 'unobserved'

/** The list, rack, cards and drawings speak about the same observation. */
export const ACTIVITY_WORD: Readonly<Record<KeeperActivity, string>> = {
  turning: '턴 도는 중',
  idle: '턴 없음',
  resting: '모델 휴식',
  down: '멈춤',
  unobserved: '턴 안 보임',
}

/** What a turns read says about one Keeper. `unread` is not "no turn": the read left the Keeper out. */
export type KeeperTurnSeen = 'open' | 'none' | 'unread'

/** One that was only declared has never started, so it is known to run nothing. */
export function keeperTurnSeen(
  turn: { readonly status: 'ok' | 'unavailable'; readonly active: unknown } | undefined,
  declaredOnly: boolean,
): KeeperTurnSeen {
  if (turn?.status === 'ok') return turn.active === null ? 'none' : 'open'
  return declaredOnly ? 'none' : 'unread'
}

/** What a Keeper does now. Lanes and Pulse both go by it, so they count the same Keepers as running. */
export function activityOf(k: {
  readonly turn: KeeperTurnSeen
  /** Paused, or waiting for an operator to start it: known from the listing alone. */
  readonly stopped: boolean
  readonly offline: boolean
  readonly resting: boolean
}): KeeperActivity {
  switch (k.turn) {
    case 'open':
      return 'turning'
    case 'unread':
      return k.stopped ? 'down' : 'unobserved'
    case 'none':
      if (k.stopped || k.offline) return 'down'
      return k.resting ? 'resting' : 'idle'
  }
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
