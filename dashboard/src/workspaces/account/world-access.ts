import type { ReactElement } from 'react'
import { html } from '../../lib/html'
import { WORLD_LIVE_PATH } from '../../routes/paths'
import type { WorldAccess, WorldDecision } from './wire'

const status: Record<WorldDecision, string> = {
  allowed: '가능',
  outside_role: '역할 제한',
  outside_permission_set: '권한 묶음 제한',
  not_acting: '계정 비활성 또는 보류',
  unrecognised: '확인할 수 없음',
}

export function WorldAccessSummary({ access, own = false }: {
  readonly access: WorldAccess
  readonly own?: boolean
}): ReactElement {
  const row = (label: string, decision: WorldDecision) => html`
    <div>
      <dt>${label}</dt>
      <dd data-decision=${decision}>${status[decision]}</dd>
    </div>
  `
  return html`
    <div className="ap-world-access" data-testid="world-access">
      <dl>
        ${row('공유 기억 읽기', access.readMemory)}
        ${row('AI 해설 요청', access.askObserver)}
      </dl>
      ${access.readMemory === 'allowed' && html`
        <p className="ap-muted">읽을 수 있는 Keeper의 자료만 표시됩니다.
          ${own && html`<a href=${'#' + WORLD_LIVE_PATH}>세계 보기</a>`}
        </p>
      `}
    </div>
  `
}
