import {
  useEffect,
  useId,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type ReactNode,
  type SyntheticEvent,
} from 'react'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { useForgetOnPageHide } from '../../lib/page-hide'
import { useOneWrite } from '../../lib/use-request'
import { pushShellToast } from '../../shell/shell-state'
import { botTokenPresent } from './connector-status'

export type CredentialPillTone = 'ok' | 'warn' | 'bad' | 'info'

export interface ConnectorCredentialBadge {
  readonly label: string
  readonly tone?: CredentialPillTone
}

export interface ConnectorCredentialBadgeLabels {
  readonly file: ConnectorCredentialBadge
  readonly env: ConnectorCredentialBadge
  readonly none: ConnectorCredentialBadge
  readonly fallbackPresent: ConnectorCredentialBadge
}

export const DISCORD_CREDENTIAL_BADGE_LABELS: ConnectorCredentialBadgeLabels = {
  file: { label: '토큰 설정됨 (파일)', tone: 'ok' },
  env: { label: '토큰 설정됨 (환경변수)', tone: 'info' },
  none: { label: '봇 없음' },
  fallbackPresent: { label: '토큰 설정됨', tone: 'ok' },
}

export const TELEGRAM_CREDENTIAL_BADGE_LABELS: ConnectorCredentialBadgeLabels = {
  file: { label: '파일 저장됨', tone: 'ok' },
  env: { label: '환경변수', tone: 'info' },
  none: { label: '미설정', tone: 'warn' },
  fallbackPresent: { label: '토큰 설정됨', tone: 'ok' },
}

export function connectorCredentialBadge(
  row: GateConnectorRow,
  labels: ConnectorCredentialBadgeLabels,
): ConnectorCredentialBadge {
  switch (row.credential_source) {
    case 'file':
      return labels.file
    case 'env':
      return labels.env
    case 'none':
      return labels.none
    case undefined:
      return botTokenPresent(row) ? labels.fallbackPresent : labels.none
  }
}

export interface ConnectorBotTokenCopy {
  readonly cardTitle: string
  readonly formTitleCreate: string
  readonly formTitleRotate: string
  readonly formHint: ReactNode
  readonly inputLabel: string
  readonly inputPlaceholder: string
  readonly whitespaceError: string
  readonly saveFailurePrefix: string
  readonly saveSuccessText: string
  readonly saveToast: string
  readonly deleteConfirmAriaLabel: string
  readonly deleteConfirmText: string
  readonly deleteSuccessText: string
  readonly deleteToast: string
  readonly defaultSourceDesc: string
}

export interface ConnectorBotTokenSectionProps {
  readonly connectorId: 'discord' | 'telegram'
  readonly row: GateConnectorRow
  readonly canAdmin: boolean
  readonly copy: ConnectorBotTokenCopy
  readonly testIdPrefix: 'discord' | 'telegram'
  readonly onMutated: () => void
}

type FeedbackBanner = { readonly kind: 'ok' | 'input_err' | 'save_err' | 'delete_err'; readonly text: string }

function hasWhitespace(value: string): boolean {
  return /\s/.test(value)
}

function sourceDescription(
  credentialSource: GateConnectorRow['credential_source'],
  defaultSourceDesc: string,
): string {
  if (credentialSource === 'file') {
    return '서버만 읽는 파일에 저장된 토큰을 씁니다.'
  }
  if (credentialSource === 'env') {
    return '환경변수의 토큰을 씁니다. 여기서 토큰을 등록하면 등록한 것을 먼저 씁니다.'
  }
  return defaultSourceDesc
}

export function ConnectorBotTokenSection({
  connectorId,
  row,
  canAdmin,
  copy,
  testIdPrefix,
  onMutated,
}: ConnectorBotTokenSectionProps): ReactElement | null {
  const epoch = sessionEpoch.value
  const writes = useOneWrite<'save' | 'delete'>()
  const { drop: dropWrites } = writes
  const deleteBtnRef = useRef<HTMLButtonElement>(null)
  const restoreDeleteFocusRef = useRef(false)
  const lastScopeRef = useRef<{ readonly epoch: number; readonly connectorId: 'discord' | 'telegram' }>({
    epoch,
    connectorId,
  })
  const feedbackId = useId()

  const [botTokenInput, setBotTokenInput] = useState('')
  const [showTokenForm, setShowTokenForm] = useState(false)
  const [confirmDeleteToken, setConfirmDeleteToken] = useState(false)
  const [tokenFeedback, setTokenFeedback] = useState<FeedbackBanner | null>(null)

  const tokenSaving = writes.running === 'save'
  const tokenDeleting = writes.running === 'delete'
  const tokenBusy = writes.running !== null

  useForgetOnPageHide(() => {
    setBotTokenInput('')
  })

  useEffect(() => {
    if (confirmDeleteToken || tokenBusy || !restoreDeleteFocusRef.current) return
    restoreDeleteFocusRef.current = false
    if (deleteBtnRef.current?.isConnected) {
      deleteBtnRef.current.focus()
    }
  }, [confirmDeleteToken, tokenBusy])

  useEffect(() => {
    const scopeChanged =
      lastScopeRef.current.epoch !== epoch || lastScopeRef.current.connectorId !== connectorId
    lastScopeRef.current = { epoch, connectorId }
    if (canAdmin && !scopeChanged) return
    dropWrites()
    restoreDeleteFocusRef.current = false
    setBotTokenInput('')
    setShowTokenForm(false)
    setConfirmDeleteToken(false)
    setTokenFeedback(null)
  }, [canAdmin, connectorId, dropWrites, epoch])

  useEffect(() => {
    if (row.credential_source !== 'file') {
      restoreDeleteFocusRef.current = false
      setConfirmDeleteToken(false)
    }
  }, [row.credential_source])

  if (!canAdmin) return null

  const badgeLabels =
    connectorId === 'discord' ? DISCORD_CREDENTIAL_BADGE_LABELS : TELEGRAM_CREDENTIAL_BADGE_LABELS
  const credentialBadge = connectorCredentialBadge(row, badgeLabels)
  const credentialSource = row.credential_source
  const tokenPresent = botTokenPresent(row)
  const sourceDesc = sourceDescription(credentialSource, copy.defaultSourceDesc)
  const inputId = `${testIdPrefix}-bot-token-input`
  const isErrorBanner = tokenFeedback !== null && tokenFeedback.kind !== 'ok'
  const isInputInvalid = tokenFeedback?.kind === 'input_err'
  const isInputDescribedByFeedback =
    tokenFeedback?.kind === 'input_err' || tokenFeedback?.kind === 'save_err'

  let submitLabel = '봇 토큰 등록'
  if (tokenSaving) submitLabel = '저장 중…'
  else if (tokenPresent) submitLabel = '토큰 교체'

  const cancelDeleteConfirm = () => {
    restoreDeleteFocusRef.current = true
    setConfirmDeleteToken(false)
    setTokenFeedback(null)
  }

  const handleTokenSubmit = (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || writes.inFlight()) return
    const trimmed = botTokenInput.trim()
    if (!trimmed || hasWhitespace(trimmed)) {
      setTokenFeedback({ kind: 'input_err', text: copy.whitespaceError })
      return
    }
    const startEpoch = currentSessionEpoch()
    void writes.run('save', async (wanted) => {
      setTokenFeedback(null)
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'POST',
        `/api/v1/gate/connector/${connectorId}/credentials`,
        { bot_token: trimmed },
      )
      if (!isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.status === 503) {
          onMutated()
        }
        if (!wanted()) return
        if (res.error.status === 503) {
          setBotTokenInput('')
        }
        setTokenFeedback({ kind: 'save_err', text: `${copy.saveFailurePrefix}: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!wanted()) return
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setTokenFeedback({ kind: 'save_err', text: `${copy.saveFailurePrefix}: ${detail}` })
        return
      }
      onMutated()
      if (!wanted()) return
      setBotTokenInput('')
      setShowTokenForm(false)
      setConfirmDeleteToken(false)
      setTokenFeedback({ kind: 'ok', text: copy.saveSuccessText })
      pushShellToast(copy.saveToast, 'success')
    })
  }

  const handleTokenDelete = () => {
    if (!canAdmin || writes.inFlight()) return
    const startEpoch = currentSessionEpoch()
    void writes.run('delete', async (wanted) => {
      setTokenFeedback(null)
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'DELETE',
        `/api/v1/gate/connector/${connectorId}/credentials`,
        {},
      )
      if (!isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.status === 503) {
          onMutated()
        }
        if (!wanted()) return
        restoreDeleteFocusRef.current = true
        setConfirmDeleteToken(false)
        setTokenFeedback({ kind: 'delete_err', text: `저장된 토큰 삭제 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!wanted()) return
        restoreDeleteFocusRef.current = true
        setConfirmDeleteToken(false)
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setTokenFeedback({ kind: 'delete_err', text: `저장된 토큰 삭제 실패: ${detail}` })
        return
      }
      onMutated()
      if (!wanted()) return
      restoreDeleteFocusRef.current = false
      setConfirmDeleteToken(false)
      setBotTokenInput('')
      setShowTokenForm(false)
      setTokenFeedback({ kind: 'ok', text: copy.deleteSuccessText })
      pushShellToast(copy.deleteToast, 'success')
    })
  }

  return html`
    ${tokenPresent && html`
      <div className="conn-row" data-testid=${`${testIdPrefix}-credential-card`}>
        <div className="conn-row-main">
          <div className="conn-row-head">
            <strong>${copy.cardTitle}</strong>
            <span className="kp-pill" data-tone=${credentialBadge.tone}>${credentialBadge.label}</span>
          </div>
          <span className="conn-muted">${sourceDesc}</span>
        </div>
        <div className="conn-row-actions">
          <button
            type="button"
            className="btn-ghost btn-sm"
            data-testid=${`${testIdPrefix}-token-rotate-toggle`}
            aria-expanded=${showTokenForm}
            disabled=${tokenBusy}
            onClick=${() => {
              setShowTokenForm((prev) => {
                if (prev) setBotTokenInput('')
                return !prev
              })
              setConfirmDeleteToken(false)
              setTokenFeedback(null)
            }}
          >
            ${showTokenForm ? '닫기' : '토큰 교체'}
          </button>
          ${credentialSource === 'file' && html`
            <button
              ref=${deleteBtnRef}
              type="button"
              className="btn-danger btn-sm"
              data-testid=${`${testIdPrefix}-token-delete-btn`}
              disabled=${tokenBusy}
              onClick=${() => {
                setConfirmDeleteToken(true)
                setShowTokenForm(false)
                setBotTokenInput('')
                setTokenFeedback(null)
              }}
            >
              저장된 토큰 삭제
            </button>
          `}
        </div>
      </div>
    `}

    ${tokenPresent && credentialSource === 'file' && confirmDeleteToken && html`
      <div
        className="conn-confirm-bar"
        role="region"
        aria-label=${copy.deleteConfirmAriaLabel}
        data-testid=${`${testIdPrefix}-token-delete-confirm-bar`}
        onKeyDown=${(e: ReactKeyboardEvent) => {
          if (!isDismissEscape(e)) return
          e.preventDefault()
          e.stopPropagation()
          e.nativeEvent.stopPropagation()
          if (tokenBusy) return
          cancelDeleteConfirm()
        }}
      >
        <span className="conn-confirm-text">
          ${copy.deleteConfirmText}
        </span>
        <div className="conn-row-actions">
          <button
            type="button"
            className="btn-danger btn-sm"
            data-testid=${`${testIdPrefix}-token-delete-confirm`}
            disabled=${tokenBusy}
            aria-busy=${tokenDeleting}
            onClick=${handleTokenDelete}
          >
            ${tokenDeleting ? '삭제 중…' : '삭제 확인'}
          </button>
          <button
            type="button"
            className="btn-ghost btn-sm"
            data-testid=${`${testIdPrefix}-token-delete-cancel`}
            autoFocus=${true}
            disabled=${tokenBusy}
            onClick=${cancelDeleteConfirm}
          >
            취소
          </button>
        </div>
      </div>
    `}

    ${tokenFeedback !== null && html`
      <div
        id=${feedbackId}
        role=${isErrorBanner ? 'alert' : 'status'}
        className=${isErrorBanner ? 'ap-error' : 'conn-muted'}
        data-testid=${`${testIdPrefix}-token-feedback`}
      >
        ${tokenFeedback.text}
      </div>
    `}

    ${(!tokenPresent || showTokenForm) && html`
      <form
        className="conn-form"
        data-testid=${`${testIdPrefix}-token-form`}
        onSubmit=${handleTokenSubmit}
      >
        <strong style=${{ fontSize: 'var(--fs-12)' }}>
          ${tokenPresent ? copy.formTitleRotate : copy.formTitleCreate}
        </strong>
        <p className="conn-muted">
          ${copy.formHint}
        </p>
        <div className="conn-field">
          <label htmlFor=${inputId}>${copy.inputLabel}</label>
          <input
            id=${inputId}
            type="password"
            autoComplete="new-password"
            spellCheck=${false}
            autoCapitalize="off"
            className="ap-input mono"
            aria-label=${copy.inputLabel}
            aria-invalid=${isInputInvalid ? 'true' : undefined}
            aria-describedby=${isInputDescribedByFeedback ? feedbackId : undefined}
            data-testid=${`${testIdPrefix}-bot-token-input`}
            placeholder=${copy.inputPlaceholder}
            value=${botTokenInput}
            disabled=${tokenBusy}
            onChange=${(e: SyntheticEvent) => {
              setBotTokenInput((e.currentTarget as HTMLInputElement).value)
              setTokenFeedback(null)
            }}
          />
        </div>
        <div className="conn-form-foot">
          <button
            type="submit"
            className="btn-primary btn-sm"
            data-testid=${`${testIdPrefix}-token-submit`}
            disabled=${tokenBusy || botTokenInput.trim() === ''}
          >
            ${submitLabel}
          </button>
        </div>
      </form>
    `}
  `
}
