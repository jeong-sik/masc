/** What the limits are called that a provider names by a code of its own. */

import type { BilingualCopy } from '../../lib/copy'

const WORDS: Readonly<Record<string, BilingualCopy>> = {
  seven_day_overage_included: { ko: '7일 추가 한도', en: '7-day extra allowance' },
  five_hour_overage_included: { ko: '5시간 추가 한도', en: '5-hour extra allowance' },
  monthly: { ko: '월간', en: 'Monthly' },
  weekly: { ko: '주간', en: 'Weekly' },
  daily: { ko: '일간', en: 'Daily' },
  'free model requests, daily': { ko: '무료 모델 일간 요청', en: 'Free model requests, daily' },
  '1 x unit 5': { ko: '단위 한도 (1×5)', en: 'Unit limit (1×5)' },
  'usage (provider resetTime)': { ko: '구독 전체', en: 'Whole plan' },
}

/** `null` for a code without words here. */
export const windowLabelWords = (label: string): BilingualCopy | null => WORDS[label] ?? null
