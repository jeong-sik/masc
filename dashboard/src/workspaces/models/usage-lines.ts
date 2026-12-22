/** How much of its allowance an account has used, and when that is filled again. */

import { html } from '../../lib/html'
import type { ModelUsage } from './model-types'
import { useModels } from './models-view'
import { clockWords, say } from './words'

const MINUTES_IN_HOUR = 60
/** From here on the bar warns: little is left before the account rests. */
const NEARLY_FULL = 0.8

function windowName(usage: ModelUsage): string {
  const { minutes } = usage
  switch (usage.window) {
    case 'FIVE_HOUR':
      return say('5시간', '5 hours')
    case 'SEVEN_DAY':
      return say('주간', 'Week')
    case 'MINUTES': {
      if (typeof minutes !== 'number') return usage.label ?? say('사용량', 'Usage')
      const hours = minutes / MINUTES_IN_HOUR
      return Number.isInteger(hours) ? say(`${hours}시간`, `${hours} hours`) : say(`${minutes}분`, `${minutes} min`)
    }
    case 'OTHER':
      return usage.label ?? say('사용량', 'Usage')
    default: {
      const unnamed: '%future added value' = usage.window
      void unnamed
      return usage.label ?? say('사용량', 'Usage')
    }
  }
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
  if (usage.length === 0) return null
  return html`<ul className="mdl-usages">${usage.map((line, index) => html`<${UsageLine} key=${index} usage=${line} />`)}</ul>`
}
