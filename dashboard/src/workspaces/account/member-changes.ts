import { signal } from '@preact/signals-react'
import { sessionEpoch } from '../../core/auth'

export type Recheck = 'member' | 'permissions' | 'credentials'
type Check = { readonly stage: 'checking'; readonly need: Recheck }
type Change = Check | { readonly stage: 'sending' }

// A request can outlive the view that sent it. Nothing goes to storage.
// The object identity binds a completion (including a late reread) to
// exactly one attempt in one session.
const changes = signal<ReadonlyMap<string, Change>>(new Map())
const refresh = signal(0)
sessionEpoch.subscribe(() => { changes.value = new Map() })

export function memberChanges() {
  return changes.value
}

export function subscribeMemberReads(reload: () => Promise<void>) {
  // The first notification on mount also checks results that arrived away.
  return refresh.subscribe(() => { void reload() })
}

function replace(userId: string, current: Change, next?: Check) {
  if (changes.peek().get(userId) !== current) return
  const updated = new Map(changes.peek())
  if (next) updated.set(userId, next)
  else updated.delete(userId)
  changes.value = updated
  if (next) refresh.value = refresh.peek() + 1
}

export function beginMemberChange(userId: string) {
  if (changes.peek().has(userId)) return null
  const change: Change = { stage: 'sending' }
  changes.value = new Map(changes.peek()).set(userId, change)
  return (need?: Recheck) => replace(userId, change, need ? { stage: 'checking', need } : undefined)
}

export function checksBeforeRead() {
  return [...changes.peek()].flatMap(([userId, current]) => current.stage === 'checking'
    ? [{ userId, need: current.need, finish: () => replace(userId, current) }]
    : [])
}
