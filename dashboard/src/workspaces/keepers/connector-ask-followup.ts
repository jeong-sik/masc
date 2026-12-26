import { useEffect, useState } from 'react'
import { graphql } from 'relay-runtime'
import type {
  ConnectorAskFollowupQuery,
  ConnectorAskFollowupQuery$data,
} from '../../__generated__/ConnectorAskFollowupQuery.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { html } from '../../lib/html'

const query = graphql`
  query ConnectorAskFollowupQuery($id: ID!) {
    node(id: $id) {
      ... on KeeperAsk {
        resolution {
          ... on KeeperAskAnswered {
            turn { state at disposition }
            toolResults { succeeded failed unconfirmed latest { tool at } }
          }
        }
      }
    }
  }
`

type Resolution = NonNullable<NonNullable<ConnectorAskFollowupQuery$data['node']>['resolution']>
type Turn = NonNullable<Resolution['turn']>
type ToolResults = NonNullable<Resolution['toolResults']>

const time = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'medium' })
const when = (seconds: number | null | undefined) => seconds == null ? '' : ` · ${time.format(seconds * 1000)}`

function finished(disposition: Turn['disposition']): string {
  switch (disposition) {
    case 'COMPLETED': return '답을 받은 턴이 끝났습니다'
    case 'CHECKPOINTED': return '답을 받은 턴이 중간 저장하고 멈췄습니다'
    case 'INPUT_REQUIRED': return '답을 받은 턴이 다른 입력을 기다리며 멈췄습니다'
    case 'CANCELLED': return '답을 받은 턴이 취소되었습니다'
    case 'SKIPPED': return '답을 받은 턴을 건너뛰었습니다'
    case 'FAILED': return '답을 받은 턴이 실패했습니다'
    case 'RESTED': return '런타임이 휴식 중이라 답을 받은 턴이 멈췄습니다'
    default: return '답을 받은 턴이 끝났지만 결과를 알 수 없습니다'
  }
}

export function turnText(turn: Turn | null | undefined): string {
  if (!turn) return '턴 기록을 읽지 못했습니다'
  switch (turn.state) {
    case 'NOT_STARTED': return '아직 답을 받은 턴이 없습니다'
    case 'TAKEN_WITHOUT_TURN': return `턴 기록 없이 대기열에서 빠졌습니다${when(turn.at)}`
    case 'STARTED': return `답을 받은 턴이 시작되었고, 끝난 기록은 아직 없습니다${when(turn.at)}`
    case 'FINISHED': return `${finished(turn.disposition)}${when(turn.at)}`
    case 'CANCELLED': return `답이 대기열에서 취소되었습니다${when(turn.at)}`
    default: return '알 수 없는 턴 상태입니다. 페이지를 새로고침하세요.'
  }
}

export function toolText(results: ToolResults | null | undefined): string {
  if (!results) return '도구 기록을 읽지 못했습니다'
  const { succeeded, failed, unconfirmed, latest } = results
  if (!latest) return '도구를 부른 기록이 없습니다'
  const counts = [
    succeeded > 0 && `성공 ${succeeded}번`,
    failed > 0 && `실패 ${failed}번`,
    unconfirmed > 0 && `결과 미확인 ${unconfirmed}번`,
  ].filter(Boolean).join(', ')
  return `도구 호출 ${counts} · 마지막 ${latest.tool}${when(latest.at)}`
}

/** Nothing after these states changes what became of the answer. A turn that ended
 *  any other way than completed leaves the answer in the queue for the next one. */
function settled(turn: Turn | null | undefined): boolean {
  return turn?.state === 'CANCELLED'
    || (turn?.state === 'FINISHED' && turn.disposition === 'COMPLETED')
}

/** What the Keeper did with the answer to the question `id`: read when the record
 *  is opened, and again as turns finish until one completes with it. */
export function AskFollowup({ id }: { id: string }) {
  const [attempt, reread] = useState(0)
  const [read, setRead] = useState<Resolution | 'reading' | 'failed'>('reading')
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    void fetchRelaySnapshot<ConnectorAskFollowupQuery>(query, { id }, { signal: controller.signal })
      .then(result => {
        if (controller.signal.aborted || !isEpochCurrent(epoch)) return
        setRead(result.ok ? result.value.node?.resolution ?? 'failed' : 'failed')
      })
    return () => controller.abort()
  }, [id, attempt])
  const over = typeof read === 'object' && settled(read.turn)
  useEffect(() => over ? undefined : followReads(['ask_followup'], () => reread(i => i + 1)), [id, over])
  return html`<div className="ct-followup" aria-live="polite">
    <strong>답한 뒤</strong>
    ${read === 'reading' ? html`<span role="status">확인 중…</span>`
      : read === 'failed' ? html`<span role="alert">답한 뒤의 일을 확인할 수 없습니다.</span>`
      : html`<span data-disposition=${read.turn?.disposition}>${turnText(read.turn)}</span>
        <span data-failed=${(read.toolResults?.failed ?? 0) > 0}>${toolText(read.toolResults)}</span>`}
    ${read !== 'reading' && html`<button type="button"
      onClick=${() => { setRead('reading'); reread(i => i + 1) }}>다시 확인</button>`}
  </div>`
}
