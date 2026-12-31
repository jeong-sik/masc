import '../../styles/features/keeper-group-settings.css'
import { html } from '../../lib/html'
import { useCallback, useEffect, useId, useRef, useState, type ReactNode, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { DiscardKeeperEdits } from './keeper-schema-refresh'
import { authSession, canAccessAdmin } from '../../core/auth'
import {
  fetchConfigSchemaApi,
  patchOpForField,
  postConfigPatchApi,
  serializeConfigValue,
  type ConfigFieldSpec,
  type ConfigPatchChange,
  type ConfigSchemaData,
} from '../../api/config-schema'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

/** The two server calls a group edit needs: the schema, which carries the group
 * file's current values and the revision a patch is compared against, and the
 * patch that writes them. Both are the ones a Keeper file is edited through. */
export interface GroupSettingsTransport {
  readonly loadSchema: (
    target: string,
    signal?: AbortSignal,
  ) => Promise<Result<ConfigSchemaData, ApiError>>
  readonly patch: (params: {
    readonly target: string
    readonly expectedSha256: string
    readonly dryRun: boolean
    readonly changes: readonly ConfigPatchChange[]
  }) => Promise<Result<unknown, ApiError>>
}

const defaultGroupSettingsTransport: GroupSettingsTransport = {
  loadSchema: fetchConfigSchemaApi,
  patch: postConfigPatchApi,
}

const INSTRUCTIONS_ROWS = 8
const TEXT_ROWS = 2

const FIELD_LABELS: Readonly<Record<string, string>> = {
  name: '이름',
  description: '설명',
  instructions: '지시문',
  goals: 'Goal id (쉼표로 구분)',
  identity: '필요한 연결 서비스 id (쉼표로 구분)',
}

export function groupSettingsTarget(groupId: string): string {
  return `group:${groupId}`
}

export function groupSettingsFields(schema: ConfigSchemaData): readonly ConfigFieldSpec[] {
  return schema.categories.flatMap((category) => category.fields)
}

export function groupSettingsDraft(schema: ConfigSchemaData): Readonly<Record<string, string>> {
  const draft: Record<string, string> = {}
  for (const field of groupSettingsFields(schema)) {
    draft[field.full_key] = serializeConfigValue(field.current_value)
  }
  return draft
}

/** The ops that turn the file's current values into the draft. A field whose
 * draft reads the same as its current value sends nothing, so saving an
 * untouched form writes no file. A field the server reports as not writable
 * sends nothing either. */
export function groupSettingsChanges(
  schema: ConfigSchemaData,
  draft: Readonly<Record<string, string>>,
): readonly ConfigPatchChange[] {
  const changes: ConfigPatchChange[] = []
  for (const field of groupSettingsFields(schema)) {
    const next = draft[field.full_key]
    if (!field.writable) continue
    if (next === undefined || next === serializeConfigValue(field.current_value)) continue
    const op = patchOpForField(field, next, false, ',')
    if (op !== null) changes.push(op)
  }
  return changes
}

type Load =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | {
    readonly kind: 'value'
    readonly schema: ConfigSchemaData
    readonly draft: Readonly<Record<string, string>>
  }

export interface KeeperGroupSettingsProps {
  readonly groupId: string
  /** Test seam. Reads and writes go through the config API by default. */
  readonly transport?: GroupSettingsTransport
  readonly onSaved?: () => void
  readonly onClose: () => void
}

/** A group's name, description, instructions, goals and required services, read from and written
 * to the group file through the config schema and PATCH path. The server is
 * the one judge of what a group file may hold: a text it refuses comes back
 * here as the reason, and the file stays as it was. */
export function KeeperGroupSettings(props: KeeperGroupSettingsProps) {
  const { groupId, transport = defaultGroupSettingsTransport, onSaved, onClose } = props
  const title = useId()
  const close = useRef<HTMLButtonElement>(null)
  const [confirm, setConfirm] = useState<'close' | 'reload' | null>(null)
  const canEdit = canAccessAdmin(authSession.value)
  const [load, setLoad] = useState<Load>({ kind: 'loading' })
  const [busy, setBusy] = useState(false)
  const [status, setStatus] = useState<{ readonly tone: 'ok' | 'err'; readonly text: string } | null>(null)
  const mountedRef = useRef(true)
  // Only the newest read may settle the form: a slower read for a group the
  // operator has left must not replace the one on screen.
  const readRevisionRef = useRef(0)
  const onSavedRef = useRef(onSaved)
  onSavedRef.current = onSaved

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const reload = useCallback((signal?: AbortSignal) => {
    setLoad({ kind: 'loading' })
    const revision = ++readRevisionRef.current
    void transport.loadSchema(groupSettingsTarget(groupId), signal).then((res) => {
      if (!mountedRef.current || revision !== readRevisionRef.current) return
      if (!res.ok) {
        setLoad({ kind: 'failed', message: res.error.message })
        return
      }
      setLoad({ kind: 'value', schema: res.value, draft: groupSettingsDraft(res.value) })
    })
  }, [groupId, transport])

  useEffect(() => {
    setStatus(null)
    const ctrl = new AbortController()
    reload(ctrl.signal)
    return () => ctrl.abort()
  }, [reload])

  const changes = load.kind === 'value' ? groupSettingsChanges(load.schema, load.draft) : []
  const leave = (action: 'close' | 'reload') => {
    setConfirm(null)
    if (action === 'close') onClose()
    else { setStatus(null); reload() }
  }
  const request = (action: 'close' | 'reload') => {
    if (busy) return
    if (changes.length > 0) setConfirm(action)
    else leave(action)
  }
  const dismiss = () => request('close')
  const dialog = (body: ReactNode) => createPortal(html`
    <${DialogOverlay} labelledBy=${title} initialFocusRef=${close} onClose=${dismiss} overlayClass="kp-modal-backdrop" panelClass="kp-modal">
      <div className="kp-card-head">
        <h2 id=${title}>${groupId} 그룹 설정</h2>
        <button type="button" ref=${close} className="btn-ghost" disabled=${busy} aria-label="닫기" onClick=${dismiss}>✕</button>
      </div>
      ${body}
      ${confirm !== null && html`<${DiscardKeeperEdits} action=${confirm} onCancel=${() => setConfirm(null)} onDiscard=${() => leave(confirm)} />`}
    <//>
  `, document.body)

  if (load.kind !== 'value') {
    return dialog(html`
      <div className="kgb-settings" data-testid="kgb-settings-placeholder">
        ${load.kind === 'loading'
          ? html`<span className="kp-roster-sub">그룹 설정을 불러오는 중…</span>`
          : html`
            <span className="kp-pill" data-tone="bad" role="status" data-testid="kgb-settings-error">
              그룹 설정을 읽지 못했습니다: ${load.message}
            </span>
            <button type="button" className="btn-ghost btn-compact" onClick=${() => request('reload')}>다시 불러오기</button>
          `}
      </div>
    `)
  }

  const { schema, draft } = load
  // The server reports a group file it cannot edit as not writable. Today that
  // is a file written without a `[group]` header, which its editor edits by.
  const readOnly = groupSettingsFields(schema).some((field) => !field.writable)

  const setField = (fullKey: string, value: string) => {
    setStatus(null)
    setLoad({ kind: 'value', schema, draft: { ...draft, [fullKey]: value } })
  }

  const handleSubmit = (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (busy || !canEdit || changes.length === 0) return
    setBusy(true)
    setStatus(null)
    void transport
      .patch({
        target: schema.target,
        expectedSha256: schema.file_sha256,
        dryRun: false,
        changes,
      })
      .then((res) => {
        if (!mountedRef.current) return
        setBusy(false)
        if (!res.ok) {
          setStatus({
            tone: 'err',
            text: res.error.kind === 'conflict_cas'
              ? '다른 곳에서 이 그룹 파일이 바뀌었습니다. 다시 읽은 뒤 덮어쓰세요.'
              : `저장 실패: ${res.error.message}`,
          })
          return
        }
        setStatus({ tone: 'ok', text: '저장됨' })
        reload()
        onSavedRef.current?.()
      })
  }

  return dialog(html`
    <form className="kgb-settings" data-testid="kgb-settings" onSubmit=${handleSubmit}>
      ${groupSettingsFields(schema).map((field) => html`
        <label key=${field.full_key} className="kgb-settings-field">
          <span className="kgb-settings-label">${FIELD_LABELS[field.key] ?? field.full_key}</span>
          ${field.kind.type === 'text'
            ? html`
              <textarea
                className="kp-textarea"
                rows=${field.key === 'instructions' ? INSTRUCTIONS_ROWS : TEXT_ROWS}
                aria-label=${field.full_key}
                value=${draft[field.full_key] ?? ''}
                disabled=${!canEdit || busy || !field.writable}
                data-testid=${`kgb-settings-${field.key}`}
                onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => setField(field.full_key, event.currentTarget.value)}
              ></textarea>
            `
            : html`
              <input
                type="text"
                className="kp-input"
                aria-label=${field.full_key}
                value=${draft[field.full_key] ?? ''}
                disabled=${!canEdit || busy || !field.writable}
                data-testid=${`kgb-settings-${field.key}`}
                onInput=${(event: SyntheticEvent<HTMLInputElement>) => setField(field.full_key, event.currentTarget.value)}
              />
            `}
        </label>
      `)}
      ${readOnly && html`
        <span className="kp-pill" data-tone="warn" role="status" data-testid="kgb-settings-readonly">
          이 그룹 파일은 <code>[group]</code> 머리글 없이 쓰여 있어 여기서 고칠 수 없습니다. 파일을 <code>[group]</code> 머리글 형태로 바꿔 주세요.
        </span>
      `}
      <div className="kgb-settings-actions">
        <button
          type="submit"
          className="btn-primary btn-compact"
          disabled=${!canEdit || busy || changes.length === 0}
          data-testid="kgb-settings-save"
        >
          ${busy ? '저장 중…' : '저장'}
        </button>
        <button
          type="button"
          className="btn-ghost btn-compact"
          disabled=${busy}
          data-testid="kgb-settings-reload"
          onClick=${() => request('reload')}
        >
          다시 불러오기
        </button>
        ${!canEdit && html`<span className="kp-pill">읽기 전용</span>`}
        ${status && html`
          <span
            className="kp-pill"
            data-tone=${status.tone === 'ok' ? 'ok' : 'bad'}
            role="status"
            data-testid="kgb-settings-status"
          >
            ${status.text}
          </span>
        `}
      </div>
    </form>
  `)
}
