import { html } from '../../lib/html'
import {
  useEffect,
  useId,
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
  type ConfigSchemaData,
} from '../../api/config-schema'
import { err, ok, type Result } from '../../lib/result'
import { NO_RUNTIME_ASSIGNMENT_LABEL, RuntimeTargetSelect } from '../runtime/runtime-target-select'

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
  id: string,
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
          label=${RUNTIME_LABEL}
          control=${{ id, 'aria-describedby': `${id}-detail` }}
          values=${kind.values}
          value=${value}
          emptyLabel=${NO_RUNTIME_ASSIGNMENT_LABEL}
          emptySelectable=${true}
          disabled=${disabled}
          onChange=${update}
        />
      `
    // The server sends a plain line when it has no runtime to list
    // (runtime.toml is missing or names none). A typed id there is refused on
    // create, so the dialog says to pick it later instead of asking.
    case 'string':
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
  const id = useId()
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [keeperName, setKeeperName] = useState('')
  const [runtimeValue, setRuntimeValue] = useState('')
  const [busy, setBusy] = useState(false)
  const invalidName = Boolean(schema && error && !keeperName.trim())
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
    if (error && !invalidName) actionErrorRef.current?.scrollIntoView?.({ block: 'nearest' })
  }, [error, invalidName])

  const runtimeField = useMemo((): ConfigFieldSpec | null => {
    const found = schema?.categories
      .flatMap((c) => c.fields)
      .find((f) => f.full_key === RUNTIME_FIELD_KEY && f.writable && !f.secret)
    return found ?? null
  }, [schema])

  const updateRuntime = (value: string) => {
    setRuntimeValue(value)
    setError(null)
  }

  const buildChanges = (): Result<ConfigPatchChange[], string> => {
    const raw = runtimeValue.trim()
    if (!runtimeField || !raw) return ok([])
    const change = patchOpForField(runtimeField, raw)
    return change ? ok([change]) : err(`${RUNTIME_LABEL} 값을 다시 골라 주세요.`)
  }

  const create = async () => {
    if (busyRef.current || !schema) return
    const trimmed = keeperName.trim()
    if (!trimmed) {
      nameInputRef.current?.focus()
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
        dryRun: false,
        changes: changes.value,
      })
      if (!mountedRef.current) return
      // A refused create comes back as an error, and its reason shows above
      // the button. An answer that is not an error is a written file: the
      // receipt decoder refuses one whose `applied` is not true.
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      props.onCreated(trimmed)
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
      <form
        className="kp-modal kp-create-form"
        noValidate
        onSubmit=${(event: SyntheticEvent) => {
          event.preventDefault()
          void create()
        }}
      >
        <div className="kp-card-head">
          <h3>${DIALOG_TITLE}</h3>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>

        <div className="kp-create-fields kp-operator-fields">
          ${!schema && error && html`<div className="ap-error" role="alert">${error}</div>`}

          <label className="kp-kv-box">
            <span className="kp-kv-k">이름</span>
            <input
              ref=${nameInputRef}
              type="text"
              className="kp-input"
              placeholder="예: code-reviewer"
              required
              aria-invalid=${invalidName || undefined}
              aria-describedby=${invalidName ? `${id}-error` : undefined}
              value=${keeperName}
              disabled=${busy}
              onInput=${(e: SyntheticEvent) => {
                setKeeperName((e.currentTarget as HTMLInputElement).value)
                if (schema) setError(null)
              }}
            />
          </label>

          ${loading
            ? html`<div className="kp-empty" role="status">런타임 목록을 불러오는 중이에요…</div>`
            : schema && html`
                <div>
                  <div className="kp-field-row">
                    ${runtimeField?.kind.type === 'runtime_target'
                      ? html`<label className="kp-roster-name" htmlFor=${id}>${RUNTIME_LABEL}</label>`
                      : html`<span className="kp-roster-name">${RUNTIME_LABEL}</span>`}
                    ${runtimeField
                      ? renderRuntimeEditor(runtimeField, id, runtimeValue, busy, updateRuntime)
                      : html`<div className="kp-roster-sub">${RUNTIME_NOT_OFFERED}</div>`}
                  </div>
                  <div id=${`${id}-detail`} className="kp-roster-sub">${LATER_IN_CONFIG}</div>
                </div>
              `}
        </div>
        ${schema && error && html`
          <div id=${`${id}-error`} ref=${actionErrorRef} className="ap-error" role="alert">${error}</div>
        `}
        <div className="kp-lifecycle-bar">
          <button type="submit" className="btn-primary" disabled=${busy || !schema}>
            ${busy ? '만드는 중…' : '만들기'}
          </button>
        </div>
      </form>
    </div>
  `
}
