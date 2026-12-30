import { useId, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { ArrowLeft, FileText, MessageCircleQuestion, Send, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { copyToClipboard } from '../../components/common/copyable-code'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { KeeperBadge } from '../../components/keeper-badge'
import { html } from '../../lib/html'
import { isSubmitEnter } from '../../lib/keyboard'
import { isMobileViewport } from '../../shell/shell-state'
import { rowKeeper, type TimelineRow } from './connector-timeline-model'
import { contextFor, TimelinePick, type Evidence, type TimelineSelection } from './connector-timeline-selection'
import { useTimelineThread } from './connector-timeline-thread'
import './connector-timeline-questions.css'

const suggestions = [
  ['흐름 정리', '선택한 기록의 흐름을 시간순으로 정리해 줘.'],
  ['전송 결과', '승인된 작업과 실제로 전송이 확인된 작업을 구분해 줘.'],
  ['확인할 점', '아직 결과가 불분명하거나 내가 확인할 점이 있어?'],
] as const

export function QuestionBar({ selection, shown, returnToChat }: {
  selection: TimelineSelection; shown: readonly TimelineRow[]; returnToChat?: () => void
}) {
  const { keeper, label, picked, open, setOpen, outside, missing, clear } = selection
  const openBtnRef = useRef<HTMLButtonElement>(null)
  if (!keeper) return null
  const visible = shown.filter(r => rowKeeper(r) === keeper)
  return html`<div className="ct-ask-bar">
    ${returnToChat ? html`<button type="button" onClick=${returnToChat}>
      <${ArrowLeft} size=${15} aria-hidden="true" />대화로 돌아가기</button>` : html`
      ${picked.size > 0 && html`
        ${visible.length > 0 && html`<${TimelinePick} rows=${visible} title="이 Keeper의 표시된 기록 전체 선택" />`}
        <span className="ct-ask-owner"><bdi>${label}</bdi></span>
        <span role="status">${picked.size}건 선택${outside.length > 0 && ' · 목록 밖 ' + outside.length + '건'}
          ${missing > 0 && ' · 조회 불가 ' + missing + '건'}</span>
        <button type="button" onClick=${() => {
          clear()
          queueMicrotask(() => {
            if (openBtnRef.current?.isConnected) openBtnRef.current.focus()
          })
        }}>선택 해제</button>
      `}
      <button ref=${openBtnRef} className="ct-ask-open" type="button" onClick=${() => setOpen(!open)} aria-expanded=${open}>
        <${MessageCircleQuestion} size=${15} aria-hidden="true" />${open ? '질문 접기' : picked.size ? 'Keeper에게 묻기' : '질문 다시 열기'}
      </button>`}
  </div>`
}

export function useTimelineDock(view: RefObject<HTMLElement | null>, open: boolean) {
  const [height, setHeight] = useState<number | null>(null)
  const mobile = isMobileViewport.value
  useLayoutEffect(() => {
    const pane = view.current?.closest<HTMLElement>('.ct-pane')
    if (!open || !pane || mobile) return
    const tabs = pane.querySelector<HTMLElement>('.cf-tabs')
    const size = () => {
      // Reserve room for the timeline itself, including its time and status columns.
      setHeight(pane.clientWidth >= 960 ? pane.clientHeight - (tabs?.offsetHeight ?? 0) : null)
    }
    size()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(size)
    observer.observe(pane)
    if (tabs) observer.observe(tabs)
    return () => observer.disconnect()
  }, [view, open, mobile])
  return mobile ? null : height
}

function Preview({ records, draft }: { records: readonly Evidence[]; draft: string }) {
  const [copyResult, setCopyResult] = useState<{ value: string; ok: boolean } | null>(null)
  const value = JSON.stringify({ message: draft.trim(), surface_context: contextFor(records) }, null, 2)
  return html`<details className="ct-ask-preview"><summary>질문과 첨부 내용 미리보기</summary>
    <pre>${value}</pre>
    <button type="button" onClick=${async (e: { currentTarget: HTMLButtonElement }) => {
      const ok = await copyToClipboard(value, e.currentTarget.parentElement ?? undefined)
      setCopyResult({ value, ok })
    }}>내용 복사</button>
    ${copyResult?.value === value && html`<span role="status">${copyResult.ok ? '복사했습니다.' : '복사하지 못했습니다.'}</span>`}
  </details>`
}

export function TimelineQuestions({ selection, view, reveal, loaded }: {
  selection: TimelineSelection; view: RefObject<HTMLElement | null>; reveal: (id: string) => void
  loaded: ReadonlySet<string>
}) {
  const { keeper, label, open, setOpen, records, outside, missing, remove, keepShown } = selection
  const thread = useTimelineThread(selection)
  const { draft, edit, questions, pending, send } = thread
  const title = useId()
  const input = useRef<HTMLTextAreaElement>(null)
  const body = useRef<HTMLDivElement>(null)
  const removeBtnRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const pendingRemoveFocusRef = useRef<string | 'input' | null>(null)
  const stick = useRef(true)
  const height = useTimelineDock(view, open)
  const tail = questions.at(-1)
  useLayoutEffect(() => {
    if (open && body.current && stick.current) body.current.scrollTop = body.current.scrollHeight
  }, [open, tail, height])
  useLayoutEffect(() => {
    const next = pendingRemoveFocusRef.current
    if (next === null) return
    pendingRemoveFocusRef.current = null
    if (next === 'input') {
      input.current?.focus()
      return
    }
    const targetBtn = removeBtnRefs.current.get(next)
    if (targetBtn?.isConnected) targetBtn.focus()
    else input.current?.focus()
  }, [records])
  if (!open || !keeper) return null
  const close = () => setOpen(false)
  const submit = () => {
    stick.current = true
    send()
    input.current?.focus()
  }
  const modal = height === null
  const visit = (id: string) => {
    if (modal) close()
    reveal(id)
  }
  const panel = html`<${DialogOverlay} modal=${modal} labelledBy=${title} onClose=${close}
    overlayClass=${modal ? 'ct-ask-overlay' : 'ct-ask-side'} panelClass="ct-ask-dialog"
    initialFocusRef=${modal ? undefined : input}>
    <div className="ct-ask-content" style=${height === null ? undefined : { height }}>
      <header className="ct-ask-head">
        <${KeeperBadge} id=${keeper} name=${label} portrait size="sm" variant="sigil" />
        <div><h2 id=${title}>Keeper에게 묻기</h2><bdi>${label}</bdi></div>
        <button type="button" onClick=${close} aria-label="질문 패널 닫기"><${X} size=${18} /></button>
      </header>
      <div className="ct-ask-history" ref=${body} onScroll=${() => {
        const node = body.current!
        stick.current = node.scrollHeight - node.clientHeight - node.scrollTop <= 1
      }}>
        ${!questions.length && html`<p className="ct-ask-hint">이 Keeper의 기록을 골라 맥락을 물어보세요.
          질문마다 선택한 기록이 함께 남습니다.</p>`}
        ${questions.map(q => html`<article className="ct-exchange" key=${q.id}>
          <p className="ct-ask-prompt">${q.prompt}</p>
          <div className="ct-citations" aria-label="질문에 첨부한 기록">
            ${q.records.map((record, i) => html`<button key=${record.id} type="button" disabled=${!loaded.has(record.id)}
              title=${loaded.has(record.id) ? record.label : '현재 조회 범위에 없는 기록입니다.'}
              aria-label=${'기록 ' + (i + 1) + ' · ' + record.time + ' · ' + record.label + ' 원본 보기'}
              onClick=${() => visit(record.id)}><${FileText} size=${12} aria-hidden="true" />${record.time}</button>`)}
          </div>
          ${q.reply && html`<${MarkdownContent} text=${q.reply} streaming=${q.status === 'streaming'} />`}
          ${q.status === 'sending' && html`<span role="status">질문 전송 중…</span>`}
          ${q.status === 'streaming' && html`<span role="status">답변 받는 중…</span>`}
          ${q.status === 'done' && !q.reply && html`<span role="status">답변 본문 없이 완료됐습니다.</span>`}
          ${q.problem && html`<p role="alert">${q.problem}</p>`}
          ${q.status === 'unknown' && html`<button type="button" disabled=${!!pending} aria-busy=${!!pending}
            onClick=${() => thread.recover(q)}>답변 다시 확인</button>`}
          ${q.status === 'failed' && html`<button type="button" disabled=${!!draft}
            onClick=${() => { edit(q.prompt); input.current?.focus() }}>질문 다시 쓰기</button>`}
        </article>`)}
      </div>
      <div className="ct-ask-compose">
        ${records.length > 0 ? html`<details className="ct-attachments">
          <summary>선택한 기록 ${records.length}건 · 시간순</summary>
          ${records.map((r, idx) => html`<div key=${r.id}>
            <button type="button" onClick=${() => visit(r.id)}><span>${r.time}</span> ${r.label}</button>
            <button
              ref=${(el: HTMLButtonElement | null) => {
                if (el) removeBtnRefs.current.set(r.id, el)
                else removeBtnRefs.current.delete(r.id)
              }}
              type="button"
              aria-label=${r.time + ' 첨부 해제'}
              onClick=${() => {
                pendingRemoveFocusRef.current = records[idx + 1]?.id ?? records[idx - 1]?.id ?? 'input'
                remove([r.id])
              }}
            ><${X} size=${14} /></button>
          </div>`)}
        </details>` : html`<p>질문할 기록을 선택하세요.</p>`}
        ${(outside.length > 0 || missing > 0) && html`<div className="ct-ask-warning" role="status">
          ${outside.length > 0 && '현재 목록 밖 ' + outside.length + '건 포함 '}
          ${missing > 0 && '다시 읽을 수 없는 기록 ' + missing + '건을 제외하세요. '}
          <button type="button" onClick=${() => {
            keepShown()
            queueMicrotask(() => {
              if (input.current?.isConnected) input.current.focus()
            })
          }}>현재 목록만 남기기</button>
        </div>`}
        ${!draft && html`<div className="ct-suggestions">
          ${suggestions.map(([name, text]) => html`<button key=${name} type="button"
            onClick=${() => { edit(text); input.current?.focus() }}>${name}</button>`)}
        </div>`}
        <textarea ref=${input} value=${draft} rows=${3} aria-label="Keeper에게 할 질문" placeholder="이 기록에서 무슨 일이 있었어?"
          onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => edit(e.currentTarget.value)}
          onKeyDown=${(e: KeyboardEvent) => {
            if (!isSubmitEnter(e) || !(e.metaKey || e.ctrlKey) || e.shiftKey || e.altKey) return
            e.preventDefault()
            if (!e.repeat && thread.canSend) submit()
          }} />
        <${Preview} records=${records} draft=${draft} />
        <div className="ct-ask-send">
          <small>${pending && pending.keeper !== keeper ? '다른 Keeper의 응답을 기다리는 중입니다.' : '기록의 시각·작업·상태·ID만 첨부합니다.'}</small>
          <button className="btn-primary" type="button" disabled=${!thread.canSend}
            aria-busy=${pending?.keeper === keeper ? 'true' : undefined}
            onClick=${submit} title="질문 보내기 (⌘/Ctrl + Enter)"><${Send} size=${15} aria-hidden="true" />보내기</button>
        </div>
      </div>
    </div>
  <//>`
  return modal ? createPortal(panel, document.body) : panel
}
