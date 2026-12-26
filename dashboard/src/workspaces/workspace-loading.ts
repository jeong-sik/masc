import { html } from '../lib/html'

export function WorkspaceLoading() {
  return html`
    <section className="ap-gate" role="status">
      <div className="ap-card"><p className="ap-muted">화면을 불러오는 중…</p></div>
    </section>
  `
}
