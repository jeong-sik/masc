/** The signing key of a trigger that is saved: shown once, replaced, or registered again. */

import { useId, useState, type SyntheticEvent } from 'react'
import { Copy, Eye, EyeOff, KeyRound, Trash2 } from 'lucide-react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import type { OneWrite } from '../../lib/use-request'
import { copyWithToast } from '../../shell/copy-with-toast'
import { pushShellToast } from '../../shell/shell-state'
import { needsWebhookKey, parseWebhookKey, WEBHOOK_PROTOCOL_INFO, type WebhookKey } from '../runtime/addon-webhooks'
import {
  BINDING_CHANGED,
  KEY_EXISTS,
  credentialFailure,
  credentialInputNotice,
  provisionWebhookKey,
  type HeldKeys,
  type WizardCompletion,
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

/** Shown while the key of a saved trigger is not registered. */
export function UnregisteredKey(props: KeyActions & {
  readonly onRegistered: () => void
  readonly onFailed: (message: string) => void
}) {
  const { completion, secret, writes } = props
  const { identity } = completion
  const retry = (key: WebhookKey) => {
    if (!isEpochCurrent(completion.createdEpoch)) return
    void writes.run('retry_key', async (wanted) => {
      const result = await provisionWebhookKey(identity, completion, key, 'create')
      if (!wanted()) return
      if (result.ok) {
        props.onRegistered()
        if (completion.providerKeyPending) pushShellToast('임시 키를 저장했습니다. 서비스에서 발급한 키를 등록하세요.', 'info')
        else pushShellToast('서명 키를 저장했습니다. 이제 바로 테스트할 수 있습니다.', 'success')
        return
      }
      if (result.error.code === 'credential_exists') return props.onReplaced(KEY_EXISTS)
      switch (credentialFailure(result.error)) {
        case 'ignore': return
        case 'reselect': return props.onReplaced(BINDING_CHANGED)
        case 'edit': return props.onReplaced(`${credentialInputNotice(result.error)} 저장한 모듈에서 키를 다시 등록하세요.`)
        case 'retry': return props.onFailed(result.error.message)
      }
    })
  }
  return html`
    <div className="pb-wiz-status-banner" data-tone="warn">
      <span role="alert">서명 키 등록 실패: ${completion.keyError ?? '알 수 없는 오류'}</span>
      <div className="pb-wiz-key-btns">
        ${completion.keyCanRetry && secret !== '' && html`
          <button type="button" className="pb-btn pb-btn--sm pb-btn--primary" disabled=${writes.running !== null} onClick=${() => retry(secret)}>
            ${writes.running === 'retry_key' ? '재시도 중...' : '서명 키 다시 저장'}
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

const CLOSED: {
  readonly open: boolean
  readonly input: string
  readonly visible: boolean
  readonly error: KeyFormError | null
} = { open: false, input: '', visible: false, error: null }

/** Opens by itself while the service's own key is still missing. */
export function WizardKeyBox(props: KeyActions & {
  readonly onForget: () => void
  readonly onKey: (key: WebhookKey) => void
}) {
  const { completion, secret, writes } = props
  const { protocol, providerKeyPending } = completion
  const replaceErrId = useId()
  const [form, setForm] = useState({ ...CLOSED, open: providerKeyPending })
  const clearInput = () => setForm((held) => ({ ...CLOSED, open: held.open }))
  useForgetOnPageHide(clearInput)

  const busy = writes.running !== null
  const receivesWebhook = completion.direction === 'inbound' && completion.choice.source === 'webhook'
  const say = (error: KeyFormError | null) => setForm((held) => ({ ...held, error }))

  const replace = (event: SyntheticEvent) => {
    event.preventDefault()
    if (!isEpochCurrent(completion.createdEpoch) || writes.inFlight()) return
    const key = parseWebhookKey(protocol, form.input)
    if (!key.ok) return say({ message: key.error, invalid: true })
    void writes.run('replace_key', async (wanted) => {
      say(null)
      const result = await provisionWebhookKey(completion.identity, completion, key.value, 'replace')
      if (!wanted()) return
      if (result.ok) {
        setForm(CLOSED)
        props.onKey(key.value)
        pushShellToast('외부 서비스 시크릿으로 서명 키를 교체했습니다.', 'success')
        return
      }
      switch (credentialFailure(result.error)) {
        case 'ignore': return
        case 'reselect': return props.onReplaced(BINDING_CHANGED)
        case 'edit': return say({ message: credentialInputNotice(result.error), invalid: true })
        case 'retry': return say({ message: result.error.message, invalid: false })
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
              onClick=${() => {
                clearInput()
                props.onForget()
              }}
            ><${Trash2} size=${13} aria-hidden="true" /> 키 지우기</button>
          `}
          ${receivesWebhook && html`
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
      ${receivesWebhook && form.open && html`
        <form className="pb-wiz-replace-secret" data-testid="pb-wiz-replace-secret-form" onSubmit=${replace}>
          <span className="pb-wiz-hint">
            ${needsWebhookKey(WEBHOOK_PROTOCOL_INFO[protocol].keyMode, completion.customSender)
              ? '서비스의 Signing Secret을 붙여 넣고 저장하세요. 기존 키를 대체합니다.'
              : '외부 서비스에 이미 설정된 시크릿을 쓰려면 아래에 붙여 넣어 바로 교체하세요.'}
          </span>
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
              disabled=${busy || form.input === ''}
            >${writes.running === 'replace_key' ? '교체 중...' : '키 저장'}</button>
          </div>
          ${form.error !== null && html`
            <div id=${replaceErrId} className="ap-error" role="alert" data-testid="pb-wiz-replace-secret-error">${form.error.message}</div>
          `}
        </form>
      `}
    </div>
  `
}
