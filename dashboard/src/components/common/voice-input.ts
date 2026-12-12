import { useCallback, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { requestMicrophone } from '../../lib/microphone'
import { LONG_RECORDING_MESSAGE, MAX_RECORDING_MS, recordingToWav } from '../../lib/voice-wav'
import { transcribeVoiceAudio } from '../../api/voice-transcribe'

type VoicePhase = 'idle' | 'requesting' | 'recording' | 'transcribing'

interface VoiceOperation {
  readonly epoch: number
  readonly abort: AbortController
  stream: MediaStream | null
  recorder: MediaRecorder | null
  timeout: ReturnType<typeof setTimeout> | null
  finishRequested: boolean
}

function releaseRecording(operation: VoiceOperation): void {
  if (operation.timeout !== null) {
    clearTimeout(operation.timeout)
    operation.timeout = null
  }
  const recorder = operation.recorder
  operation.recorder = null
  if (recorder) {
    recorder.ondataavailable = null
    recorder.onstop = null
    recorder.onerror = null
  }
  try {
    if (recorder && recorder.state !== 'inactive') recorder.stop()
  } finally {
    operation.stream?.getTracks().forEach(track => track.stop())
    operation.stream = null
  }
}

function microphoneError(cause: unknown): string {
  const name = cause instanceof Error ? cause.name : null
  switch (name) {
    case 'NotAllowedError': return '브라우저 설정에서 이 사이트의 마이크 권한을 허용하세요.'
    case 'NotFoundError': return '연결된 마이크를 찾지 못했습니다.'
    default: return cause instanceof Error ? `마이크를 열 수 없습니다. ${cause.message}` : '마이크를 열 수 없습니다.'
  }
}

/** The parent keys this control by the authorized draft scope. */
interface VoiceInputProps {
  /** Private controls can lose access before React removes the pane. */
  readonly signal?: AbortSignal
  readonly onTranscript: (text: string) => void
  readonly onActiveChange?: (active: boolean) => void
}

export function VoiceInput({ onTranscript, onActiveChange, signal }: VoiceInputProps) {
  const [phase, setPhase] = useState<VoicePhase>('idle')
  useLayoutEffect(() => { onActiveChange?.(phase !== 'idle') }, [onActiveChange, phase])
  const [error, setError] = useState<string | null>(null)
  const fileInput = useRef<HTMLInputElement>(null)
  const active = useRef<VoiceOperation | null>(null)

  const owns = (operation: VoiceOperation) => active.current === operation
    && isEpochCurrent(operation.epoch) && canAccessAdmin(authSession.peek())

  const begin = (initial: VoicePhase): VoiceOperation | null => {
    if (signal?.aborted || active.current || !canAccessAdmin(authSession.peek())) return null
    const operation = {
      epoch: currentSessionEpoch(), abort: new AbortController(),
      stream: null, recorder: null, timeout: null, finishRequested: false,
    }
    active.current = operation
    setPhase(initial)
    setError(null)
    return operation
  }

  const clear = useCallback(() => {
    const operation = active.current
    active.current = null
    if (operation) {
      operation.abort.abort()
      releaseRecording(operation)
    }
  }, [])

  useLayoutEffect(() => {
    signal?.addEventListener('abort', clear, { once: true })
    return () => {
      signal?.removeEventListener('abort', clear)
      clear()
    }
  }, [clear, signal])

  const finish = (operation: VoiceOperation, message: string | null = null) => {
    if (!owns(operation)) return
    clear()
    setPhase('idle')
    setError(message)
  }

  const transcribe = async (operation: VoiceOperation, file: Blob, recorded: boolean) => {
    if (!owns(operation)) return
    if (file.size === 0) {
      finish(operation, '전사할 오디오가 없습니다.')
      return
    }
    setPhase('transcribing')
    try {
      const audio = recorded ? await recordingToWav(file) : file
      if (!owns(operation)) return
      const result = await transcribeVoiceAudio(audio, audio.type || 'audio/webm', {
        signal: operation.abort.signal,
      })
      if (!owns(operation)) return
      if (!result.ok) {
        finish(operation, result.error.status === 413
          ? '오디오가 서버의 전사 용량 한도를 넘었습니다. 더 짧은 오디오를 사용해 주세요.'
          : result.error.message)
        return
      }
      const text = result.value.trim()
      if (text) onTranscript(text)
      finish(operation, text ? null : '인식된 음성이 없습니다.')
    } catch (cause) {
      finish(operation, cause instanceof Error ? cause.message : '오디오를 읽지 못했습니다.')
    }
  }

  const startRecording = async () => {
    if (typeof navigator.mediaDevices?.getUserMedia !== 'function'
        || typeof MediaRecorder === 'undefined') {
      setError(globalThis.isSecureContext === false
        ? '마이크 녹음은 HTTPS 또는 localhost에서 사용할 수 있습니다.'
        : '이 브라우저에서는 마이크 녹음을 사용할 수 없습니다.')
      return
    }
    const operation = begin('requesting')
    if (!operation) return
    try {
      const stream = await requestMicrophone()
      if (!owns(operation)) {
        // The browser permission prompt cannot be aborted.
        stream.getTracks().forEach(track => track.stop())
        return
      }
      operation.stream = stream
      const recorder = new MediaRecorder(stream)
      operation.recorder = recorder
      const chunks: Blob[] = []
      recorder.ondataavailable = event => {
        if (event.data.size > 0) chunks.push(event.data)
      }
      recorder.onstop = () => {
        releaseRecording(operation)
        if (!operation.finishRequested) {
          finish(operation, '마이크 녹음이 중단됐습니다.')
          return
        }
        void transcribe(operation, new Blob(chunks, { type: recorder.mimeType }), true)
      }
      recorder.onerror = () => finish(operation, '마이크 녹음 중 오류가 발생했습니다.')
      recorder.start()
      operation.timeout = setTimeout(() => {
        if (recorder.state === 'recording') finish(operation, LONG_RECORDING_MESSAGE)
      }, MAX_RECORDING_MS)
      setPhase('recording')
    } catch (cause) {
      finish(operation, microphoneError(cause))
    }
  }

  const stopRecording = () => {
    const operation = active.current
    if (!operation || !owns(operation) || operation.recorder?.state !== 'recording') return
    operation.finishRequested = true
    setPhase('transcribing')
    try {
      operation.recorder.stop()
    } catch (cause) {
      finish(operation, cause instanceof Error ? cause.message : '녹음을 마치지 못했습니다.')
    }
  }

  const handleFile = (event: ChangeEvent<HTMLInputElement>) => {
    const input = event.currentTarget
    const file = input.files?.[0]
    input.value = ''
    if (!file) return
    const operation = begin('transcribing')
    if (operation) void transcribe(operation, file, false)
  }

  return html`
    <input ref=${fileInput} type="file" accept="audio/*" hidden onChange=${handleFile} />
    <button type="button" className="btn-ghost" disabled=${phase === 'requesting' || phase === 'transcribing'}
      onClick=${phase === 'recording' ? stopRecording : () => void startRecording()}>
      ${phase === 'recording' ? '녹음 완료' : '마이크'}
    </button>
    ${phase !== 'idle' && html`
      <button type="button" className="btn-ghost" onClick=${() => { clear(); setPhase('idle') }}>취소</button>
      <span role="status">${phase === 'requesting' ? '마이크 여는 중…' : phase === 'recording' ? '녹음 중' : '전사 중…'}</span>
    `}
    <button type="button" className="btn-ghost" disabled=${phase !== 'idle'}
      onClick=${() => fileInput.current?.click()}>음성 파일 전사</button>
    ${error !== null && html`<span className="ap-error" role="alert">${error}</span>`}
  `
}
