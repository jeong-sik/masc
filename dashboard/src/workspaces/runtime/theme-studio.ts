import { Suspense, useId, type SyntheticEvent } from 'react'
import { readInstantMs } from '../../lib/format-time'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { ShellPart } from '../../shell/shell-part'
import type { ScheduleRow } from '../work/schedule-observation'
import { chosenWhen, nextRuns, type WhenEdit } from '../work/schedule-when'
import { studyJobs } from './study-model-orders'
import { THEME_BRIEF_LIMIT, THEME_STUDIO_OUTPUT } from './theme-studio-contract'

const ModelSetup = createPreloadableLazy(async () => (await import('./study-models')).StudyModels).Component
const copy = {
  title: '팔레트 모델',
  disclosure: '연결하면 대기 중인 요청부터 팔레트 설명을 위 서비스에 보냅니다. 비용이 들 수 있습니다.',
}

export function PaletteModels({ installationId, outputs }: { installationId: string; outputs: unknown }) {
  const jobs = isRecord(outputs) && Object.hasOwn(outputs, THEME_STUDIO_OUTPUT)
    ? studyJobs(installationId, { [THEME_STUDIO_OUTPUT]: outputs[THEME_STUDIO_OUTPUT] }) : null
  if (jobs === null) return html`
    <p className="la-notice" role="alert">이 설치에서는 팔레트를 요청할 수 없습니다. 기존 예약은 확인하거나 취소할 수 있습니다.</p>`
  return html`
    <section className="ap-card study-control" aria-label="팔레트 만들기">
      <h2 className="ap-card-title">팔레트 만들기</h2>
      <p>한 번에 팔레트 하나를 요청합니다. 완성된 팔레트는 테마에서 직접 골라 적용하세요.</p>
      <${ShellPart} name=${copy.title} resetKey=${installationId}>
        <${Suspense} fallback=${html`<p role="status">모델 설정을 여는 중…</p>`}>
          <${ModelSetup} jobs=${jobs} copy=${copy} />
        <//>
      <//>
    </section>
  `
}

type PaletteAction = { readonly kind: 'compose'; readonly brief: string }

/** The worker counts Unicode scalar values. HTML maxLength counts UTF-16 units. */
export function paletteAction(brief: string): Result<PaletteAction, string> {
  if (!brief.trim()) return err('원하는 색과 분위기를 적어 주세요.')
  if (/\p{Cs}/u.test(brief)) return err('설명에 깨진 문자가 있습니다. 다시 입력하세요.')
  if (Array.from(brief).length > THEME_BRIEF_LIMIT) return err(`팔레트 설명은 ${THEME_BRIEF_LIMIT}자까지 쓸 수 있습니다.`)
  return ok<PaletteAction>({ kind: 'compose', brief })
}

/** Editing must preserve the whole command, including any fields we do not know how to draw. */
export function readPaletteAction(raw: unknown): Result<PaletteAction, string> {
  if (!isRecord(raw) || raw.kind !== 'compose' || typeof raw.brief !== 'string'
    || Object.keys(raw).some(key => key !== 'kind' && key !== 'brief')) {
    return err('이 설치에서는 팔레트 설명으로만 제작을 요청할 수 있습니다.')
  }
  return paletteAction(raw.brief)
}

/** A lost reply can be confirmed only by the same operator's unchanged
 * request. The first run also carries the start date of a calendar rule. */
export function matchesPaletteSchedule(
  row: ScheduleRow, operator: string, body: Readonly<Record<string, unknown>>, time: WhenEdit,
): boolean {
  const { definition, repeat } = row
  if (row.scheduleId !== body.schedule_id || !row.scheduleInstanceId || row.editedAt !== null
    || row.expiresAt !== null || row.expiresAtUnix !== null || (row.status !== 'scheduled' && row.status !== 'due')
    || row.requestedByKind !== 'human_operator' || row.requestedBy !== operator
    || definition?.kind !== 'lane' || definition.installation !== body.installation_id
    || !repeat || repeat.kind !== body.recurrence_kind) return false
  const stored = readPaletteAction(definition.action)
  const sent = readPaletteAction(body.action)
  if (!stored.ok || !sent.ok || stored.value.brief !== sent.value.brief) return false
  const at = readInstantMs(row.requestedAt)
  const due = typeof body.due_at_iso === 'string' ? readInstantMs(body.due_at_iso)
    : at === null ? null : nextRuns(chosenWhen(time.draft), at, 1)?.[0]
  if (due == null || readInstantMs(row.dueAt) !== Math.floor(due / 1000) * 1000) return false
  switch (repeat.kind) {
    case 'one_shot': return true
    case 'interval': return repeat.seconds === body.recurrence_interval_sec
    case 'daily': return repeat.zone === body.recurrence_timezone && repeat.hour === body.recurrence_hour
      && repeat.minute === body.recurrence_minute && repeat.second === body.recurrence_second
    case 'cron': return repeat.zone === body.recurrence_timezone && repeat.expression === body.recurrence_cron
  }
}

export function PaletteBriefField({ brief, disabled, onChange }: {
  readonly brief: string
  readonly disabled: boolean
  readonly onChange: (value: string) => void
}) {
  const hint = useId()
  const parsed = paletteAction(brief)
  const invalid = brief !== '' && !parsed.ok
  return html`
    <div className="la-command">
      <label>
        <span>팔레트 설명</span>
        <textarea className="ap-textarea" rows=${3} value=${brief} required disabled=${disabled}
          aria-describedby=${hint} aria-invalid=${invalid}
          placeholder="예를 들어 짙은 남색 바탕에 살구색으로 강조해 주세요."
          onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => onChange(event.currentTarget.value)} />
      </label>
      <div id=${hint}>
        <small>${Array.from(brief).length} / ${THEME_BRIEF_LIMIT}자 · 예약한 시간마다 이 설명을 모델에 보냅니다.</small>
        ${invalid && html`<div role="alert" className="ap-error">${parsed.error}</div>`}
      </div>
    </div>
  `
}
