import { Fragment, useCallback, useState, type ReactElement } from 'react'
import { html } from '../../lib/html'
import { readReplacement, type Replacement, type WriteLocation } from './keeper-memory-replacement-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { outcomeLabels } from './turn-outcome'

type Turn = Replacement['subsequent']['turns'][number]
interface Props extends WriteLocation {
  readonly memoryId?: string
  readonly named: boolean
  readonly tools: (turnRef: string, after: string) => ReactElement
}

const endLabel = (outcome: Turn['outcome']) => outcome === null ? '종료 기록 없음' : outcomeLabels[outcome]

function appearance(assembly: Turn['assembly']) {
  switch (assembly.status) {
    case 'missing': return '조립본 없음'
    case 'unavailable': return '조립 기록 확인 불가'
    case 'unobserved': return '개별 ID 기록 없음'
    case 'observed': {
      const ids = [assembly.before && '교체 전', assembly.after && '교체 직후',
        ...(assembly.later ?? []).map(seq => `후속 변경 #${seq}`)].filter(Boolean)
      const matched = ids.length ? `${ids.join(' · ')} ID 포함` : null
      if (assembly.later === null) return `${matched ?? '교체 전·직후 ID 없음'} · 이후 변경 ID 미확인`
      return matched ?? '관련 ID 없음'
    }
  }
}

function Journal({ value }: { value: Replacement }) {
  const j = value.journal
  if (j.status === 'conflict') return html`<p role="status">하나의 변경 경로를 확인할 수 없습니다. 이전 ID로 되돌아온 경우에도 추적을 멈춥니다.</p>`
  if (!('moves' in j)) return html`<p>연속된 원장을 확인할 수 없습니다. 저장 영수증만 확인했습니다.</p>`
  return html`<div className="km-replacement-journal">
    <p>${j.status === 'direct' ? '직접 기록 일치' : '압축 이력에서 이동 확인'} · 원장 #${j.matched_seq}부터 #${j.through_seq}까지</p>
    ${j.from_checkpoint !== null && html`<p>체크포인트 #${j.from_checkpoint} 이전 이력은 확인할 수 없습니다.</p>`}
    <p className="kp-roster-sub">${j.status === 'direct'
      ? '작성 주체와 대화 추적 ID가 일치합니다. 원장에는 실행 ID가 없습니다.'
      : '압축 이력에는 작성 주체와 실행 ID가 남지 않습니다.'}</p>
    <p>${j.moves.length > 0 && `이후 ${j.moves.length}회 변경 · `}
      ${j.removed_at === null ? `개정 ${j.through_revision}까지 연결됨` : `원장 #${j.removed_at}에서 삭제되어 추적 종료`}</p>
    ${j.moves.some(m => m.relation === 'merge') && html`<p className="kp-roster-sub">병합된 기억에는 다른 내용도 섞일 수 있습니다.</p>`}
    <details className="km-times">
      <summary>변경 순서와 기억 ID</summary>
      <dl>
        <dt>교체 전</dt><dd><code>${value.before}</code></dd>
        <dt>교체 직후</dt><dd><code>${value.after}</code></dd>
        ${j.moves.map(m => html`<${Fragment} key=${m.seq}>
          <dt>#${m.seq} ${m.relation === 'merge' ? '병합' : '수정'}</dt><dd><code>${m.target}</code></dd>
        <//>`)}
      </dl>
    </details>
  </div>`
}

const boundaries: Record<Replacement['subsequent']['coverage'], string> = {
  complete: '조회 시작 시점의 마지막 턴까지 확인했습니다.',
  more: '다음 턴 기록이 더 있습니다.',
  gap: '기록이 끊겨 이후 턴을 확인할 수 없습니다.',
  reset: '대화 초기화 지점에서 멈췄습니다.',
  overlap: '앞선 턴이 닫히기 전에 다음 턴이 시작되어 연결을 멈췄습니다.',
  missing: '교체 요청이 있었던 턴을 찾지 못했습니다.',
  ambiguous: '같은 턴 참조가 여러 번 나와 후속 턴을 연결하지 않았습니다.',
}

function Page({ source, cursor, nextPage }: {
  source: Props; cursor: string | null; nextPage: (cursor: string) => void
}) {
  const { keeper, turnRef, executionId } = source
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    readReplacement({ keeper, turnRef, executionId }, cursor, signal),
  [keeper, turnRef, executionId, cursor]), false, true, { retainOnError: false })
  const value = read.received ? read.data : null
  if (!value) return html`<${KeeperReadNotice} label="교체 이력" read=${read} />`
  if (value.outcome !== 'committed') {
    const label = {
      unconfirmed: '이 호출에서 교체가 저장됐는지 확인할 수 없습니다.',
      refused: '저장이 거절됐습니다. 이 호출로 바뀐 기억은 없습니다.',
      unchanged: '이미 처리됐거나 기존 기억이 유지되어 새로 저장한 내용이 없습니다.',
    }
    return html`<p role="status">${label[value.outcome]}</p>`
  }
  const page = value.subsequent
  const next = page.next
  return html`<section className="km-replacement" aria-label="교체 이력">
    <div>
      <strong>${source.memoryId === value.before ? '선택한 기억의 교체 저장 확인' : '교체 저장 확인'} · 개정 ${value.revision}</strong>
        <p>${value.disposition === 'inserted' ? '새 기억을 추가했습니다.' : '이미 있던 기억을 다시 확인했습니다.'}</p>
        ${value.invalidated > 0 && html`<p>근거가 사라져 파생 기억 ${value.invalidated}건도 삭제됐습니다.</p>`}
      <p className="kp-roster-sub">${value.summary_retained === null ? '별도 요약의 보존 여부는 미확인입니다.'
        : value.summary_retained ? '별도 요약이 남았습니다. 이전 내용이 남았는지는 알 수 없습니다.' : '교체 당시 별도 요약은 비어 있었습니다.'}</p>
    </div>
    <${Journal} value=${value} />
    <div>
      <strong>후속 턴의 첫 입력 조립본</strong>
      ${page.source_found && html`<p>N · 교체 요청 턴 · ${endLabel(page.source_outcome)}</p>`}
      ${page.turns.length > 0 && html`
        <p className="kp-roster-sub">한 턴을 여러 번 준비했다면 마지막 조립본을 봅니다. 같은 ID가 있어도 판본, 모델 전달, 판단에 미친 영향은 알 수 없습니다.</p>
        <ol aria-label="교체 이후 시작된 턴">
          ${page.turns.map(t => html`<li key=${t.turn_ref}>
            <div className="km-turn-appearance">
              <span>N+${t.distance} · ${t.runtime || '런타임 미상'}</span>
              <span>${endLabel(t.outcome)}</span>
              <span>${appearance(t.assembly)}</span>
            </div>
            <details className="km-times">
              <summary>턴 참조와 교체 직후 ID의 후속 요청</summary>
              <p><code>${t.turn_ref}</code></p>
              ${source.tools(t.turn_ref, value.after)}
            </details>
          </li>`)}
        </ol>
      `}
      ${page.coverage === 'complete' && !page.turns.length && html`<p>이후에 시작된 턴이 없습니다.</p>`}
      <p className="kp-roster-sub">${boundaries[page.coverage]}</p>
      ${next !== null && html`<button type="button" className="btn-ghost" onClick=${() => nextPage(next)}>다음 턴 보기</button>`}
    </div>
  </section>`
}

export function ReplacementHistory(source: Props) {
  const [pages, setPages] = useState<readonly (string | null)[]>([])
  const cursor = pages.at(-1)
  return html`
    <button type="button" className="btn-ghost" aria-expanded=${cursor !== undefined}
      onClick=${() => setPages(cursor === undefined ? [null] : [])}>
      ${cursor !== undefined ? '교체 이력 접기' : source.named ? '교체 이후 보기' : '교체 여부 확인'}
    </button>
    ${pages.length > 1 && html`<button type="button" className="btn-ghost"
      onClick=${() => setPages(pages.slice(0, -1))}>이전 턴 보기</button>`}
    ${cursor !== undefined && html`<${Page} key=${cursor ?? 'first'} cursor=${cursor} source=${source}
      nextPage=${(next: string) => setPages([...pages, next])} />`}
  `
}
