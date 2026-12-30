/** The signing key of a trigger that is saved: shown once, replaced, or registered again. */

import { useId, useState, type SyntheticEvent } from 'react'
import { Copy, Eye, EyeOff, KeyRound, Trash2 } from 'lucide-react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import type { OneWrite } from '../../lib/use-request'
import { copyWithToast } from '../../shell/copy-with-toast'
import { needsWebhookKey, parseWebhookKey, WEBHOOK_PROTOCOL_INFO, type WebhookKey } from '../runtime/addon-webhooks'
import {
  KEY_ACCESS_DENIED,
  KEY_EXISTS,
  KEY_MISSING,
  KEY_RECEIPT_UNKNOWN,
  KEY_UNCONFIRMED,
  checkKeyTarget,
  credentialFailure,
  credentialInputNotice,
  provisionWebhookKey,
  type KeyRegistration,
} from './patchbay-wizard-credential'
import {
  BINDING_CHANGED,
  replacedBinding,
  wiringStillSelected,
  type HeldKeys,
  type WizardCompletion,
  type WizardSurroundings,
} from './patchbay-wizard-connect'
import { useForgetOnPageHide } from './patchbay-wizard-parts'
import type { BindingWrite } from './patchbay-wizard-remote'

interface KeyActions {
  readonly completion: WizardCompletion
  /** The key as made here, while it can still be shown. */
  readonly secret: HeldKeys['secret']
  readonly writes: OneWrite<BindingWrite>
  /** The binding is no longer the one this key is for. */
  readonly onReplaced: (notice: string) => void
}

type KeyAction = { readonly kind: 'inspect' } | { readonly kind: 'create' | 'replace'; readonly key: WebhookKey }

/** The declaration is saved. Only a matching write receipt confirms this key. */
export function UnregisteredKey(props: KeyActions & {
  readonly around: () => WizardSurroundings
  readonly onRegistered: (wanted: () => boolean) => Promise<void>
  readonly onStopped: (registration: KeyRegistration) => void
}) {
  const { completion, secret, writes } = props
  const { identity, registration, wireOutcome } = completion
  if (registration.kind === 'registered' || registration.kind === 'replacement_unconfirmed') return null
  const occupied = () => props.onStopped({ kind: 'occupied', notice: KEY_EXISTS })
  const missing = () => props.onStopped({ kind: 'missing', notice: KEY_MISSING })
  const run = (action: KeyAction) => {
    if (!isEpochCurrent(completion.createdEpoch)) return
    void writes.run(action.kind === 'inspect' ? 'check_key' : 'retry_key', async (wanted) => {
      const status = await checkKeyTarget(completion)
      if (!wanted() || status === 'stale') return
      if (status === 'denied') return props.onReplaced(KEY_ACCESS_DENIED)
      if (status === 'unknown') return props.onStopped({ kind: 'retry', notice: KEY_UNCONFIRMED })
      const rack = props.around()
      if (status === 'changed' || replacedBinding(rack.inventory, completion, completion.previousKey, completion.refreshId)) {
        return props.onReplaced(BINDING_CHANGED)
      }
      // A read can establish presence, never which value the server stored.
      if (action.kind === 'inspect') return status === 'occupied' ? occupied() : missing()
      if (action.kind === 'create' && status === 'occupied') return occupied()
      if (action.kind === 'replace' && status === 'missing') return missing()
      if (action.kind === 'replace' && wireOutcome.state === 'awaiting_key'
        && (!rack.wireCable || !wiringStillSelected(wireOutcome, rack))) {
        return props.onStopped({ kind: 'occupied', notice: '패치나 대상이 바뀌어 키를 교체하지 않았습니다. 원래 대상을 확인하세요.' })
      }
      const result = await provisionWebhookKey(identity, completion, action.key, action.kind)
      if (!wanted()) return
      if (result.ok) {
        await props.onRegistered(wanted)
        return
      }
      switch (credentialFailure(result.error)) {
        case 'ignore': return
        case 'denied': return props.onReplaced(KEY_ACCESS_DENIED)
        case 'occupied': return occupied()
        case 'unconfirmed': return props.onStopped({ kind: 'retry', notice: KEY_RECEIPT_UNKNOWN })
        case 'reselect': return props.onReplaced(BINDING_CHANGED)
        case 'edit': return props.onReplaced(`${credentialInputNotice(result.error)} 저장한 모듈에서 키를 다시 등록하세요.`)
        case 'retry': return props.onStopped({ kind: 'retry', notice: result.error.message })
      }
    })
  }
  const replace = registration.kind === 'occupied'
  return html`
    <div className="pb-wiz-status-banner" data-tone="warn">
      <span role="alert">${secret === '' ? '입력한 키를 지웠습니다. 모듈에서 키 상태를 확인하세요.'
        : registration.notice}</span>
      <div className="pb-wiz-key-btns">
        ${secret !== '' && html`
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${writes.running !== null}
            onClick=${() => run({ kind: 'inspect' })}>
            ${writes.running === 'check_key' ? '확인 중…' : '키 상태만 확인'}
          </button>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--primary" disabled=${writes.running !== null}
            onClick=${() => run({ kind: replace ? 'replace' : 'create', key: secret })}>
            ${writes.running === 'retry_key' ? '처리 중…' : replace ? '이 키로 교체하고 이어가기'
              : wireOutcome.state === 'awaiting_key' ? '서명 키 다시 저장 후 연결' : '서명 키 다시 저장'}
          </button>
        `}
        ${identity.kind === 'keeper' && html`
          <a className="pb-btn pb-btn--sm pb-btn--quiet" href=${`#/keepers/${encodeURIComponent(identity.keeper)}/config`}>
            Keeper Config에서 승인 →
          </a>
        `}
      </div>
    </div>
  `
}

interface KeyFormError {
  readonly message: string
  readonly invalid: boolean
}

type Presence = 'missing' | 'occupied'

const CLOSED: {
  readonly open: boolean
  readonly input: string
  readonly visible: boolean
  readonly error: KeyFormError | null
  readonly checked: Presence | null
} = { open: false, input: '', visible: false, error: null, checked: null }

/** Opens by itself while the service's own key is still missing. */
export function WizardKeyBox(props: KeyActions & {
  readonly onForget: () => void
  readonly onUnconfirmed: () => void
  readonly onKey: (key: WebhookKey) => void
}) {
  const { completion, secret, writes } = props
  const { protocol, providerKeyPending } = completion
  const replaceErrId = useId()
  const [form, setForm] = useState({ ...CLOSED, open: providerKeyPending })
  const clearInput = () => setForm((held) => ({ ...CLOSED, open: held.open }))
  useForgetOnPageHide(clearInput)

  const busy = writes.running !== null
  const recovering = completion.registration.kind === 'replacement_unconfirmed'
  const canReplace = completion.direction === 'inbound' && completion.choice.source === 'webhook'
    && (completion.registration.kind === 'registered' || recovering)
  if (!canReplace && secret === '') return null
  const say = (error: KeyFormError | null) => setForm((held) => ({ ...held, error }))
  const checked = (presence: Presence) => setForm((held) => ({ ...held, checked: presence, error: null }))
  const uncertain = (message: string) => {
    props.onUnconfirmed()
    setForm((held) => ({ ...held, checked: null, visible: false, error: { message, invalid: false } }))
  }

  // Presence never identifies the key. A read alone cannot authorize replacement.
  const read = async (wanted: () => boolean): Promise<Presence | null> => {
    const status = await checkKeyTarget(completion)
    if (!wanted() || status === 'stale') return null
    if (status === 'missing' || status === 'occupied') return status
    if (status === 'denied') props.onReplaced(KEY_ACCESS_DENIED)
    else if (status === 'changed') props.onReplaced(BINDING_CHANGED)
    else uncertain(KEY_UNCONFIRMED)
    return null
  }
  const inspect = () => {
    if (!isEpochCurrent(completion.createdEpoch)) return
    void writes.run('check_key', async (wanted) => {
      const status = await read(wanted)
      if (wanted() && status) checked(status)
    })
  }

  const replace = (event: SyntheticEvent) => {
    event.preventDefault()
    if (!canReplace || !isEpochCurrent(completion.createdEpoch) || writes.inFlight()) return
    if (recovering && form.checked === null) return
    const key = parseWebhookKey(protocol, form.input)
    if (!key.ok) return say({ message: key.error, invalid: true })
    void writes.run('replace_key', async (wanted) => {
      say(null)
      if (recovering) {
        const status = await read(wanted)
        if (!wanted() || !status) return
        if (status !== form.checked) return checked(status)
      }
      const intent = form.checked === 'missing' ? 'create' : 'replace'
      const result = await provisionWebhookKey(completion.identity, completion, key.value, intent)
      if (!wanted()) return
      if (result.ok) {
        setForm(CLOSED)
        props.onKey(key.value)
        return
      }
      switch (credentialFailure(result.error)) {
        case 'ignore': return
        case 'denied': return props.onReplaced(KEY_ACCESS_DENIED)
        case 'occupied': return checked('occupied')
        case 'reselect': return props.onReplaced(BINDING_CHANGED)
        case 'edit': return say({ message: credentialInputNotice(result.error), invalid: true })
        case 'unconfirmed':
        case 'retry': return uncertain(KEY_RECEIPT_UNKNOWN)
      }
    })
  }

  return html`
    <div className="pb-wiz-box">
      <div className="pb-wiz-box-head">
        <span className="pb-wiz-label">
          ${secret !== ''
            ? '서명 키 · 이 화면을 닫으면 다시 볼 수 없습니다'
            : providerKeyPending ? '서비스에서 발급한 서명 키' : '서명 키 관리'}
        </span>
        <div className="pb-wiz-key-btns">
          ${secret !== '' && html`
            <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" onClick=${() => void copyWithToast('서명 키', secret)}>
              <${Copy} size=${13} aria-hidden="true" /> 키 복사
            </button>
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              data-testid="pb-wiz-clear-secret"
              disabled=${writes.running !== null}
              onClick=${() => {
                if (writes.inFlight()) return
                clearInput()
                props.onForget()
              }}
            ><${Trash2} size=${13} aria-hidden="true" /> 키 지우기</button>
          `}
          ${canReplace && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              data-testid="pb-wiz-replace-secret-toggle"
              aria-expanded=${form.open}
              disabled=${busy}
              onClick=${() => setForm((held) => ({ ...CLOSED, open: !held.open }))}
            >
              <${KeyRound} size=${13} aria-hidden="true" />
              ${form.open ? '교체 닫기' : '서명 키 변경'}
            </button>
          `}
        </div>
      </div>
      ${canReplace && form.open && html`
        <form className="pb-wiz-replace-secret" data-testid="pb-wiz-replace-secret-form" onSubmit=${replace}>
          <span className="pb-wiz-hint">
            ${recovering ? '먼저 키 상태를 확인하세요. 교체를 누르면 그때 저장된 키를 덮어씁니다.'
              : needsWebhookKey(WEBHOOK_PROTOCOL_INFO[protocol].keyMode, completion.customSender)
              ? '서비스의 Signing Secret을 붙여 넣고 저장하세요. 기존 키를 대체합니다.'
              : '외부 서비스에 이미 설정된 시크릿을 쓰려면 아래에 붙여 넣어 바로 교체하세요.'}
          </span>
          ${recovering && html`
            <div className="pb-wiz-key-btns">
              <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${inspect}>
                ${writes.running === 'check_key' ? '확인 중…' : '키 상태만 확인'}
              </button>
              ${form.checked && html`<span role="status">${form.checked === 'missing' ? KEY_MISSING
                : '키가 있습니다. 입력한 값과 일치하는지는 확인할 수 없습니다.'}</span>`}
            </div>
          `}
          <div className="pb-wiz-tunnel-row">
            <input
              type=${form.visible ? 'text' : 'password'}
              className="pb-wiz-input mono"
              data-testid="pb-wiz-replace-secret-input"
              aria-label="외부 서비스 서명 시크릿"
              aria-invalid=${form.error?.invalid ? 'true' : undefined}
              aria-describedby=${form.error !== null ? replaceErrId : undefined}
              value=${form.input}
              placeholder=${WEBHOOK_PROTOCOL_INFO[protocol].keyPlaceholder}
              spellCheck=${false}
              autoCapitalize="off"
              autoComplete="new-password"
              disabled=${busy}
              onInput=${(e: SyntheticEvent<HTMLInputElement>) => {
                const input = e.currentTarget.value
                setForm((held) => ({ ...held, input, error: null }))
              }}
            />
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              disabled=${busy}
              onClick=${() => setForm((held) => ({ ...held, visible: !held.visible }))}
            >
              <${form.visible ? EyeOff : Eye} size=${13} aria-hidden="true" />
              ${form.visible ? '숨기기' : '보기'}
            </button>
            <button
              type="submit"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-wiz-replace-secret-submit"
              disabled=${busy || form.input === '' || (recovering && form.checked === null)}
            >${writes.running === 'replace_key' ? '저장 중…' : form.checked === 'occupied' ? '입력한 키로 교체'
              : form.checked === 'missing' ? '새 키 등록' : '키 저장'}</button>
          </div>
          ${form.error !== null && html`
            <div id=${replaceErrId} className="ap-error" role="alert" data-testid="pb-wiz-replace-secret-error">${form.error.message}</div>
          `}
        </form>
      `}
    </div>
  `
}
