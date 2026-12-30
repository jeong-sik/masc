/**
 * Shared write-only Webhook signing key drawer used by both AddonWebhooksPanel
 * and KeeperWebhooksCard. Mounted only while open (and keyed by session epoch
 * + binding target/revision) so plaintext state is atomically discarded on
 * close, binding change, or session switch.
 */

import { useEffect, useId, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { useForgetOnPageHide } from '../../lib/page-hide'
import type { Result } from '../../lib/result'
import { useOneWrite } from '../../lib/use-request'
import { copyWithToast } from '../../shell/copy-with-toast'
import type { WebhookProtocol } from './addon-inputs'
import {
  generateWebhookKey,
  parseWebhookKey,
  webhookGuide,
  webhookKeyPrompt,
  type ProvisionWebhookKeyReceipt,
  type WebhookKey,
} from './addon-webhooks'

export interface WebhookKeyDrawerProps {
  readonly bindingId: string
  readonly protocol: WebhookProtocol
  readonly direction: 'inbound' | 'outbound'
  readonly title: string
  readonly subtitle: string
  readonly submitLabel: string
  readonly submittingLabel: string
  readonly externalBusy?: boolean
  readonly testIds: {
    readonly form: string
    readonly generate: string
    readonly submit: string
  }
  readonly onProvision: (key: WebhookKey) => Promise<Result<ProvisionWebhookKeyReceipt, ApiError>>
  readonly onProvisioned: () => void
  readonly onConflict?: () => void
  readonly onBusyChange?: (busy: boolean) => void
  readonly onClose: () => void
}

export function WebhookKeyDrawer(props: WebhookKeyDrawerProps): ReactElement {
  const [keyValue, setKeyValue] = useState('')
  const [keyVisible, setKeyVisible] = useState(false)
  const [keyGenerated, setKeyGenerated] = useState(false)
  const [keyError, setKeyError] = useState<string | null>(null)
  const keyFormatErrId = useId()
  const keySaveErrId = useId()
  const write = useOneWrite<'provision'>()
  const onBusyChangeRef = useRef(props.onBusyChange)
  onBusyChangeRef.current = props.onBusyChange

  const ownBusy = write.running !== null
  const busy = ownBusy || Boolean(props.externalBusy)

  useForgetOnPageHide(() => {
    setKeyValue('')
    setKeyVisible(false)
    setKeyGenerated(false)
  })

  useEffect(() => {
    onBusyChangeRef.current?.(ownBusy)
  }, [ownBusy])

  useEffect(() => () => {
    onBusyChangeRef.current?.(false)
  }, [])

  const protoInfo = webhookGuide(props.protocol, props.direction)
  const prompt = webhookKeyPrompt(protoInfo.keyMode)
  const key = keyValue !== '' ? parseWebhookKey(props.protocol, keyValue) : null
  const keyFormatInvalid = key !== null && !key.ok
  const describedBy = [
    keyFormatInvalid ? keyFormatErrId : null,
    keyError !== null ? keySaveErrId : null,
  ].filter((id): id is string => id !== null).join(' ') || undefined

  const handleSubmit = (event: SyntheticEvent) => {
    event.preventDefault()
    if (props.externalBusy || write.inFlight() || !key?.ok) return
    const validKey = key.value
    void write.run('provision', async (wanted) => {
      setKeyError(null)
      const res = await props.onProvision(validKey)
      if (!wanted()) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setKeyError(res.error.message)
        if (res.error.kind === 'conflict_cas' || res.error.status === 409) {
          props.onConflict?.()
        }
        return
      }
      props.onProvisioned()
    })
  }

  return html`
    <form
      className="rack-wh-key-drawer"
      data-testid=${props.testIds.form}
      onSubmit=${handleSubmit}
    >
      <div className="rack-wh-key-head">
        <strong>${props.title}</strong>
        <span className="rack-wh-key-note">${props.subtitle}</span>
      </div>
      <div className="rack-wh-key-note">${protoInfo.keyHint}</div>
      <div className="rack-wh-key-row">
        <input
          type=${keyVisible ? 'text' : 'password'}
          className="mono"
          autoComplete="new-password"
          spellCheck=${false}
          autoCapitalize="off"
          aria-label=${`${props.bindingId} 서명 키`}
          aria-invalid=${keyFormatInvalid ? 'true' : undefined}
          aria-describedby=${describedBy}
          placeholder=${protoInfo.keyPlaceholder}
          value=${keyValue}
          disabled=${busy}
          onInput=${(event: SyntheticEvent) => {
            setKeyValue((event.currentTarget as HTMLInputElement).value)
            setKeyGenerated(false)
            setKeyError(null)
          }}
        />
        <button
          type="button"
          className="btn-ghost"
          aria-pressed=${keyVisible}
          disabled=${busy}
          onClick=${() => setKeyVisible((v) => !v)}
        >
          ${keyVisible ? '숨기기' : '보기'}
        </button>
        ${prompt.action && html`<button
          type="button"
          className="btn-ghost"
          data-testid=${props.testIds.generate}
          disabled=${busy}
          onClick=${() => {
            const generated = generateWebhookKey(props.protocol)
            setKeyValue(generated)
            setKeyVisible(true)
            setKeyGenerated(true)
            setKeyError(null)
          }}
        >${prompt.action}</button>`}
        ${key?.ok && html`
          <button
            type="button"
            className="btn-ghost"
            disabled=${busy}
            onClick=${() => void copyWithToast('서명 키', key.value)}
          >
            키 복사
          </button>
        `}
      </div>
      ${keyGenerated && html`
        <div className="rack-wh-key-note">${prompt.hint}</div>
      `}
      ${keyFormatInvalid && html`<div id=${keyFormatErrId} className="rack-reason">${key.error}</div>`}
      ${keyError !== null && html`<div id=${keySaveErrId} className="ap-error" role="alert">${keyError}</div>`}
      <div className="rack-wh-key-foot">
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${props.onClose}>취소</button>
        <button
          type="submit"
          className="btn-primary"
          data-testid=${props.testIds.submit}
          disabled=${busy || !key?.ok}
        >${ownBusy ? props.submittingLabel : props.submitLabel}</button>
      </div>
    </form>
  `
}
