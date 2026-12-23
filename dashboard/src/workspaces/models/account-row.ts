/** One account of a service: its place, whether it can answer, and what is left of it. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { settingsSectionPath } from '../../routes/paths'
import type { ModelAccount, ModelService } from './model-types'
import { useModels } from './models-view'
import { accountWords, askedOf, toneOf } from './standing-words'
import { UsageLines } from './usage-lines'
import { agoWords, say } from './words'

export interface AccountRowProps {
  readonly service: ModelService
  readonly account: ModelAccount
  /** Its place among those every step calls. `null` for one that stands alone, or answers only a step that names it. */
  readonly number: number | null
}

/** Accounts of the same login share one allowance. It is said once, at the later of them. */
function sharedWith(service: ModelService, account: ModelAccount): readonly string[] {
  const rank = (name: string) => service.accounts.findIndex((entry) => entry.name === name)
  return account.sameLoginAs.flatMap((name) => {
    const other = service.accounts[rank(name)]
    return other && rank(name) < rank(account.name) ? [other.label] : []
  })
}

/** How long ago an account that waits for a person was refused, which tells whether that was before or after the person helped. */
function RefusedAt({ at }: { readonly at: number }) {
  useNowSecondsTicker()
  const ago = agoWords(at, nowSecondsSignal.value)
  return html`<span className="mdl-account-when">${ago ? say(`${ago.ko}에 거절`, `Refused ${ago.en}`) : say('방금 거절', 'Refused just now')}</span>`
}

export function AccountRow({ service, account, number }: AccountRowProps) {
  const { stored, now, onNavigate } = useModels()
  const tone = toneOf(account.enabled, account.standing)
  const state = resolveCopy(accountWords(stored, service, account, now))
  const shared = sharedWith(service, account)
  return html`
    <li
      className=${number === null ? 'mdl-account' : 'mdl-account mdl-account--numbered'} data-testid="models-account" data-account=${account.name}
      data-off=${account.enabled ? undefined : 'true'}
    >
      <div className="mdl-account-line">
        ${number !== null && html`<span className="mdl-account-no tnum">${number}</span>`}
        <span className="mdl-dot" data-tone=${tone} aria-hidden="true" />
        <span className="mdl-account-name" title=${account.login ?? undefined}>${account.label}</span>
        <span className=${account.enabled && account.standing?.state === 'VERIFIED' ? 'sr-only' : 'mdl-account-state'}>
          ${tone === 'bad' && typeof account.accountFactNotedAt === 'number' && html`<${RefusedAt} at=${account.accountFactNotedAt} />${' '}`}
          ${askedOf(service.kind, account)
            ? html`<button type="button" className="mdl-link" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${state}</button>`
            : state}
        </span>
      </div>
      ${account.enabled && html`<${UsageLines} usage=${account.usage} />`}
      ${shared.length > 0 && html`<p className="mdl-hint">${say(
        `「${shared.join('」, 「')}」 계정과 같은 로그인이라 한도를 나눠 씁니다.`,
        `Same login as “${shared.join('”, “')}”, so they share one allowance.`,
      )}</p>`}
    </li>
  `
}
