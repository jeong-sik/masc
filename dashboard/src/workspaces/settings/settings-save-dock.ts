import { Fragment, useRef, type ReactNode, type RefObject } from 'react'
import type { ConfigPatchResult } from '../../api/config-schema'
import { EmptyState, ErrorState } from '../../components/common/feedback-state'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { tCommon } from '../../lib/copy'
import { html } from '../../lib/html'
import { reloadScopeNotice } from './types'
import '../../styles/features/settings-surface.css'
import './settings-save-dock.css'

type FocusRef = RefObject<HTMLElement | null>

const warnings = (result: ConfigPatchResult) => result.validation_warnings.length > 0 && html`
  <div className="ap-error sev-warn">
    ${result.validation_warnings.map((warning, i) => html`<div key=${i}>${warning}</div>`)}
  </div>
`

const fileLines = (result: ConfigPatchResult, title: string, isOpen = false) => html`
  <details className="set-diff-details" open=${isOpen}>
    <summary>${title}</summary>
    <${UnifiedDiffView} diffText=${result.unified_diff} testId="settings-unified-diff" />
  </details>
`

/** What the save about to be made writes. `children` tell it in words. Without them the lines of the file stand open. */
export function SavePreview({ id, result, resultRef, children }: {
  readonly id: string
  readonly result: ConfigPatchResult
  readonly resultRef: FocusRef
  readonly children?: ReactNode
}) {
  return html`
    <section className="set-dry-run" id=${id} data-testid="settings-dry-run-panel">
      <h3 ref=${resultRef} tabIndex=${-1}>저장하면 바뀌는 것</h3>
      ${children}
      ${warnings(result)}
      ${result.unified_diff
        ? fileLines(result, '파일에서 바뀌는 줄', children === undefined)
        : html`<${EmptyState} compact message="파일에서 바뀌는 줄이 없습니다." />`}
    </section>
  `
}

interface SaveDockProps {
  /** The file changed after it was read, so nothing was saved. */
  readonly isStale: boolean
  readonly onReadAgain: () => void
  readonly error: string | null | undefined
  /** What the last save did, until it is closed. */
  readonly saved: ConfigPatchResult | null
  readonly previewWarnings?: readonly string[]
  readonly onCloseSaved: () => void
  readonly errorRef: FocusRef
  readonly resultRef: FocusRef
  /** The save bar, under the preview while that is open. */
  readonly children: ReactNode
}

/** Everything a save answers stays at the bottom of the page with the button that was pressed, wherever it is scrolled. */
export function SaveDock({ isStale, onReadAgain, error, saved, previewWarnings = [], onCloseSaved, errorRef, resultRef, children }: SaveDockProps) {
  const dock = useRef<HTMLDivElement>(null)
  // The pressed button leaves with its box, so focus moves first, to where the bar says what came of it.
  const leaving = (act: () => void) => () => {
    dock.current?.focus({ preventScroll: true })
    act()
  }
  const statusAnnouncement = [
    saved
      ? saved.changed
        ? `저장했습니다. ${reloadScopeNotice(saved.reload_scope).detail}`
        : '파일에 이미 같은 값이 있습니다.'
      : '',
    ...(saved?.validation_warnings ?? previewWarnings),
  ].filter(Boolean).join(' ')
  return html`
    <${Fragment}>
      <div className="sr-only" role="status">${statusAnnouncement}</div>
      <div className="set-save-dock" ref=${dock} tabIndex=${-1}>
        ${isStale && html`
          <section className="ap-error set-conflict" data-testid="settings-cas-conflict" ref=${errorRef} tabIndex=${-1}>
            <div role="alert">
              <strong>그 사이 설정 파일이 바뀌었습니다.</strong> 다시 읽어도 고치던 값은 그대로 남습니다.
            </div>
            <button type="button" className="btn-primary" onClick=${leaving(onReadAgain)}>
              바뀐 파일 다시 불러오기
            </button>
          </section>
        `}
        ${error && html`<div ref=${errorRef} tabIndex=${-1}><${ErrorState} message=${error} /></div>`}
        ${saved && html`
          <section className="set-receipt" data-testid="settings-apply-receipt" ref=${resultRef} tabIndex=${-1}>
            <div>
              ${saved.changed
                ? html`<strong>저장했습니다.</strong> ${reloadScopeNotice(saved.reload_scope).detail}`
                : html`<strong>파일에 이미 같은 값이 있습니다.</strong>`}
              ${saved.changed && saved.snapshot_id !== null && html`
                <div className="set-receipt-meta">저장하기 전 파일 <span className="mono">${saved.snapshot_id}</span></div>
              `}
              ${warnings(saved)}
              ${saved.unified_diff !== '' && fileLines(saved, '파일에서 바뀐 줄')}
            </div>
            <button type="button" className="btn-ghost btn-sm" onClick=${leaving(onCloseSaved)}>${tCommon('close')}</button>
          </section>
        `}
        ${children}
      </div>
    <//>
  `
}
