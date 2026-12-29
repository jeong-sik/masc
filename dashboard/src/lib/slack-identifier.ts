// Mirror Slack_identifier and Authz_types.Slack_id on the server. This is
// MASC's account limit. IDs are ASCII and must never be truncated to fit.
export const SLACK_ID_LIMIT = 64

export function isSlackId(raw: unknown): raw is string {
  return typeof raw === 'string' && raw.length <= SLACK_ID_LIMIT && /^[A-Z0-9]+$/.test(raw)
}

export function isSlackMemberId(id: string): boolean {
  return id.length >= 2 && (id[0] === 'U' || id[0] === 'W') && isSlackId(id)
}

export function isSlackChannelId(id: string): boolean {
  return id.length >= 2 && (id[0] === 'C' || id[0] === 'G') && isSlackId(id)
}
