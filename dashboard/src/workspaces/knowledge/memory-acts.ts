/**
 * What a person can do when the job that picks what a Keeper remembers (`librarian_memory`) is stuck
 * (`POST /api/v1/keepers/:k/memory/act`). The server says which acts it would take now, and only those are offered.
 */

import { useSignal } from '@preact/signals-react'
import { useState, type SyntheticEvent } from 'react'
import { authSession, isEpochCurrent, sessionEpoch, type AuthSession } from '../../core/auth'
import { apiMutate, type ApiError } from '../../core/transport'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import {
  buildMemoryRecoveryPayload, type MemoryRecoveryAct, type MemoryRecoveryActPayload,
} from '../../lib/memory-recovery'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'
import { pushShellToast } from '../../shell/shell-state'
import { say } from '../models/words'
import './knowledge.css'

/** What is known of the file the memory is in. To go on with it as it is, an act names its hash. */
export type MemoryFile =
  | { readonly kind: 'absent' }
  | { readonly kind: 'present'; readonly sha: string }
  | { readonly kind: 'not_read' }

export interface MemoryActTarget {
  readonly keeper: string
  readonly acts: readonly MemoryRecoveryAct[]
  readonly file: MemoryFile
}

/** Why a store stopped (`Keeper_tool_memory_validation.memory_unwritable_to_string`). A reason this page does not know is shown as it came. */
const STOP_REASONS: ReadonlyMap<string, BilingualCopy> = new Map([
  ['store_stopped_log_diverged', { ko: '기억 파일이 적어 온 기록과 다릅니다.', en: 'The memory file differs from the log of what was written.' }],
  ['store_stopped_memory_unreadable', { ko: '기억 파일을 읽지 못했습니다.', en: 'The memory file could not be read.' }],
  ['store_stopped_log_unreadable', { ko: '적어 온 기록을 읽지 못했습니다.', en: 'The log of what was written could not be read.' }],
  ['store_stopped_store_unwritable', { ko: '기억을 파일에 쓰지 못했습니다.', en: 'The memory could not be written to its file.' }],
  ['store_stopped_raised', { ko: '예상하지 못한 오류가 났습니다.', en: 'An unexpected error came up.' }],
])

export function stopWords(reason: string): string {
  const words = STOP_REASONS.get(reason)
  return words === undefined ? reason : resolveCopy(words)
}

/** Why the server did not take an act (`Server_refusal.memory_act`). It sends the code alone. */
const REFUSALS: ReadonlyMap<string, BilingualCopy> = new Map([
  ['nothing_to_resume', { ko: '이미 돌고 있어 다시 시도할 것이 없습니다.', en: 'It is running already, so there is nothing to try again.' }],
  ['not_stopped', { ko: '멈춘 상태가 아니라서 할 일이 없습니다.', en: 'It is not stopped, so there is nothing to do.' }],
  ['snapshot_mismatch', { ko: '그 사이 기억 파일이 바뀌었습니다. 새로 읽고 다시 고르세요.', en: 'The memory file changed meanwhile. Read it again and choose again.' }],
  ['snapshot_unreadable', { ko: '기억 파일을 읽지 못해 그대로 쓸 수 없습니다.', en: 'The memory file could not be read, so it cannot be used as it is.' }],
  ['not_replaced', { ko: '그 대화 기록은 지금 파일과 다르거나, 읽던 자리가 아직 멀쩡합니다.', en: 'That is not the turn log now, or the place in it is still good.' }],
  ['turn_log_unread', { ko: '대화 기록을 읽지 못했습니다. 바뀐 것은 없습니다.', en: 'The turn log could not be read. Nothing changed.' }],
  ['not_the_head', { ko: '지금 막힌 곳이 아닙니다.', en: 'That is not where it is stuck now.' }],
  ['not_the_faulted_line', { ko: '지금 막힌 줄이 아닙니다.', en: 'That is not the line it is stuck at now.' }],
  ['turn_log_stopped_on_line', { ko: '대화 기록도 이 줄에서 멈춰 건너뛸 수 없습니다. 대화 기록을 먼저 복구하세요.', en: 'The turn log stopped at this line too. Recover the log before trying to skip this line.' }],
  ['content_unread', { ko: '필요한 파일을 읽지 못했습니다. 바뀐 것은 없습니다.', en: 'A file it needs could not be read. Nothing changed.' }],
  ['keeper_not_registered', { ko: '이 Keeper가 돌고 있지 않습니다.', en: 'This Keeper is not running.' }],
  ['no_writer_in_process', { ko: '이 서버는 기억 정리를 돌리지 않습니다.', en: 'This server does not run this job.' }],
])

function unconfirmed(): string {
  return say('복구 결과를 확인하지 못했습니다. 다시 실행하기 전에 기록기 상태를 확인하세요.',
    'Recovery could not be confirmed. Check the writer before submitting again.')
}

function refusalWords(error: ApiError, keeper: string, action: MemoryRecoveryAct): string {
  const body = error.body
  if (error.status === 401 || error.status === 403) return error.message
  if (!isRecord(body) || body.ok !== false || 'store' in body) return unconfirmed()
  if (error.status === 400 && body.code === 'invalid_request' && isNonBlank(body.error)
    && !('keeper' in body) && !('action' in body)) return body.error
  if (body.keeper !== keeper || body.action !== action || 'error' in body
    || !isNonBlank(body.code) || body.code !== error.code) return unconfirmed()
  if (body.code === 'no_writer_in_process') {
    if (error.status !== 503 || 'stopped' in body) return unconfirmed()
  } else if (error.status !== 409) return unconfirmed()
  if (body.code === 'store_stopped') return isNonBlank(body.stopped) ? stopWords(body.stopped) : unconfirmed()
  const words = REFUSALS.get(body.code)
  if (words === undefined) return unconfirmed()
  const now = body.now
  if (body.code !== 'not_the_head' || !isRecord(now) || !isNonBlank(now.turn_log) || !isCount(now.line)) return resolveCopy(words)
  const position = `${now.turn_log} · ${say('줄', 'line')} ${now.line}`
  const at = now.kind === 'head_item' && isNonBlank(now.store) && isCount(now.at)
    ? `${position} · ${now.store} ${now.at}`
    : now.kind === 'unreadable_unit' ? position : null
  return at === null ? resolveCopy(words) : `${resolveCopy(words)} ${say('지금은', 'It is at')} ${at}`
}

/** Applying an act and observing an open writer are separate results. */
type After =
  | { readonly kind: 'open' | 'booting' | 'no_writer' }
  | { readonly kind: 'stopped'; readonly reason: string }

function decodeAfter(raw: unknown, status: number, keeper: string, action: MemoryRecoveryAct): After {
  if (status === 200 && isRecord(raw) && raw.ok === true && raw.keeper === keeper && raw.action === action) {
    const fields = ['ok', 'keeper', 'action', 'store']
    if (raw.store === 'stopped') fields.push('stopped', 'expected_snapshot', 'observed_snapshot', 'raised')
    if (!Object.keys(raw).every(key => fields.includes(key))) throw new Error(unconfirmed())
    if (raw.store === 'open' || raw.store === 'booting' || raw.store === 'no_writer') return { kind: raw.store }
    if (raw.store === 'stopped' && isNonBlank(raw.stopped)) return { kind: 'stopped', reason: raw.stopped }
  }
  throw new Error(unconfirmed())
}

function actWords(act: MemoryRecoveryAct): BilingualCopy {
  switch (act) {
    case 'resume': return { ko: '다시 시도', en: 'Try again' }
    case 'adopt': return { ko: '지금 파일 그대로 쓰기', en: 'Go on with the file as it is' }
    case 'restart_reading': return { ko: '대화를 처음부터 다시 읽기', en: 'Read the conversation again from the start' }
    case 'skip_item': return { ko: '막힌 대화 건너뛰기', en: 'Skip the message it is stuck at' }
    case 'skip_line': return { ko: '읽지 못한 줄 건너뛰기', en: 'Skip the line it could not read' }
  }
}

interface ActField {
  readonly name: 'observed' | 'turnLog' | 'line' | 'store' | 'at' | 'offset'
  readonly words: BilingualCopy
  readonly optional?: boolean
  readonly number?: boolean
}

/** What a person has to say with an act, so it holds for what they looked at and not for what came after. */
function fieldsOf(act: MemoryRecoveryAct, file: MemoryFile): readonly ActField[] {
  switch (act) {
    case 'resume': return []
    case 'adopt': return file.kind === 'present'
      ? []
      : [{ name: 'observed', words: { ko: '기억 파일의 해시 (snapshot_file.sha)', en: 'Hash of the memory file (snapshot_file.sha)' } }]
    case 'restart_reading': return [{ name: 'observed', words: { ko: '대화 기록 ID (turn_log)', en: 'Turn log ID (turn_log)' } }]
    case 'skip_item': return [
      { name: 'turnLog', words: { ko: '대화 기록 ID (turn_log)', en: 'Turn log ID (turn_log)' } },
      { name: 'line', words: { ko: '줄 (line)', en: 'Line (line)' }, number: true },
      { name: 'store', words: { ko: '항목이 있는 곳 (store) · 항목 하나만 건너뛸 때', en: 'Where the item is (store), to skip one item' }, optional: true },
      { name: 'at', words: { ko: '항목 번호 (at) · 항목 하나만 건너뛸 때', en: 'Item number (at), to skip one item' }, optional: true, number: true },
    ]
    case 'skip_line': return [{ name: 'offset', words: { ko: '바이트 위치 (offset)', en: 'Byte offset (offset)' }, number: true }]
  }
}

interface Asked {
  readonly target: MemoryActTarget
  readonly act: MemoryRecoveryAct
}

export interface MemoryActs {
  readonly mayAct: boolean
  readonly isSending: boolean
  readonly refusal: string | null
  readonly asked: Asked | null
  readonly close: () => void
  readonly start: (target: MemoryActTarget, act: MemoryRecoveryAct) => void
  readonly submit: (event: SyntheticEvent<HTMLFormElement>, asked: Asked) => void
}

/** One act at a time. The component that holds this is remounted for each session, so nothing of one is sent or shown in the next. */
export function useMemoryActs({ canAct, onActed }: {
  readonly canAct: (session: AuthSession) => boolean
  /** True only when the writer read returned fresh data. Cache reads can resolve with a failure. */
  readonly onActed: () => Promise<boolean>
}): MemoryActs {
  const epoch = sessionEpoch.value
  const [asked, setAsked] = useState<Asked | null>(null)
  // Both entry points can run again before React disables the controls.
  const sending = useSignal(false)
  const [refusal, setRefusal] = useState<string | null>(null)

  const perform = async (keeper: string, payload: MemoryRecoveryActPayload) => {
    const act = actWords(payload.action)
    setRefusal(null)
    const sent = await apiMutate<After>('POST', `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/act`, payload, {
      decode: (raw, status) => decodeAfter(raw, status, keeper, payload.action),
    })
    if (!isEpochCurrent(epoch)) return
    if (!sent.ok) {
      setRefusal(`${keeper} · ${resolveCopy(act)}: ${refusalWords(sent.error, keeper, payload.action)}`)
      return
    }
    setAsked(null)
    const after = sent.value
    const restored = await Promise.resolve().then(onActed).catch(() => false)
    if (!isEpochCurrent(epoch)) return
    const missed = say('복구 작업은 처리됐지만 상태를 다시 읽지 못했습니다.', 'The recovery was applied but the writer could not be reloaded.')
    if (!restored) {
      const message = `${keeper} · ${missed}`
      // Losing the read can remove this Keeper's panel from the page.
      pushShellToast(message, 'warning')
      setRefusal(after.kind === 'stopped' ? `${message} ${stopWords(after.reason)}` : message)
      return
    }
    switch (after.kind) {
      case 'open':
        pushShellToast(say(`${keeper} 기억 기록기가 열렸습니다.`, `${keeper} memory writer is open.`), 'success')
        break
      case 'booting':
        pushShellToast(say(`${keeper} 기억 기록기가 시작 중입니다.`, `${keeper} memory writer is starting.`), 'info')
        break
      case 'no_writer':
        setRefusal(`${keeper} · ${resolveCopy(act)} · ${say('작업 후 활성 기억 기록기가 없습니다.', 'There is no active memory writer after the operation.')}`)
        break
      case 'stopped':
        setRefusal(`${keeper} · ${resolveCopy(act)}: ${say('했지만 다시 멈췄습니다.', 'Done, but it stopped again.')} ${stopWords(after.reason)}`)
        break
    }
  }

  const send = async (keeper: string, payload: MemoryRecoveryActPayload) => {
    if (sending.peek() || !isEpochCurrent(epoch) || !canAct(authSession.peek())) return
    sending.value = true
    try {
      await perform(keeper, payload)
    } finally {
      sending.value = false
    }
  }

  return {
    mayAct: canAct(authSession.value),
    isSending: sending.value,
    refusal,
    asked,
    close: () => setAsked(null),
    start: (target, act) => {
      setRefusal(null)
      if (act === 'resume') void send(target.keeper, { action: 'resume' })
      else if (act === 'adopt' && target.file.kind === 'present') {
        void send(target.keeper, { action: 'adopt', observed: target.file.sha })
      } else setAsked({ target, act })
    },
    submit: (event, { target, act }) => {
      event.preventDefault()
      const values = new FormData(event.currentTarget)
      const said = Object.fromEntries(fieldsOf(act, target.file).map((field) => [field.name, String(values.get(field.name) ?? '')]))
      const payload = buildMemoryRecoveryPayload({ action: act, ...said })
      if (payload.ok) void send(target.keeper, payload.value)
      else setRefusal(payload.error)
    },
  }
}

export function MemoryActButtons({ acts, target, emptyLabel }: {
  readonly acts: MemoryActs
  readonly target: MemoryActTarget
  readonly emptyLabel?: string
}) {
  // The file as it is can only be taken when there is one.
  const offered = target.acts.filter((act) => act !== 'adopt' || target.file.kind !== 'absent')
  if (!acts.mayAct) return null
  if (!offered.length && emptyLabel) return html`<span className="dtable-absent">${emptyLabel}</span>`
  return html`
    <div className="kn-actions">
      ${offered.map((act) => html`
        <button key=${act} type="button" className="btn-ghost kn-btn-compact" disabled=${acts.isSending} onClick=${() => acts.start(target, act)}>
          ${resolveCopy(actWords(act))}${fieldsOf(act, target.file).length > 0 && '…'}
        </button>
      `)}
    </div>
  `
}

/** Why the last act was not taken, and the form of the one that has to name something. */
export function MemoryActPanel({ acts }: { readonly acts: MemoryActs }) {
  const { asked, refusal, isSending } = acts
  return html`
    ${refusal !== null && html`<div className="kn-notice kn-notice--err" role="alert">${refusal}</div>`}
    ${acts.mayAct && asked !== null && html`
      <form
        key=${`${asked.target.keeper}:${asked.act}`}
        className="kn-section kn-recovery-box"
        onSubmit=${(event: SyntheticEvent<HTMLFormElement>) => acts.submit(event, asked)}
      >
        <div className="kn-section-head">
          <strong>${asked.target.keeper} · ${resolveCopy(actWords(asked.act))}</strong>
          <button type="button" className="btn-ghost" onClick=${acts.close}>${say('닫기', 'Close')}</button>
        </div>
        <p>${say('값은 서버의 ', 'The values are in the ')}<span className="mono">librarian</span>${say(' 상태에 있습니다: ', ' part of ')}<span className="mono">/health?full=1</span></p>
        <div className="kn-grid-auto">
          ${fieldsOf(asked.act, asked.target.file).map((field) => html`
            <label key=${field.name} className="kn-field">
              <span className="kn-field-label">${resolveCopy(field.words)}</span>
              <input
                name=${field.name}
                className=${`kn-input ${field.number ? 'tnum' : 'mono'}`}
                type=${field.number ? 'number' : 'text'}
                min=${field.number ? 0 : undefined}
                required=${field.optional !== true}
              />
            </label>
          `)}
        </div>
        <div className="kn-actions">
          <button type="submit" className="kn-btn-warn" disabled=${isSending}>
            ${isSending ? say('보내는 중…', 'Sending…') : resolveCopy(actWords(asked.act))}
          </button>
        </div>
      </form>
    `}
  `
}
