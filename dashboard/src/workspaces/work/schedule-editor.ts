import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { useEffect, useId, useLayoutEffect, useRef, useState, type SubmitEvent as ReactSubmitEvent, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import type { ScheduleRepeat, ScheduleRow } from './schedule-observation'
// The dialog's own styles, so a screen outside Work can open it.
import './work.css'
import './schedule.css'
import { isRecord } from '../../lib/type-guards'

export type ScheduleDialog =
  | { readonly kind: 'create' | 'prune' }
  | { readonly kind: 'edit' | 'cancel' | 'delete'; readonly row: ScheduleRow }

export function scheduleDialogTrigger(open: () => void) {
  return {
    'aria-haspopup': 'dialog',
    onKeyDown: preventRepeatedEnter,
    onClick: (event: SyntheticEvent<HTMLButtonElement>) => {
      // Pointer activation does not focus the trigger in every browser.
      event.currentTarget.focus({ preventScroll: true })
      open()
    },
  }
}

// A successful edit can replace the row or disable the button while the
// ledger refreshes. Let the dialog restore the opener first. Only recover
// focus if it fell to the page and the original pane is still mounted.
export function useScheduleReturnFocus(open: boolean) {
  const region = useRef<HTMLElement | null>(null)
  useEffect(() => {
    if (open) return
    const origin = region.current
    region.current = null
    if (!origin?.isConnected || document.activeElement !== document.body) return
    // On a narrow screen saving a new entry can reveal its detail and hide the list.
    const panes = origin.closest('.wk-schedule-split')?.querySelectorAll<HTMLElement>(':scope > section[tabindex="-1"]')
    const destination = panes && getComputedStyle(origin).visibility === 'hidden'
      ? Array.from(panes).find(pane => getComputedStyle(pane).visibility === 'visible')
      : origin
    destination?.focus({ preventScroll: true })
  }, [open])
  return () => {
    region.current = document.activeElement?.closest<HTMLElement>('section[tabindex="-1"]') ?? null
  }
}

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

type ScheduleField = 'keeper' | 'message' | 'action' | 'reason' | 'first_due' | 'daily' | 'zone' | 'cron' | 'interval'

class ScheduleFieldError extends Error {
  constructor(readonly field: ScheduleField, message: string) {
    super(message)
  }
}

function integerField(data: FormData, name: ScheduleField, min: number, max = Number.MAX_SAFE_INTEGER): number {
  const raw = formText(data, name)
  const value = Number(raw)
  if (!raw || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new ScheduleFieldError(name, '반복 시각 또는 간격을 다시 확인하세요.')
  }
  return value
}

function timingArguments(data: FormData, repeat: ScheduleRepeat['kind'], row: ScheduleRow | null) {
  const input = formText(data, 'first_due')
  const local = input ? new Date(input) : null
  if (local !== null && (!Number.isFinite(local.getTime()) || !localDateTime(local.toISOString()).startsWith(input))) {
    throw new ScheduleFieldError('first_due', '선택한 현지 시각을 해석할 수 없습니다.')
  }
  if (local === null && (repeat === 'one_shot' || repeat === 'interval')) throw new ScheduleFieldError('first_due', '예정 시각을 입력하세요.')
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
    if (!args.recurrence_timezone) throw new ScheduleFieldError('zone', '반복 시간대를 입력하세요.')
    if (repeat === 'cron') {
      const cron = formText(data, 'cron').trim()
      if (!cron) throw new ScheduleFieldError('cron', 'Cron 규칙을 입력하세요.')
      args.recurrence_cron = cron
    } else {
      const [hour, minute, second = '00'] = formText(data, 'daily').split(':')
      if (hour === undefined || minute === undefined) throw new ScheduleFieldError('daily', '매일 실행할 시각을 입력하세요.')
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
      throw new ScheduleFieldError('action', '레인 작업의 JSON 형식을 확인하세요.')
    }
    if (!isRecord(action)) throw new ScheduleFieldError('action', '레인 작업에는 JSON 객체가 필요합니다.')
    return { installation_id: definition.installation, action }
  }
  const keeper = formText(data, 'keeper').trim()
  const message = formText(data, 'message')
  if (!keeper) throw new ScheduleFieldError('keeper', '대상 Keeper를 입력하세요.')
  if (!message.trim()) throw new ScheduleFieldError('message', '실행할 프롬프트를 입력하세요.')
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
  const [validation, setValidation] = useState<{ field?: ScheduleField; message: string } | null>(null)
  const formRef = useRef<HTMLFormElement>(null)
  const submitRef = useRef<HTMLButtonElement>(null)
  const alertRef = useRef<HTMLParagraphElement>(null)
  const errorId = useId()
  const timingHintId = useId()
  const closeRef = useRef<HTMLButtonElement>(null)
  const edit = dialog.kind === 'create' || dialog.kind === 'edit'
  // Keep each rule's native inputs mounted. Changing an edited time input
  // into a text input would otherwise send the time as a Cron expression.
  const calendar = repeat === 'daily' || repeat === 'cron'
  const oneShotOnly = definition?.kind === 'keeper' && (definition.delivery === 'receipt' || definition.watch !== null)
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
  const dueAt = row?.nextDueAt
  const labels = dialog.kind === 'cancel'
    ? '예정된 실행을 중단하고 Keeper 큐의 대기 요청을 회수합니다. 취소 기록은 전체 이력에서 확인할 수 있습니다.'
    : dialog.kind === 'delete'
      ? '이 예약과 보존된 실행 기록을 삭제합니다.'
      : '현재 워크스페이스의 종료된 예약과 보존된 실행 기록을 정리합니다.'

  const failure = validation ? (validation.field ? null : validation.message) : error
  useLayoutEffect(() => {
    if (validation?.field) {
      const invalid = formRef.current?.elements.namedItem(validation.field)
      if (invalid instanceof HTMLElement) invalid.focus()
    } else if (failure && !busy && (document.activeElement === submitRef.current
      || document.activeElement === formRef.current?.closest('[role="dialog"]'))) {
      alertRef.current?.focus()
    }
  }, [validation, failure, busy])

  const field = (name: ScheduleField, hint?: string) => {
    const invalid = validation?.field === name
    return {
      name,
      'aria-invalid': invalid || undefined,
      'aria-describedby': invalid ? errorId : hint,
      onInput: invalid ? () => setValidation(null) : undefined,
    }
  }
  const problem = (name: ScheduleField) => validation?.field === name && html`
    <small id=${errorId} className="wk-schedule-field-error" role="alert">${validation.message}</small>
  `

  const submit = (event: ReactSubmitEvent) => {
    event.preventDefault()
    if (busy || !(event.currentTarget instanceof HTMLFormElement)) return
    setValidation(null)
    try {
      const data = new FormData(event.currentTarget)
      const reason = formText(data, 'reason').trim()
      if (dialog.kind === 'cancel' && !reason) throw new ScheduleFieldError('reason', '취소 이유를 입력하세요.')
      const body = edit
        ? { ...definitionArguments(data, row), ...(changeTiming ? timingArguments(data, repeat, row) : {}) }
        : { reason }
      // The fieldset is disabled while saving. Keep one Tab stop in the dialog,
      // including when Enter submitted from a field rather than the button.
      submitRef.current?.focus()
      void onSubmit(body)
    } catch (err) {
      setValidation(err instanceof ScheduleFieldError ? err : { message: err instanceof Error ? err.message : String(err) })
    }
  }

  return html`
    <${DialogOverlay} labelledBy="schedule-dialog-title" describedBy=${edit ? undefined : 'schedule-dialog-description'}
      overlayClass="wk-schedule-overlay" panelClass="wk-schedule-dialog"
      initialFocusRef=${edit ? undefined : closeRef} onClose=${() => { if (!busy) onClose() }}>
      <form ref=${formRef} className="wk-schedule-form" onSubmit=${submit}>
        <header>
          <h2 id="schedule-dialog-title">${titles[dialog.kind]}</h2>
          ${row && html`<p>${row.summary ?? row.scheduleId}</p>`}
        </header>
        <fieldset disabled=${busy}>
          ${edit ? html`
            ${definition?.kind === 'lane' ? html`
              <div className="wk-field">
                <label htmlFor="schedule-action">레인 작업 · ${definition.installation}</label>
                <textarea id="schedule-action" className="wk-textarea mono" ...${field('action')} required rows="6"
                  defaultValue=${JSON.stringify(definition.action, null, 2)} />
                ${problem('action')}
              </div>
            ` : html`
              <div className="wk-form-grid">
                <div className="wk-field">
                  <label htmlFor="schedule-keeper">대상 Keeper</label>
                  <input id="schedule-keeper" ...${field('keeper')} className="wk-input" list="schedule-keepers"
                    required defaultValue=${definition?.keeper ?? defaultKeeper} />
                  ${problem('keeper')}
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
                    <option value="patchbay">패치베이 예약 신호</option>
                  </select>
                </div>
              `}
              <div className="wk-field">
                <label htmlFor="schedule-prompt">실행 프롬프트</label>
                <textarea id="schedule-prompt" ...${field('message')} className="wk-textarea" required rows="4"
                  defaultValue=${definition?.message ?? ''} />
                ${problem('message')}
              </div>
            `}
            ${dialog.kind === 'edit' && html`
              <label className="wk-schedule-timing-toggle">
                <input type="checkbox" checked=${changeTiming} disabled=${initialRepeat === null}
                  onChange=${(e: SyntheticEvent) => {
                    setValidation(null)
                    setChangeTiming((e.currentTarget as HTMLInputElement).checked)
                  }} />
                ${initialRepeat === null ? '저장된 반복 규칙을 읽지 못했습니다' : '시각과 반복 규칙 수정'}
              </label>
            `}
            <fieldset disabled=${!changeTiming} hidden=${!changeTiming}>
              <div className="wk-form-grid">
                <div className="wk-field">
                  <label htmlFor="schedule-repeat">반복</label>
                  <select id="schedule-repeat" className="wk-select" value=${repeat}
                    onChange=${(e: SyntheticEvent) => {
                      setValidation(null)
                      setRepeat((e.currentTarget as HTMLSelectElement).value as ScheduleRepeat['kind'])
                    }}>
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
                  <input id="schedule-due" ...${field('first_due', calendar ? timingHintId : undefined)} className="wk-input tnum" type="datetime-local" step="1"
                    required=${!calendar} defaultValue=${dueAt ? localDateTime(dueAt) : ''} />
                  ${problem('first_due')}
                </div>
              </div>
              <div className="wk-form-grid" hidden=${!calendar}>
                <div className="wk-field" hidden=${repeat !== 'daily'}>
                  <label htmlFor="schedule-clock">매일 실행 시각</label>
                  <input id="schedule-clock" ...${field('daily')} className="wk-input tnum" type="time"
                    disabled=${repeat !== 'daily'} required step="1"
                    defaultValue=${initialRepeat?.kind === 'daily'
                      ? [initialRepeat.hour, initialRepeat.minute, initialRepeat.second].map(value => String(value).padStart(2, '0')).join(':')
                      : '09:00:00'} />
                  ${problem('daily')}
                </div>
                <div className="wk-field" hidden=${repeat !== 'cron'}>
                  <label htmlFor="schedule-cron">Cron 규칙</label>
                  <input id="schedule-cron" ...${field('cron')} className="wk-input mono"
                    disabled=${repeat !== 'cron'} required placeholder="0 9 * * 1-5"
                    defaultValue=${initialRepeat?.kind === 'cron' ? initialRepeat.expression : ''} />
                  ${problem('cron')}
                </div>
                <div className="wk-field">
                  <label htmlFor="schedule-zone">반복 시간대</label>
                  <input id="schedule-zone" ...${field('zone')} className="wk-input mono"
                    disabled=${!calendar} required placeholder="Asia/Seoul 또는 +09:00"
                    defaultValue=${initialRepeat?.kind === 'daily' || initialRepeat?.kind === 'cron' ? initialRepeat.zone : localOffset()} />
                  ${problem('zone')}
                </div>
              </div>
              <small hidden=${!calendar} id=${timingHintId}>예정 시각을 비우면 반복 규칙에 따라 첫 실행 시각이 정해집니다.</small>
              <div className="wk-field" hidden=${repeat !== 'interval'}>
                <label htmlFor="schedule-interval">반복 간격 (초)</label>
                <input id="schedule-interval" ...${field('interval')} type="number" min="1" step="1"
                  disabled=${repeat !== 'interval'} required className="wk-input tnum"
                  defaultValue=${initialRepeat?.kind === 'interval' ? initialRepeat.seconds : 3600} />
                ${problem('interval')}
              </div>
            </fieldset>
          ` : html`
            <p id="schedule-dialog-description">${labels}</p>
            ${dialog.kind === 'cancel' && html`
              <div className="wk-field"><label htmlFor="schedule-reason">취소 이유</label>
                <input id="schedule-reason" ...${field('reason')} className="wk-input" required />
                ${problem('reason')}
              </div>
            `}
          `}
        </fieldset>
        ${failure && html`<p ref=${alertRef} tabIndex="-1" className="wk-notice wk-notice--err" role="alert">${failure}</p>`}
        <footer className="wk-actions">
          <button ref=${closeRef} type="button" className="btn-ghost" disabled=${busy}
            onKeyDown=${preventRepeatedEnter} onClick=${onClose}>닫기</button>
          <button type="submit" ref=${submitRef} aria-disabled=${busy} onKeyDown=${preventRepeatedEnter}
            className=${edit ? 'btn-primary' : 'wk-btn-danger'}>
            ${busy ? '저장 중…' : dialog.kind === 'edit' ? '변경 저장' : dialog.kind === 'create' ? '예약 등록' : titles[dialog.kind]}
          </button>
        </footer>
      </form>
    </${DialogOverlay}>
  `
}
