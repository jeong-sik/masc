import { useEffect, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { AddonWebhookReceiptsQuery } from '../../__generated__/AddonWebhookReceiptsQuery.graphql'
import { isEpochCurrent, currentSessionEpoch } from '../../core/auth'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { html } from '../../lib/html'

const query = graphql`
  query AddonWebhookReceiptsQuery($installationId: String!, $runId: String!) {
    laneAddonWebhookReceipts(installationId: $installationId, runId: $runId) {
      observedAt
      direction
      status
      httpStatus
    }
  }
`

type Rows = NonNullable<AddonWebhookReceiptsQuery['response']['laneAddonWebhookReceipts']>
type State = { kind: 'idle' | 'loading' | 'error' } | { kind: 'ready'; rows: Rows }

const labels: Readonly<Record<string, string>> = {
  received: '수신됨', confirmed: '전달 확인', not_sent: '미전송', unconfirmed: '전달 미확인',
}

export function WebhookReceipts({ installationId, runId }: {
  readonly installationId: string
  readonly runId: string
}) {
  const [refresh, setRefresh] = useState(0)
  const [state, setState] = useState<State>({ kind: 'idle' })

  useEffect(() => {
    if (refresh === 0) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    setState({ kind: 'loading' })
    const failed = () => {
      if (!controller.signal.aborted && isEpochCurrent(epoch)) setState({ kind: 'error' })
    }

    void fetchRelaySnapshot<AddonWebhookReceiptsQuery>(
      query, { installationId, runId }, { signal: controller.signal, noStore: true },
    ).then(result => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      const rows = result.ok ? result.value.laneAddonWebhookReceipts : null
      if (rows == null) failed()
      else setState({ kind: 'ready', rows })
    }).catch(failed)

    return () => controller.abort()
  }, [installationId, runId, refresh])

  return html`
    <section aria-label="호스트 Webhook 영수증">
      <h4>호스트 Webhook 영수증</h4>
      <button type="button" className="btn-ghost" disabled=${state.kind === 'loading'}
        onClick=${() => setRefresh(n => n + 1)}>${refresh === 0 ? '영수증 조회' : '영수증 새로고침'}</button>
      ${state.kind === 'loading' && html`<p role="status">영수증을 불러오는 중입니다.</p>`}
      ${state.kind === 'error' && html`<p role="alert">영수증을 조회할 수 없습니다.</p>`}
      ${state.kind === 'ready' && (state.rows.length === 0
        ? html`<p role="status">이 설치 실행의 영수증이 없습니다.</p>`
        : html`<ul>${state.rows.map((row, index) => html`
            <li key=${index}>
              ${new Date(row.observedAt * 1000).toLocaleString('ko-KR')} ·
              ${row.direction === 'INBOUND' ? '수신' : '발신'} ·
              ${labels[row.status] ?? '상태 확인 불가'}${row.httpStatus == null ? '' : ` · HTTP ${row.httpStatus}`}
            </li>
          `)}</ul>`)}
    </section>
  `
}
