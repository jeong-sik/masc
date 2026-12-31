import { signal } from '@preact/signals-react'
import { useEffect, useEffectEvent, useRef, useState, type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { authSession, canAccessMemberWorkspace, canWriteWorkspaceContent, isEpochCurrent } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { holdUnsaved } from '../../core/unsaved'
import type { ApiError } from '../../core/transport'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { uuidV7 } from '../../lib/uuid'
import { scheduleTime, type ScheduleActorKind } from './schedule-observation'
import { addScheduleNote, confirmsScheduleNote, readNotesPage, refusedScheduleNote, type ScheduleNotesPage } from './schedule-notes'
import { callMcpToolViaCore } from './types'

const authorLabel: Record<ScheduleActorKind, string> = {
  human_operator: '사용자', automated_actor: '에이전트', system: '시스템',
}

type SaveNotice = { readonly kind: 'saved' } | { readonly kind: 'refused' | 'unconfirmed'; readonly message: string }

function failureMessage(error: ApiError) {
  if (error.kind === 'network') return '서버 응답을 받지 못했습니다.'
  if (error.kind === 'timeout') return '서버 응답 시간이 초과됐습니다.'
  return error.message
}

// A schedule keeps its notes across definition changes. Always authorize the
// currently open definition, even when retrying one of its earlier sends.
interface NoteSend {
  readonly scheduleId: string
  readonly body: string
  readonly id: string
  readonly phase: 'sending' | 'unconfirmed'
}

const outstanding = signal<readonly NoteSend[]>([])
const readers = new Set<(scheduleId: string) => void>()
holdUnsaved({
  isHeld: () => outstanding.peek().length > 0,
  forget: () => { outstanding.value = [] },
})

function settle(send: NoteSend, outcome: SaveNotice['kind']) {
  const entries = outstanding.peek()
  if (!entries.includes(send)) return
  outstanding.value = outcome === 'unconfirmed'
    ? entries.map(entry => entry === send ? { ...send, phase: 'unconfirmed' } : entry)
    : entries.filter(entry => entry !== send)
  // The write can outlive its panel. A missing receipt can still mean the
  // server appended a row. Refresh the open list without settling by text.
  if (outcome !== 'refused') {
    for (const refresh of readers) refresh(send.scheduleId)
  }
}

export function ScheduleNotesPanel({ epoch, scheduleId, instance, current, canWrite, targetStillCurrent }: {
  readonly epoch: number
  readonly scheduleId: string
  readonly instance: string
  readonly current: boolean
  readonly canWrite: boolean
  readonly targetStillCurrent: () => boolean
}) {
  const [open, setOpen] = useState(false)
  const [page, setPage] = useState<ScheduleNotesPage | null>(null)
  const pageStart = useRef<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [draft, setDraft] = useState('')
  const [notice, setNotice] = useState<SaveNotice | null>(null)
  const read = useLatestRead()
  const write = useOneWrite<'add'>()
  const target = { schedule_id: scheduleId, expected_schedule_instance_id: instance }
  const pending = outstanding.value.filter(entry => entry.scheduleId === scheduleId)
  const retry = pending.find(entry => entry.body === draft.trim())
  const busy = read.loading || write.running !== null || retry?.phase === 'sending'

  function load(before: string | null) {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    pageStart.current = before
    setError(null)
    return read.run(async (signal, wanted) => {
      const args = before === null ? target : { ...target, before_note_id: before }
      const result = await callMcpToolViaCore('masc_schedule_notes_list', args, signal)
      if (!wanted()) return
      const next = result.ok ? readNotesPage(result.value.parsed, scheduleId, before) : null
      setPage(next)
      if (!next) {
        setError(result.ok ? '메모 목록을 확인할 수 없습니다.' : '메모 목록을 읽지 못했습니다. ' + failureMessage(result.error))
      }
    })
  }

  const refreshLatest = useEffectEvent((changed: string) => {
    if (!open || scheduleId !== changed || !isEpochCurrent(epoch)) return
    setPage(null)
    void load(null)
  })
  useEffect(() => {
    const refresh = (changed: string) => refreshLatest(changed)
    readers.add(refresh)
    return () => { readers.delete(refresh) }
  }, [])

  // Server notices do not identify the notes of a particular schedule.
  useUnnamedReads(() => {
    if (open && !write.inFlight()) void load(pageStart.current)
  })
  function toggle() {
    if (open) {
      read.drop()
      setPage(null)
    } else {
      void load(null)
    }
    setOpen(!open)
  }

  function submit(event: SyntheticEvent<HTMLFormElement>) {
    event.preventDefault()
    const body = draft.trim()
    const author = authSession.peek()
    if (!body || busy || !isEpochCurrent(epoch) || !canWrite || author.kind !== 'signed_in'
      || !canWriteWorkspaceContent(author)) return
    if (!current || !targetStillCurrent()) {
      setError('예약 정보를 다시 확인한 뒤 메모를 남겨 주세요.')
      return
    }
    void write.run('add', async wanted => {
      setNotice(null)
      const send: NoteSend = { scheduleId, body, id: retry?.id ?? uuidV7(), phase: 'sending' }
      outstanding.value = retry
        ? outstanding.peek().map(entry => entry === retry ? send : entry)
        : [...outstanding.peek(), send]
      const input = { ...target, body, submission_id: send.id }
      const result = await addScheduleNote(input, { confirmRetry: retry !== undefined })
      let outcome: SaveNotice
      if (!result.ok) {
        // A refusal on a retry says nothing about the first write.
        const refused = !retry && refusedScheduleNote(result.error)
        outcome = { kind: refused ? 'refused' : 'unconfirmed', message: failureMessage(result.error) }
      } else if (confirmsScheduleNote(result.value, input, author)) {
        outcome = { kind: 'saved' }
      } else {
        outcome = { kind: 'unconfirmed', message: '메모 저장을 확인할 수 없습니다.' }
      }
      settle(send, outcome.kind)
      if (!wanted()) return
      if (outcome.kind === 'saved') setDraft('')
      setNotice(outcome)
    })
  }

  return html`
    <section className="wk-form" aria-label="예약 메모">
      <div className="wk-actions">
        <button type="button" className="btn-ghost" aria-expanded=${open} disabled=${write.running !== null}
          onClick=${toggle}>${open ? '예약 메모 접기' : '예약 메모 보기'}</button>
        ${open && html`
          <button type="button" className="btn-ghost" onClick=${() => void load(null)}
            disabled=${busy}>최근 메모 다시 읽기</button>
          ${page && html`<span className="wk-muted-sm">전체 ${page.total}건</span>`}
        `}
      </div>
      ${open && html`
        ${canWrite && html`
          <form className="wk-field" onSubmit=${submit}>
            <label>새 메모
              <textarea className="wk-textarea" rows=${3} value=${draft} disabled=${write.running !== null}
                onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => {
                  setDraft(event.currentTarget.value)
                  setNotice(null)
                }}
                onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
                  if (isImeComposing(event) || event.repeat || !(event.metaKey || event.ctrlKey) || event.key !== 'Enter') return
                  if (busy || !current || !draft.trim()) return
                  event.preventDefault()
                  event.currentTarget.form?.requestSubmit()
                }} />
            </label>
            <div className="wk-actions">
              <button type="submit" className="wk-btn-ok"
                disabled=${busy || !current || !draft.trim()}>
                ${retry?.phase === 'unconfirmed' ? '같은 번호로 다시 보내기' : '메모 남기기'}
              </button>
              <span className="wk-muted-sm">남긴 메모는 고치거나 지울 수 없습니다. Keeper에게 자동으로 전달되지 않습니다.</span>
            </div>
          </form>
          ${current && page && pending.map(entry => entry !== retry && html`
            <details key=${entry.id} className="wk-schedule-prompt">
              <summary>${entry.phase === 'sending' ? '저장 중인 메모' : '저장을 확인하지 못한 메모'}</summary>
              <p>${entry.body}</p>
              ${entry.phase === 'unconfirmed' && html`
                <button type="button" className="btn-ghost" disabled=${busy || draft !== ''}
                  onClick=${() => { setDraft(entry.body); setNotice(null) }}>메모 불러오기</button>
              `}
            </details>
          `)}
        `}
        ${notice?.kind === 'saved' && html`<span role="status">메모를 남겼습니다.</span>`}
        ${notice?.kind === 'refused' && html`
          <div className="wk-notice wk-notice--err" role="alert">메모를 남길 수 없습니다. ${notice.message}</div>
        `}
        ${notice?.kind === 'unconfirmed' && html`
          <div className="wk-notice wk-notice--err" role="alert">
            ${notice.message} 다시 보내기 전에 최근 메모를 확인해 주세요.
            같은 번호로 다시 보내면 이미 저장한 메모는 한 번만 남습니다.
          </div>
        `}
        ${read.loading && html`<span role="status">메모를 읽고 있습니다.</span>`}
        ${error && html`<div className="wk-notice wk-notice--err" role="alert">${error}</div>`}
        ${page?.total === 0 && html`<span className="wk-muted-sm">남긴 메모가 없습니다.</span>`}
        ${page?.notes.map(note => html`
          <article className="wk-schedule-prompt" key=${note.id}>
            <header className="wk-muted-sm">${authorLabel[note.kind]} · ${note.author} · <time dateTime=${note.createdAt}>${scheduleTime(note.createdAt)}</time></header>
            ${note.body === null
              ? html`<div className="wk-muted-sm" role="note">${resolveCopy({
                  ko: '저장된 메모에 본문이 없습니다.',
                  en: 'This saved note has no text.',
                })}</div>`
              : html`<div>${note.body}</div>`}
          </article>
        `)}
        ${page?.older && html`
          <button type="button" className="btn-ghost" disabled=${busy}
            onClick=${() => void load(page.older)}>이전 메모 보기</button>
        `}
      `}
    </section>
  `
}
