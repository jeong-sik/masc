import '../../src/styles/tokens.generated.css'
import '../../src/styles/base.css'
import '../../src/styles/primitives.css'
import '../../src/styles/shell.css'
import '../../src/styles/surfaces.css'
import '../../src/styles/user-prefs.css'
import '../../src/workspaces/work/work.css'
import { AddonsTab } from '../../src/workspaces/runtime/addons-tab'
import { SchedulesTab } from '../../src/workspaces/work/schedules-tab'
import './preview.css'
import { useState } from 'react'
import { createRoot } from 'react-dom/client'
import { QuickPeekDrawer } from '../../src/components/primitives/quick-peek-drawer'
import { authSession } from '../../src/core/auth'
import { html } from '../../src/lib/html'
import { ROUTE } from '../../src/routes/paths'
import { currentRoute, initAPlusRouter, navigate } from '../../src/routes/router'
import { routedScheduleScope, schedulesRoute } from '../../src/routes/work-tasks-view'
import { dismissShellToast, shellToasts } from '../../src/shell/shell-state'
import { makeSignedInSession } from '../../src/test-support/auth-session'
import { readLaneAddons } from '../../src/workspaces/runtime/addon-address'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../../src/workspaces/types'
import { previewFetch, refreshWorkers } from './requests'
import { hasInitialSchedule } from './schedule-ledger'

globalThis.fetch = previewFetch
authSession.value = makeSignedInSession({ role: 'worker', displayName: '미리보기', email: null })
const dashboard = document.querySelector<HTMLMetaElement>('meta[name="dashboard"]')?.content
const initial = currentRoute.peek()
if (!location.hash) location.hash = ROUTE.lanesAddons
else if (initial.subroute === 'schedules' && (initial.entityId || initial.query.instance)
  && !hasInitialSchedule(initial.entityId, initial.query.instance)) {
  // A reload discards edits. Replace just the fragment, including on file: URLs.
  location.replace('#' + schedulesRoute(routedScheduleScope(initial.query)))
}
initAPlusRouter()

function Preview() {
  const route = currentRoute.value
  const schedules = route.subroute === 'schedules'
  const path = schedules ? ROUTE.workSchedules : ROUTE.lanesAddons
  const [mobile, setMobile] = useState(false)
  const [reads, setReads] = useState(0)
  const [detail, setDetail] = useState<WorkspaceInspectPayload | null>(null)
  const toast = shellToasts.value.at(-1)
  const props: WorkspaceViewProps = { route, subroute: route.subroute, entityId: route.entityId, onNavigate: navigate, onInspect: setDetail }
  const refresh = async () => {
    refreshWorkers()
    await readLaneAddons('manual')
    setReads(count => count + 1)
  }
  const reset = () => {
    location.hash = path
    location.reload()
  }

  return html`
    <header className="preview-head">
      <strong>MASC <span>미리보기</span></strong>
      <nav aria-label="미리보기 화면">
        <a href=${'#' + ROUTE.lanesAddons} aria-current=${schedules ? undefined : 'page'}>Lanes · Add-ons</a>
        <a href=${'#' + ROUTE.workSchedules} aria-current=${schedules ? 'page' : undefined}>Work · 예약</a>
      </nav>
      <div>
        <button className="btn-ghost preview-size" aria-pressed=${mobile} onClick=${() => setMobile(!mobile)}>
          ${mobile ? '데스크톱' : '모바일'}
        </button>
        <button className="btn-ghost" onClick=${reset}>초기화</button>
        ${dashboard && html`<a className="btn-primary" href=${dashboard + '#' + path} target="_blank" rel="noreferrer">실제 화면 열기 ↗</a>`}
      </div>
    </header>
    <section className="preview-guide">
      ${schedules
        ? '예시 예약은 실행되지 않으며 새로고침하면 초기화됩니다. 반복 규칙으로 다음 예정 시각을 자동 계산하지 않습니다.'
        : html`
          <span>작업 공간에서 ‘Open Tabs 읽기’를 누른 뒤 워커를 갱신해 보세요. 예시 탭만 읽습니다.</span>
          <button className="btn-ghost" onClick=${refresh}>워커 갱신 시험${reads ? ' · ' + reads + '회' : ''}</button>
        `}
    </section>
    <main className="preview-stage" data-narrow=${mobile}>
      ${schedules
        ? html`<section className="wk-root"><div className="wk-body"><${SchedulesTab} ...${props} /></div></section>`
        : html`<${AddonsTab} ...${props} />`}
    </main>
    ${detail && html`
      <${QuickPeekDrawer} open mode="overlay" title=${detail.title} subtitle=${detail.subtitle} onClose=${() => setDetail(null)}>
        ${detail.render?.()}
      <//>
    `}
    ${toast && html`<div className="preview-toast" role="status">
      <button className="btn-primary" onClick=${() => dismissShellToast(toast.id)}>${toast.message}　×</button>
    </div>`}
  `
}

createRoot(document.getElementById('app')!).render(html`<${Preview} />`)
