import { useCallback, useState, type ReactElement, type ReactNode } from 'react'
import { PageFrame } from '../../components/common/page-frame'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'

/**
 * A page that carries scripts. It opens still, as `children`, and runs only
 * after the reader starts it. Give each revision its own `key`: leaving it, or
 * a newer revision, must not start the next one.
 */
export function ScriptedArtifactPage({ page, title, className, epoch, children }: {
  /** Read when the reader starts the page. */
  readonly page: () => string
  readonly title: string
  readonly className: string
  readonly epoch: number
  readonly children: ReactNode
}): ReactElement {
  // The page as it was when it was started: a theme change must not restart it.
  const [running, setRunning] = useState<string | null>(null)
  const [failed, setFailed] = useState(false)
  const allowed = useCallback(() => isEpochCurrent(epoch), [epoch])
  const fail = useCallback(() => {
    setRunning(null)
    setFailed(true)
  }, [])
  const toggle = () => {
    setFailed(false)
    setRunning(running === null ? page() : null)
  }

  return html`
    <div className="kn-notice kn-notice--info kn-scripts-bar">
      <span>
        이 페이지의 스크립트를 실행합니다. 브라우저에 따라 페이지 내용, 여기에 입력한 글, IP 주소가 밖으로 전송될 수 있습니다.
      </span>
      <button type="button" className=${running === null ? 'btn-primary' : 'btn-ghost'} onClick=${toggle}>
        ${running === null ? '움직이기' : '멈추기'}
      </button>
    </div>
    ${failed && html`
      <div className="kn-notice kn-notice--err" role="alert">페이지를 움직이지 못했습니다. 다시 눌러 주세요.</div>
    `}
    ${running === null ? children : html`
      <${PageFrame} className=${className} title=${title} page=${running} allowed=${allowed} failed=${fail} />
    `}
  ` as unknown as ReactElement
}
