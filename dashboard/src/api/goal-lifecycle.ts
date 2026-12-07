export type GoalResumePhase = 'executing' | 'verifying' | 'awaiting_confirmation'

/** Suspensions require an explicit live restore state. No fabricated default. */
export function decodeGoalResumePhase(phase: string, raw: unknown): GoalResumePhase | null {
  if (phase === 'paused' || phase === 'blocked') {
    if (raw === 'executing' || raw === 'verifying' || raw === 'awaiting_confirmation') return raw
    throw new Error(`Goal ${phase} requires a valid resume_phase`)
  }
  if (raw != null) throw new Error('Only a suspended Goal may carry resume_phase')
  return null
}
