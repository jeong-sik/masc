import { useId, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { Maximize2, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { html } from '../../lib/html'

// Keep the same mounted result while it moves out of a narrow chat or drawer.
// Re-rendering a second copy would reset the picked chart, filter or document page.
export function ConnectorWideView({ title, children }: {
  readonly title: string
  readonly children: ReactNode
}) {
  const [wide, setWide] = useState(false)
  const [host] = useState(() => typeof document === 'undefined' ? null : document.createElement('div'))
  const heading = useId()
  if (!host) return children
  const mount = (node: HTMLDivElement | null) => {
    if (node && host.parentNode !== node) node.appendChild(host)
  }
  const close = () => setWide(false)
  return html`
    <div className="connector-frame">
      <button type="button" className="connector-enlarge" aria-haspopup="dialog"
        onClick=${() => setWide(true)} aria-label=${title + ' 넓게 보기'}>
        <${Maximize2} size=${14} aria-hidden="true" /> 넓게 보기
      </button>
      ${!wide && html`<div ref=${mount}></div>`}
      ${createPortal(children, host)}
      ${wide && createPortal(html`
        <${DialogOverlay} labelledBy=${heading} onClose=${close}
          overlayClass="connector-overlay" panelClass="connector-window">
          <header>
            <strong id=${heading}>${title}</strong>
            <button type="button" className="connector-enlarge" onClick=${close}>
              <${X} size=${16} aria-hidden="true" /> 닫기
            </button>
          </header>
          <div className="connector-window-content" ref=${mount}></div>
        <//>
      `, document.body)}
    </div>
  `
}
