import { copyToClipboard } from '../components/common/copyable-code'
import { pushShellToast } from './shell-state'

/** Copies `text` and says so in a toast that names it by `label`. */
export async function copyWithToast(label: string, text: string): Promise<void> {
  if (await copyToClipboard(text)) pushShellToast(`${label} 복사됨`, 'success')
  else pushShellToast('클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'info')
}
