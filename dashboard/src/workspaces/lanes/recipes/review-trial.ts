import { useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import type { Rehearsal, TrialResult } from '../../../api/patchbay-plan-wire'
import {
  cableDelivery, shortJackLabel, wakeModeText,
  type PatchbayPatch, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { outcomes, stopReasons, trialFilter } from '../patchbay-trial-outcomes'
import { indexPorts, sampleBranch, type Ports } from './ports'
import { ServerEvent, trialRoster, type ServerTrial } from './server-event'
import './review-trial.css'

export interface ReviewTrialProps {
  readonly trial: ServerTrial
  readonly snapshot: PatchbaySnapshot
  readonly before: PatchbayPatch
  readonly draft: PatchbayPatch
  readonly baseline: string
}

/** An effect may combine multiple cables. Resolve its ids only on the
 * document it came from; the other side can reuse an id at a different jack. */
function DecisionList({ title, patch, result, ports }: {
  readonly title: string; readonly patch: PatchbayPatch; readonly result: TrialResult; readonly ports: Ports
}) {
  const cables = new Map(patch.cables.map(c => [c.id, c]))
  const utilities = new Map(patch.utilities.map(u => [u.id, u]))
  const label = (jack: string) => shortJackLabel(jack, ports.names, utilities)
  const route = (id: string) => {
    const cable = cables.get(id)!
    const filter = trialFilter(cable)
    return html`<div key=${id} data-cable=${id}>
      ${label(cable.fromJack)} → <strong>${label(cable.toJack)}</strong>
      ${cableDelivery(cable)?.kind === 'keeper' && html`<span> · ${wakeModeText(cable.wake)}</span>`}
      ${filter && html`<span> · ${filter}</span>`}
      <code>${id}</code>
    </div>`
  }
  return html`
    <section aria-label=${title}>
      <strong>${title}</strong>
      ${!result.effects.length && !result.skipped?.length && html`<p>이 사건에 대한 전달 결정 없음</p>`}
      ${result.effects.map((effect, i) => html`
        <div key=${i} data-effect=${effect.kind}>
          <b>${outcomes[effect.kind]}</b>
          ${effect.cables.map(route)}
          ${effect.kind === 'wake' && effect.cables.length > 1 && html`<small>같은 Keeper에게 한 번만 전달</small>`}
        </div>
      `)}
      ${result.skipped?.map(({ cable, reason }) => html`
        <div key=${cable} data-skip=${reason}>
          <b>${stopReasons[reason]}</b>
          ${route(cable)}
        </div>
      `)}
    </section>
  `
}

function Results({ answer, before, draft, baseline, ports }: Pick<ReviewTrialProps, 'before' | 'draft' | 'baseline'> & {
  readonly answer: Rehearsal; readonly ports: Ports
}) {
  if (answer.kind !== 'compared') return html`<p role="alert">두 버전의 시험 결과를 확인할 수 없습니다.</p>`
  return html`
    <div className="pb-version-results" data-testid="pb-version-results">
      <${DecisionList} title=${baseline} patch=${before} result=${answer.before} ports=${ports} />
      <${DecisionList} title="현재 초안" patch=${draft} result=${answer.sample} ports=${ports} />
    </div>
    <p>시험 당시의 수신 후보입니다. 그룹에서 실제로 받은 사람은 통과 기록에서 확인하세요.</p>
  `
}

/** A Switch listening to all verdicts needs a concrete decision. Retain
 * removed outputs only while the current catalogue still offers them. */
export function ReviewTrial({ trial, snapshot, before, draft, baseline }: ReviewTrialProps) {
  const ports = useMemo(() => indexPorts(snapshot), [snapshot])
  const offered = useMemo(() => {
    const wired = new Set([...before.cables, ...draft.cables].map(c => c.fromJack))
    const all = ports.verdictSource !== null && wired.has(ports.verdictSource)
    return snapshot.outJacks.flatMap(({ jack, produced }) => {
      if (!produced || (!wired.has(jack) && !(all && sampleBranch(jack, ports) !== null))) return []
      const context = ports.examples.get(jack)
      return context ? [{ jack, context }] : []
    })
  }, [snapshot, ports, before, draft])
  const [picked, pick] = useState(offered[0]?.jack ?? '')
  const selected = offered.find(o => o.jack === picked)
  if (!offered.length) return html`<p role="note">두 버전의 출력 중 지금 시험할 수 있는 사건이 없습니다.</p>`
  return html`
    <div className="pb-version-trial">
      <label>시험할 사건
        <select className="pb-dsl-select" data-testid="pb-version-source" value=${selected?.jack ?? ''}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => pick(e.currentTarget.value)}>
          ${!selected && html`<option disabled value="">출력이 사라졌습니다. 다시 선택하세요.</option>`}
          ${offered.map(({ jack }) => html`<option key=${jack} value=${jack}>${shortJackLabel(jack, ports.names)} · ${jack}</option>`)}
        </select>
      </label>
      ${selected && html`
        <${ServerEvent} key=${JSON.stringify([trial.account, trial.revision, before.toml, draft.toml, selected.jack, trialRoster(ports, selected.context)])}
          trial=${trial} from=${selected.jack} scope="" ports=${ports} context=${selected.context}
          before=${before} patch=${draft} revision=${trial.revision}
          result=${(answer: Rehearsal) => html`
            <${Results} answer=${answer} before=${before} draft=${draft} baseline=${baseline} ports=${ports} />
          `} />
      `}
    </div>
  `
}
