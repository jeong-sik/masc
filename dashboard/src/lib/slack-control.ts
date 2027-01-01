/** Replies from the Slack account and Keeper routes in lib/auth. */
import { isRecord } from './type-guards'

export function slackAnswer<T>(read: (raw: unknown) => T) {
  return (raw: unknown, status: number): T => {
    if (status !== 200 || !isRecord(raw) || 'error' in raw) {
      throw new Error('Slack 요청 결과를 확인하지 못했습니다.')
    }
    return read(raw)
  }
}

export function slackRemoval(raw: unknown, status: number): null {
  if (status !== 204 || raw !== null) throw new Error('Slack 연결 해제 결과를 확인하지 못했습니다.')
  return null
}

/** lib/auth/slack_control_code.ml issues a different wire value for
 * each action. Sending the wrong kind of code changes who gets access. */
export function slackControlCode(kind: 'link' | 'owner' | 'guest', value: unknown): string {
  const prefix = `masc-${kind}-`
  if (typeof value !== 'string' || !value.startsWith(prefix) || !/^[0-9a-f]{32}$/.test(value.slice(prefix.length))) {
    throw new Error('용도에 맞는 Slack 코드를 받지 못했습니다.')
  }
  return value
}
