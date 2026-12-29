// Clipboard helper — falls back to execCommand('copy') when navigator.clipboard
// is unavailable (e.g. http:// + non-localhost host where Clipboard API is gated).

export {
  useCopyFeedback,
  type CopyFeedbackState,
  type UseCopyFeedbackOptions,
  type UseCopyFeedbackResult,
} from './use-copy-feedback'

export async function copyToClipboard(text: string, container?: HTMLElement): Promise<boolean> {
  if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch {
      // fall through to execCommand fallback
    }
  }
  if (typeof document === 'undefined') return false
  const ta = document.createElement('textarea')
  ta.value = text
  ta.setAttribute('readonly', '')
  ta.style.position = 'absolute'
  ta.style.left = '-9999px'
  const previousFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null
  // Native modal dialogs make the rest of the document inert. A caller in
  // a dialog keeps the fallback selection inside that active dialog.
  const parent = container ?? document.body
  parent.appendChild(ta)
  ta.select()
  let ok = false
  try {
    ok = document.execCommand('copy')
  } catch {
    ok = false
  }
  parent.removeChild(ta)
  if (previousFocus?.isConnected) previousFocus.focus({ preventScroll: true })
  return ok
}
