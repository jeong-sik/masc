/** What the limits are called that a service names by a word of its own. The server says which one it is. */

import type { UsageOwnLimit } from '../../__generated__/OperatorAccountsReadRuntimeAccountsQuery.graphql'
import type { BilingualCopy } from '../../lib/copy'

export type OwnLimit = Exclude<UsageOwnLimit, '%future added value'>

export const OWN_LIMIT_WORDS: Readonly<Record<OwnLimit, BilingualCopy>> = {
  FIVE_HOUR_EXTRA: { ko: '5시간 추가 한도', en: '5-hour extra allowance' },
  SEVEN_DAY_EXTRA: { ko: '7일 추가 한도', en: '7-day extra allowance' },
  MONTH: { ko: '월간', en: 'Month' },
  WHOLE_PLAN: { ko: '구독 전체', en: 'Whole plan' },
  CURRENT: { ko: '현재 구간', en: 'Current window' },
  KEY_CREDIT: { ko: '키 한도', en: 'Key limit' },
  KEY_SPEND: { ko: '키 누적 사용액', en: 'Key spend so far' },
  SESSION: { ko: '세션 한도', en: 'Session limit' },
  INCLUDED_CREDIT: { ko: '포함된 크레딧', en: 'Included credit' },
  PURCHASED_CREDIT: { ko: '구매한 크레딧', en: 'Purchased credit' },
  BALANCE: { ko: '잔액', en: 'Balance' },
  EXTRA_CREDIT: { ko: '추가 사용 크레딧', en: 'Extra usage credit' },
  FREE_REQUESTS: { ko: '무료 모델 하루 요청', en: 'Free model requests a day' },
  TOOL_CALLS: { ko: '도구 호출 한도', en: 'Tool call limit' },
}

/** `null` also for a kind that a newer server names. */
export function knownOwnLimit(limit: UsageOwnLimit | null | undefined): OwnLimit | null {
  return limit != null && limit !== '%future added value' && limit in OWN_LIMIT_WORDS ? limit : null
}
