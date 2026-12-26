import type { PassageTurn } from '../../patchbay/cable-passages'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { turnOutcomeLabel } from '../keepers/turn-outcome'

export function PassageTurnDetail({ turn }: { readonly turn: PassageTurn }) {
  switch (turn.kind) {
    case 'unobserved': return html`
      <span title="열람할 수 있는 최근 턴 한 페이지에서 이 사건을 확인하지 못했습니다.">턴 처리 결과 미확인</span>
    `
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
