/**
 * One CLI OAuth login at a time, for one credential scope.
 *
 * The personal scope (Account → 제공자 계정) streams
 * /api/v1/setup/accounts/login*, the host scope (Settings → Providers & Models) streams
 * /api/v1/setup/host-accounts/login*. The stream opens the provider's page
 * once, shows its device code, and takes the text or Enter key the CLI asks
 * for. A sign-out, an account switch or a lost permission ends the stream
 * and drops what it showed.
 */

import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  apiGet,
  authSession,
  cancelSetupLogin,
  currentSessionEpoch,
  isEpochCurrent,
  sendSetupLoginInput,
  sessionEpoch,
  setupLoginBasePath,
  streamSetupAccountLogin,
  type AuthSession,
  type SetupLoginScope,
} from '../../core'
import { pushShellToast } from '../../shell/shell-state'
import {
  receiptCompleted,
  receiptFailed,
  receiptOutput,
  receiptRead,
  receiptScreen,
  receiptStarted,
  startingReceipt,
  type LoginReceipt,
} from './login-receipt'

/** The busy marks a login sets: one while its stream runs, one while the
 *  CLI's answer is sent. */
export type LoginBusy = `login:${string}` | 'login-input'

export interface ProviderLogin {
  readonly receipt: LoginReceipt | null
  readonly busy: LoginBusy | null
  readonly cancelPending: boolean
  readonly inputText: string
  readonly setInputText: (text: string) => void
  readonly start: (integrationId: string) => Promise<void>
  readonly submitInput: (ev: SyntheticEvent) => Promise<void>
  readonly sendEnter: () => Promise<void>
  readonly cancel: () => Promise<void>
  readonly refresh: () => Promise<void>
  readonly dismiss: () => void
}

export interface ProviderLoginOptions {
  readonly scope: SetupLoginScope
  /** Whether this session may manage credentials of this scope. */
  readonly allowed: (session: AuthSession) => boolean
  readonly onFailure: (text: string) => void
  readonly onClearFailure: () => void
  /** A completed login: the surface reads its accounts again. [loginId]
   *  names the login's receipt. */
  readonly onComplete: (integrationId: string, accountRef: string | null, loginId: string) => void
}

export function useProviderLogin(options: ProviderLoginOptions): ProviderLogin {
  const { scope } = options
  const session = authSession.value
  const epoch = sessionEpoch.value
  const allowedNow = options.allowed(session)
  const [receipt, setReceipt] = useState<LoginReceipt | null>(null)
  const [busy, setBusy] = useState<LoginBusy | null>(null)
  const [cancelPending, setCancelPending] = useState(false)
  const [inputText, setInputText] = useState('')
  const opener = useRef<HTMLButtonElement | null>(null)
  const mountedRef = useRef(true)
  const streamRef = useRef<{ controller: AbortController; controlsOpen: boolean } | null>(null)
  const receiptReadRef = useRef<AbortController | null>(null)
  const openedUrlRef = useRef<string | null>(null)
  // The handlers change with each render of the surface; the stream's
  // callbacks read the latest ones.
  const optionsRef = useRef(options)
  optionsRef.current = options
  // The login whose completion the surface was told: the stream's frame and
  // a receipt read can both see it, and the surface hears it once.
  const completedLoginRef = useRef<string | null>(null)
  const reportComplete = (integrationId: string, accountRef: string | null, loginId: string) => {
    if (loginId !== '' && completedLoginRef.current === loginId) return
    completedLoginRef.current = loginId
    optionsRef.current.onComplete(integrationId, accountRef, loginId)
  }

  const cancelReceiptRead = useCallback(() => {
    const pending = receiptReadRef.current
    receiptReadRef.current = null
    pending?.abort()
  }, [])

  // A final event or receipt can arrive before the HTTP answer to an
  // input or cancel. Stop taking control replies immediately, even before
  // React renders the terminal status.
  const finishControls = useCallback(() => {
    if (streamRef.current) streamRef.current.controlsOpen = false
    setBusy(null)
    setInputText('')
    setCancelPending(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      streamRef.current?.controller.abort('unmount')
      cancelReceiptRead()
    }
  }, [cancelReceiptRead])

  // A sign-out, an account switch or a lost permission ends the stream and
  // drops what it showed.
  useEffect(() => {
    streamRef.current?.controller.abort('session_changed')
    streamRef.current = null
    opener.current = null
    cancelReceiptRead()
    openedUrlRef.current = null
    setReceipt(null)
    finishControls()
  }, [epoch, session.kind, allowedNow, cancelReceiptRead, finishControls])

  const start = async (integrationId: string) => {
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    opener.current = document.activeElement instanceof HTMLButtonElement ? document.activeElement : null
    streamRef.current?.controller.abort('superseded')
    cancelReceiptRead()
    const stream = { controller: new AbortController(), controlsOpen: false }
    streamRef.current = stream
    openedUrlRef.current = null
    setCancelPending(false)
    setInputText('')
    const mark: LoginBusy = `login:${integrationId}`
    setBusy(mark)
    optionsRef.current.onClearFailure()

    const isActive = () =>
      mountedRef.current && isEpochCurrent(startEpoch) && !stream.controller.signal.aborted && streamRef.current === stream

    setReceipt(startingReceipt(integrationId))

    let startedLoginId = ''
    await streamSetupAccountLogin({
      integrationId,
      scope,
      signal: stream.controller.signal,
      callbacks: {
        onStarted: (started) => {
          if (!isActive()) return
          startedLoginId = started.loginId
          stream.controlsOpen = started.status === 'running'
          setReceipt((cur) => receiptStarted(cur, started, integrationId))
        },
        onOutput: (_stream, text) => {
          if (!isActive()) return
          setReceipt((cur) => (cur ? receiptOutput(cur, text) : cur))
        },
        onScreen: (text) => {
          if (!isActive()) return
          setReceipt((cur) => (cur ? receiptScreen(cur, text) : cur))
        },
        onAuthUrl: (url) => {
          if (!isActive()) return
          let popupBlocked = false
          if (openedUrlRef.current !== url) {
            openedUrlRef.current = url
            if (typeof window !== 'undefined' && typeof window.open === 'function') {
              try {
                const win = window.open(url, '_blank', 'noopener,noreferrer')
                popupBlocked = win === null
              } catch {
                popupBlocked = true
              }
            }
          }
          setReceipt((cur) => (cur ? { ...cur, authUrl: url, popupBlocked } : cur))
        },
        onDeviceCode: (code) => {
          if (!isActive()) return
          setReceipt((cur) => (cur ? { ...cur, deviceCode: code } : cur))
        },
        onInputReady: () => {
          if (!isActive() || !stream.controlsOpen) return
          setReceipt((cur) => (cur ? { ...cur, inputReady: true } : cur))
        },
        onComplete: (done) => {
          if (!isActive()) return
          finishControls()
          cancelReceiptRead()
          setReceipt((cur) => receiptCompleted(cur, done, integrationId))
          optionsRef.current.onClearFailure()
          pushShellToast(`${integrationId} CLI OAuth 로그인이 완료되었습니다.`, 'success')
          reportComplete(integrationId, done.accountRef ?? null, done.loginId || startedLoginId)
        },
        onError: (message, failed) => {
          if (!isActive()) return
          finishControls()
          if (failed) cancelReceiptRead()
          setReceipt((cur) => (cur ? receiptFailed(cur, message, failed) : null))
          // An interrupted connection with a receipt is explained by the
          // panel's live status. A separate banner could outlive recovery.
          if (!failed && startedLoginId !== '') return
          if (failed?.status === 'cancelled') optionsRef.current.onClearFailure()
          else optionsRef.current.onFailure(`${failed ? 'CLI OAuth 로그인 실패' : 'CLI OAuth 스트림 오류'}: ${message}`)
        },
      },
    })

    if (isActive()) {
      finishControls()
      setReceipt((cur) => (cur ? { ...cur, streaming: false } : cur))
    }
  }

  const sendInput = async (input: { kind: 'text'; text: string } | { kind: 'key'; key: 'enter' }, failure: string) => {
    const owner = streamRef.current
    if (!owner?.controlsOpen || !receipt?.loginId || !receipt.inputReady || busy === 'login-input' || cancelPending) return
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setBusy('login-input')
    setReceipt((cur) => (cur ? { ...cur, inputReady: false } : cur))
    optionsRef.current.onClearFailure()
    const res = await sendSetupLoginInput(receipt.loginId, input, scope)
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || streamRef.current !== owner || !owner.controlsOpen) return
    setBusy(`login:${receipt.integrationId}`)
    if (!res.ok || !res.value?.accepted) {
      setReceipt((cur) => (cur ? { ...cur, inputReady: true } : cur))
      optionsRef.current.onFailure(res.ok ? failure : `${failure}: ${res.error.message}`)
      return
    }
    if (input.kind === 'text') setInputText((current) => current === inputText ? '' : current)
  }

  const submitInput = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    const text = inputText.trim()
    if (!text) return
    await sendInput({ kind: 'text', text }, 'CLI 입력 전송 실패')
  }

  const sendEnter = async () => {
    await sendInput({ kind: 'key', key: 'enter' }, 'Enter 키 전송 실패')
  }

  const cancel = async () => {
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const owner = streamRef.current
    if (!owner?.controlsOpen || !receipt?.loginId || cancelPending) return
    setCancelPending(true)
    optionsRef.current.onClearFailure()
    const res = await cancelSetupLogin(receipt.loginId, scope)
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || streamRef.current !== owner || !owner.controlsOpen) return
    if (!res.ok || !res.value?.accepted) {
      setCancelPending(false)
      optionsRef.current.onFailure(res.ok ? '로그인 취소 요청이 거절되었습니다.' : `로그인 취소 실패: ${res.error.message}`)
      return
    }
    // 202 acknowledges the request. Keep listening for the actual outcome.
    owner.controlsOpen = false
  }

  const refresh = async () => {
    if (!receipt) return
    if (!optionsRef.current.allowed(authSession.peek())) return
    const loginId = receipt.loginId.trim()
    if (!loginId) return
    const startEpoch = currentSessionEpoch()
    cancelReceiptRead()
    const read = new AbortController()
    receiptReadRef.current = read
    const res = await apiGet<Record<string, unknown>>(
      `${setupLoginBasePath(scope)}/${encodeURIComponent(loginId)}`,
      { signal: read.signal },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || receiptReadRef.current !== read) return
    receiptReadRef.current = null
    if (!res.ok) {
      optionsRef.current.onFailure(`로그인 영수증 조회 실패: ${res.error.message}`)
      return
    }
    const payload = res.value
    if (typeof payload.status === 'string' && payload.status !== 'running') finishControls()
    setReceipt((cur) => receiptRead(cur, loginId, payload))
    // The stream can drop after the server saved the login complete; the
    // read then finishes the login for the surface, as the frame would have.
    if (payload.status === 'complete') {
      reportComplete(receipt.integrationId, typeof payload.account_ref === 'string' ? payload.account_ref : null, loginId)
    }
  }

  const dismiss = () => {
    streamRef.current?.controller.abort('dismissed')
    cancelReceiptRead()
    finishControls()
    setReceipt(null)
    const button = opener.current
    opener.current = null
    // The form may disable its login button until the panel closes.
    queueMicrotask(() => {
      if (button?.isConnected && button.ownerDocument.activeElement === button.ownerDocument.body) button.focus()
    })
  }

  return { receipt, busy, cancelPending, inputText, setInputText, start, submitInput, sendEnter, cancel, refresh, dismiss }
}
