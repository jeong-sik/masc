/** How much of its allowance an account has used, and when that is filled again. */

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { ModelUsage } from './model-types'
import { useModels } from './models-view'
import { clockWords, daysAhead, say } from './words'

const MINUTES_IN_HOUR = 60
/** From here on the bar warns: little is left before the account rests. */
const NEARLY_FULL = 0.8

/** What a limit runs over. `null` for one that is known by its label alone. */
function lengthWords({ window, minutes }: ModelUsage): string | null {
  switch (window) {
    case 'FIVE_HOUR':
      return say('5시간', '5 hours')
    case 'SEVEN_DAY':
      return say('주간', 'Week')
    case 'MINUTES': {
      if (typeof minutes !== 'number') return null
      const hours = minutes / MINUTES_IN_HOUR
      return Number.isInteger(hours) ? say(`${hours}시간`, `${hours} hours`) : say(`${minutes}분`, `${minutes} min`)
    }
    case 'FIVE_HOUR_EXTRA':
      return say('5시간 추가 한도', '5-hour extra allowance')
    case 'SEVEN_DAY_EXTRA':
      return say('7일 추가 한도', '7-day extra allowance')
    case 'MONTH':
      return say('월간', 'Month')
    case 'WHOLE_PLAN':
      return say('구독 전체', 'Whole plan')
    case 'CURRENT':
      return say('현재 구간', 'Current window')
    case 'KEY_CREDIT':
      return say('키 한도', 'Key limit')
    case 'SESSION':
      return say('세션 한도', 'Session limit')
    case 'INCLUDED_CREDIT':
      return say('포함된 크레딧', 'Included credit')
    case 'PURCHASED_CREDIT':
      return say('구매한 크레딧', 'Purchased credit')
    case 'BALANCE':
      return say('잔액', 'Balance')
    case 'OTHER':
      return null
    default: {
      const unnamed: '%future added value' = window
      void unnamed
      return null
    }
  }
}

/** The server labels a window where an account has several limits: two of them can be of the same length. */
export function windowName(usage: ModelUsage): string {
  return [lengthWords(usage), usage.label].flatMap((part) => part ?? []).join(' · ') || say('사용량', 'Usage')
}

/** When the lines were heard, where that was on an earlier day. Some accounts tell of their allowance only while they answer. */
export function heardWords(usage: readonly ModelUsage[], now: number): readonly string[] {
  const whenOf = ({ observedAt }: ModelUsage) => resolveCopy(clockWords(observedAt, now))
  const earlier = usage.filter(({ observedAt }) => daysAhead(observedAt, now) !== 0)
  return [...new Set(earlier.map(whenOf))].map((when) => {
    const lines = earlier.filter((line) => whenOf(line) === when)
    const which = lines.length === usage.length ? '' : `: ${lines.map(windowName).join(', ')}`
    return say(`${when}에 들은 값${which}`, `Heard ${when}${which}`)
  })
}

function moneyWords(amount: number, currency: string | null | undefined): string {
  return `${amount.toLocaleString(undefined, { maximumFractionDigits: 2 })}${currency ? ` ${currency}` : ''}`
}

function UsageLine({ usage }: { readonly usage: ModelUsage }) {
  const { now } = useModels()
  const name = windowName(usage)
  const { usedFraction, remaining } = usage
  if (typeof usedFraction !== 'number') {
    if (typeof remaining !== 'number') return null
    return html`<li className="mdl-usage" data-kind="balance"><span>${name}</span><span className="tnum">${say(
      `${moneyWords(remaining, usage.currency)} 남았습니다`,
      `${moneyWords(remaining, usage.currency)} left`,
    )}</span></li>`
  }
  const percent = Math.round(usedFraction * 100)
  const back = typeof usage.resetsAt === 'number' && usage.resetsAt > now ? clockWords(usage.resetsAt, now) : null
  return html`
    <li
      className="mdl-usage" data-level=${usedFraction >= NEARLY_FULL ? 'high' : undefined}
      title=${back ? say(`${back.ko}에 다시 찹니다`, `Resets ${back.en}`) : undefined}
    >
      <span>${name}</span>
      <span className="mdl-bar" aria-hidden="true"><span style=${{ inlineSize: `${Math.min(100, percent)}%` }} /></span>
      <span className="mdl-usage-part tnum">${say(`${percent}% 씀`, `${percent}% used`)}</span>
      <span className="mdl-usage-back tnum">${back && say(back.ko, back.en)}</span>
    </li>
  `
}

export function UsageLines({ usage }: { readonly usage: readonly ModelUsage[] }) {
  const { now } = useModels()
  if (usage.length === 0) return null
  return html`
    <ul className="mdl-usages">${usage.map((line, index) => html`<${UsageLine} key=${index} usage=${line} />`)}</ul>
    ${heardWords(usage, now).map((words) => html`<p key=${words} className="mdl-hint">${words}</p>`)}
  `
}
