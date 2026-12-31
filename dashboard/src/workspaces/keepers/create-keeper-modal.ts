import { useBackdropPress } from '../../lib/backdrop-press'
import { configFieldChoiceWord } from '../../lib/config-choice-words'
import { html } from '../../lib/html'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import {
  useEffect,
  useId,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { useFocusScope } from '../../lib/use-focus-scope'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import {
  KEEPER_NETWORK_FIELD,
  fetchConfigSchemaApi,
  isConfigDraftRejection,
  patchOpForField,
  postConfigPatchApi,
  type ConfigFieldSpec,
  type ConfigPatchChange,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { err, ok, type Result } from '../../lib/result'
import { say } from '../models/words'
import { loadModelSettings, modelSettings } from '../runtime/model-names'
import { INSTRUCTIONS_FIELD, keeperFieldCopy } from './keeper-config-copy'
import {
  KEEPER_ORDER_FIELD, POLICY_NETWORK,
  keeperBootProblems, networkChoiceFits, type KeeperFieldDraft,
} from './keeper-config-value'
import { OrderChoices, type OrderChoice } from './order-choices'
import { useKeeperCreateFocus } from './use-keeper-create-focus'
// The Patchbay opens this dialog too, and the Keepers page that loads these rules may not have been visited.
import './keepers.css'

export interface CreateKeeperModalProps {
  readonly onClose: () => void
  readonly onCreated: (name: string) => void
}

// Boot needs the Keeper's own instructions and an explicit execution profile.
// Never supply a role or an image the operator didn't choose.
const SANDBOX_PROFILE_KEY = 'keeper.sandbox_profile'
const SANDBOX_IMAGE_KEY = 'keeper.sandbox_image'
const REMOTE_ENDPOINT_KEY = 'keeper.remote_endpoint'
const MICROVM_BACKEND_KEY = 'keeper.microvm_backend'
const ACTIVATION_MODE_KEY = 'keeper.activation_mode'
const SANDBOX_PROFILE_LABEL = '실행 환경'
const SANDBOX_IMAGE_LABEL = '샌드박스 이미지'
const REMOTE_ENDPOINT_LABEL = '원격 SSH 연결'
const MICROVM_BACKEND_LABEL = 'microVM 런타임'
const CHOOSE_ONE = '골라 주세요'
const MICROVM_BACKEND_UNSET = '미지정 (macOS만 기본값 제공)'
const NOT_OFFERED = '여기서는 고를 수 없습니다.'
const PROFILE_REQUIRED = '실행 환경을 골라 주세요.'
const LATER_IN_CONFIG = '나머지는 만든 뒤 그 Keeper의 「설정」에서 바꿀 수 있습니다.'
const DIALOG_TITLE = '새 Keeper 만들기'
const INSTRUCTION_ROWS = 3

// Which further fields each profile shows. Whether a shown field may stay
// empty is the Config tab's boot check (`keeperBootProblems`); a microVM
// runtime left unset is the host's to supply, and the server refuses where
// there is none.
interface ProfileFields {
  readonly image: boolean
  readonly endpoint: boolean
  readonly microvmBackend: boolean
  /** Remote SSH has the network of its machine and nothing to choose. */
  readonly network: boolean
}

function fieldsForProfile(profile: string): ProfileFields {
  switch (profile) {
    case 'docker': return { image: true, endpoint: false, microvmBackend: false, network: true }
    case 'microvm': return { image: true, endpoint: false, microvmBackend: true, network: true }
    case 'remote_ssh': return { image: false, endpoint: true, microvmBackend: false, network: false }
    default: return { image: false, endpoint: false, microvmBackend: false, network: false }
  }
}

/** When a new Keeper calls its model. No length of time: the operator sets that one. */
function whenItCallsItsModel(mode: string): string | null {
  switch (mode) {
    case 'autonomous': return say('할 일이 없어도 가끔 스스로 깨어 모델을 부릅니다.', 'It also wakes by itself now and then and calls its model with nothing to do.')
    case 'on_demand': return say('메시지, 멘션, 예약처럼 할 일이 올 때만 모델을 부릅니다.', 'It calls its model only when something comes, such as a message, a mention or a schedule.')
    case 'manual': return say('직접 켤 때까지 아무 일도 하지 않습니다.', 'It does nothing until you start it.')
    default: return null
  }
}

interface CreateFields {
  readonly instructions: ConfigFieldSpec
  readonly profile: ConfigFieldSpec
  readonly order: ConfigFieldSpec | null
  /** The server's reason when it takes no order along with a new Keeper. */
  readonly orderProblem: string | undefined
  readonly image: ConfigFieldSpec | null
  readonly endpoint: ConfigFieldSpec | null
  readonly backend: ConfigFieldSpec | null
  readonly network: ConfigFieldSpec | null
  readonly activation: ConfigFieldSpec | null
}

interface CreationError {
  readonly field: 'name' | 'instructions' | 'form'
  readonly message: string
}

function createFields(schema: ConfigSchemaData): Result<CreateFields, string> {
  const fields = schema.categories.flatMap((c) => c.fields)
  const writable = (key: string) => fields.find((f) => f.full_key === key && f.writable && !f.secret) ?? null
  const instructions = writable(INSTRUCTIONS_FIELD)
  const profile = writable(SANDBOX_PROFILE_KEY)
  const network = writable(KEEPER_NETWORK_FIELD)
  if (instructions?.kind.type !== 'text' || !profile) {
    return err(say('서버에서 개별 지시문이나 실행 환경을 설정할 수 없습니다.', 'The server does not offer both instructions and an execution environment.'))
  }
  return ok({
    instructions, profile,
    order: writable(KEEPER_ORDER_FIELD), orderProblem: fields.find((f) => f.full_key === KEEPER_ORDER_FIELD)?.problem,
    image: writable(SANDBOX_IMAGE_KEY),
    endpoint: writable(REMOTE_ENDPOINT_KEY), backend: writable(MICROVM_BACKEND_KEY),
    network: network?.kind.type === 'enum' ? network : null,
    activation: writable(ACTIVATION_MODE_KEY),
  })
}

// The server offers shipped images
// and registered SSH connections when available. Otherwise the operator can
// type a name. `unsetLabel` makes leaving it empty a choice of its own.
function renderSandboxEditor(
  field: ConfigFieldSpec,
  id: string,
  value: string,
  disabled: boolean,
  update: (value: string) => void,
  unsetLabel?: string,
  fits: (choice: string) => boolean = () => true,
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
          ${kind.values.filter(v => v === value || fits(v)).map(v => html`
            <option key=${v} value=${v} disabled=${!fits(v)}>${configFieldChoiceWord(field, v)}</option>
          `)}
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

/** Which models answer the new Keeper. It goes by the default order, and another one is there for whoever looks for it. */
function ModelOrderField({ canChoose, problem, chosen, isDisabled, onChoose }: {
  /** Whether the server takes an order along with a new Keeper. */
  readonly canChoose: boolean
  /** The server's reason when it takes none. */
  readonly problem: string | undefined
  readonly chosen: OrderChoice
  readonly isDisabled: boolean
  readonly onChoose: (choice: OrderChoice) => void
}) {
  const settings = modelSettings.value
  useEffect(() => { void loadModelSettings('mount') }, [])
  return html`
    <div className="kp-field-row kp-order-wide">
      <span className="kp-roster-name">${say('모델 순서', 'Model order')}</span>
      <div className="kp-models">
        ${settings
          ? html`<${OrderChoices} settings=${settings} chosen=${chosen} isDisabled=${isDisabled} onChoose=${canChoose ? onChoose : null} />`
          : html`<p>${say('기본 모델 순서를 따릅니다.', 'It follows the default model order.')}</p>`}
        ${problem && html`<p className="kp-roster-sub">${say('지금은 다른 순서를 고를 수 없습니다.', 'Another order cannot be chosen now.')} ${problem}</p>`}
      </div>
    </div>
  `
}

export function CreateKeeperModal(props: CreateKeeperModalProps) {
  const id = useId()
  const [fields, setFields] = useState<CreateFields | null>(null)
  const { run: readSchema, loading } = useLatestRead()
  const write = useOneWrite<'create'>()
  const [error, setError] = useState<CreationError | null>(null)
  const [keeperName, setKeeperName] = useState('')
  const [instructions, setInstructions] = useState('')
  const [order, setOrder] = useState<OrderChoice>({ kind: 'default' })
  const [profileValue, setProfileValue] = useState('')
  const [imageValue, setImageValue] = useState('')
  const [endpointValue, setEndpointValue] = useState('')
  const [backendValue, setBackendValue] = useState('')
  const [networkValue, setNetworkValue] = useState('')
  // Null until the operator chooses; the server's default is shown and sent then.
  const [chosenActivation, setChosenActivation] = useState<string | null>(null)
  const busy = write.running !== null
  const invalidName = error?.field === 'name'
  const invalidInstructions = error?.field === 'instructions'
  const modalRef = useRef<HTMLDivElement>(null)
  const nameInputRef = useRef<HTMLInputElement>(null)
  const instructionsRef = useRef<HTMLTextAreaElement>(null)
  const focus = useKeeperCreateFocus(error?.message ?? null)
  const onCloseRef = useRef(props.onClose)
  onCloseRef.current = props.onClose

  const backdrop = useBackdropPress(props.onClose)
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
        if (hasOpenModalDialog(undefined, { excluding: modalRef.current })) return
        event.preventDefault()
        event.stopPropagation()
        onCloseRef.current()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [])

  useEffect(() => {
    void readSchema(async (signal, wanted) => {
      const res = await fetchConfigSchemaApi('keeper_create', signal)
      if (!wanted()) return
      const parsed = res.ok ? createFields(res.value) : err(res.error.message)
      if (parsed.ok) {
        const offered = parsed.value
        const pool = offered.endpoint?.default_value
        if (offered.profile.default_value === 'remote_ssh' && typeof pool === 'string' && pool !== '') {
          setProfileValue('remote_ssh')
          setEndpointValue(pool)
        }
        setFields(offered)
      } else setError({ field: 'form', message: parsed.error })
    })
  }, [readSchema])
  const shown = fieldsForProfile(profileValue.trim())
  const network = fields?.network
  const activationDefault = fields?.activation?.default_value
  const activationValue = chosenActivation ?? (typeof activationDefault === 'string' ? activationDefault : '')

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
  const updateNetwork = (value: string) => {
    setNetworkValue(value)
    setError(null)
  }
  const updateActivation = (value: string) => {
    setChosenActivation(value)
    setError(null)
  }

  const buildChanges = (available: CreateFields): Result<ConfigPatchChange[], string> => {
    const changes: ConfigPatchChange[] = []
    if (available.order && order.kind === 'order') {
      const change = patchOpForField(available.order, order.name)
      if (!change) return err(say('모델 순서를 다시 고르세요.', 'Choose the model order again.'))
      changes.push(change)
    }
    const profile = profileValue.trim()
    if (!profile) return err(PROFILE_REQUIRED)
    // The shown fields with what the operator entered; a field the profile
    // does not show is not sent.
    const entered: Array<readonly [ConfigFieldSpec | null, boolean, string]> = [
      [available.instructions, true, instructions],
      [available.profile, true, profile],
      [available.image, shown.image, imageValue.trim()],
      [available.endpoint, shown.endpoint, endpointValue.trim()],
      [available.backend, shown.microvmBackend, backendValue.trim()],
      [available.network, shown.network && networkValue !== '', networkValue],
      [available.activation, true, activationValue],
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

  const create = () => {
    if (write.inFlight() || !fields) return
    const trimmed = keeperName.trim()
    if (!trimmed) {
      nameInputRef.current?.focus()
      setError({ field: 'name', message: '이름을 적어 주세요.' })
      return
    }
    if (!instructions.trim()) {
      instructionsRef.current?.focus()
      setError({ field: 'instructions', message: say('이 Keeper가 맡을 일을 적어 주세요.', 'Describe what this Keeper should do.') })
      return
    }
    const changes = buildChanges(fields)
    if (!changes.ok) {
      setError({ field: 'form', message: changes.error })
      return
    }
    focus.pending()
    setError(null)
    void write.run('create', async (wanted) => {
      try {
        const res = await postConfigPatchApi({
          target: 'keeper_create',
          keeperName: trimmed,
          dryRun: false,
          changes: changes.value,
        })
        if (!wanted()) return
        // The receipt decoder accepts only applied writes.
        if (res.ok) {
          props.onCreated(trimmed)
        } else if (isConfigDraftRejection(res.error) && res.error.field === INSTRUCTIONS_FIELD) {
          setError({
            field: 'instructions',
            message: say('개별 지시문에 남은 예시 문구를 지우고 맡길 일을 적어 주세요.', 'Replace the placeholder in the instructions with this Keeper’s role.'),
          })
        } else {
          setError({ field: 'form', message: res.error.message })
        }
      } catch (err) {
        if (wanted()) setError({ field: 'form', message: err instanceof Error ? err.message : String(err) })
      }
    })
  }

  return html`
    <div
      ref=${modalRef}
      className="kp-modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label=${DIALOG_TITLE}
      ...${backdrop}
    >
      <form
        className="kp-modal kp-create-form"
        noValidate
        onSubmit=${(event: SyntheticEvent) => {
          event.preventDefault()
          create()
        }}
      >
        <div className="kp-card-head">
          <h3>${DIALOG_TITLE}</h3>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>

        <div className="kp-create-fields kp-operator-fields">
          ${!fields && error && html`<div className="ap-error" role="alert">${error.message}</div>`}

          <div className="kp-kv-box">
            <label htmlFor=${`${id}-name`} className="kp-kv-k">이름</label>
            <input
              id=${`${id}-name`}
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
                if (fields) setError(null)
              }}
            />
            ${fields && html`
              <label className="kp-kv-k" htmlFor=${`${id}-instructions`}>${keeperFieldCopy(fields.instructions).label}</label>
              <textarea
                id=${`${id}-instructions`}
                ref=${instructionsRef}
                className="kp-textarea"
                rows=${INSTRUCTION_ROWS}
                placeholder=${say('예: 코드 변경을 검토하고 발견한 문제와 근거를 정리하세요.', 'Review code changes and explain each issue you find.')}
                required
                aria-invalid=${invalidInstructions || undefined}
                aria-describedby=${invalidInstructions ? `${id}-error` : undefined}
                value=${instructions}
                disabled=${busy}
                onInput=${(e: SyntheticEvent) => {
                  setInstructions((e.currentTarget as HTMLTextAreaElement).value)
                  setError(null)
                }}
              />
            `}
          </div>

          ${loading
            ? html`<div className="kp-empty" role="status">선택지를 불러오는 중입니다…</div>`
            : fields && html`
                <div>
                  <${ModelOrderField}
                    canChoose=${fields.order !== null} problem=${fields.orderProblem}
                    chosen=${order} isDisabled=${busy} onChoose=${chooseOrder}
                  />
                  <div className="kp-field-row">
                    <label className="kp-roster-name" htmlFor=${`${id}-sandbox`}>${SANDBOX_PROFILE_LABEL}</label>
                    ${renderSandboxEditor(fields.profile, `${id}-sandbox`, profileValue, busy, updateProfile)}
                  </div>
                  ${shown.endpoint && endpointValue && (fields.endpoint?.workspace_pools?.includes(endpointValue)
                    || endpointValue === fields.endpoint?.default_value) && html`
                    <div className="kp-pool-notice" role="status">
                      <strong>${endpointValue === fields.endpoint?.default_value
                        ? say('새 Keeper 기본 · Firecracker 작업 공간', 'Default for new Keepers · Firecracker workspace')
                        : say('Firecracker 작업 공간', 'Firecracker workspace')}</strong>
                      <span>${say(
                        '필요할 때 VM이 켜지고 유휴 상태가 되면 꺼집니다. 파일은 유지됩니다. 인터넷은 샌드박스 화면의 ‘VM 인터넷’ 설정을 따릅니다.',
                        'The VM starts on demand and stops when idle. Its files persist. Its internet follows the VM internet switch on the Sandboxes page.',
                      )}</span>
                    </div>
                  `}
                  ${shown.image && fields.image && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-image`}>${SANDBOX_IMAGE_LABEL}</label>
                      ${renderSandboxEditor(fields.image, `${id}-image`, imageValue, busy, updateImage)}
                    </div>
                  `}
                  ${shown.microvmBackend && fields.backend && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-backend`}>${MICROVM_BACKEND_LABEL}</label>
                      ${renderSandboxEditor(fields.backend, `${id}-backend`, backendValue, busy, updateBackend, MICROVM_BACKEND_UNSET)}
                    </div>
                  `}
                  ${shown.network && network && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-network`}>${keeperFieldCopy(network).label}</label>
                      ${renderSandboxEditor(network, `${id}-network`, networkValue, busy, updateNetwork,
                        say('기본값 (막음)', 'Default (blocked)'),
                        choice => networkChoiceFits(network, profileValue.trim(), fields.backend, backendValue.trim(), choice))}
                    </div>
                    ${networkValue === POLICY_NETWORK && html`
                      <div className="kp-roster-sub">${say(
                        '생성 후 설정에서 접속을 허용할 주소를 지정하세요. 목록이 비면 외부 연결을 차단합니다.',
                        'Set allowed hosts in Keeper settings after creation. An empty list blocks outbound connections.',
                      )}</div>
                    `}
                  `}
                  ${shown.endpoint && fields.endpoint && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-endpoint`}>${REMOTE_ENDPOINT_LABEL}</label>
                      ${renderSandboxEditor(fields.endpoint, `${id}-endpoint`, endpointValue, busy, updateEndpoint)}
                    </div>
                  `}
                  ${fields.activation && html`
                    <div className="kp-field-row">
                      <label className="kp-roster-name" htmlFor=${`${id}-activation`}>${keeperFieldCopy(fields.activation).label}</label>
                      ${renderSandboxEditor(fields.activation, `${id}-activation`, activationValue, busy, updateActivation)}
                    </div>
                    <div className="kp-roster-sub">${whenItCallsItsModel(activationValue)}</div>
                  `}
                  <div className="kp-roster-sub">${LATER_IN_CONFIG}</div>
                </div>
              `}
        </div>
        ${fields && error && html`
          <div id=${`${id}-error`} className="ap-error" ...${focus.alert}>${error.message}</div>
        `}
        <div className="kp-lifecycle-bar" ...${focus.actions}>
          <button type="submit" className="btn-primary" disabled=${busy || !fields}>
            ${busy ? '만드는 중…' : '만들기'}
          </button>
        </div>
      </form>
    </div>
  `
}
