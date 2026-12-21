import { useCallback, useEffect, useRef, useState } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { pushShellToast } from '../../shell/shell-state'

const COPY_CONFIRM_MS = 1500
export const COPY_CONFIG_KEY_FAILURE_MESSAGE = '클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.'

/**
 * Copies a config key path via `copyToClipboard` and only shows the transient
 * confirmation state when the clipboard write actually succeeds.
 */
export function useCopyConfigKey() {
  const [copiedKey, setCopiedKey] = useState<string | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    }
  }, [])

  const copyConfigKey = useCallback(async (fullKey: string): Promise<boolean> => {
    const ok = await copyToClipboard(fullKey)
    if (!mountedRef.current) return ok
    if (!ok) {
      pushShellToast(COPY_CONFIG_KEY_FAILURE_MESSAGE, 'info')
      return false
    }
    setCopiedKey(fullKey)
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      if (mountedRef.current) setCopiedKey(null)
    }, COPY_CONFIRM_MS)
    return true
  }, [])

  return { copiedKey, copyConfigKey }
}
