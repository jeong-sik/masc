import { html } from '../../lib/html'
import { isServingWorker, type LaneAddonInstanceRow } from './types'
import { authSession, canAccessAdmin, canManageWorkspaceContent } from '../../core/auth'
import { modelJobPath, ROUTE } from '../../routes/paths'
import { hostWaits, type ModelWait } from './addon-host-wait'
import { focusAskCard, type WaitingAskCards } from './addon-ask-focus'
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
    month: 'long', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
    second: date.getSeconds() ? '2-digit' : undefined,
  })}</time>`
}

function NextEvent() {
  return html`<div role="note">
    <p>이 요청에 따로 예약된 재시도는 없습니다. 모델 연결 변경, 워커 동작 완료, 다른 요청의 재시도 시각 도달 등으로 이 Add-on이 대기 목록을 다시 확인합니다. 상태 조회는 모델을 호출하지 않습니다.</p>
    <p>연결마다 실패 원인이 다를 수 있습니다. ${canAccessAdmin(authSession.value)
      ? '모델 연결별 인증과 권한도 확인하세요.'
      : '관리자에게 모델 연결별 인증과 권한 확인을 요청하세요.'}</p>
  </div>`
}

function ModelJob({ job, live }: { job: string; live: boolean }) {
  return live && canAccessAdmin(authSession.value)
    ? html`<a className="lw-link" href=${'#' + modelJobPath(job)}>${job} 모델 연결 확인 →</a>`
    : html`<code>${job}</code>`
}

export function ModelWaitNotice({ wait }: { wait: ModelWait }) {
  return html`
    <div className="lw-host-wait" role="status" data-risk=${wait.atRisk || undefined}>
      ${wait.atRisk && html`<b>${wait.label}</b>`}
      ${wait.onNextEvent && html`<${NextEvent} />`}
      ${wait.until !== null && html`<div>재시도 가능 · <${WaitTime} seconds=${wait.until} /></div>`}
      ${wait.deadline !== null && html`<div>응답 기한 · <${WaitTime} seconds=${wait.deadline} /></div>`}
      ${wait.atRisk && html`<p className="lw-warning">현재 연결로는 기한 안에 답을 받기 어렵습니다.</p>`}
      ${wait.job ? html`<${ModelJob} job=${wait.job} live=${true} />`
        : wait.atRisk && canManageWorkspaceContent(authSession.value) && html`<a className="lw-link" href=${'#' + ROUTE.models}>모델 연결 확인 →</a>`}
    </div>`
}

interface HostStatusProps {
  readonly instance: LaneAddonInstanceRow
  readonly refresh: () => void
  readonly askCards?: { readonly targets: WaitingAskCards; readonly refreshing: boolean }
  readonly retryBinding?: () => void
  readonly retrying?: boolean
}

export function AddonHostStatus({ instance, refresh, askCards, retryBinding, retrying }: HostStatusProps) {
  const host = instance.host_requests
  const stopping = instance.runtime_presence === 'live' && instance.stopping === true
  const live = instance.runtime_presence === 'live' && !instance.stopping
  const serving = isServingWorker(instance)
  const failed = live && instance.phase.kind === 'failed'
  const notice = failed
    ? 'Add-on 실행 중 오류가 발생했습니다. 실행 상태가 돌아오면 기존 작업의 마지막 단계를 확인해 주세요.'
    : problem(host?.issue)
  const requests = hostWaits(instance)
  const partial = host?.waiting_complete === false
  const unlisted = partial && host?.cycles === 0
  const heading = notice ? '요청 처리 확인 필요'
    : unlisted ? (live ? '첫 조회 대기' : '요청 목록 미확인')
      : partial ? '대기 목록 일부' : '요청 대기'
  const scope = live ? 'Add-on 전체' : stopping ? '중지 중' : '이전 실행'
  const unlistedNotice = live ? '아직 요청 목록을 확인하지 못했습니다.'
    : stopping ? '첫 조회 전에 중지를 요청했습니다.'
      : '요청 목록을 확인하기 전에 실행이 종료되었습니다.'
  const retry = failed && instance.stopping === false && !!instance.instance_id && !!instance.incarnation
    && unlisted && host?.can_retry_binding === true && retryBinding
  if (!notice && !requests.length && !partial) return null
  // A changing retry time must not close an operator's expanded group.
  const groups = new Map<string, typeof requests>()
  for (const request of requests) {
    const group = groups.get(request.label) ?? []
    group.push(request)
    groups.set(request.label, group)
  }
  return html`
    <section className="la-overview la-host-status" data-attention=${!!notice || undefined} aria-label="Add-on 요청">
      <div role="status">
        <strong>${scope} · ${heading}</strong>
        ${notice && html`<p>${notice}</p>`}
        ${unlisted && html`<p>${unlistedNotice}${retry && ' 관측 오류를 해결한 뒤 다시 관측을 요청하세요.'}</p>`}
        ${partial && !unlisted && html`<p>요청 목록의 일부만 확인했습니다. 표시된 건수는 전체 대기 건수와 다를 수 있습니다.</p>`}
      </div>
      ${Array.from(groups, ([label, group]) => {
        const common = group.every(row => row.until === group[0]!.until) ? group[0]!.until : null
        const caption = live && !failed ? '재시도 가능' : '당시 재시도 기준'
        return html`<details key=${label}>
          <summary>${failed ? '마지막 확인 · ' : ''}${label} · ${group.length}건${common !== null && html`
            · ${caption} <${WaitTime} seconds=${common} />`}</summary>
          ${serving && group[0]?.onNextEvent && html`<${NextEvent} />`}
          <ul aria-label="요청 번호">${group.map(({ id, until, job }, i) => {
            const target = id && askCards?.targets.get(id)
            return html`<li key=${i}>
              ${job && html`<${ModelJob} job=${job} live=${serving} /> · `}
              <code>${id ?? '번호 미확인'}</code>${common === null && until !== null && html`
                · ${caption} <${WaitTime} seconds=${until} />`}
              ${target && html`<button type="button" className="btn-ghost" aria-controls=${target.anchor}
                aria-label=${`질문으로 이동 · ${id}`} aria-disabled=${askCards?.refreshing}
                onClick=${askCards?.refreshing ? undefined : () => focusAskCard(target.anchor, target.block)}>질문으로 이동</button>`}
            </li>`
          })}</ul>
        </details>`
      })}
      ${live && html`<div className="la-toolbar">
        ${retry && html`<button type="button" className="btn-primary" onClick=${retry}
          aria-busy=${retrying} disabled=${retrying}>${retrying ? '관측 요청 중…' : '관측 다시 요청'}</button>`}
        <button type="button" className="btn-ghost" onClick=${refresh}>요청 상태 다시 불러오기</button>
      </div>`}
    </section>`
}
