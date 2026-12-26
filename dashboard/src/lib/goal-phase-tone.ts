/**
 * Goal phases shared by Work, Pulse and Patchbay.
 */

export const GOAL_PHASES = [
  'Executing',
  'Verifying',
  'Awaiting_confirmation',
  'Blocked',
  'Paused',
  'Completed',
  'Dropped',
] as const

export type CanonicalGoalPhase = typeof GOAL_PHASES[number]

export type GoalSemanticTone = 'ok' | 'info' | 'warn' | 'err' | 'stalled' | 'idle'

const phasesByName = new Map(GOAL_PHASES.map(phase => [phase.toLowerCase(), phase] as const))

export function parseCanonicalGoalPhase(raw: string | null | undefined): CanonicalGoalPhase | null {
  return raw ? phasesByName.get(raw.trim().toLowerCase()) ?? null : null
}

export function goalPhaseSemanticTone(phase: CanonicalGoalPhase): GoalSemanticTone {
  switch (phase) {
    case 'Executing': return 'info'
    case 'Verifying': return 'stalled'
    case 'Awaiting_confirmation': return 'warn'
    case 'Blocked': return 'err'
    case 'Paused': return 'idle'
    case 'Completed': return 'ok'
    case 'Dropped': return 'idle'
  }
}
