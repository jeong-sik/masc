/**
 * A Keeper's health word, read against the closed set the server writes
 * (`Keeper_status_runtime.keeper_health_to_string`), and the word the
 * dashboard shows for it. `unknown` is the dashboard's own word, for a row
 * that carries no health.
 */

const KEEPER_HEALTHS = ['healthy', 'idle', 'failing', 'offline', 'unknown'] as const
export type KeeperHealth = (typeof KEEPER_HEALTHS)[number]

/** The server's word, or `null` when it is outside the closed set. */
export function parseKeeperHealth(raw: string | null | undefined): KeeperHealth | null {
  if (raw == null) return null
  const word = raw.trim().toLowerCase()
  return KEEPER_HEALTHS.find((known) => known === word) ?? null
}

function keeperHealthWord(health: KeeperHealth): string {
  switch (health) {
    case 'healthy': return '정상'
    case 'idle': return '첫 턴 전'
    case 'failing': return '오류'
    case 'offline': return '오프라인'
    case 'unknown': return '알 수 없음'
  }
}

/** The chip text for a raw health word. A word outside the set is shown as
 *  sent, so a state a newer server adds stays visible instead of renamed. */
export function keeperHealthLabel(raw: string): string {
  const health = parseKeeperHealth(raw)
  return health === null ? raw : keeperHealthWord(health)
}

/** Only a Keeper known to be well is green. */
export function keeperHealthTone(raw: string): 'ok' | 'bad' | 'default' {
  switch (parseKeeperHealth(raw)) {
    case 'healthy':
    case 'idle': return 'ok'
    case 'failing': return 'bad'
    case 'offline':
    case 'unknown':
    case null: return 'default'
  }
}

/** The phases a Keeper goes through, as the server names them. */
const KEEPER_PHASES = ['offline', 'running', 'draining', 'paused', 'stopped', 'crashed', 'restarting'] as const
export type KeeperPhase = (typeof KEEPER_PHASES)[number]

/** The phase of a Keeper row, or `null` when it is outside the closed set. */
export function parseKeeperPhase(raw: string): KeeperPhase | null {
  const word = raw.trim().toLowerCase()
  return KEEPER_PHASES.find((known) => known === word) ?? null
}

const PHASE_WORDS: Record<KeeperPhase, string> = {
  offline: '꺼짐',
  running: '켜짐',
  draining: '멈추는 중',
  paused: '일시정지',
  stopped: '꺼짐',
  crashed: '오류로 멈춤',
  restarting: '다시 켜지는 중',
}

/** The short words for a raw phase. A phase outside the set is shown as sent. */
export function keeperPhaseLabel(raw: string): string {
  const phase = parseKeeperPhase(raw)
  return phase === null ? raw : PHASE_WORDS[phase]
}

/** A Keeper that is written down and was never started. */
export const NOT_STARTED_LABEL = '시작 안 함'
