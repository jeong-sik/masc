import { html } from '../../lib/html'
import type { LaneAddonInstanceRow } from './types'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { ROUTE } from '../../routes/paths'
import { hostWaits, type ModelWait } from './addon-host-wait'
import './addon-overview.css'
import { isRecord } from '../../lib/type-guards'

// This is the last host cycle for a plugin. It cannot tell which question
// was affected or whether a provider ran. Details can quote private input.
function problem(issue: unknown) {
  if (!isRecord(issue)) return null
  switch (issue.kind) {
    case 'listing_refused':
      return 'MASC가 Add-on의 요청 목록을 받아들이지 못했습니다. 새 요청이 모델에 전달되지 않았을 수 있습니다. 실행 중인 MASC와 Add-on의 버전이 맞는지 확인해 주세요.'
    case 'listing_failed':
      return '요청 목록을 읽지 못했습니다. Add-on이 실행 중인지 확인해 주세요.'
    case 'no_exact_runner':
      return '모델 요청을 실행할 연결이 없습니다. MASC에서 모델 연결과 실행 설정을 확인해 주세요.'
    case 'no_web_search_runner':
      return '검색 요청을 처리할 연결이 없습니다. MASC의 검색 설정을 확인해 주세요.'
    case 'result_delivery_failed':
      return 'Add-on으로 보낸 결과의 전달을 확인하지 못했습니다. 다시 의뢰하기 전에 기존 작업 기록을 확인해 주세요.'
    case 'relisted_delivered_request':
      return '결과를 보낸 요청이 목록에 다시 나타났습니다. 같은 요청을 다시 보내기 전에 기존 결과를 확인해 주세요.'
    case 'exact_record_failed':
    case 'ask_record_failed':
      return '요청 기록을 저장하지 못했습니다. 실행 여부를 먼저 확인해 주세요.'
    default:
      return 'Add-on 요청을 처리하는 중 문제가 생겼습니다. 최근 실행 기록을 확인해 주세요.'
  }
}

function WaitTime({ seconds }: { seconds: number }) {
  const date = new Date(seconds * 1000)
  return html`<time dateTime=${date.toISOString()}>${date.toLocaleString('ko-KR', {
    month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
  })}</time>`
}

export function ModelWaitNotice({ wait }: { wait: ModelWait }) {
  return html`
    <div className="lw-host-wait" role="status" data-risk=${wait.atRisk || undefined}>
      ${wait.atRisk && html`<b>${wait.label}</b>`}
      ${wait.until !== null && html`<div>재시도 가능 · <${WaitTime} seconds=${wait.until} /></div>`}
      ${wait.deadline !== null && html`<div>응답 기한 · <${WaitTime} seconds=${wait.deadline} /></div>`}
      ${wait.atRisk && html`<p className="lw-warning">기한 전에 다시 시도하기 어렵습니다. 더 일찍 응답할 수 있는 모델을 연결하세요.</p>`}
      ${wait.atRisk && canManageWorkspaceContent(authSession.value) && html`<a className="lw-link" href=${'#' + ROUTE.models}>모델 연결 확인 →</a>`}
    </div>`
}

export function AddonHostStatus({ instance, refresh }: { instance: LaneAddonInstanceRow; refresh: () => void }) {
  const host = instance.host_requests
  const live = instance.runtime_presence === 'live' && !instance.stopping
  const failed = live && instance.phase.kind === 'failed'
  const notice = failed
    ? 'Add-on 실행 중 오류가 발생했습니다. 실행 상태가 돌아오면 기존 작업의 마지막 단계를 확인해 주세요.'
    : problem(host?.issue)
  const requests = hostWaits(instance)
  if (!notice && !requests.length) return null
  const groups = new Map<string, { label: string; until: number | null; ids: string[] }>()
  for (const { id, label, until } of requests) {
    const key = JSON.stringify([label, until])
    const group = groups.get(key) ?? { label, until, ids: [] }
    group.ids.push(id ?? '번호 미확인')
    groups.set(key, group)
  }
  return html`
    <section className="la-overview la-host-status" data-attention=${!!notice || undefined} aria-label="Add-on 요청">
      <div role="status">
        <strong>${live ? 'Add-on 전체' : '이전 실행'} · ${notice ? '요청 처리 확인 필요' : '요청 대기'}</strong>
        ${notice && html`<p>${notice}</p>`}
      </div>
      ${Array.from(groups, ([key, { label, until, ids }]) => html`
        <details key=${key}>
          <summary>${failed ? '마지막 확인 · ' : ''}${label} · ${ids.length}건${until !== null && html`
            · ${live && !failed ? '재시도 가능' : '당시 재시도 기준'} <${WaitTime} seconds=${until} />`}</summary>
          <ul aria-label="요청 번호">${ids.map((id, i) => html`<li key=${i}><code>${id}</code></li>`)}</ul>
        </details>`)}
      ${live && html`<div className="la-toolbar"><button type="button" className="btn-ghost" onClick=${refresh}>요청 상태 다시 불러오기</button></div>`}
    </section>`
}
