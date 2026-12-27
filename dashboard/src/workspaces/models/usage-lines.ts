/** How much of its allowance an account has used, and when that is filled again. */

import { resolveCopy } from '../../lib/copy'
import { daysAhead } from '../../lib/format-time'
import { html } from '../../lib/html'
import { OWN_LIMIT_WORDS } from '../runtime/own-limit-words'
import type { ModelService, ModelUsage } from './model-types'
import { useModels } from './models-view'
import { toneOf } from './standing-words'
import { clockWords, say } from './words'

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
    case 'SEVEN_DAY_EXTRA':
    case 'MONTH':
    case 'WHOLE_PLAN':
    case 'CURRENT':
    case 'KEY_CREDIT':
    case 'KEY_SPEND':
    case 'SESSION':
    case 'INCLUDED_CREDIT':
    case 'PURCHASED_CREDIT':
    case 'BALANCE':
    case 'EXTRA_CREDIT':
    case 'FREE_REQUESTS':
    case 'TOOL_CALLS':
      return resolveCopy(OWN_LIMIT_WORDS[window])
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

const percentOf = (usedFraction: number): number => Math.round(usedFraction * 100)
const usedWords = (usedFraction: number): string => say(`${percentOf(usedFraction)}% 씀`, `${percentOf(usedFraction)}% used`)

/** The limit an account comes to first. One that has been filled again since the provider spoke of it is left out: nobody knows how much of it is used by now. */
function tightest(usage: readonly ModelUsage[], now: number): { readonly limit: ModelUsage; readonly used: number } | null {
  const known = usage.flatMap((limit) =>
    typeof limit.usedFraction === 'number' && (typeof limit.resetsAt !== 'number' || limit.resetsAt > now) ? [{ limit, used: limit.usedFraction }] : [])
  return known.sort((one, other) => other.used - one.used)[0] ?? null
}

/** How much is left on a service: said of the account with the most, among those that can answer right now. `null` while no provider says. */
export function roomWords({ accounts, undecided }: ModelService, now: number): string | null {
  const [roomiest] = accounts
    .filter(({ enabled, place, standing }) => enabled && (undecided || typeof place === 'number') && ['ok', 'off'].includes(toneOf(true, standing)))
    .flatMap(({ label, usage }) => {
      const first = tightest(usage, now)
      return first ? [{ label, ...first }] : []
    })
    .sort((one, other) => one.used - other.used)
  if (!roomiest) return null
  const { label, limit, used } = roomiest
  return `${accounts.length > 1 ? `${say(`「${label}」`, `“${label}”`)} ` : ''}${windowName(limit)} ${usedWords(used)}`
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
  const back = typeof usage.resetsAt === 'number' && usage.resetsAt > now ? clockWords(usage.resetsAt, now) : null
  return html`
    <li
      className="mdl-usage" data-level=${usedFraction >= NEARLY_FULL ? 'high' : undefined}
      title=${back ? say(`${back.ko}에 다시 찹니다`, `Resets ${back.en}`) : undefined}
    >
      <span>${name}</span>
      <span className="mdl-bar" aria-hidden="true"><span style=${{ inlineSize: `${Math.min(100, percentOf(usedFraction))}%` }} /></span>
      <span className="mdl-usage-part tnum">${usedWords(usedFraction)}</span>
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
