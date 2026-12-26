import type { PassageTurn } from '../../patchbay/cable-passages'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { turnOutcomeLabel } from '../keepers/turn-outcome'

export function PassageTurnDetail({ turn, queued }: { readonly turn: PassageTurn; readonly queued: boolean }) {
  switch (turn.kind) {
    // The row already says it is in the queue. No finished log is scanned
    // while that is true, and no opening time may be visible to this reader.
    case 'unobserved': return queued ? null : html`<span role="note">최근 턴에서 처리 결과 미확인</span>`
    case 'unreadable': return html`<span>턴 기록 읽기 실패</span>`
    case 'running': return html`<span>턴 진행 중 · ${formatDateTimeKo(turn.at)} 시작</span>`
    case 'finished': {
      const href = connectorTimelinePath({ kind: 'turn', keeper: turn.keeper, turnRef: turn.ref, from: turn.start, until: turn.until })
      return html`
        <span>턴 ${turnOutcomeLabel(turn.outcome)} · ${formatDateTimeKo(turn.end)}</span>
        <a className="pb-btn" href=${'#' + href}>이 턴의 기록</a>
      `
    }
  }
}
