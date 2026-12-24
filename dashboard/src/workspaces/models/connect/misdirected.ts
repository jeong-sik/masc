/** A service whose program is on the computer, and accounts of it whose command finds none. Nothing in the window corrects a command. */

import { html } from '../../../lib/html'
import type { ModelSettings } from '../model-types'
import { useModels } from '../models-view'
import { say } from '../words'
import { Press } from './connect-parts'
import type { ConnectSession } from './connect-session'
import type { ConnectableService } from './connections-read'

export function LookAgain({ session, look }: { readonly session: ConnectSession; readonly look?: 'primary' }) {
  const { isLooking } = session.look.value
  return html`<${Press} look=${look} isWaiting=${isLooking} waits=${say('찾는 중', 'Looking')} onPress=${() => { void session.lookAgain() }}>${say('다시 찾기', 'Look again')}<//>`
}

/** Names the accounts where the service has others as well. */
function commandWords(settings: ModelSettings, { label, connected, misdirectedAccounts }: ConnectableService): string {
  if (connected === 1) {
    return say(
      `설정 파일의 command가 가리키는 자리에 ${label}가 없습니다. command를 고치세요.`,
      `${label} is not where command in the settings file points. Correct command.`,
    )
  }
  const accounts = settings.services.flatMap((service) => service.accounts)
  const labels = misdirectedAccounts.map((name) => accounts.find((account) => account.name === name)?.label ?? name)
  return say(
    `설정 파일에서 ${labels.map((one) => `「${one}」`).join(' ')} 계정의 command가 가리키는 자리에 ${label}가 없습니다. command를 고치세요.`,
    `${label} is not where command of ${labels.map((one) => `“${one}”`).join(', ')} in the settings file points. Correct command.`,
  )
}

export function Misdirected({ session, service }: { readonly session: ConnectSession; readonly service: ConnectableService }) {
  const { stored } = useModels()
  return service.misdirectedAccounts.length > 0 && html`
    <p data-testid="connect-misdirected">${commandWords(stored, service)}</p>
    <div className="mdl-form-acts"><${LookAgain} session=${session} /></div>
  `
}
