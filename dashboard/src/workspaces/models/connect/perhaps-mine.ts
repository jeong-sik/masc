/** Asks whether an account that came while no answer did is the one a person connected. Somebody else may have connected it. */

import { useEffect, useRef } from 'react'
import { html } from '../../../lib/html'
import { useModels } from '../models-view'
import { say } from '../words'
import type { ConnectFlow } from './connect-flow'
import { isFocusLost, outcomeWords, Press } from './connect-parts'
import type { RowOutcome } from './row-state'

export function PerhapsMine({ flow, row, outcome }: {
  readonly flow: ConnectFlow
  readonly row: string
  readonly outcome: Extract<RowOutcome, { readonly kind: 'perhaps' }>
}) {
  const { stored } = useModels()
  const holder = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (holder.current && isFocusLost(holder.current)) holder.current.querySelector('button')?.focus({ preventScroll: true })
    holder.current?.scrollIntoView({ block: 'nearest' })
  }, [])
  const settle = (isMine: boolean) => () => { void flow.settle(row, isMine) }
  return html`
    <div ref=${holder} className="mdl-ask" role="group" aria-label=${say('연결한 계정 확인', 'Which account it is')} data-testid="connect-perhaps">
      <p role="alert">${outcomeWords(outcome, stored)} ${say('방금 연결한 계정이 맞습니까?', 'Is it the one you just connected?')}</p>
      <div className="mdl-form-acts">
        <${Press} look="primary" onPress=${settle(true)}>${say('맞습니다', 'Yes, it is')}<//>
        <${Press} onPress=${settle(false)}>${say('아닙니다', 'No')}<//>
      </div>
    </div>
  `
}
