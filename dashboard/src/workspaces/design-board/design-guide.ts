/** How the board is used, from the first request to the code of a product. */

import './design-guide.css'
import text from '../../../docs/design-studio.md?raw'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { designBoardPath } from '../../routes/paths'

export function DesignGuide({ installationId }: { installationId: string }) {
  return html`
    <div className="db-table">
      <header className="db-title">
        <a className="db-sign db-back" href=${`#${designBoardPath(installationId)}`} aria-label="볼 것으로 돌아가기" title="볼 것">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>쓰는 법</h1>
      </header>
      <${MarkdownContent} document text=${text} class="db-guide" />
    </div>`
}
