// A missing reply may mean the message was saved. Remember that fact before
// calling confirm. Never write the draft, token or trace to browser storage.
export type BroadcastAttempt = { readonly key: string }
const attempts = new Map<string, BroadcastAttempt>()

export function broadcastKey(account: string, workspace: string): string {
  return 'masc:broadcast:pending:' + JSON.stringify([account, workspace])
}

export function pendingBroadcast(key: string): BroadcastAttempt | undefined {
  const current = attempts.get(key)
  if (current) return current
  try {
    if (sessionStorage.getItem(key) === null) return
  } catch {
    return
  }
  const recovered = { key }
  attempts.set(key, recovered)
  return recovered
}

export function beginBroadcast(key: string): BroadcastAttempt | undefined {
  if (pendingBroadcast(key)) return
  const attempt = { key }
  attempts.set(key, attempt)
  try { sessionStorage.setItem(key, '1') } catch { /* Keep the in-memory guard. */ }
  return attempt
}

export function finishBroadcast(attempt: BroadcastAttempt) {
  if (attempts.get(attempt.key) !== attempt) return
  attempts.delete(attempt.key)
  try { sessionStorage.removeItem(attempt.key) } catch { /* The marker may reappear after reload. */ }
}
