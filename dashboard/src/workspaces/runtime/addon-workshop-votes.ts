import { useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { modelLabelForId, type ModelIdentityIndex, type ModelLabelIndex } from './addon-role-plan'
import { matchesOrder, previousVotes, type Evidence, type Review, type Vote } from './addon-workshop-evidence'

const stages = { design: '자료와 근거', storyboard: '장면 설계', page: '완성 화면' }
const decisions = { accept: '모델 전원 동의', revise: '수정 필요', cross_check: '원본 대조', pending: '판정 수집 중', blocked: '판정 보류' }
const final = { accept: '승인', revise: '수정 요청', missing: '추가 장면 필요' }
const roles = { direction: '설계 검수', reader: '그림 판독', editor: '사실 대조' }
const conclusions = { accept: '동의', revise: '수정', partial: '일부 확인', pending: '대기', blocked: '보류' }
const tone = { accept: 'ok', revise: 'warn', partial: 'warn', blocked: 'warn', missing: 'warn', pending: 'muted', cross_check: 'muted' }
const rank = { revise: 0, blocked: 1, partial: 2, pending: 3, accept: 4 }
const target = (v: Vote) => [v.plate === 'main' ? '본 그림' : v.plate, v.width && v.width + 'px'].filter(Boolean).join(' · ')

// The panel's decision and the Keeper's verdict are independent. Even full
// agreement can be followed by a request for changes to the actual page.
function outcome({ stage, decision, keeper, archived, required, votes }: Review, identities?: ModelIdentityIndex) {
  const covered = matchesOrder(required, votes, identities)
  const independent = stage === 'page' && (decision === 'accept' || decision === 'cross_check')
  const title = [stages[stage], archived && '참고 기록', independent && '독립 검수자'].filter(Boolean).join(' · ')
  if (!covered && decision === 'accept') return { title, verdict: '합의 미확인', models: null, accent: 'muted', covered }
  const verdict = independent ? (keeper ? final[keeper] : '최종 판정 미확인') : decisions[decision]
  const models = independent ? decisions[decision] : null
  const accent = archived ? 'muted' : tone[independent ? keeper ?? 'pending' : decision]
  return { title, verdict, models, accent, covered }
}

/** A separate reading at another width is another check by the same reviewer. */
function byModel(votes: readonly Vote[]) {
  const groups = new Map<string, Vote[]>()
  for (const vote of [...votes].sort((a, b) => rank[a.verdict] - rank[b.verdict])) {
    const key = JSON.stringify([vote.role, vote.model, vote.model ? null : vote.slot])
    const group = groups.get(key)
    if (group) group.push(vote)
    else groups.set(key, [vote])
  }
  return [...groups]
}

function Ballots({ votes, previous, labels }: { votes: readonly Vote[]; previous: ReadonlyMap<Vote, Vote>; labels?: ModelLabelIndex }) {
  const first = votes[0]!
  const slots = [...new Set(votes.map(v => v.slot).filter((s): s is string => !!s))]
  const name = first.model ? modelLabelForId(first.model, labels) : '모델명 미기록'
  return html`<li className="wc-model" aria-label=${roles[first.role] + ' · ' + name}>
    <div className="wc-line"><b>${name}</b><span>${first.model ? '배정 모델 · ' : ''}${roles[first.role]}</span></div>
    <ul className="wc-ballots">
      ${votes.map((v, i) => html`<li key=${i} data-tone=${tone[v.verdict]}>
        <span className="ap-badge">${conclusions[v.verdict]}</span>
        <div>
          ${target(v) && html`<b>${target(v)}</b>`}
          ${previous.has(v) && previous.get(v)!.verdict !== v.verdict && html`
            <p className="wc-changed">이전 판정 · ${conclusions[previous.get(v)!.verdict]} → ${conclusions[v.verdict]}</p>`}
          ${v.note && html`<p>${v.note}</p>`}
          ${!v.note && !target(v) && html`<p>${v.verdict === 'pending' ? '응답을 기다리고 있습니다.' : '상세 기록 없음'}</p>`}
        </div>
      </li>`)}
    </ul>
    ${(first.model || slots.length > 0) && html`<details className="wc-source">
      <summary>모델과 연결 기록</summary>
      ${first.model && html`<div>배정 모델 <code>${first.model}</code></div>`}
      ${slots.length === 1 ? html`<div>확인된 연결 <code>${slots[0]}</code></div>`
        : votes.map((v, i) => v.slot && html`<div key=${i}>${target(v)} <code>${v.slot}</code></div>`)}
    </details>`}
  </li>`
}

const guidance = {
  pending: '모든 담당자의 답변이 도착해야 판정을 마칠 수 있습니다.',
  revise: '지적이 남아 있습니다. 다른 모델이 동의해도 수정이 필요합니다.',
  blocked: '근거가 부족하거나 판정을 확인할 수 없는 항목이 있습니다.',
  cross_check: '독립 검수자가 모델이 지적한 장면을 원본과 대조합니다.',
  accept: '모델이 모든 검사 항목에 동의했습니다.',
}
function Round({ panel, history, identities, labels }: { panel: Review; history: readonly Review[]; identities?: ModelIdentityIndex; labels?: ModelLabelIndex }) {
  const { decision, keeper, votes } = panel
  const [filter, focus] = useState<'all' | 'issues' | 'changes'>('all')
  const previous = previousVotes(panel, history, identities)
  const changes = votes.filter(v => previous.has(v) && previous.get(v)!.verdict !== v.verdict)
  const issues = votes.filter(v => v.verdict !== 'accept' && v.verdict !== 'pending')
  const active = filter === 'changes' && changes.length ? 'changes'
    : filter === 'issues' && issues.length && issues.length < votes.length ? 'issues' : 'all'
  const visible = active === 'changes' ? changes : active === 'issues' ? issues : votes
  const pending = votes.filter(v => v.verdict === 'pending').length
  const agreed = votes.filter(v => v.verdict === 'accept').length
  const { title, verdict, models, accent, covered } = outcome(panel, identities)
  return html`
    <div className="wc-outcome" role="group" aria-label="검수 결과" data-tone=${accent}>
      <div className="wc-line">
        <strong>${title}</strong>
        <span className="ap-badge">${verdict}</span>
      </div>
      ${panel.archived ? html`<p>이전 검수 방식에서 남긴 참고 기록입니다.</p>`
        : !keeper && (covered || decision !== 'accept') && html`<p>${guidance[decision]}</p>`}
      ${models && html`<div className="wc-line wc-final"><b>${models}</b></div>`}
      ${!covered ? html`<p>전체 배정과 응답을 대조하지 못했습니다. 기록이 있는 항목만 보여 드립니다.</p>` : html`<div className="wc-summary">
        <strong>검토 항목 ${votes.length}건</strong>
        <span>동의 ${agreed}</span><span>확인 필요 ${votes.length - agreed - pending}</span><span>대기 ${pending}</span>
      </div>`}
    </div>
    ${panel.retries > 0 && html`<p>교체된 요청 ${panel.retries}건은 중복 집계에서 제외했습니다.</p>`}
    ${votes.some(v => v.model === null) && html`<p>모델명이 기록되지 않은 응답은 확인된 연결까지만 표시합니다.</p>`}
    ${previous.size > 0 && html`<p>같은 모델과 역할이 맡은 ${previous.size}건을 이전 검수와 비교했습니다.
      ${panel.stage === 'page' && '그림과 화면 너비, 조작 순서를 대조하고 판독 질문이 달라진 독자 항목은 제외합니다.'}</p>`}
    ${(changes.length > 0 || issues.length > 0 && issues.length < votes.length) && html`
      <div className="lw-switch" role="group" aria-label="판정 필터">
        <button type="button" aria-pressed=${active === 'all'} onClick=${() => focus('all')}>전체 ${votes.length}</button>
        ${issues.length > 0 && issues.length < votes.length && html`
          <button type="button" aria-pressed=${active === 'issues'} onClick=${() => focus('issues')}>확인 필요 ${issues.length}</button>`}
        ${changes.length > 0 && html`
          <button type="button" aria-pressed=${active === 'changes'} onClick=${() => focus('changes')}>판정 변경 ${changes.length}</button>`}
      </div>`}
    <ul className="wc-votes" aria-label="역할별 모델 응답">
      ${byModel(visible).map(([key, items]) => html`<${Ballots} key=${key} votes=${items} previous=${previous} labels=${labels} />`)}
    </ul>
  `
}

export function ModelVotes({ result, selected, select, identities, labels }: {
  result: Evidence; selected: string | null; select: (revision: string) => void
  identities?: ModelIdentityIndex; labels?: ModelLabelIndex
}) {
  const panels = [...result.panels].reverse()
  const index = Math.max(0, panels.findIndex(p => p.revision === selected))
  const current = panels[index]
  if (result.panels_unavailable || !current) return html`
    <p className="lw-warning" role="status">판정 기록과 검수 대상을 대조하지 못했습니다.</p>`
  return html`<section className="wc-section" aria-label="모델별 판정">
    <h4>모델별 판정</h4>
    ${panels.length > 1 && html`<label className="wc-picker">검수 이력
      <select value=${String(index)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
        const next = panels[e.currentTarget.selectedIndex]
        if (next) select(next.revision)
      }}>
        ${panels.map((p, i) => {
          const { title, verdict, models } = outcome(p, identities)
          return html`<option key=${p.revision} value=${String(i)}>
            ${[i === 0 ? '최근' : '이전 ' + i, verdict, title, models].filter(Boolean).join(' · ')}
          </option>`
        })}
      </select>
    </label>`}
    ${result.omitted > 0 && html`<small>응답 크기 제한으로 이전 기록 ${result.omitted}건은 생략했습니다.</small>`}
    <${Round} key=${current.revision} panel=${current} history=${result.panels} identities=${identities} labels=${labels} />
  </section>`
}
