import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import type { Rehearsal } from '../../../api/patchbay-plan-wire'
import { html } from '../../../lib/html'
import { shortJackLabel } from '../../../patchbay/patchbay-model'
import { ExampleEvent } from './example-event'
import type { Ports } from './ports'
import { ServerEvent, trialRoster, type TrialContext, type TrialInputs } from './server-event'
import { TrialReport } from './trial-results'
import { type Composition, type RecipientField, type Route } from './wiring'

export type { TrialContext, TrialInputs } from './server-event'

interface TrialProps {
  readonly trial: TrialContext
  readonly composition: Composition
  readonly routes: readonly Route[]
  readonly ports: Ports
  readonly append: boolean
  readonly scope: string
  readonly retry: TrialInputs | null
  readonly revise: (field: RecipientField, inputs: TrialInputs) => void
}

export function Trial(props: TrialProps) {
  const { trial, ports, routes, composition, scope } = props
  const sources = [...new Set(routes.map(row => row.source))]
  const retry = trial.kind === 'server' && props.retry?.account === trial.account ? props.retry : null
  const [from, choose] = useState(retry && sources.includes(retry.from) ? retry.from : sources[0]!)
  const header = useRef<HTMLHeadingElement>(null)
  useLayoutEffect(() => { header.current?.focus() }, [])
  const context = ports.examples.get(from)
  const revision = trial.kind === 'server' && props.append ? trial.revision : null
  // A lamp changes every time a Keeper starts or ends a turn. A result
  // records a point in time. Only changes to identities invalidate it.
  const roster = trialRoster(ports, context)
  return html`
    <div className="pb-recipe-scroll">
      <div className="pb-recipe-column pb-recipe-trial">
        <h4 tabIndex=${-1} ref=${header}>${trial.kind === 'server' ? '저장 전 서버에서 경로 시험' : '오프라인 조건 실습'}</h4>
        <div className="pb-recipe-controls">
          <label>시험할 사건
            <select value=${from} data-testid="recipe-trial-from"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.currentTarget.value)}>
              ${sources.map(source => html`<option key=${source} value=${source}>${shortJackLabel(source, ports.names)}</option>`)}
            </select>
          </label>
        </div>
        ${trial.kind === 'example'
          ? html`<${ExampleEvent} key=${from} from=${from} ports=${ports} composition=${composition} scope=${scope} />`
          : context ? html`
            <${ServerEvent} key=${JSON.stringify([trial.account, revision, composition.patch.toml, from, roster])}
              trial=${trial} from=${from} patch=${composition.patch} scope=${scope} ports=${ports} context=${context}
              revision=${revision} retry=${retry?.from === from ? retry : null}
              result=${(answer: Rehearsal, inputs: TrialInputs) => html`
                <${TrialReport} answer=${answer} ports=${ports} composition=${composition}
                  revise=${(field: RecipientField) => props.revise(field, inputs)} />`} />
          ` : html`<p className="pb-recipe-warn">서버에서 이 출력의 시험 사건을 제공하지 않습니다. 시험할 수 있는 다른 출력을 고르세요.</p>`}
      </div>
    </div>
  `
}
