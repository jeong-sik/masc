import { useSettled } from '../../lib/settled-press'
import { pushShellToast } from '../../shell/shell-state'

/** Sends what the reader decided about `shown`. A press made right after `shown` changed was aimed at what stood there before: it sends nothing, and a notice says so. */
export function useSettledDecision(shown: string): (send: () => void | Promise<void>) => void {
  const settled = useSettled(shown)
  return (send) => {
    if (settled()) void send()
    else pushShellToast('요청이 방금 바뀌어 누른 것을 받지 않았습니다. 확인하고 다시 누르세요.', 'warning')
  }
}
