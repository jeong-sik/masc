import { html } from 'htm/preact'

export function WorkspaceLoading() {
  return html`
    <section class="ap-gate" role="status">
      <div class="ap-card"><p class="ap-muted">워크스페이스 불러오는 중…</p></div>
    </section>
  `
}
