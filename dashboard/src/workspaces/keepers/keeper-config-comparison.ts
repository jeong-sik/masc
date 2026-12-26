import { useCallback, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { err, type Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import {
  fetchConfigSchemaApi,
  patchOpForField,
  postConfigPatchApi,
  serializeConfigValue,
  type ConfigPatchResult,
} from '../../api/config-schema'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'

interface Draft {
  readonly fullKey: string
  // An untouched field follows a fresh read of the file. An empty edit stays empty.
  readonly text: string | null
}

// Keep the operator's input across tabs. Opening the comparison again asks
// for the current file and starts without any preview of the previous read.
export function KeeperConfigComparison({ keeperName, active }: {
  readonly keeperName: string
  readonly active: boolean
}) {
  const [draft, setDraft] = useState<Draft | null>(null)
  return active
    ? html`<${Comparison} keeperName=${keeperName} draft=${draft} onDraft=${setDraft} />`
    : null
}

function Comparison({ keeperName, draft, onDraft }: {
  readonly keeperName: string
  readonly draft: Draft | null
  readonly onDraft: (draft: Draft) => void
}) {
  const target = `keeper:${keeperName}`
  const read = useKeeperRead(useCallback((signal: AbortSignal) => fetchConfigSchemaApi(target, signal), [target]))
  const preview = useLatestRead()
  const [outcome, setOutcome] = useState<Result<ConfigPatchResult, string> | null>(null)
  const schema = read.data
  if (!read.received || !schema) return html`<${KeeperReadNotice} label="Keeper 설정" read=${read} />`

  const editable = schema.categories.flatMap(({ fields }) => fields).filter((f) => f.writable && !f.secret)
  const field = editable.find((f) => f.full_key === draft?.fullKey) ?? editable[0]
  if (!field) return html`<div className="kp-empty" role="status">비교할 수 있는 항목이 없습니다.</div>`
  const text = draft?.fullKey === field.full_key && draft.text !== null
    ? draft.text : serializeConfigValue(field.current_value)

  const edit = (next: Draft) => {
    preview.drop()
    setOutcome(null)
    onDraft(next)
  }
  const input = (e: SyntheticEvent<HTMLInputElement | HTMLTextAreaElement>) => {
    edit({ fullKey: field.full_key, text: e.currentTarget.value })
  }
  const compare = () => {
    const change = patchOpForField(field, text, false, ',')
    if (!change) {
      preview.drop()
      setOutcome(err(`${field.full_key} (${field.kind.type})에 유효한 값을 입력하세요.`))
      return
    }
    setOutcome(null)
    void preview.run(async (signal, wanted) => {
      const res = await postConfigPatchApi({
        target, expectedSha256: schema.file_sha256, dryRun: true, changes: [change],
      }, signal)
      if (wanted()) setOutcome(res.ok ? res : err(res.error.message))
    })
  }

  return html`
    <div className="kp-card">
      <div className="kp-card-head">
        <h3>빠른 설정 비교</h3>
        <span className="kp-pill">sha: ${schema.file_sha256.slice(0, 8)}</span>
      </div>
      ${outcome && !outcome.ok && html`<div className="ap-error" role="alert">${outcome.error}</div>`}
      <select
        className="kp-input"
        aria-label="설정 필드 선택"
        value=${field.full_key}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => edit({ fullKey: e.currentTarget.value, text: null })}
      >
        ${editable.map((f) => html`<option key=${f.full_key} value=${f.full_key}>${f.full_key}</option>`)}
      </select>
      ${field.kind.type === 'text'
        ? html`<textarea className="kp-textarea" rows="6" aria-label="새 값" value=${text} onInput=${input} />`
        : html`<input type="text" className="kp-input" aria-label="새 값" value=${text} onInput=${input} />`}
      <button type="button" className="btn-primary" onClick=${compare} aria-busy=${preview.loading}>
        Dry-Run Diff 계산
      </button>
      ${outcome?.ok && html`
        <section aria-label="설정 변경 미리보기">
          <span className="kp-pill" data-tone="info">reload: ${outcome.value.reload_scope}</span>
          <${UnifiedDiffView} diffText=${outcome.value.unified_diff || '(변경 없음)'} inline=${true} />
        </section>
      `}
    </div>
  `
}
