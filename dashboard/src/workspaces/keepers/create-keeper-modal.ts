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
import type { ModelSettings } from '../models/model-types'
import { chainWords, say } from '../models/words'
import { loadModelSettings, modelSettings } from '../runtime/model-names'
import { keeperFieldCopy } from './keeper-config-copy'
import { KEEPER_ORDER_FIELD, keeperBootProblems, type KeeperFieldDraft } from './keeper-config-value'
import { OrderChoices, type OrderChoice } from './order-choices'
import { useKeeperCreateFocus } from './use-keeper-create-focus'
// The Patchbay opens this dialog too, and the Keepers page that loads these rules may not have been visited.
import './keepers.css'

export interface CreateKeeperModalProps {
  readonly onClose: () => void
  readonly onCreated: (name: string) => void
}

// Creating a Keeper asks its name and where its commands run.
// The server takes `keeper_name` and writes `keeper.name` from it. It refuses a
// create without the sandbox facts boot needs: a profile, and for a profile
// that starts a container, an image name. Nothing is picked for the operator:
// an image chosen by nobody once left Keepers without the toolchain their
// instructions used. Every other setting is changed later in the Config tab.
const SANDBOX_PROFILE_KEY = 'keeper.sandbox_profile'
const SANDBOX_IMAGE_KEY = 'keeper.sandbox_image'
const REMOTE_ENDPOINT_KEY = 'keeper.remote_endpoint'
const MICROVM_BACKEND_KEY = 'keeper.microvm_backend'
const SANDBOX_PROFILE_LABEL = '실행 환경'
const SANDBOX_IMAGE_LABEL = '샌드박스 이미지'
const REMOTE_ENDPOINT_LABEL = '원격 SSH 연결'
const MICROVM_BACKEND_LABEL = 'microVM 런타임'
const CHOOSE_ONE = '골라 주세요'
const MICROVM_BACKEND_UNSET = '미지정 (macOS만 기본값 제공)'
const NOT_OFFERED = '여기서는 고를 수 없습니다.'
const PROFILE_REQUIRED = '실행 환경을 골라 주세요.'
const LATER_IN_CONFIG = '나머지 설정은 만든 뒤 「Keeper 설정」에서 바꿀 수 있습니다.'
const DIALOG_TITLE = '새 Keeper 만들기'

// Which further fields each profile shows. Whether a shown field may stay
// empty is the Config tab's boot check (`keeperBootProblems`); a microVM
// runtime left unset is the host's to supply, and the server refuses where
// there is none.
interface ProfileFields {
  readonly image: boolean
  readonly endpoint: boolean
  readonly microvmBackend: boolean
}

function fieldsForProfile(profile: string): ProfileFields {
  switch (profile) {
    case 'docker': return { image: true, endpoint: false, microvmBackend: false }
    case 'microvm': return { image: true, endpoint: false, microvmBackend: true }
    case 'remote_ssh': return { image: false, endpoint: true, microvmBackend: false }
    default: return { image: false, endpoint: false, microvmBackend: false }
  }
}

function writableField(schema: ConfigSchemaData | null, key: string): ConfigFieldSpec | null {
  const found = schema?.categories
    .flatMap((c) => c.fields)
    .find((f) => f.full_key === key && f.writable && !f.secret)
  return found ?? null
}

// A sandbox field opens with nothing chosen. The shipped image names arrive as
// a list; a server that could not read its image catalog sends a plain line,
// and the operator types the name. `unsetLabel` makes leaving it empty a
// choice of its own.
function renderSandboxEditor(
  field: ConfigFieldSpec,
  id: string,
  value: string,
  disabled: boolean,
  update: (value: string) => void,
  unsetLabel?: string,
) {
  const kind = field.kind
  switch (kind.type) {
    case 'enum':
      return html`
        <select
          id=${id}
          className="kp-input"
          value=${value}
          disabled=${disabled}
          onChange=${(e: SyntheticEvent) => update((e.currentTarget as HTMLSelectElement).value)}
        >
          <option value="" disabled=${unsetLabel === undefined}>${unsetLabel ?? CHOOSE_ONE}</option>
          ${kind.values.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
        </select>
      `
    case 'string':
      return html`
        <input
          id=${id}
          type="text"
          className="kp-input"
          value=${value}
          disabled=${disabled}
          onInput=${(e: SyntheticEvent) => update((e.currentTarget as HTMLInputElement).value)}
        />
      `
    case 'boolean':
    case 'integer':
    case 'float':
    case 'text':
    case 'runtime_target':
    case 'string_list':
    case 'structured':
    case 'secret':
      return html`<div className="kp-roster-sub">${NOT_OFFERED}</div>`
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

/** Which order the new Keeper will go by, as far as the settings have been read. */
function orderSentence(settings: ModelSettings | null, chosen: OrderChoice): string {
  if (chosen.kind === 'order') {
    const { ko, en } = chainWords(chosen)
    return say(`${ko}를 따릅니다.`, `It follows ${en}.`)
  }
  if (!settings) return say('기본 모델 순서를 따릅니다.', 'It follows the default model order.')
  if (typeof settings.defaultOrder !== 'string') {
    return say('아직 기본 순서가 없습니다. 모델 화면에서 먼저 정하세요.', 'There is no default order yet. Set one on the Models screen first.')
  }
  const { ko, en } = chainWords({ kind: 'order', name: settings.defaultOrder })
  return say(`기본인 ${ko}를 따릅니다.`, `It follows the default order, ${en}.`)
}

/** Which models answer the new Keeper. It goes by the default order, and another one is there for whoever looks for it. */
function ModelOrderField({ canChoose, chosen, isDisabled, onChoose }: {
  /** Whether the server takes an order along with a new Keeper. */
  readonly canChoose: boolean
  readonly chosen: OrderChoice
  readonly isDisabled: boolean
  readonly onChoose: (choice: OrderChoice) => void
}) {
  const settings = modelSettings.value
  useEffect(() => { void loadModelSettings('mount') }, [])
  return html`
    <div className="kp-field-row">
      <span className="kp-roster-name">${say('모델', 'Model')}</span>
      <div className="kp-models">
        <p>${orderSentence(settings, chosen)}</p>
        ${canChoose && settings?.orders.some(({ name }) => name !== settings.defaultOrder) && html`
          <details className="ap-disclosure">
            <summary className="ap-disclosure-trigger">${say('모델 순서', 'Model order')}</summary>
            <div className="ap-disclosure-body">
              <${OrderChoices} settings=${settings} chosen=${chosen} isDisabled=${isDisabled} onChoose=${onChoose} />
            </div>
          </details>
        `}
      </div>
    </div>
  `
}

export function CreateKeeperModal(props: CreateKeeperModalProps) {
  const id = useId()
  const [schema, setSchema] = useState<ConfigSchemaData | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [keeperName, setKeeperName] = useState('')
  const [order, setOrder] = useState<OrderChoice>({ kind: 'default' })
  const [profileValue, setProfileValue] = useState('')
  const [imageValue, setImageValue] = useState('')
  const [endpointValue, setEndpointValue] = useState('')
  const [backendValue, setBackendValue] = useState('')
  const [busy, setBusy] = useState(false)
  const invalidName = Boolean(schema && error && !keeperName.trim())
  const busyRef = useRef(false)
  const mountedRef = useRef(true)
  const modalRef = useRef<HTMLDivElement>(null)
  const nameInputRef = useRef<HTMLInputElement>(null)
  const focus = useKeeperCreateFocus(schema && !invalidName ? error : null)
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

  const orderField = useMemo(() => writableField(schema, KEEPER_ORDER_FIELD), [schema])
  const profileField = useMemo(() => writableField(schema, SANDBOX_PROFILE_KEY), [schema])
  const imageField = useMemo(() => writableField(schema, SANDBOX_IMAGE_KEY), [schema])
  const endpointField = useMemo(() => writableField(schema, REMOTE_ENDPOINT_KEY), [schema])
  const backendField = useMemo(() => writableField(schema, MICROVM_BACKEND_KEY), [schema])
  const shown = fieldsForProfile(profileValue.trim())

  const chooseOrder = (choice: OrderChoice) => {
    setOrder(choice)
    setError(null)
  }
  const updateProfile = (value: string) => {
    setProfileValue(value)
    setError(null)
  }
  const updateImage = (value: string) => {
    setImageValue(value)
    setError(null)
  }
  const updateEndpoint = (value: string) => {
    setEndpointValue(value)
    setError(null)
  }
  const updateBackend = (value: string) => {
    setBackendValue(value)
    setError(null)
  }

  // A schema without the sandbox fields leaves the decision to the server,
  // which names what is missing.
  const buildChanges = (): Result<ConfigPatchChange[], string> => {
    const changes: ConfigPatchChange[] = []
    if (orderField && order.kind === 'order') {
      const change = patchOpForField(orderField, order.name)
      if (!change) return err(say('모델 순서를 다시 고르세요.', 'Choose the model order again.'))
      changes.push(change)
    }
    if (!profileField) return ok(changes)
    const profile = profileValue.trim()
    if (!profile) return err(PROFILE_REQUIRED)
    // The shown fields with what the operator entered; a field the profile
    // does not show is not sent.
    const entered: Array<readonly [ConfigFieldSpec | null, boolean, string]> = [
      [profileField, true, profile],
      [imageField, shown.image, imageValue.trim()],
      [endpointField, shown.endpoint, endpointValue.trim()],
      [backendField, shown.microvmBackend, backendValue.trim()],
    ]
    const sent = entered.flatMap(([field, isShown, text]) => (field && isShown ? [{ field, text }] : []))
    const drafts: Record<string, KeeperFieldDraft> = {}
    for (const { field, text } of sent) drafts[field.full_key] = { text, remove: false }
    const problem = keeperBootProblems(sent.map(({ field }) => field), drafts)[0]
    if (problem) return err(problem.message)
    for (const { field, text } of sent) {
      if (!text) continue
      const change = patchOpForField(field, text)
      if (!change) return err(`${keeperFieldCopy(field).label} 값을 다시 골라 주세요.`)
      changes.push(change)
    }
    return ok(changes)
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
    focus.pending()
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
            ? html`<div className="kp-empty" role="status">선택지를 불러오는 중입니다…</div>`
            : schema && html`
                <div>
                  <${ModelOrderField} canChoose=${orderField !== null} chosen=${order} isDisabled=${busy} onChoose=${chooseOrder} />
                  ${profileField && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-sandbox`}>${SANDBOX_PROFILE_LABEL}</label>
                      ${renderSandboxEditor(profileField, `${id}-sandbox`, profileValue, busy, updateProfile)}
                    </div>
                  `}
                  ${shown.image && imageField && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-image`}>${SANDBOX_IMAGE_LABEL}</label>
                      ${renderSandboxEditor(imageField, `${id}-image`, imageValue, busy, updateImage)}
                    </div>
                  `}
                  ${shown.microvmBackend && backendField && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-backend`}>${MICROVM_BACKEND_LABEL}</label>
                      ${renderSandboxEditor(backendField, `${id}-backend`, backendValue, busy, updateBackend, MICROVM_BACKEND_UNSET)}
                    </div>
                  `}
                  ${shown.endpoint && endpointField && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-endpoint`}>${REMOTE_ENDPOINT_LABEL}</label>
                      ${renderSandboxEditor(endpointField, `${id}-endpoint`, endpointValue, busy, updateEndpoint)}
                    </div>
                  `}
                  <div className="kp-roster-sub">${LATER_IN_CONFIG}</div>
                </div>
              `}
        </div>
        ${schema && error && html`
          <div id=${`${id}-error`} className="ap-error" ...${focus.alert}>${error}</div>
        `}
        <div className="kp-lifecycle-bar" ...${focus.actions}>
          <button type="submit" className="btn-primary" disabled=${busy || !schema}>
            ${busy ? '만드는 중…' : '만들기'}
          </button>
        </div>
      </form>
    </div>
  `
}
