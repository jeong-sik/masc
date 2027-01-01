import { html } from '../../lib/html'

interface Props {
  readonly close: () => void
  readonly locked: boolean
  readonly status: string
  readonly error: string | null
  readonly action: 'generate' | 'generate-output'
  readonly submit: (() => void) | null
}

/** The only actions shown while composing. A draft never submits the previous file. */
export function WorkflowDraftDock({ close, locked, status, error, action, submit }: Props) {
  return html`
    ${error && html`<p role="alert" className="wf-alert">${error}</p>`}
    <div className="wf-dock">
      <span role="status">${locked ? '초안 만드는 중…' : status}</span>
      <div className="wf-actions">
        <button type="button" className="btn-ghost" onClick=${close} disabled=${locked}>닫기</button>
        <button type="button" className="btn-primary" data-testid=${`workflow-${action}`}
          disabled=${locked || !submit} onClick=${submit ?? undefined}>TOML 초안 만들기</button>
      </div>
    </div>
  `
}
