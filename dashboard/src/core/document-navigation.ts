// A page can still be visible when WebKit stops accepting new reads.
// beforeunload can be cancelled. Once pagehide fires, only pageshow brings
// this document back, including a restore from the back/forward cache.
type Phase = 'active' | 'leaving' | 'away'

let phase: Phase = 'active'
const readers = new Set<{ readonly resume: (() => void) | undefined }>()
let events: AbortController | null = null

export function documentIsLeaving(): boolean {
  return phase !== 'active'
}

function resumeDocument(): void {
  if (phase === 'active') return
  phase = 'active'
  for (const reader of readers) reader.resume?.()
}

/** A cancelled navigation need not fire pageshow. The live stream or a
 *  person interacting with the same page can confirm that it stayed. */
export function confirmDocumentActivity(): void {
  if (phase === 'leaving') resumeDocument()
}

/** Keep the departure state across stream disconnects while another reader
 *  still has work in this document. */
export function watchDocumentNavigation(resume?: () => void): () => void {
  const reader = { resume }
  readers.add(reader)
  if (events === null && typeof window !== 'undefined') {
    events = new AbortController()
    const { signal } = events
    window.addEventListener('beforeunload', () => {
      if (phase === 'active') phase = 'leaving'
    }, { signal })
    window.addEventListener('pagehide', () => { phase = 'away' }, { signal })
    window.addEventListener('pageshow', resumeDocument, { signal })
    window.addEventListener('pointerdown', confirmDocumentActivity, { signal, capture: true })
    window.addEventListener('keydown', confirmDocumentActivity, { signal, capture: true })
  }
  return () => {
    if (!readers.delete(reader) || readers.size > 0) return
    events?.abort()
    events = null
    phase = 'active'
  }
}
