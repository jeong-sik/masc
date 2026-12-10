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

// Creating a Keeper asks two things: its name and what it runs on. The server
// needs only the name: it takes `keeper_name` and writes `keeper.name` from it.
// The runtime is the one schema field shown here. Every other Keeper setting
// is changed later in the Keeper's Config tab.
const RUNTIME_FIELD_KEY = 'runtime.assignments.runtime'
const RUNTIME_LABEL = '런타임'
const RUNTIME_NOT_OFFERED = '여기서는 런타임을 고를 수 없어요. 만든 뒤 Config 탭에서 골라 주세요.'
const LATER_IN_CONFIG = '나머지 설정은 만든 뒤 Config 탭에서 바꿀 수 있어요.'
const DIALOG_TITLE = '새 Keeper 만들기'

function renderRuntimeEditor(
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
    // The server sends a plain line when it has no runtime to list.
    case 'string':
      return html`
        <input
          type="text"
          className="kp-input"
          aria-label=${field.label ?? field.full_key}
          disabled=${disabled}
          value=${value}
          onInput=${(e: SyntheticEvent) => update((e.currentTarget as HTMLInputElement).value)}
        />
      `
    case 'boolean':
    case 'integer':
    case 'float':
    case 'text':
    case 'enum':
    case 'string_list':
    case 'structured':
    case 'secret':
      return html`<div className="kp-roster-sub">${RUNTIME_NOT_OFFERED}</div>`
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
  const [runtimeValue, setRuntimeValue] = useState('')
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

  const runtimeField = useMemo((): ConfigFieldSpec | null => {
    const found = schema?.categories
      .flatMap((c) => c.fields)
      .find((f) => f.full_key === RUNTIME_FIELD_KEY && f.writable && !f.secret)
    return found ? { ...found, label: RUNTIME_LABEL } : null
  }, [schema])

  const updateRuntime = (value: string) => {
    setRuntimeValue(value)
    setPreview(null)
    setError(null)
  }

  const buildChanges = (): Result<ConfigPatchChange[], string> => {
    const raw = runtimeValue.trim()
    if (!runtimeField || !raw) return ok([])
    const change = patchOpForField(runtimeField, raw)
    return change ? ok([change]) : err(`${RUNTIME_LABEL} 값을 다시 골라 주세요.`)
  }

  const runPatch = async (dryRun: boolean) => {
    if (busyRef.current || !schema) return
    const trimmed = keeperName.trim()
    if (!trimmed) {
      setError('이름을 적어 주세요.')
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
      aria-label=${DIALOG_TITLE}
      onClick=${(e: ReactMouseEvent) => {
        if (e.target === e.currentTarget) props.onClose()
      }}
    >
      <div className="kp-modal">
        <div className="kp-card-head">
          <h3>${DIALOG_TITLE}</h3>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>

        ${!schema && error && html`<div className="ap-error" role="alert">${error}</div>`}

        <label className="kp-kv-box">
          <span className="kp-kv-k">이름</span>
          <input
            ref=${nameInputRef}
            type="text"
            className="kp-input"
            placeholder="예: code-reviewer"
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
          ? html`<div className="kp-empty">런타임 목록을 불러오는 중이에요…</div>`
          : schema && html`
              <div>
                <div className="kp-field-row">
                  <div className="kp-roster-name">${RUNTIME_LABEL}</div>
                  ${runtimeField
                    ? renderRuntimeEditor(runtimeField, runtimeValue, busy, updateRuntime)
                    : html`<div className="kp-roster-sub">${RUNTIME_NOT_OFFERED}</div>`}
                </div>
                <div className="kp-roster-sub">${LATER_IN_CONFIG}</div>
              </div>
            `}

        ${preview && html`
          <div>
            ${preview.validation_warnings.length > 0 && html`
              <div className="kp-pill-row">
                ${preview.validation_warnings.map((w, i) => html`
                  <span key=${i} className="kp-pill" data-tone="warn">⚠ ${w}</span>
                `)}
              </div>
            `}
            <pre className="kp-diff">${preview.unified_diff || '(변경 diff 없음)'}</pre>
          </div>
        `}

        ${schema && error && html`
          <div ref=${actionErrorRef} className="ap-error" role="alert">${error}</div>
        `}
        <div className="kp-lifecycle-bar">
          <button type="button" className="btn-ghost" disabled=${busy || !schema} onClick=${() => void runPatch(true)}>
            미리보기
          </button>
          <button type="button" className="btn-primary" disabled=${busy || !schema} onClick=${() => void runPatch(false)}>
            만들기
          </button>
        </div>
      </div>
    </div>
  `
}
