/** Read metadata shared by the awaiting queue and task-specific verification history. */
export interface VerificationCoverage {
  readonly backlogError: string | null
  readonly backlogRecovery: string | null
  readonly unreadableTotal: number | null
  readonly unresolvedTotal: number | null
  readonly total: number | null
  readonly truncated: boolean
}
