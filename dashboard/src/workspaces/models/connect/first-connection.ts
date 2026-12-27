/** What a workspace without a model needs first, on the page itself: everything there is to connect. */

import { useId, useRef } from 'react'
import { html } from '../../../lib/html'
import { haltOf } from '../model-types'
import { useModels } from '../models-view'
import { say } from '../words'
import { ConnectPanel, useConnectSession } from './connect-panel'

/** Stays after the first account is connected, to say what came of it and to take another. `onClose` puts it away then. */
export function FirstConnection({ onClose }: { readonly onClose: () => void }) {
  const session = useConnectSession(null, null)
  const search = useRef<HTMLInputElement>(null)
  const titleId = useId()
  const isDone = haltOf(useModels().stored)?.kind !== 'no_model'
  return html`
    <section className="mdl-card mdl-first" aria-labelledby=${titleId} data-testid="models-first-connection">
      <header className="mdl-card-head">
        <h2 id=${titleId}>${say('모델 계정 연결', 'Connect a model account')}</h2>
        <span className="mdl-gap" />
        ${isDone && html`<button type="button" className="btn-ghost btn-sm" onClick=${onClose}>${say('완료', 'Done')}</button>`}
      </header>
      <${ConnectPanel} session=${session} search=${search} />
    </section>
  `
}
