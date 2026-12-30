/**
 * One CLI OAuth login of a person's own account at a time
 * (계정 → 내 모델 계정), over /api/v1/setup/accounts/login*.
 *
 * The stream opens the provider's page once, shows its device code, and takes
 * the text or Enter key the CLI asks for. A sign-out, an account switch or a
 * lost permission ends the stream and drops what it showed.
 */

import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  authSession,
  cancelSetupLogin,
  currentSessionEpoch,
  isEpochCurrent,
  sendSetupLoginInput,
  sessionEpoch,
  readSetupLoginReceipt,
  type SetupLoginReceipt,
  streamSetupAccountLogin,
  type AuthSession,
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
  /** Whether this session may manage its own provider accounts. */
  readonly allowed: (session: AuthSession) => boolean
  readonly onFailure: (text: string) => void
  readonly onClearFailure: () => void
  /** A check may outlive the login panel. The owner signal protects the
   * panel's notices without cancelling an already submitted check. */
  readonly onComplete: (integrationId: string, accountRef: string | null, owner: AbortSignal) => void
}

interface ActiveLogin {
  readonly controller: AbortController
  controlsOpen: boolean
  stopping: boolean
  pending: { readonly draft: string | null } | null
}

export function useProviderLogin(options: ProviderLoginOptions): ProviderLogin {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const allowedNow = options.allowed(session)
  const [receipt, setReceipt] = useState<LoginReceipt | null>(null)
  const [busy, setBusy] = useState<LoginBusy | null>(null)
  const [cancelPending, setCancelPending] = useState(false)
  const [inputText, setInputText] = useState('')
  const opener = useRef<HTMLButtonElement | null>(null)
  const mountedRef = useRef(true)
  const streamRef = useRef<ActiveLogin | null>(null)
  const receiptReadRef = useRef<AbortController | null>(null)
  const openedUrlRef = useRef<string | null>(null)
  // The handlers change with each render of the surface; the stream's
  // callbacks read the latest ones.
  const optionsRef = useRef(options)
  optionsRef.current = options
  // The login whose completion the surface was told: the stream's frame and
  // a receipt read can both see it, and the surface hears it once.
  const terminalStatus = useRef<SetupLoginReceipt['status'] | null>(null)
  const completedLoginRef = useRef<string | null>(null)
  const reportComplete = (integrationId: string, accountRef: string | null, loginId: string) => {
    const owner = streamRef.current?.controller.signal
    if (!owner || owner.aborted || completedLoginRef.current === loginId) return
    completedLoginRef.current = loginId
    optionsRef.current.onComplete(integrationId, accountRef, owner)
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
    if (streamRef.current) {
      streamRef.current.controlsOpen = false
      streamRef.current.pending = null
    }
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
    const stream: ActiveLogin = { controller: new AbortController(), controlsOpen: false, stopping: false, pending: null }
    streamRef.current = stream
    terminalStatus.current = null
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
          if (!isActive() || !stream.controlsOpen) return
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
          if (!isActive() || !stream.controlsOpen) return
          setReceipt((cur) => (cur ? { ...cur, deviceCode: code } : cur))
        },
        onInputReady: () => {
          if (!isActive() || !stream.controlsOpen || !stream.pending) return
          const { draft } = stream.pending
          stream.pending = null
          if (draft !== null) setInputText((current) => current === draft ? '' : current)
          setBusy(mark)
          if (!stream.stopping) optionsRef.current.onClearFailure()
          setReceipt((cur) => (cur ? { ...cur, inputReady: true } : cur))
        },
        onComplete: (done) => {
          if (!isActive()) return
          finishControls()
          cancelReceiptRead()
          if (terminalStatus.current !== null) return
          terminalStatus.current = done.status
          setReceipt((cur) => receiptCompleted(cur, done, integrationId))
          optionsRef.current.onClearFailure()
          pushShellToast(`${integrationId} CLI OAuth 로그인이 완료되었습니다.`, 'success')
          reportComplete(done.integrationId, done.accountRef, done.loginId)
        },
        onError: (message, failed) => {
          if (!isActive()) return
          finishControls()
          if (failed) cancelReceiptRead()
          if (terminalStatus.current !== null) return
          if (failed) terminalStatus.current = failed.status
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
    if (!owner?.controlsOpen || owner.pending || owner.stopping || !receipt?.loginId || !receipt.inputReady || busy === 'login-input' || cancelPending) return
    if (!optionsRef.current.allowed(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const sent = { draft: input.kind === 'text' ? inputText : null }
    owner.pending = sent
    setBusy('login-input')
    setReceipt((cur) => (cur ? { ...cur, inputReady: false } : cur))
    optionsRef.current.onClearFailure()
    const res = await sendSetupLoginInput(receipt.loginId, input)
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || streamRef.current !== owner
      || !owner.controlsOpen || owner.pending !== sent) return
    setBusy(`login:${receipt.integrationId}`)
    if (res.kind === 'refused') {
      owner.pending = null
      setReceipt((cur) => (cur ? { ...cur, inputReady: true } : cur))
      if (!owner.stopping) optionsRef.current.onFailure(`${failure}: ${res.message}`)
    } else if (res.kind === 'unconfirmed' && !owner.stopping) {
      optionsRef.current.onFailure('입력 접수를 확인하지 못했습니다. 로그인 프로그램의 응답을 기다려 주세요.')
    }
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
    if (!owner?.controlsOpen || owner.stopping || !receipt?.loginId || cancelPending) return
    owner.stopping = true
    setCancelPending(true)
    optionsRef.current.onClearFailure()
    const res = await cancelSetupLogin(receipt.loginId)
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || streamRef.current !== owner || !owner.controlsOpen) return
    if (res.kind === 'refused') {
      owner.stopping = false
      setCancelPending(false)
      optionsRef.current.onFailure(`로그인 취소 실패: ${res.message}`)
      return
    }
    if (res.kind === 'unconfirmed') {
      optionsRef.current.onFailure('취소 요청의 접수 여부를 확인하지 못했습니다. 로그인 결과를 기다려 주세요.')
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
    const res = await readSetupLoginReceipt(
      { scope: 'personal', integrationId: receipt.integrationId }, receipt, { signal: read.signal },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || receiptReadRef.current !== read) return
    receiptReadRef.current = null
    if (!res.ok) {
      optionsRef.current.onFailure(`로그인 영수증 조회 실패: ${res.error.message}`)
      return
    }
    const payload = res.value
    if (terminalStatus.current !== null) return
    if (payload.status !== 'running') {
      terminalStatus.current = payload.status
      finishControls()
    }
    setReceipt((cur) => receiptRead(cur, payload))
    // The stream can drop after the server saved the login complete; the
    // read then finishes the login for the surface, as the frame would have.
    if (payload.status === 'complete') {
      optionsRef.current.onClearFailure()
      reportComplete(payload.integrationId, payload.accountRef, payload.loginId)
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
