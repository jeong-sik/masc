/**
 * Open a settings file of another server, read what it would do here, and
 * write the documents that are chosen.
 */

import { useEffect, useRef, useState, type ChangeEvent } from 'react'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { html } from '../../lib/html'
import {
  applySettings, previewSettings, SETTINGS_ITEMS, type AccountNotReady, type AppliedRow, type ArrivalChange,
  type Outcome, type PlanNote, type PlanRow, type SettingsItem, type Standing,
} from '../../api/settings-transfer'
import { toggled } from './host-account-models'
import { OutcomeLine } from './settings-import-outcome'
import { SETTINGS_ITEM_LABEL } from './settings-item-label'
import { SettingsSecretsImport } from './settings-secrets-panel'
import './settings-import-panel.css'

type Preview =
  | { readonly kind: 'none' }
  | { readonly kind: 'reading'; readonly file: string }
  | { readonly kind: 'failed'; readonly file: string; readonly message: string }
  | { readonly kind: 'read'; readonly file: string; readonly bundle: unknown; readonly rows: readonly PlanRow[] }

type Applying =
  | { readonly kind: 'choosing' }
  | { readonly kind: 'applying' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'applied'; readonly rows: readonly AppliedRow[] }

const rowKey = ({ item, name }: { readonly item: SettingsItem; readonly name: string }) => `${item}/${name}`
const canBeWritten = (row: PlanRow) => row.standing.kind === 'add' || row.standing.kind === 'change'

const STANDING_LABEL: Readonly<Record<Standing['kind'], string>> = {
  add: '새로 추가',
  change: '바뀜',
  refused: '받을 수 없음',
  same: '같음',
}

const STANDINGS = Object.keys(STANDING_LABEL) as readonly Standing['kind'][]

function changeText(change: ArrivalChange): string {
  switch (change.kind) {
    case 'patch_enabled':
    case 'addon_enabled': return change.enabled ? '여기 스위치대로 켜 둡니다.' : '끈 채로 들어옵니다.'
    case 'auto_sync':
      return change.enabled ? '여기 설정대로 자동 동기화를 켜 둡니다.' : '자동 동기화를 끈 채로 들어옵니다.'
    case 'next_due':
      return `적힌 시각이 지나 다음 시각부터 돕니다: ${new Date(change.dueAt).toLocaleString('ko-KR')}`
    case 'activation_mode':
      return change.mode === null
        ? '여기 선언처럼 activation_mode 를 비워 둡니다.'
        : `activation_mode 를 ${change.mode} 로 씁니다.`
    case 'goals_dropped': return `여기에 없는 Goal 연결을 뺍니다: ${change.goals.join(', ')}`
    case 'key_files_of_this_server': return `API 키를 이 서버의 파일에서 읽습니다: ${change.providers.join(', ')}`
    case 'tables_of_this_server': return `이 서버의 값을 그대로 둡니다: ${change.tables.join(', ')}`
  }
}

function notReadyText(account: AccountNotReady): string {
  switch (account.missing) {
    case 'key_file': return `${account.provider} (키 파일 없음)`
    case 'environment': return `${account.provider} (환경 변수 ${account.variable} 없음)`
    case 'login': return `${account.provider} (로그인 필요)`
  }
}

function noteText(note: PlanNote): string {
  switch (note.kind) {
    case 'needs_group': return `그룹 ${note.group} 도 같이 받아야 합니다.`
    case 'needs_services': return `서비스 연결 정의도 같이 받아야 합니다: ${note.services.join(', ')}`
    case 'allows_every_tool': return '승인을 묻지 않고 모든 도구를 쓰는 Keeper 입니다 (always_allow).'
    case 'everyone_reads_transcripts': return '읽기 권한만 있어도 운영자 Keeper 의 대화를 봅니다 (operator_keepers = everyone).'
    case 'runs_without_asking': return '저장하면 바로 승인을 묻지 않고 실행합니다.'
    case 'already_registered': return '여기서 이미 켠 Keeper 입니다. 저장하면 다음 턴부터 새 선언으로 돕니다.'
    case 'starts_at_once': return '여기서는 꺼져 있던 기능입니다. 저장하면 바로 켜집니다.'
    case 'accounts_not_ready': return `여기서 아직 쓸 수 없는 계정: ${note.accounts.map(notReadyText).join(', ')}`
    case 'approval_rules_off': return '승인 규칙이 든 패치입니다. 켜기 전에는 승인을 묻지 않습니다.'
  }
}

interface Choice {
  readonly chosen: ReadonlySet<string>
  readonly locked: boolean
  readonly choose: (row: PlanRow) => void
  readonly outcomes: ReadonlyMap<string, Outcome>
}

function Row({ row, choice }: { readonly row: PlanRow; readonly choice: Choice }) {
  const outcome = choice.outcomes.get(rowKey(row))
  return html`
    <li className="set-import-row" data-standing=${row.standing.kind}>
      <label className="set-import-head">
        ${canBeWritten(row) && html`
          <input type="checkbox" checked=${choice.chosen.has(rowKey(row))} disabled=${choice.locked}
            onChange=${() => choice.choose(row)} />
        `}
        <span className="mono">${row.name}</span>
        <span className="set-import-standing">${STANDING_LABEL[row.standing.kind]}</span>
      </label>
      ${outcome !== undefined && html`<${OutcomeLine} outcome=${outcome} />`}
      ${row.standing.kind === 'refused' && html`<div className="ap-error">${row.standing.reason}</div>`}
      ${row.changes.map((change) => html`<div key=${change.kind} className="set-import-change">${changeText(change)}</div>`)}
      ${row.notes.map((note) => html`<div key=${note.kind} className="set-import-warning">${noteText(note)}</div>`)}
      ${row.standing.kind === 'change' && html`
        <details>
          <summary>바뀌는 줄</summary>
          <${UnifiedDiffView} diffText=${row.standing.diff} />
        </details>
      `}
    </li>
  `
}

function ItemRows({ item, rows, choice }: {
  readonly item: SettingsItem
  readonly rows: readonly PlanRow[]
  readonly choice: Choice
}) {
  const same = rows.filter((row) => row.standing.kind === 'same')
  const other = rows.filter((row) => row.standing.kind !== 'same')
  return html`
    <section data-item=${item}>
      <h3>${SETTINGS_ITEM_LABEL[item]}</h3>
      <ul className="set-import-rows">${other.map((row) => html`<${Row} key=${row.name} row=${row} choice=${choice} />`)}</ul>
      ${same.length > 0 && html`
        <details>
          <summary>여기와 같은 것 ${same.length.toLocaleString()}개</summary>
          <ul>${same.map((row) => html`<li key=${row.name} className="mono">${row.name}</li>`)}</ul>
        </details>
      `}
    </section>
  `
}

function Plan({ rows, choice }: { readonly rows: readonly PlanRow[]; readonly choice: Choice }) {
  const counts = STANDINGS
    .map((kind) => ({ kind, count: rows.filter((row) => row.standing.kind === kind).length }))
    .filter(({ count }) => count > 0)
  return html`
    <div className="set-import-plan" data-testid="settings-import-plan">
      <p>
        ${counts.length === 0
          ? '파일에 든 설정이 없습니다.'
          : counts.map(({ kind, count }) => `${STANDING_LABEL[kind]} ${count.toLocaleString()}개`).join(' · ')}
      </p>
      ${SETTINGS_ITEMS.map((item) => {
        const own = rows.filter((row) => row.item === item)
        return own.length > 0 && html`<${ItemRows} key=${item} item=${item} rows=${own} choice=${choice} />`
      })}
    </div>
  `
}

export function SettingsImportPanel() {
  const [preview, setPreview] = useState<Preview>({ kind: 'none' })
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set())
  const [applying, setApplying] = useState<Applying>({ kind: 'choosing' })
  const abort = useRef<AbortController | null>(null)

  useEffect(() => () => abort.current?.abort(), [])

  // A document that is new here starts ticked. One that replaces what is here,
  // or sets something going, is ticked by the person who read what it does.
  const compare = async (file: string, load: () => Promise<unknown>) => {
    abort.current?.abort()
    const controller = new AbortController()
    abort.current = controller
    setPreview({ kind: 'reading', file })
    setApplying({ kind: 'choosing' })
    const failed = (message: string) => setPreview({ kind: 'failed', file, message })
    let bundle: unknown
    try {
      bundle = await load()
    } catch {
      if (!controller.signal.aborted) failed('JSON 파일이 아닙니다.')
      return
    }
    if (controller.signal.aborted) return
    const res = await previewSettings(bundle, controller.signal)
    if (controller.signal.aborted) return
    if (!res.ok) {
      failed(res.error.message)
      return
    }
    setPreview({ kind: 'read', file, bundle, rows: res.value })
    setChosen(new Set(res.value
      .filter((row) => row.standing.kind === 'add' && !row.notes.some((note) => note.kind === 'starts_at_once'))
      .map(rowKey)))
  }

  const apply = async (bundle: unknown, rows: readonly PlanRow[]) => {
    const controller = new AbortController()
    abort.current = controller
    setApplying({ kind: 'applying' })
    const res = await applySettings(bundle, rows.filter((row) => chosen.has(rowKey(row))), controller.signal)
    if (controller.signal.aborted) return
    setApplying(res.ok ? { kind: 'applied', rows: res.value } : { kind: 'failed', message: res.error.message })
  }

  // Cleared, so the same file can be picked again after something here changed.
  const pick = (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.currentTarget.files?.[0]
    event.currentTarget.value = ''
    if (file !== undefined) void compare(file.name, async () => JSON.parse(await file.text()))
  }

  const choice: Choice = {
    chosen,
    locked: applying.kind !== 'choosing',
    choose: (row) => setChosen((before) => toggled(before, rowKey(row))),
    outcomes: new Map(applying.kind === 'applied' ? applying.rows.map((row) => [rowKey(row), row.outcome]) : []),
  }

  return html`
    <div className="set-import-wrap" data-testid="settings-import-panel">
      <p>다른 서버에서 내보낸 파일을 열면 여기서 무엇이 바뀔지 먼저 보여 줍니다. 고른 것만 저장합니다.</p>
      <${SettingsSecretsImport} />
      <label className="set-import-file">
        설정 파일
        <input type="file" accept=".json,application/json" data-testid="settings-import-file"
          disabled=${applying.kind === 'applying'} onChange=${pick} />
      </label>
      ${preview.kind !== 'none' && html`<p className="mono">${preview.file}</p>`}
      ${preview.kind === 'reading' && html`<div className="dtable-absent">견주는 중…</div>`}
      ${preview.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 견주지 못했습니다: ${preview.message}</div>`}
      ${preview.kind === 'read' && html`<${Plan} rows=${preview.rows} choice=${choice} />`}
      ${applying.kind === 'failed' && html`
        <div role="alert" className="ap-error">
          저장 결과를 받지 못했습니다: ${applying.message} 일부는 저장됐을 수 있으니 다시 견주어 보세요.
        </div>
      `}
      ${preview.kind === 'read' && html`
        <div className="set-export-actions">
          ${applying.kind === 'applied' || applying.kind === 'failed'
            ? html`
                <button type="button" className="btn-primary" data-testid="settings-import-again"
                  onClick=${() => void compare(preview.file, async () => preview.bundle)}>
                  다시 견주기
                </button>
              `
            : html`
                <button type="button" className="btn-primary" data-testid="settings-import-apply"
                  disabled=${chosen.size === 0 || applying.kind === 'applying'}
                  onClick=${() => void apply(preview.bundle, preview.rows)}>
                  ${applying.kind === 'applying' ? '저장하는 중…' : `고른 ${chosen.size.toLocaleString()}개 저장`}
                </button>
              `}
        </div>
      `}
    </div>
  `
}
