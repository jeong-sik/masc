export type KeeperResolvedApprovalDecision = 'approve' | 'reject'

export function normalizeKeeperResolvedApprovalDecision(
  raw: string | null | undefined,
): KeeperResolvedApprovalDecision | null {
  if (raw === 'approve' || raw === 'reject') return raw
  return null
}
