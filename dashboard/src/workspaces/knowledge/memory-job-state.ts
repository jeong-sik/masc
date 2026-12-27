/**
 * How the job that picks what a Keeper remembers (`librarian_memory`) stands for each Keeper, the stuck ones first,
 * and what an admin can do about one. The server says which acts it would take now, and only those are offered.
 */

import { useState, type SyntheticEvent } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { authSession, canManageWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { modelJobPath } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { jobWords, say } from '../models/words'
import { SettingsLink } from '../settings/settings-link'
import {
  buildMemoryRecoveryPayload,
  formatBytes,
  type LibrarianWriterRow,
  type LibrarianWriters,
  type MemoryRecoveryAct,
  type MemoryRecoveryActPayload,
  type MemoryWriterState,
} from './types'

const JOB = 'librarian_memory'

interface StateWords {
  readonly words: BilingualCopy
  readonly tone: 'ok' | 'idle' | 'warn' | 'err'
  /** Where the row stands in the table: what waits for a person is first. */
  readonly rank: number
}

function stateWords(state: MemoryWriterState): StateWords {
  switch (state) {
    case 'stopped': return { words: { ko: '멈춤', en: 'Stopped' }, tone: 'err', rank: 0 }
    case 'refused_at_bottom': return { words: { ko: '모든 모델이 거절함', en: 'Refused by every model' }, tone: 'err', rank: 1 }
    case 'resting': return { words: { ko: '적지 못해 다시 시도할 예정', en: 'Wrote nothing, will try again' }, tone: 'warn', rank: 2 }
    case 'asking': return { words: { ko: '모델에 묻는 중', en: 'Asking a model' }, tone: 'ok', rank: 3 }
    case 'booting': return { words: { ko: '아직 시작하지 않음', en: 'Not started yet' }, tone: 'idle', rank: 4 }
    case 'idle': return { words: { ko: '대기', en: 'Waiting' }, tone: 'ok', rank: 5 }
    case 'retired': return { words: { ko: '끝남', en: 'Ended' }, tone: 'idle', rank: 6 }
  }
}

/** Why a store stopped (`Keeper_tool_memory_validation.memory_unwritable_to_string`). A reason this page does not know is shown as it came. */
const STOP_REASONS: ReadonlyMap<string, BilingualCopy> = new Map([
  ['store_stopped_log_diverged', { ko: '기억 파일이 적어 온 기록과 다릅니다.', en: 'The memory file differs from the log of what was written.' }],
  ['store_stopped_memory_unreadable', { ko: '기억 파일을 읽지 못했습니다.', en: 'The memory file could not be read.' }],
  ['store_stopped_log_unreadable', { ko: '적어 온 기록을 읽지 못했습니다.', en: 'The log of what was written could not be read.' }],
  ['store_stopped_store_unwritable', { ko: '기억을 파일에 쓰지 못했습니다.', en: 'The memory could not be written to its file.' }],
  ['store_stopped_raised', { ko: '예상하지 못한 오류가 났습니다.', en: 'An unexpected error came up.' }],
])

function stopWords(reason: string): string {
  const words = STOP_REASONS.get(reason)
  return words === undefined ? reason : resolveCopy(words)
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
function fieldsOf(act: MemoryRecoveryAct): readonly ActField[] {
  switch (act) {
    case 'resume':
    case 'adopt': return []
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

function State({ row }: { readonly row: LibrarianWriterRow }) {
  const { words, tone } = stateWords(row.state)
  return html`
    <span className=${`kn-badge kn-badge--${tone}`}>${resolveCopy(words)}</span>
    ${row.stopReason !== null && html`<p>${stopWords(row.stopReason)}</p>`}
    ${row.snapshotFault !== null && html`<p>${say('기억 파일', 'Memory file')}: <span className="mono">${row.snapshotFault}</span></p>`}
    ${row.snapshotSha !== null && html`<p>${say('기억 파일', 'Memory file')}: ${formatBytes(row.snapshotBytes)}</p>`}
  `
}

interface Asked {
  readonly keeper: string
  readonly act: MemoryRecoveryAct
}

/** Remounted for each session, so nothing of one is sent or shown in the next. */
export function MemoryJobState({ writers, onActed }: {
  /** `null` when this server does not run the job. */
  readonly writers: LibrarianWriters | null
  readonly onActed: () => Promise<unknown>
}) {
  const epoch = sessionEpoch.value
  const mayAct = canManageWorkspaceContent(authSession.value)
  const [asked, setAsked] = useState<Asked | null>(null)
  const [isSending, setIsSending] = useState(false)
  const [refusal, setRefusal] = useState<string | null>(null)
  const { name, about } = jobWords(JOB)

  const send = async (keeper: string, payload: MemoryRecoveryActPayload) => {
    if (!isEpochCurrent(epoch) || !canManageWorkspaceContent(authSession.peek())) return
    const act = actWords(payload.action)
    setIsSending(true)
    setRefusal(null)
    const sent = await apiMutate<unknown>('POST', `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/act`, payload)
    if (!isEpochCurrent(epoch)) return
    setIsSending(false)
    if (!sent.ok) {
      setRefusal(`${keeper} · ${resolveCopy(act)}: ${sent.error.message}`)
      return
    }
    setAsked(null)
    pushShellToast(say(`${keeper} · 「${act.ko}」를 보냈습니다.`, `${keeper}: sent “${act.en}”.`), 'success')
    await onActed()
  }

  const start = (row: LibrarianWriterRow, act: MemoryRecoveryAct) => {
    setRefusal(null)
    if (act === 'resume') void send(row.keeper, { action: 'resume' })
    else if (act === 'adopt') {
      if (row.snapshotSha !== null) void send(row.keeper, { action: 'adopt', observed: row.snapshotSha })
    } else setAsked({ keeper: row.keeper, act })
  }

  const submit = (event: SyntheticEvent<HTMLFormElement>, { keeper, act }: Asked) => {
    event.preventDefault()
    const values = new FormData(event.currentTarget)
    const said = Object.fromEntries(fieldsOf(act).map((field) => [field.name, String(values.get(field.name) ?? '')]))
    const payload = buildMemoryRecoveryPayload({ action: act, ...said })
    if (payload.ok) void send(keeper, payload.value)
    else setRefusal(payload.error)
  }

  // The file as it is can only be taken when there is one to name.
  const actsOf = (row: LibrarianWriterRow) => row.availableActs.filter((act) => act !== 'adopt' || row.snapshotSha !== null)
  const columns: readonly DataTableColumn<LibrarianWriterRow>[] = [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (row) => row.keeper,
      cell: (row) => html`<${KeeperBadge} id=${row.keeper} portrait=${true} />`,
    },
    {
      id: 'state',
      header: say('상태', 'State'),
      sortable: true,
      sortValue: (row) => stateWords(row.state).rank,
      cell: (row) => html`<${State} row=${row} />`,
    },
    ...(mayAct ? [{
      id: 'acts',
      header: say('할 수 있는 일', 'What you can do'),
      cell: (row: LibrarianWriterRow) => html`
        <div className="kn-actions">
          ${actsOf(row).map((act) => html`
            <button key=${act} type="button" className="btn-ghost kn-btn-compact" disabled=${isSending} onClick=${() => start(row, act)}>
              ${resolveCopy(actWords(act))}${fieldsOf(act).length > 0 && '…'}
            </button>
          `)}
        </div>
      `,
    }] : []),
  ]

  return html`
    <section className="kn-section" aria-label=${resolveCopy(name)}>
      <div className="kn-section-head">
        <h3 className="kn-section-title">${resolveCopy(name)}</h3>
        <div className="kn-chips">
          ${writers === null
            ? html`<span className="kn-badge kn-badge--idle">${say('이 서버에서 돌지 않음', 'Not run by this server')}</span>`
            : html`
              ${writers.errorCount > 0 && html`<span className="kn-badge kn-badge--err">${say('오류', 'Errors')} ${writers.errorCount}</span>`}
              ${writers.warnCount > 0 && html`<span className="kn-badge kn-badge--warn">${say('경고', 'Warnings')} ${writers.warnCount}</span>`}
            `}
        </div>
      </div>
      <p className="flex flex-wrap gap-3">
        ${about !== null && html`<span>${resolveCopy(about)}</span>`}
        <a href=${`#${modelJobPath(JOB)}`}>${say('이 작업의 모델 바꾸기 →', 'Change the model of this job →')}</a>
        <${SettingsLink} page="memory" section="made" />
      </p>

      ${refusal !== null && html`<div className="kn-notice kn-notice--err" role="alert">${refusal}</div>`}

      ${mayAct && asked !== null && html`
        <form
          key=${`${asked.keeper}:${asked.act}`}
          className="kn-section kn-recovery-box"
          onSubmit=${(event: SyntheticEvent<HTMLFormElement>) => submit(event, asked)}
        >
          <div className="kn-section-head">
            <strong>${asked.keeper} · ${resolveCopy(actWords(asked.act))}</strong>
            <button type="button" className="btn-ghost" onClick=${() => setAsked(null)}>${say('닫기', 'Close')}</button>
          </div>
          <p>${say('값은 서버의 ', 'The values are in the ')}<span className="mono">librarian</span>${say(' 상태에 있습니다: ', ' part of ')}<span className="mono">/health?full=1</span></p>
          <div className="kn-grid-auto">
            ${fieldsOf(asked.act).map((field) => html`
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

      ${writers !== null && html`
        <${DataTable}
          data=${writers.keepers}
          columns=${columns}
          getRowId=${(row: LibrarianWriterRow) => row.keeper}
          initialSort=${{ id: 'state' }}
          caption=${resolveCopy(name)}
          emptyLabel=${say('아직 이 작업을 시작한 Keeper가 없습니다.', 'No Keeper has started this job yet.')}
        />
      `}
    </section>
  `
}
