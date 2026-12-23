/** What a person does for an account that cannot be got into: a press that opens the connect window at it, or where its key is. */

import { html } from '../../lib/html'
import { ProgramKey } from './connect/connect-parts'
import { openConnect } from './connect/opening'
import { wayBackIn } from './connect/way-back-in'
import type { ModelAccount, ModelService } from './model-types'
import { useModels } from './models-view'
import { say } from './words'

/** What the press is called, `null` for an account that nothing on this screen can let in. */
export function wayInWords(service: ModelService, account: ModelAccount): string | null {
  if (account.billing === 'LOCAL') return null
  switch (wayBackIn(service, account).kind) {
    case 'login':
    case 'terminal':
      return say('다시 로그인', 'Sign in again')
    case 'key':
      return say('키 바꾸기', 'Replace the key')
    case 'key_of_program':
      return null
  }
}

export function WayIn({ service, account, onGo }: { readonly service: ModelService; readonly account: ModelAccount; readonly onGo: () => void }) {
  const { mayChange } = useModels()
  const words = wayInWords(service, account)
  if (words === null) return account.billing !== 'LOCAL' && html`<${ProgramKey} />`
  return mayChange && html`
    <button
      type="button" className="btn-ghost btn-sm"
      onClick=${() => {
        onGo()
        openConnect(service.name, account.name)
      }}
    >${words}</button>
  `
}
