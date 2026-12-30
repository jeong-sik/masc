import { useCallback, useRef, useState, type ReactElement, type ReactNode } from 'react'
import { PageFrame } from '../../components/common/page-frame'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'

const failures = {
  start: '페이지를 움직이지 못했습니다. 다시 눌러 주세요.',
  fill: '전체 화면을 열지 못했습니다.',
}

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
  const [failure, setFailure] = useState<keyof typeof failures | null>(null)
  const frame = useRef<HTMLIFrameElement>(null)
  const allowed = useCallback(() => isEpochCurrent(epoch), [epoch])
  const fail = useCallback(() => {
    setRunning(null)
    setFailure('start')
  }, [])
  const toggle = () => {
    setFailure(null)
    setRunning(running === null ? page() : null)
  }
  // The dashboard asks for the screen, so the page itself is never allowed to.
  const fillScreen = () => {
    setFailure(null)
    const node = frame.current!
    node.focus()
    node.requestFullscreen().catch(() => setFailure('fill'))
  }

  return html`
    <div className="kn-notice kn-notice--info kn-scripts-bar">
      <span>
        이 페이지의 스크립트를 실행합니다. 브라우저에 따라 페이지 내용, 여기에 입력한 글, IP 주소가 밖으로 전송될 수 있습니다.
      </span>
      ${running !== null && document.fullscreenEnabled && html`
        <button type="button" className="btn-ghost" onClick=${fillScreen}>전체 화면</button>
      `}
      <button type="button" className=${running === null ? 'btn-primary' : 'btn-ghost'} onClick=${toggle}>
        ${running === null ? '움직이기' : '멈추기'}
      </button>
    </div>
    ${failure !== null && html`
      <div className="kn-notice kn-notice--err" role="alert">${failures[failure]}</div>
    `}
    ${running === null ? children : html`
      <${PageFrame} ref=${frame} className=${className} title=${title} page=${running} allowed=${allowed} failed=${fail} />
    `}
  ` as unknown as ReactElement
}
