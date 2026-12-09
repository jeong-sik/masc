/**
 * One CLI OAuth login at a time, for one credential scope.
 *
 * The personal scope (Account → 제공자 계정) streams
 * /api/v1/setup/accounts/login*, the host scope (Settings → 제공자) streams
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

export interface LoginReceipt {
  readonly loginId: string
  readonly integrationId: string
  readonly status: string
  readonly accountRef: string | null
  readonly authentication: string | null
  readonly message?: string
  readonly authUrl: string | null
  readonly deviceCode: string | null
  readonly inputReady: boolean
  readonly outputTail: string
  readonly streaming: boolean
  readonly popupBlocked: boolean
}

/** The busy marks a login sets: one while its stream runs, one while the
 *  CLI's answer is sent. */
export type LoginBusy = `login:${string}` | 'login-input'

export interface ProviderLogin {
  readonly receipt: LoginReceipt | null
  readonly busy: LoginBusy | null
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
  /** A completed login: the surface reads its accounts again. */
  readonly onComplete: (integrationId: string, accountRef: string | null) => void
}

function startingReceipt(integrationId: string): LoginReceipt {
  return {
    loginId: '',
    integrationId,
    status: 'starting',
    accountRef: null,
    authentication: null,
    authUrl: null,
    deviceCode: null,
    inputReady: false,
    outputTail: '',
    streaming: true,
    popupBlocked: false,
  }
}

export function useProviderLogin(options: ProviderLoginOptions): ProviderLogin {
  const { scope } = options
  const session = authSession.value
  const epoch = sessionEpoch.value
  const allowedNow = options.allowed(session)
  const [receipt, setReceipt] = useState<LoginReceipt | null>(null)
  const [busy, setBusy] = useState<LoginBusy | null>(null)
  const [inputText, setInputText] = useState('')
  const mountedRef = useRef(true)
  const streamRef = useRef<AbortController | null>(null)
  const receiptReadRef = useRef<AbortController | null>(null)
  const openedUrlRef = useRef<string | null>(null)
  // The handlers change with each render of the surface; the stream's
  // callbacks read the latest ones.
  const optionsRef = useRef(options)
  optionsRef.current = options

  const cancelReceiptRead = useCallback(() => {
    const pending = receiptReadRef.current
    receiptReadRef.current = null
    pending?.abort()
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      streamRef.current?.abort('unmount')
      cancelReceiptRead()
    }
  }, [cancelReceiptRead])

  // A sign-out, an account switch or a lost permission ends the stream and
  // drops what it showed.
  useEffect(() => {
    streamRef.current?.abort('session_changed')
    streamRef.current = null
    cancelReceiptRead()
    openedUrlRef.current = null
    setReceipt(null)
    setInputText('')
    setBusy(null)
  }, [epoch, session.kind, allowedNow, cancelReceiptRead])

  const start = async (integrationId: string) => {
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    streamRef.current?.abort('superseded')
    cancelReceiptRead()
    const ctrl = new AbortController()
    streamRef.current = ctrl
    openedUrlRef.current = null
    setInputText('')
    const mark: LoginBusy = `login:${integrationId}`
    setBusy(mark)
    optionsRef.current.onClearFailure()

    const isActive = () =>
      mountedRef.current && isEpochCurrent(startEpoch) && !ctrl.signal.aborted && streamRef.current === ctrl

    setReceipt(startingReceipt(integrationId))

    await streamSetupAccountLogin({
      integrationId,
      scope,
      signal: ctrl.signal,
      callbacks: {
        onStarted: (started) => {
          if (!isActive()) return
          setReceipt((cur) => {
            const base = cur ?? startingReceipt(integrationId)
            return {
              ...base,
              loginId: started.loginId || base.loginId,
              integrationId: started.integrationId || integrationId,
              status: started.status,
              accountRef: started.accountRef ?? base.accountRef,
              authentication: started.authentication ?? base.authentication,
              streaming: true,
            }
          })
        },
        onOutput: (_stream, text) => {
          if (!isActive()) return
          setReceipt((cur) => (cur ? { ...cur, outputTail: `${cur.outputTail}${text}`.slice(-2000) } : cur))
        },
        onScreen: (text) => {
          if (!isActive()) return
          setReceipt((cur) => (cur ? { ...cur, outputTail: text.slice(-2000) } : cur))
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
          if (!isActive()) return
          setReceipt((cur) => (cur ? { ...cur, inputReady: true } : cur))
        },
        onComplete: (done) => {
          if (!isActive()) return
          cancelReceiptRead()
          setReceipt((cur) => {
            const base = cur ?? startingReceipt(integrationId)
            return {
              ...base,
              loginId: done.loginId || base.loginId,
              integrationId: done.integrationId || integrationId,
              status: 'complete',
              accountRef: done.accountRef ?? base.accountRef,
              authentication: done.authentication ?? base.authentication,
              inputReady: false,
              streaming: false,
            }
          })
          optionsRef.current.onClearFailure()
          pushShellToast(`${integrationId} CLI OAuth 로그인이 완료되었습니다.`, 'success')
          optionsRef.current.onComplete(integrationId, done.accountRef ?? null)
        },
        onError: (message, failed) => {
          if (!isActive()) return
          if (failed) cancelReceiptRead()
          setReceipt((cur) => (cur
            ? {
                ...cur,
                loginId: failed?.loginId || cur.loginId,
                status: failed?.status ?? (cur.loginId ? cur.status : 'failed'),
                accountRef: failed?.accountRef ?? cur.accountRef,
                message,
                inputReady: false,
                streaming: false,
              }
            : null))
          optionsRef.current.onFailure(`${failed ? 'CLI OAuth 로그인 실패' : 'CLI OAuth 스트림 오류'}: ${message}`)
        },
      },
    })

    if (isActive()) {
      setBusy((cur) => (cur === mark ? null : cur))
      setReceipt((cur) => (cur ? { ...cur, streaming: false } : cur))
    }
  }

  const sendInput = async (input: { kind: 'text'; text: string } | { kind: 'key'; key: 'enter' }, failure: string) => {
    if (!receipt?.loginId) return false
    if (!optionsRef.current.allowed(authSession.peek())) return false
    const startEpoch = currentSessionEpoch()
    setBusy('login-input')
    const res = await sendSetupLoginInput(receipt.loginId, input, scope)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return false
    setBusy(null)
    if (!res.ok) {
      optionsRef.current.onFailure(`${failure}: ${res.error.message}`)
      return false
    }
    setReceipt((cur) => (cur ? { ...cur, inputReady: false } : cur))
    return true
  }

  const submitInput = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    const text = inputText.trim()
    if (!text) return
    if (await sendInput({ kind: 'text', text }, 'CLI 입력 전송 실패')) setInputText('')
  }

  const sendEnter = async () => {
    await sendInput({ kind: 'key', key: 'enter' }, 'Enter 키 전송 실패')
  }

  const cancel = async () => {
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const owner = streamRef.current
    if (receipt?.loginId) {
      await cancelSetupLogin(receipt.loginId, scope)
    }
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || streamRef.current !== owner) return
    owner?.abort('cancelled')
    cancelReceiptRead()
    setReceipt((cur) => (cur ? { ...cur, status: 'cancelled', streaming: false, inputReady: false } : cur))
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
    setReceipt((cur) => {
      if (!cur || cur.loginId !== loginId) return cur
      return {
        ...cur,
        status: typeof payload.status === 'string' ? payload.status : cur.status,
        accountRef: typeof payload.account_ref === 'string' ? payload.account_ref : cur.accountRef,
        authentication: typeof payload.authentication === 'string' ? payload.authentication : cur.authentication,
      }
    })
  }

  const dismiss = () => {
    streamRef.current?.abort('dismissed')
    setReceipt(null)
  }

  return { receipt, busy, inputText, setInputText, start, submitInput, sendEnter, cancel, refresh, dismiss }
}
