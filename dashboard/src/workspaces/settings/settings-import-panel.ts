/**
 * Open a settings file of another server and read what it would do here.
 * Nothing is written.
 */

import { useEffect, useRef, useState, type ChangeEvent } from 'react'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { html } from '../../lib/html'
import {
  previewSettings, SETTINGS_ITEMS, type ArrivalChange, type PlanNote, type PlanRow, type SettingsItem, type Standing,
} from '../../api/settings-transfer'
import { SETTINGS_ITEM_LABEL } from './settings-item-label'
import './settings-import-panel.css'

type Preview =
  | { readonly kind: 'none' }
  | { readonly kind: 'reading'; readonly file: string }
  | { readonly kind: 'failed'; readonly file: string; readonly message: string }
  | { readonly kind: 'read'; readonly file: string; readonly rows: readonly PlanRow[] }

const STANDING_LABEL: Readonly<Record<Standing['kind'], string>> = {
  add: '새로 추가',
  change: '바뀜',
  refused: '받을 수 없음',
  not_importable_yet: '아직 가져올 수 없음',
  same: '같음',
}

const STANDINGS = Object.keys(STANDING_LABEL) as readonly Standing['kind'][]

function changeText(change: ArrivalChange): string {
  switch (change.kind) {
    case 'patch_enabled': return change.enabled ? '여기 스위치대로 켜 둡니다.' : '끈 채로 들어옵니다.'
    case 'activation_mode':
      return change.mode === null
        ? '여기 선언처럼 activation_mode 를 비워 둡니다.'
        : `activation_mode 를 ${change.mode} 로 씁니다.`
    case 'goals_dropped': return `여기에 없는 Goal 연결을 뺍니다: ${change.goals.join(', ')}`
    case 'tables_of_this_server': return `이 서버의 값을 그대로 둡니다: ${change.tables.join(', ')}`
  }
}

function noteText(note: PlanNote): string {
  switch (note.kind) {
    case 'needs_group': return `그룹 ${note.group} 도 같이 받아야 합니다.`
    case 'needs_services': return `서비스 연결 정의도 같이 받아야 합니다: ${note.services.join(', ')}`
    case 'allows_every_tool': return '승인을 묻지 않고 모든 도구를 쓰는 Keeper 입니다 (always_allow).'
    case 'everyone_reads_transcripts': return '읽기 권한만 있어도 운영자 Keeper 의 대화를 봅니다 (operator_keepers = everyone).'
    case 'approval_rules_off': return '승인 규칙이 든 패치입니다. 켜기 전에는 승인을 묻지 않습니다.'
  }
}

function Row({ row }: { readonly row: PlanRow }) {
  return html`
    <li className="set-import-row" data-standing=${row.standing.kind}>
      <div className="set-import-head">
        <span className="mono">${row.name}</span>
        <span className="set-import-standing">${STANDING_LABEL[row.standing.kind]}</span>
      </div>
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

function ItemRows({ item, rows }: { readonly item: SettingsItem; readonly rows: readonly PlanRow[] }) {
  const same = rows.filter((row) => row.standing.kind === 'same')
  const other = rows.filter((row) => row.standing.kind !== 'same')
  return html`
    <section data-item=${item}>
      <h3>${SETTINGS_ITEM_LABEL[item]}</h3>
      <ul className="set-import-rows">${other.map((row) => html`<${Row} key=${row.name} row=${row} />`)}</ul>
      ${same.length > 0 && html`
        <details>
          <summary>여기와 같은 것 ${same.length.toLocaleString()}개</summary>
          <ul>${same.map((row) => html`<li key=${row.name} className="mono">${row.name}</li>`)}</ul>
        </details>
      `}
    </section>
  `
}

function Plan({ rows }: { readonly rows: readonly PlanRow[] }) {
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
        return own.length > 0 && html`<${ItemRows} key=${item} item=${item} rows=${own} />`
      })}
    </div>
  `
}

export function SettingsImportPanel() {
  const [preview, setPreview] = useState<Preview>({ kind: 'none' })
  const abort = useRef<AbortController | null>(null)

  useEffect(() => () => abort.current?.abort(), [])

  const read = async (file: File) => {
    abort.current?.abort()
    const controller = new AbortController()
    abort.current = controller
    setPreview({ kind: 'reading', file: file.name })
    const failed = (message: string) => setPreview({ kind: 'failed', file: file.name, message })
    let bundle: unknown
    try {
      bundle = JSON.parse(await file.text())
    } catch {
      if (!controller.signal.aborted) failed('JSON 파일이 아닙니다.')
      return
    }
    if (controller.signal.aborted) return
    const res = await previewSettings(bundle, controller.signal)
    if (controller.signal.aborted) return
    if (res.ok) setPreview({ kind: 'read', file: file.name, rows: res.value })
    else failed(res.error.message)
  }

  // Cleared, so the same file can be picked again after something here changed.
  const pick = (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.currentTarget.files?.[0]
    event.currentTarget.value = ''
    if (file !== undefined) void read(file)
  }

  return html`
    <div className="set-import-wrap" data-testid="settings-import-panel">
      <p>다른 서버에서 내보낸 파일을 열면 여기서 무엇이 바뀔지 보여 줍니다. 아무것도 저장하지 않습니다.</p>
      <label className="set-import-file">
        설정 파일
        <input type="file" accept=".json,application/json" data-testid="settings-import-file" onChange=${pick} />
      </label>
      ${preview.kind !== 'none' && html`<p className="mono">${preview.file}</p>`}
      ${preview.kind === 'reading' && html`<div className="dtable-absent">견주는 중…</div>`}
      ${preview.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 견주지 못했습니다: ${preview.message}</div>`}
      ${preview.kind === 'read' && html`<${Plan} rows=${preview.rows} />`}
    </div>
  `
}
