import { html } from '../lib/html'
import { Suspense, type ReactElement, type ReactNode } from 'react'
import { ErrorBoundary } from '../components/common/error-boundary'
import { isServerAway } from '../core/server-boot'
import { askServerBoot } from '../core/server-boot-watch'
import { CodeLoadError } from '../lib/lazy-component'
import { pushShellToast, recordIncident, shellToasts } from './shell-state'

/** The files of an old page are gone once a newer dashboard is served, so every part fails alike: one toast says it. */
let reloadToast: number | null = null

function offerReload(): void {
  if (shellToasts.peek().some(({ id }) => id === reloadToast)) return
  reloadToast = pushShellToast('화면 일부를 불러오지 못했습니다. 새로고침하면 열립니다.', 'info', 0, {
    label: '새로고침',
    run: () => window.location.reload(),
  })
}

async function tellFailure(name: string, error: Error): Promise<void> {
  recordIncident({ severity: 'error', source: 'shell', summary: `${name} 열기 실패`, detail: error.message })
  if (!(error instanceof CodeLoadError)) pushShellToast(`${name}: 표시하는 중 오류가 발생했습니다. ${error.message}`, 'error')
  else if (isServerAway(await askServerBoot())) pushShellToast(`${name}: 서버가 응답하지 않아 열지 못했습니다.`, 'error')
  else offerReload()
}

/**
 * A part that opens beside or over the screen: the strip under the top bar, a drawer, the palette, a form.
 * Its code comes when it is first needed. When it fails it is closed and a toast says why: the screen stays, with
 * what is being written there.
 */
export function ShellPart({ name, onFail, resetKey, children }: {
  /** Named in a toast and in the list of incidents, which outlives the account: no title of a record. */
  readonly name: string
  /** Closes the part. The next time it opens it is tried again. */
  readonly onFail?: () => void
  /** For a part that nobody opens or closes: a new value tries it again. */
  readonly resetKey?: unknown
  readonly children: ReactNode
}): ReactElement {
  return html`
    <${ErrorBoundary}
      label=${name}
      resetKey=${resetKey}
      fallback=${() => null}
      onError=${(error: Error) => {
        onFail?.()
        void tellFailure(name, error)
      }}
    >
      <${Suspense} fallback=${null}>${children}<//>
    <//>
  `
}
