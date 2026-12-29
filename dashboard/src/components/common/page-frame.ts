import { useLayoutEffect, useRef, type ReactElement } from 'react'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'

const FRAME_PATH = '/dashboard/page-frame'
const FRAME_READY = 'masc-page-frame-v1'
const FRAME_WAIT_MS = 20_000

/**
 * Runs a page with its scripts, away from the dashboard.
 *
 * A srcdoc frame would inherit the dashboard's ban on inline scripts, so the
 * server answers a separate document without an origin (Server_page_frame) and
 * the page goes to it once, through a port. The page is never part of the
 * frame's address or of this document.
 */
export function PageFrame({ page, title, className, allowed, failed }: {
  readonly page: string
  readonly title: string
  readonly className: string
  /** Asked again when the frame is ready: the reader may have signed out while it loaded. */
  readonly allowed: () => boolean
  readonly failed: () => void
}): ReactElement {
  const frame = useRef<HTMLIFrameElement>(null)
  useLayoutEffect(() => {
    const node = frame.current!
    const id = randomUuid()
    const url = new URL(FRAME_PATH, location.origin)
    url.hash = id
    const disconnect = () => {
      window.removeEventListener('message', receive)
      window.clearTimeout(timer)
    }
    const receive = (event: MessageEvent<unknown>) => {
      if (event.source !== node.contentWindow || event.origin !== 'null' ||
        !isRecord(event.data) || event.data.kind !== FRAME_READY ||
        event.data.id !== id || event.ports.length !== 1 || !allowed()) return
      disconnect()
      const port = event.ports[0]!
      try { port.postMessage(page) }
      catch { failed() }
      finally { port.close() }
    }
    const timer = window.setTimeout(() => {
      disconnect()
      if (allowed()) failed()
    }, FRAME_WAIT_MS)
    window.addEventListener('message', receive)
    node.src = url.href
    return disconnect
  }, [page, allowed, failed])
  return html`<iframe className=${className} title=${title} sandbox="allow-scripts"
    ref=${frame} referrerPolicy="no-referrer"></iframe>` as ReactElement
}
