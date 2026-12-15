import { useEffect, useRef, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiMutate } from '../../core/transport'

export const commonCheckIssues = {
  disabled: '설정에서 연결을 켠 뒤 다시 점검하세요.',
  changed: '점검 중 설정이나 계정이 바뀌었습니다. 새로고침한 뒤 다시 점검하세요.',
  rate_limited: '서비스의 요청 한도에 도달했습니다. 잠시 뒤 다시 점검하세요.',
  unavailable: '서비스에 연결할 수 없습니다. 네트워크와 서비스 상태를 확인하세요.',
} as const

type Progress<T> = { kind: 'idle' | 'checking' | 'error' } | { kind: 'done'; value: T }

// Mount one instance per target and revision. Only the operator starts the
// POST. Never reuse a previous result across sessions or a selection change.
export function useConnectionCheck<T>(path: string, target: unknown, decode: (raw: unknown) => T) {
  const [progress, setProgress] = useState<Progress<T>>({ kind: 'idle' })
  const flight = useRef<AbortController | null>(null)
  useEffect(() => () => {
    flight.current?.abort()
    flight.current = null
  }, [])

  const run = async () => {
    if (flight.current || !canManageWorkspaceContent(authSession.peek())) return
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    const current = () => flight.current === controller && !controller.signal.aborted && isEpochCurrent(epoch)
    flight.current = controller
    setProgress({ kind: 'checking' })
    try {
      const response = await apiMutate('POST', path, target, {
        signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode,
      })
      if (current()) setProgress(response.ok ? { kind: 'done', value: response.value } : { kind: 'error' })
    } catch {
      if (current()) setProgress({ kind: 'error' })
    } finally {
      if (flight.current === controller) flight.current = null
    }
  }

  return { progress, run }
}
