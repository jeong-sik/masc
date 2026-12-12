import {
  authSession, canAccessAdmin, currentSessionEpoch, getActiveCsrfToken,
  isEpochCurrent, resolveWorkspaceUrl, sessionEpoch,
} from '../core/auth'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'

/** The operator transcription endpoint accepts the audio bytes as the entire request body. */
export async function transcribeVoiceAudio(
  audioBytes: ArrayBuffer | Blob | Uint8Array,
  mimeType: string,
  opts: { readonly signal?: AbortSignal; readonly fetchImpl?: typeof fetch } = {},
): Promise<Result<string, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessAdmin(curSession)) {
    return err({
      kind: 'forbidden',
      status: null,
      code: 'admin_only',
      message: '음성 전사(/api/v1/voice/transcribe)는 관리자 전용입니다.',
      retryable: false,
    })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const controller = new AbortController()
  const onAbort = () => controller.abort(opts.signal?.reason)
  if (opts.signal) {
    if (opts.signal.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: 'Aborted', retryable: false })
    }
    opts.signal.addEventListener('abort', onAbort, { once: true })
  }
  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch) controller.abort('epoch_stale')
  })

  const headers: Record<string, string> = {
    Accept: 'application/json',
    'Content-Type': mimeType && mimeType.trim() ? mimeType.trim() : 'audio/webm',
  }
  const csrf = getActiveCsrfToken()
  if (csrf) headers['x-masc-csrf-token'] = csrf

  try {
    const bodyInit: BodyInit = audioBytes instanceof Uint8Array
      ? new Uint8Array(audioBytes)
      : audioBytes
    const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/voice/transcribe'), {
      method: 'POST',
      credentials: 'same-origin',
      headers,
      body: bodyInit,
      signal: controller.signal,
    })
    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false })
    }
    const raw: unknown = await res.json().catch(() => null)
    if (!res.ok) {
      const msg = isRecord(raw) && typeof raw.error === 'string' ? raw.error : `HTTP ${res.status}`
      return err({ kind: res.status >= 500 ? 'server' : 'validation', status: res.status, code: null, message: msg, retryable: res.status >= 500 })
    }
    const text = isRecord(raw) && typeof raw.text === 'string'
      ? raw.text
      : isRecord(raw) && typeof raw.transcript === 'string'
        ? raw.transcript
        : ''
    return ok(text)
  } catch (cause) {
    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false, cause })
    }
    return err({
      kind: controller.signal.aborted ? 'aborted' : 'network',
      status: null,
      code: null,
      message: cause instanceof Error ? cause.message : String(cause),
      retryable: !controller.signal.aborted,
      cause,
    })
  } finally {
    unsubEpoch()
    opts.signal?.removeEventListener('abort', onAbort)
  }
}
