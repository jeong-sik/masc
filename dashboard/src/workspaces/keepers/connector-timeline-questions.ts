import { useId, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent, type MouseEvent, type RefObject } from 'react'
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
import { TimelinePick, type Evidence, type TimelineSelection } from './connector-timeline-selection'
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

type Quotes = ReturnType<typeof useTimelineThread>['quotes']

function Preview({ payload }: { payload: Quotes['payload'] }) {
  const [copied, setCopied] = useState<boolean | null>(null)
  const value = JSON.stringify(payload, null, 2)
  const version = useRef(0)
  useLayoutEffect(() => { version.current++; setCopied(null) }, [value])
  return html`<details className="ct-ask-preview"><summary>질문과 첨부 내용 미리보기</summary>
    <pre>${value}</pre>
    <button type="button" onClick=${async (e: { currentTarget: HTMLButtonElement }) => {
      const current = version.current
      const ok = await copyToClipboard(value, e.currentTarget.parentElement ?? undefined)
      if (version.current === current) setCopied(ok)
    }}>내용 복사</button>
    ${copied !== null && html`<span role="status">${copied ? '복사했습니다.' : '복사하지 못했습니다.'}</span>`}
  </details>`
}

function QuoteRow({ quotes, index, record }: { quotes: Quotes; index: number; record: Evidence }) {
  const source = quotes.sources[index]
  const item = quotes.choices?.get(record.id)
  if (!source) return html`<small>이 기록은 상태만 첨부할 수 있습니다.</small>`
  const title = '기록 ' + (index + 1) + ' ' + source.label
  if (!item) return html`<div className="ct-quote-load">
    <button type="button" disabled=${!!quotes.busy} aria-label=${title + ' 확인'}
      onClick=${() => void quotes.load(index)}>
      ${quotes.busy?.id === record.id ? '읽는 중…' : source.label + ' 확인'}
    </button>
    ${item === null && html`<small role="status">공유할 수 있는 내용을 확인하지 못했습니다.</small>`}
  </div>`
  return html`<div className="ct-quote-text" data-included=${item.include}>
    <pre tabIndex=${0} dir="auto" aria-label=${title}>${item.text}</pre>
    <label><input type="checkbox" checked=${item.include} aria-label=${title + ' 포함'}
      onChange=${(e: ChangeEvent<HTMLInputElement>) => quotes.include(record.id, e.currentTarget.checked)} />
      이 ${source.label} 포함</label>
  </div>`
}

// Fragment numbers belong to the original question. Ignore arbitrary text,
// guessed receipt IDs and contradictory link labels in the reply.
function Answer({ text, streaming, records, loaded, visit }: {
  text: string; streaming: boolean; records: readonly Evidence[]; loaded: ReadonlySet<string>; visit: (id: string) => void
}) {
  const [problem, setProblem] = useState('')
  const follow = (e: MouseEvent<HTMLDivElement>) => {
    const link = e.target instanceof Element ? e.target.closest('a[href^="#ct-record-"]') : null
    if (!link) return
    e.preventDefault()
    const record = records.find((_, i) => link.getAttribute('href') === '#ct-record-' + (i + 1)
      && link.textContent?.trim() === '기록 ' + (i + 1))
    if (!record || !loaded.has(record.id)) {
      setProblem(record ? '현재 조회 범위에 없는 기록입니다.' : '이 질문의 첨부 번호와 맞지 않습니다.')
      return
    }
    setProblem('')
    visit(record.id)
  }
  return html`<div className="ct-answer" onClickCapture=${follow}>
    <${MarkdownContent} text=${text} streaming=${streaming} />
    ${problem && html`<span role="status">${problem}</span>`}
  </div>`
}

export function TimelineQuestions({ selection, view, reveal, loaded, personal = false }: {
  selection: TimelineSelection; view: RefObject<HTMLElement | null>; reveal: (id: string) => void
  loaded: ReadonlySet<string>; personal?: boolean
}) {
  const { keeper, label, open, setOpen, records, outside, missing, remove, keepShown } = selection
  const thread = useTimelineThread(selection, personal)
  const { draft, edit, questions, pending, send, quotes } = thread
  const attachments = useRef<HTMLDetailsElement>(null)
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
              onClick=${() => visit(record.id)}><${FileText} size=${12} aria-hidden="true" />
              기록 ${i + 1} · ${record.time}${q.included.includes(i + 1) && ' · 내용 포함'}</button>`)}
          </div>
          ${q.reply && html`<${Answer} text=${q.reply} streaming=${q.status === 'streaming'}
            records=${q.records} loaded=${loaded} visit=${visit} />`}
          ${q.status === 'sending' && html`<span role="status">질문 전송 중…</span>`}
          ${q.status === 'streaming' && html`<span role="status">답변 받는 중…</span>`}
          ${q.status === 'done' && !q.reply && html`<span role="status">답변 본문 없이 완료됐습니다.</span>`}
          ${q.problem && html`<p role="alert">${q.problem}</p>`}
          ${q.status === 'unknown' && html`<button type="button" disabled=${!!pending || !!quotes.busy} aria-busy=${!!pending}
            onClick=${() => thread.recover(q)}>답변 다시 확인</button>`}
          ${q.status === 'failed' && html`<div className="ct-ask-retry">
            <button type="button" disabled=${!!draft}
              onClick=${() => { quotes.reset(false); edit(q.prompt); input.current?.focus() }}>질문 다시 쓰기</button>
            ${(q.included.length > 0 || quotes.choices) && html`<small>
              질문만 복원합니다. 함께 보낼 내용은 다시 선택하세요.
            </small>`}
          </div>`}
        </article>`)}
      </div>
      <div className="ct-ask-compose">
        ${quotes.sources.some(Boolean) && html`<div className="ct-quote-mode" role="group" aria-label="기록 첨부 범위">
          <button type="button" aria-pressed=${!quotes.choices} onClick=${() => quotes.reset(false)}>상태만</button>
          <button type="button" aria-pressed=${!!quotes.choices} onClick=${() => {
            if (!quotes.choices) quotes.reset(true)
            if (attachments.current) attachments.current.open = true
          }}>내용 선택</button>
          ${quotes.choices && html`<small>이번 질문에 ${quotes.included.length}건 포함</small>`}
        </div>`}
        ${records.length > 0 ? html`<details className="ct-attachments" ref=${attachments}>
          <summary>선택한 기록 ${records.length}건 · 시간순</summary>
          ${records.map((r, idx) => html`<section key=${r.id}>
            <div className="ct-attachment-heading">
              <button type="button" onClick=${() => visit(r.id)}><span>${idx + 1} · ${r.time}</span> ${r.label}</button>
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
            </div>
            ${quotes.choices && html`<${QuoteRow} quotes=${quotes} index=${idx} record=${r} />`}
          </section>`)}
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
        <${Preview} payload=${quotes.payload} />
        ${quotes.problem && html`<div role="alert" className="ct-ask-warning">${quotes.problem}</div>`}
        <div className="ct-ask-send">
          <small role="status">${pending && pending.keeper !== keeper ? '다른 Keeper의 응답을 기다리는 중입니다.'
            : quotes.busy?.id === null ? '선택한 내용을 다시 확인하는 중…'
            : !quotes.choices ? '기록의 시각·작업·상태·ID만 첨부합니다.'
            : quotes.included.length ? '기록 정보와 체크한 내용 ' + quotes.included.length + '건을 보냅니다.'
            : '내용을 확인한 뒤 포함할 기록을 체크하세요.'}</small>
          <button className="btn-primary" type="button" disabled=${!thread.canSend}
            aria-busy=${pending?.keeper === keeper || quotes.busy?.id === null ? 'true' : undefined}
            onClick=${submit} title="질문 보내기 (⌘/Ctrl + Enter)"><${Send} size=${15} aria-hidden="true" />보내기</button>
        </div>
      </div>
    </div>
  <//>`
  return modal ? createPortal(panel, document.body) : panel
}
