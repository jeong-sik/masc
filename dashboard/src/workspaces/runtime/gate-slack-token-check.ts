// A refused or unverified assignment leaves the existing Keeper app intact.

type SlackTokenCheck =
  | { readonly outcome: 'refused'; readonly token: 'app' | 'bot'; readonly detail: string }
  | { readonly outcome: 'no_answer'; readonly token: 'app' | 'bot'; readonly detail: string }

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function decodeSlackTokenCheck(body: unknown): SlackTokenCheck | null {
  if (!isRecord(body) || !isRecord(body.token_check)) return null
  const { outcome, token, detail } = body.token_check
  if (token !== 'app' && token !== 'bot') return null
  if (typeof detail !== 'string') return null
  if (outcome === 'refused') return { outcome, token, detail }
  if (outcome === 'no_answer') return { outcome, token, detail }
  return null
}

/** The line to show for a save that Slack's answer stopped, or `null` when the
 *  response is some other failure. */
export function slackTokenCheckMessage(body: unknown): string | null {
  if (isRecord(body) && body.code === 'slack_app_already_assigned'
      && typeof body.keeper_name === 'string' && body.keeper_name.trim()) {
    return `이 Slack 앱은 이미 ${body.keeper_name} Keeper에 등록돼 있습니다. Keeper마다 별도의 앱을 만들어 연결하세요.`
  }
  const check = decodeSlackTokenCheck(body)
  if (check === null) return null
  const tokenLabel = check.token === 'app' ? '앱 토큰(xapp-)' : '봇 토큰(xoxb-)'
  switch (check.outcome) {
    case 'refused':
      return `Slack 이 ${tokenLabel}을 받지 않았습니다(${check.detail}). 아무것도 바꾸지 않았습니다.`
    case 'no_answer':
      return `Slack 에 ${tokenLabel}을 확인하지 못했습니다(${check.detail}). 아무것도 바꾸지 않았습니다. 잠시 뒤 다시 저장하세요.`
  }
}

/** A token a save route can take: the prefix, a value after it, and no space
 *  or control character. Slack itself checks the value when the server saves. */
export function isValidSlackToken(value: string, prefix: 'xapp-' | 'xoxb-'): boolean {
  return value.startsWith(prefix) && value.length > prefix.length && /^[\x21-\x7e]+$/.test(value)
}
