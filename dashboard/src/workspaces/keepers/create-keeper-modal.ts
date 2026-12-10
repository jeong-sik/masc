import { html } from '../../lib/html'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { useFocusScope } from '../../../design-system/headless-react/use-focus-scope'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  fetchConfigSchemaApi,
  patchOpForField,
  postConfigPatchApi,
  type ConfigFieldSpec,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { err, ok, type Result } from '../../lib/result'
import { RuntimeTargetSelect } from '../runtime/runtime-target-select'

export interface CreateKeeperModalProps {
  readonly onClose: () => void
  readonly onCreated: (name: string) => void
}

// The field kind alone picks the editor. A `text` value keeps its line breaks
// only in a `<textarea>`; an `<input>` drops them.
function renderCreateFieldEditor(
  field: ConfigFieldSpec,
  value: string,
  disabled: boolean,
  update: (value: string) => void,
) {
  const kind = field.kind
  switch (kind.type) {
    case 'runtime_target':
      return html`
        <${RuntimeTargetSelect}
          className="kp-input"
          label=${field.label ?? field.full_key}
          values=${kind.values}
          value=${value}
          emptyLabel=${`(기본값: ${String(field.default_value ?? '없음')})`}
          emptySelectable=${true}
          disabled=${disabled}
          onChange=${update}
        />
      `
    case 'enum':
      return html`
        <select
          className="kp-input"
          aria-label=${field.label ?? field.full_key}
          disabled=${disabled}
          value=${value}
          onChange=${(e: SyntheticEvent) => update((e.currentTarget as HTMLSelectElement).value)}
        >
          <option value="">(기본값: ${String(field.default_value ?? '없음')})</option>
          ${kind.values.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
        </select>
      `
    case 'text':
      return html`
        <textarea
          className="kp-textarea"
          rows="6"
          aria-label=${field.label ?? field.full_key}
          placeholder=${String(field.default_value ?? '')}
          disabled=${disabled}
          value=${value}
          onInput=${(e: SyntheticEvent) => update((e.currentTarget as HTMLTextAreaElement).value)}
        />
      `
    case 'boolean':
    case 'integer':
    case 'float':
    case 'string':
    case 'string_list':
    case 'structured':
    case 'secret':
      return html`
        <input
          type="text"
          className="kp-input"
          aria-label=${field.label ?? field.full_key}
          placeholder=${String(field.default_value ?? '')}
          disabled=${disabled}
          value=${value}
          onInput=${(e: SyntheticEvent) => update((e.currentTarget as HTMLInputElement).value)}
        />
      `
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

export function CreateKeeperModal(props: CreateKeeperModalProps) {
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [keeperName, setKeeperName] = useState('')
  const [draftValues, setDraftValues] = useState<Record<string, string>>({})
  const [preview, setPreview] = useState<ConfigPatchResult | null>(null)
  const [busy, setBusy] = useState(false)
  const busyRef = useRef(false)
  const mountedRef = useRef(true)
  const modalRef = useRef<HTMLDivElement>(null)
  const nameInputRef = useRef<HTMLInputElement>(null)
  const actionErrorRef = useRef<HTMLDivElement>(null)
  const onCloseRef = useRef(props.onClose)
  onCloseRef.current = props.onClose

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useFocusScope({
    containerRef: modalRef,
    active: true,
    initialFocus: () => nameInputRef.current,
  })

  useEffect(() => {
    queueMicrotask(() => nameInputRef.current?.focus())
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined') {
          const otherModalOpen = Array.from(
            document.querySelectorAll('[role="dialog"][aria-modal="true"]'),
          ).some((el) => el !== modalRef.current)
          if (otherModalOpen) return
        }
        event.preventDefault()
        event.stopPropagation()
        onCloseRef.current()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [])

  useEffect(() => {
    let active = true
    void fetchConfigSchemaApi('keeper_create').then((res) => {
      if (!active) return
      setLoading(false)
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setSchema(res.value)
    })
    return () => { active = false }
  }, [])

  useEffect(() => {
    if (error) actionErrorRef.current?.scrollIntoView?.({ block: 'nearest' })
  }, [error])

  const editableFields = useMemo(() => {
    if (!schema) return []
    return schema.categories
      .flatMap((c) => c.fields)
      .filter((f) => f.writable && !f.secret)
  }, [schema])

  const updateField = (key: string, value: string) => {
    setDraftValues((current) => ({ ...current, [key]: value }))
    setPreview(null)
    setError(null)
  }

  const buildChanges = (): Result<ConfigPatchChange[], string> => {
    const changes: ConfigPatchChange[] = []
    for (const field of editableFields) {
      const raw = draftValues[field.full_key]?.trim()
      if (!raw) continue
      const change = patchOpForField(field, raw, false, ',')
      if (!change) return err(`${field.full_key} (${field.kind.type})에 유효한 값을 입력하세요.`)
      changes.push(change)
    }
    return ok(changes)
  }

  const runPatch = async (dryRun: boolean) => {
    if (busyRef.current || !schema) return
    const trimmed = keeperName.trim()
    if (!trimmed) {
      setError('Keeper 이름(소문자/숫자/하이픈)을 입력하세요.')
      return
    }
    const changes = buildChanges()
    if (!changes.ok) {
      setError(changes.error)
      return
    }
    busyRef.current = true
    setBusy(true)
    setError(null)
    try {
      const res = await postConfigPatchApi({
        target: 'keeper_create',
        keeperName: trimmed,
        dryRun,
        changes: changes.value,
      })
      if (!mountedRef.current) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setPreview(res.value)
      if (!dryRun && res.value.applied) {
        props.onCreated(trimmed)
      }
    } catch (err) {
      if (mountedRef.current) {
        setError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      busyRef.current = false
      if (mountedRef.current) setBusy(false)
    }
  }

  return html`
    <div
      ref=${modalRef}
      className="kp-modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="새 Keeper 생성"
      onClick=${(e: ReactMouseEvent) => {
        if (e.target === e.currentTarget) props.onClose()
      }}
    >
      <div className="kp-modal">
        <div className="kp-card-head">
          <h3>+ Create Keeper (target=keeper_create)</h3>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>

        ${!schema && error && html`<div className="ap-error" role="alert">${error}</div>`}

        <label className="kp-kv-box">
          <span className="kp-kv-k">Keeper Name (필수)</span>
          <input
            ref=${nameInputRef}
            type="text"
            className="kp-input"
            placeholder="e.g. code-reviewer-alpha"
            value=${keeperName}
            disabled=${busy}
            onInput=${(e: SyntheticEvent) => {
              setKeeperName((e.currentTarget as HTMLInputElement).value)
              setPreview(null)
              if (schema) setError(null)
            }}
          />
        </label>

        ${loading
          ? html`<div className="kp-empty">keeper_create 스키마 불러오는 중…</div>`
          : html`
              <div>
                ${editableFields.map((field) => html`
                  <div key=${field.full_key} className="kp-field-row">
                    <div>
                      <div className="kp-roster-name">${field.label ?? field.full_key}</div>
                      ${field.description
                        ? html`<${MarkdownContent} class="kp-roster-sub" text=${field.description} />`
                        : html`<div className="kp-roster-sub">${field.kind.type}</div>`}
                    </div>
                    ${renderCreateFieldEditor(
                      field,
                      draftValues[field.full_key] ?? '',
                      busy,
                      (value) => updateField(field.full_key, value),
                    )}
                  </div>
                `)}
              </div>
            `}

        ${preview && html`
          <div>
            <div className="kp-pill-row">
              <span className="kp-pill" data-tone="info">reload: ${preview.reload_scope}</span>
              ${preview.validation_warnings.map((w, i) => html`
                <span key=${i} className="kp-pill" data-tone="warn">⚠ ${w}</span>
              `)}
            </div>
            <pre className="kp-diff">${preview.unified_diff || '(변경 diff 없음)'}</pre>
          </div>
        `}

        ${schema && error && html`
          <div ref=${actionErrorRef} className="ap-error" role="alert">${error}</div>
        `}
        <div className="kp-lifecycle-bar">
          <button type="button" className="btn-ghost" disabled=${busy || !schema} onClick=${() => void runPatch(true)}>
            Dry-Run Diff 미리보기
          </button>
          <button type="button" className="btn-primary" disabled=${busy || !schema} onClick=${() => void runPatch(false)}>
            Keeper 생성 적용
          </button>
        </div>
      </div>
    </div>
  `
}
