import { html } from '../../lib/html'
import { useRef, useState, type SubmitEvent as ReactSubmitEvent, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import type { ScheduleRepeat, ScheduleRow } from './schedule-observation'
import { isRecord } from './types'
// The dialog's own styles, so a screen outside Work can open it.
import './work.css'
import './schedule.css'

export type ScheduleDialog =
  | { readonly kind: 'create' | 'prune' }
  | { readonly kind: 'edit' | 'cancel' | 'delete'; readonly row: ScheduleRow }

const titles = {
  create: '새 예약',
  edit: '예약 수정',
  cancel: '예약 취소',
  delete: '실행 기록 삭제',
  prune: '종료된 이력 정리',
} as const

function localDateTime(at: string): string {
  const date = new Date(at)
  return new Date(date.getTime() - date.getTimezoneOffset() * 60_000).toISOString().slice(0, 19)
}

function localOffset(): string {
  const offset = -new Date().getTimezoneOffset()
  const hours = String(Math.floor(Math.abs(offset) / 60)).padStart(2, '0')
  const minutes = String(Math.abs(offset) % 60).padStart(2, '0')
  return `${offset < 0 ? '-' : '+'}${hours}:${minutes}`
}

function formText(data: FormData, name: string): string {
  const value = data.get(name)
  return typeof value === 'string' ? value : ''
}

function integerField(data: FormData, name: string, min: number, max = Number.MAX_SAFE_INTEGER): number {
  const raw = formText(data, name)
  const value = Number(raw)
  if (!raw || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error('반복 시각 또는 간격을 다시 확인하세요.')
  }
  return value
}

function timingArguments(data: FormData, repeat: ScheduleRepeat['kind'], row: ScheduleRow | null) {
  const input = formText(data, 'first_due')
  const local = input ? new Date(input) : null
  if (local !== null && (!Number.isFinite(local.getTime()) || !localDateTime(local.toISOString()).startsWith(input))) {
    throw new Error('선택한 현지 시각을 해석할 수 없습니다.')
  }
  if (local === null && (repeat === 'one_shot' || repeat === 'interval')) throw new Error('예정 시각을 입력하세요.')
  const args: Record<string, unknown> = { recurrence_kind: repeat }
  if (local !== null) {
    const original = row?.nextDueAt
    const entered = input.length === 16 ? input + ':00' : input
    if (row && original && localDateTime(original) === entered) {
      if (row.nextDueUnix === null) args.due_at_iso = original
      else args.due_at_unix = row.nextDueUnix
    } else {
      args.due_at_iso = local.toISOString()
    }
  }
  if (row?.expiresAt) args.expires_at_unix = row.expiresAtUnix ?? Date.parse(row.expiresAt) / 1000
  if (repeat === 'interval') args.recurrence_interval_sec = integerField(data, 'interval', 1)
  if (repeat === 'daily' || repeat === 'cron') {
    args.recurrence_timezone = formText(data, 'zone').trim()
    if (!args.recurrence_timezone) throw new Error('반복 시간대를 입력하세요.')
    if (repeat === 'cron') {
      const cron = formText(data, 'cron').trim()
      if (!cron) throw new Error('Cron 규칙을 입력하세요.')
      args.recurrence_cron = cron
    } else {
      const [hour, minute, second = '00'] = formText(data, 'daily').split(':')
      if (hour === undefined || minute === undefined) throw new Error('매일 실행할 시각을 입력하세요.')
      Object.assign(args, {
        recurrence_hour: Number(hour), recurrence_minute: Number(minute), recurrence_second: Number(second),
      })
    }
  }
  return args
}

function definitionArguments(data: FormData, row: ScheduleRow | null) {
  const definition = row?.definition
  if (definition?.kind === 'lane') {
    let action: unknown
    try {
      action = JSON.parse(formText(data, 'action'))
    } catch {
      throw new Error('Lane 작업의 JSON 형식을 확인하세요.')
    }
    if (!isRecord(action)) throw new Error('Lane 작업에는 JSON 객체가 필요합니다.')
    return { installation_id: definition.installation, action }
  }
  const keeper = formText(data, 'keeper').trim()
  const message = formText(data, 'message')
  if (!keeper || !message.trim()) throw new Error('대상 Keeper와 실행 프롬프트를 입력하세요.')
  const title = formText(data, 'title').trim()
  const selectedDelivery = formText(data, 'delivery')
  const delivery = selectedDelivery === 'patchbay' ? 'patchbay'
    : selectedDelivery === 'queue' && definition?.delivery ? 'queue'
    : definition?.delivery
  return {
    keeper_name: keeper, message, ...(title ? { title } : {}),
    ...(delivery ? { delivery } : {}),
    ...(definition?.urgency && delivery !== 'receipt' && delivery !== 'patchbay' ? { urgency: definition.urgency } : {}),
    ...(definition?.watch ? { [definition.watch.field]: definition.watch.url } : {}),
  }
}

export function ScheduleActionDialog({ dialog, keepers, defaultKeeper, busy, error, onSubmit, onClose }: {
  readonly dialog: ScheduleDialog
  readonly keepers: readonly string[]
  readonly defaultKeeper: string
  readonly busy: boolean
  readonly error: string | null
  readonly onSubmit: (body: Record<string, unknown>) => Promise<void>
  readonly onClose: () => void
}) {
  const row = 'row' in dialog ? dialog.row : null
  const definition = row?.definition
  const initialRepeat = row?.repeat
  const [repeat, setRepeat] = useState<ScheduleRepeat['kind']>(initialRepeat?.kind ?? 'one_shot')
  const [changeTiming, setChangeTiming] = useState(dialog.kind === 'create')
  const [validation, setValidation] = useState<string | null>(null)
  const closeRef = useRef<HTMLButtonElement>(null)
  const edit = dialog.kind === 'create' || dialog.kind === 'edit'
  const calendar = repeat === 'daily' || repeat === 'cron'
  const oneShotOnly = definition?.kind === 'keeper' && (definition.delivery === 'receipt' || definition.watch !== null)
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
  const dueAt = row?.nextDueAt
  const labels = dialog.kind === 'cancel'
    ? '예정된 실행을 중단하고 Keeper 큐의 대기 요청을 회수합니다. 취소 기록은 전체 이력에서 확인할 수 있습니다.'
    : dialog.kind === 'delete'
      ? '이 예약과 보존된 실행 기록을 삭제합니다.'
      : '현재 워크스페이스의 종료된 예약과 보존된 실행 기록을 정리합니다.'

  const submit = (event: ReactSubmitEvent) => {
    event.preventDefault()
    if (busy || !(event.currentTarget instanceof HTMLFormElement)) return
    setValidation(null)
    try {
      const data = new FormData(event.currentTarget)
      const reason = formText(data, 'reason').trim()
      if (dialog.kind === 'cancel' && !reason) throw new Error('취소 이유를 입력하세요.')
      const body = edit
        ? { ...definitionArguments(data, row), ...(changeTiming ? timingArguments(data, repeat, row) : {}) }
        : { reason }
      void onSubmit(body)
    } catch (err) {
      setValidation(err instanceof Error ? err.message : String(err))
    }
  }

  return html`
    <${DialogOverlay} labelledBy="schedule-dialog-title" describedBy=${edit ? undefined : 'schedule-dialog-description'}
      overlayClass="wk-schedule-overlay" panelClass="wk-schedule-dialog"
      initialFocusRef=${edit ? undefined : closeRef} onClose=${() => { if (!busy) onClose() }}>
      <form className="wk-schedule-form" onSubmit=${submit}>
        <header>
          <h2 id="schedule-dialog-title">${titles[dialog.kind]}</h2>
          ${row && html`<p>${row.summary ?? row.scheduleId}</p>`}
        </header>
        ${edit ? html`
          ${definition?.kind === 'lane' ? html`
            <div className="wk-field">
              <label htmlFor="schedule-action">Lane 작업 · ${definition.installation}</label>
              <textarea id="schedule-action" className="wk-textarea mono" name="action" required rows="6"
                defaultValue=${JSON.stringify(definition.action, null, 2)} />
            </div>
          ` : html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="schedule-keeper">대상 Keeper</label>
                <input id="schedule-keeper" name="keeper" className="wk-input" list="schedule-keepers"
                  required defaultValue=${definition?.keeper ?? defaultKeeper} />
                <datalist id="schedule-keepers">${keepers.map(name => html`<option key=${name} value=${name} />`)}</datalist>
              </div>
              <div className="wk-field">
                <label htmlFor="schedule-title">제목</label>
                <input id="schedule-title" name="title" className="wk-input" defaultValue=${definition?.title ?? ''} />
              </div>
            </div>
            ${definition?.delivery !== 'receipt' && html`
              <div className="wk-field">
                <label htmlFor="schedule-delivery">전달 방식</label>
                <select id="schedule-delivery" name="delivery" className="wk-select" defaultValue=${definition?.delivery ?? 'queue'}>
                  <option value="queue">Keeper 받은함</option>
                  <option value="patchbay">Patchbay 예약 신호</option>
                </select>
              </div>
            `}
            <div className="wk-field">
              <label htmlFor="schedule-prompt">Keeper에게 전달할 프롬프트</label>
              <textarea id="schedule-prompt" name="message" className="wk-textarea" required rows="4"
                defaultValue=${definition?.message ?? ''} />
            </div>
          `}
          ${dialog.kind === 'edit' && html`
            <label className="wk-schedule-timing-toggle">
              <input type="checkbox" checked=${changeTiming} disabled=${initialRepeat === null}
                onChange=${(e: SyntheticEvent) => setChangeTiming((e.currentTarget as HTMLInputElement).checked)} />
              ${initialRepeat === null ? '저장된 반복 규칙을 읽지 못했습니다' : '시각과 반복 규칙 수정'}
            </label>
          `}
          ${changeTiming && html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="schedule-repeat">반복</label>
                <select id="schedule-repeat" className="wk-select" value=${repeat}
                  onChange=${(e: SyntheticEvent) => setRepeat((e.currentTarget as HTMLSelectElement).value as ScheduleRepeat['kind'])}>
                  <option value="one_shot">한 번</option>
                  ${!oneShotOnly && html`
                    <option value="daily">매일</option>
                    <option value="interval">간격 반복</option>
                    <option value="cron">Cron</option>
                  `}
                </select>
              </div>
              <div className="wk-field">
                <label htmlFor="schedule-due">예정 시각 · ${timezone}</label>
                <input id="schedule-due" name="first_due" className="wk-input tnum" type="datetime-local" step="1"
                  required=${!calendar} defaultValue=${dueAt ? localDateTime(dueAt) : ''} />
              </div>
            </div>
            ${calendar && html`
              <div className="wk-form-grid">
                ${repeat === 'daily' ? html`
                  <div className="wk-field"><label htmlFor="schedule-clock">매일 실행 시각</label>
                    <input id="schedule-clock" name="daily" className="wk-input tnum" type="time" required step="1"
                      defaultValue=${initialRepeat?.kind === 'daily'
                        ? [initialRepeat.hour, initialRepeat.minute, initialRepeat.second].map(value => String(value).padStart(2, '0')).join(':')
                        : '09:00:00'} /></div>
                ` : html`
                  <div className="wk-field"><label htmlFor="schedule-cron">Cron 규칙</label>
                    <input id="schedule-cron" name="cron" className="wk-input mono" required placeholder="0 9 * * 1-5"
                      defaultValue=${initialRepeat?.kind === 'cron' ? initialRepeat.expression : ''} /></div>
                `}
                <div className="wk-field"><label htmlFor="schedule-zone">반복 시간대</label>
                  <input id="schedule-zone" name="zone" className="wk-input mono" required placeholder="Asia/Seoul 또는 +09:00"
                    defaultValue=${initialRepeat?.kind === 'daily' || initialRepeat?.kind === 'cron' ? initialRepeat.zone : localOffset()} /></div>
              </div>
              <small>예정 시각을 비워두면 반복 규칙으로 첫 회차를 계산합니다.</small>
            `}
            ${repeat === 'interval' && html`
              <div className="wk-field"><label htmlFor="schedule-interval">반복 간격 (초)</label>
                <input id="schedule-interval" name="interval" type="number" min="1" step="1" required className="wk-input tnum"
                  defaultValue=${initialRepeat?.kind === 'interval' ? initialRepeat.seconds : 3600} /></div>
            `}
          `}
        ` : html`
          <p id="schedule-dialog-description">${labels}</p>
          ${dialog.kind === 'cancel' && html`
            <div className="wk-field"><label htmlFor="schedule-reason">취소 이유</label>
              <input id="schedule-reason" name="reason" className="wk-input" required /></div>
          `}
        `}
        ${(validation ?? error) && html`<p className="wk-notice wk-notice--err" role="alert">${validation ?? error}</p>`}
        <footer className="wk-actions">
          <button ref=${closeRef} type="button" className="btn-ghost" disabled=${busy} onClick=${onClose}>닫기</button>
          <button type="submit" disabled=${busy} className=${edit ? 'btn-primary' : 'wk-btn-danger'}>
            ${busy ? '저장 중…' : dialog.kind === 'edit' ? '변경 저장' : dialog.kind === 'create' ? '예약 등록' : titles[dialog.kind]}
          </button>
        </footer>
      </form>
    </${DialogOverlay}>
  `
}
