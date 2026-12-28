import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { readDashboardStyleNonce, withStyleNonce } from '../../lib/artifact-html-foundation'
import { html } from '../../lib/html'
import type { Shot } from './design-answers'
import { type FlowMotion, type FlowStep, sameTarget } from './design-flow'
import { type FlowControl, onPage, press } from './design-flow-controls'
import type { DraftPage, Shelf } from './design-pictures'
import { answerMedia, chooseColours, screenOf } from './design-still'

export interface FlowDisplay {
  readonly doc: Document
  readonly page: string
}

interface Preview {
  readonly shelf: Shelf
  readonly source: DraftPage
  readonly shot: Shot
  readonly motion: FlowMotion
  readonly cursor: number
  readonly replay: readonly FlowStep[]
  readonly hint?: FlowStep
  readonly disabled: boolean
  readonly ready: (display: FlowDisplay) => void
  readonly failed: (reason: string) => void
  readonly select: (control: FlowControl) => void
}

// A fresh frame is mounted on entry, rewind and file change. The browser
// cannot navigate the preview. Only the parent buttons receive input.
function Sheet({ text, preview }: { text: string; preview: Preview }) {
  const { shot, source, ready, failed, hint, cursor, select, disabled, motion } = preview
  const frame = useRef<HTMLIFrameElement>(null)
  const area = useRef<HTMLDivElement>(null)
  const [width, setWidth] = useState(shot.width)
  const [height, setHeight] = useState(shot.height)
  const [doc, setDoc] = useState<Document>()
  const [buttons, setButtons] = useState<readonly FlowControl[]>([])
  const initial = useRef(preview.replay)
  const marked = useMemo(() => withStyleNonce(text, readDashboardStyleNonce()), [text])
  const scale = Math.min(1, width / shot.width)
  function fit(page: Document) {
    const node = frame.current
    if (!node || node.contentDocument !== page) return
    // Always measure against the original height. Using the previous
    // scrollHeight here grows pages with 100vh and padding indefinitely.
    node.style.height = `${shot.height}px`
    const content = Math.max(shot.height, page.documentElement.scrollHeight)
    node.style.height = `${content}px`
    setHeight(content)
  }
  const load = async () => {
    const view = frame.current?.contentWindow
    if (!view) return
    const page = view.document
    try {
      const screen = screenOf(shot)
      answerMedia(page, screen)
      chooseColours(view, screen.dark)
      await page.fonts.ready
      if (frame.current?.contentDocument !== page) return
      for (const step of initial.current) {
        fit(page)
        const result = press(page, source.sha, step)
        if (!result.ok) {
          failed(result.error)
          return
        }
      }
      setDoc(page)
      ready({ doc: page, page: source.sha })
    } catch (error) {
      if (frame.current?.contentDocument === page) {
        console.error('[design-board] Could not open the flow preview', error)
        failed('시안의 동작 화면을 열지 못했습니다.')
      }
    }
  }
  useLayoutEffect(() => {
    const box = area.current
    if (!box) return
    const observer = new ResizeObserver(([entry]) => {
      if (entry && entry.contentRect.width > 0) setWidth(entry.contentRect.width)
    })
    observer.observe(box)
    return () => observer.disconnect()
  }, [shot.width])
  useLayoutEffect(() => {
    if (!doc) return
    const refresh = () => {
      if (frame.current?.contentDocument !== doc) return
      setButtons(onPage(doc, source.sha))
    }
    fit(doc)
    refresh()
    const observer = new ResizeObserver(refresh)
    observer.observe(doc.body)
    return () => observer.disconnect()
  }, [doc, cursor, source.sha, shot.height])
  useLayoutEffect(() => {
    if (hint) area.current?.querySelector('[data-hint]')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [buttons, hint])
  return html`
    <div className="db-flow-view" ref=${area}>
      <div className="db-flow-paper" data-motion=${doc ? motion : 'cut'} style=${{ width: shot.width * scale, height: height * scale }}>
        <iframe ref=${frame} title="동작 시안" sandbox="allow-same-origin" inert=${true} tabIndex=${-1} srcDoc=${marked}
          style=${{ width: shot.width, height, transform: `scale(${scale})` }} onLoad=${load} />
        ${buttons.map((control, i) => {
          const { box, label } = control
          return html`<button key=${i} type="button" className="db-flow-hit" aria-label=${label} title=${label}
            disabled=${disabled} data-hint=${hint && sameTarget(control.target, hint.target) || undefined}
            onClick=${() => select(control)}
            style=${{ left: box.left * scale, top: box.top * scale, width: box.width * scale, height: box.height * scale }}>
            ${control.also.map((other, part) => html`<span key=${part} aria-hidden="true" style=${{
              position: 'absolute', left: (other.left - box.left) * scale, top: (other.top - box.top) * scale,
              width: other.width * scale, height: other.height * scale,
            }} />`)}
          </button>`
        })}
      </div>
      ${doc && !buttons.length && html`<p className="db-flow-blank">이 화면에 누를 수 있는 요소가 없습니다.</p>`}
    </div>`
}

export function FlowPreview(props: Preview) {
  const { source, shelf, failed } = props
  const { design, draft, sha } = source
  useEffect(() => shelf.want([{ design, draft, sha }]), [shelf, design, draft, sha])
  const file = shelf.picture(sha).value
  useEffect(() => {
    if (file.kind === 'failed') failed(file.say)
    else if (file.kind !== 'coming' && file.text === undefined) failed('시안의 페이지가 없습니다.')
  }, [file, failed])
  if (file.kind === 'failed') return html`<div className="db-alone">
    <button type="button" className="db-key" onClick=${shelf.retry}>다시 읽기</button></div>`
  if (file.kind === 'coming') return html`<p className="db-alone" role="status">시안을 읽고 있습니다.</p>`
  if (file.text === undefined) return html`<div className="db-alone" />`
  return html`<${Sheet} text=${file.text} preview=${props} />`
}
