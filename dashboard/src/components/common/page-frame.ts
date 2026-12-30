import { useEffectEvent, useImperativeHandle, useLayoutEffect, useRef, type ReactElement, type Ref } from 'react'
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
 * frame's address or of this document. A frame takes one page, so another page
 * gets a frame of its own.
 */
export function PageFrame({ ref, page, title, className, allowed, failed }: {
  readonly ref?: Ref<HTMLIFrameElement>
  readonly page: string
  readonly title: string
  readonly className: string
  /** Asked again when the frame is ready: the reader may have signed out while it loaded. */
  readonly allowed: () => boolean
  readonly failed: () => void
}): ReactElement {
  const frame = useRef<HTMLIFrameElement>(null)
  useImperativeHandle(ref, () => frame.current!, [page])
  const mayDeliver = useEffectEvent(allowed)
  const fail = useEffectEvent(failed)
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
        event.data.id !== id || event.ports.length !== 1 || !mayDeliver()) return
      disconnect()
      const port = event.ports[0]!
      try { port.postMessage(page) }
      catch { fail() }
      finally { port.close() }
    }
    const timer = window.setTimeout(() => {
      disconnect()
      if (mayDeliver()) fail()
    }, FRAME_WAIT_MS)
    window.addEventListener('message', receive)
    node.src = url.href
    return disconnect
  }, [page])
  return html`<iframe key=${page} className=${className} title=${title} sandbox="allow-scripts"
    ref=${frame} referrerPolicy="no-referrer"></iframe>` as ReactElement
}
