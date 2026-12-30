import { authSession, canWriteWorkspaceContent, resolveWorkspaceUrl } from '../../core/auth'
import { DECLARATION_PATH } from '../runtime/addon-declaration'
import { readDeclaration } from '../runtime/addon-declaration-api'
import { isRecord } from '../../lib/type-guards'
import type { PendingTrigger } from './patchbay-wizard-connect'
import type { WizardInventory } from './patchbay-wizard-draft'

export interface WriteTicket {
  readonly choiceId: string
  readonly baseRevision: string | null
  readonly fileName: string
  readonly sourcePath: string | null
  readonly installationId: string
  readonly runId: string
  readonly bindingId: string
  readonly revision: string | null
}

export function triggerTicketKey(): string | null {
  const session = authSession.peek()
  return session.kind === 'signed_in' && canWriteWorkspaceContent(session)
    ? 'masc.patchbay.trigger-write.' + JSON.stringify([
      resolveWorkspaceUrl(DECLARATION_PATH), session.workspaceId, session.accountId,
    ])
    : null
}

export async function makeTriggerTicket(pending: PendingTrigger, bindingId: string, choiceId: string): Promise<WriteTicket> {
  const { change } = pending
  let revision: string | null = null
  try {
    const data = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(change.sourceText))
    revision = Array.from(new Uint8Array(data), byte => byte.toString(16).padStart(2, '0')).join('')
  } catch {
    // An unidentified result stays pending when a digest is unavailable.
  }
  return {
    choiceId, baseRevision: change.mode === 'save' ? change.from.sourceRevision : null,
    fileName: change.mode === 'create' ? change.fileName : change.from.fileName,
    sourcePath: change.mode === 'save' ? change.from.sourcePath : null,
    installationId: pending.installationId, runId: pending.runId, bindingId, revision,
  }
}

export function readTriggerTicket(key: string | null): WriteTicket | null {
  if (key === null) return null
  try {
    const value: unknown = JSON.parse(sessionStorage.getItem(key) ?? 'null')
    if (!isRecord(value)) return null
    const { fileName, sourcePath, installationId, runId, bindingId, revision } = value
    if (typeof fileName !== 'string' || typeof installationId !== 'string'
      || typeof runId !== 'string' || typeof bindingId !== 'string'
      || (sourcePath !== null && typeof sourcePath !== 'string')
      || (revision !== null && (typeof revision !== 'string' || !/^[0-9a-f]{64}$/.test(revision)))) return null
    const choiceId = typeof value.choiceId === 'string' ? value.choiceId : ''
    const baseRevision = typeof value.baseRevision === 'string' ? value.baseRevision : null
    return { fileName, sourcePath, installationId, runId, bindingId, revision, choiceId, baseRevision }
  } catch {
    return null
  }
}

export function keepTriggerTicket(key: string | null, ticket: WriteTicket | null): void {
  if (key === null) return
  try {
    if (ticket === null) sessionStorage.removeItem(key)
    else sessionStorage.setItem(key, JSON.stringify(ticket))
  } catch {
    // A same-page remount can still use the in-memory recovery state.
  }
}

export async function observeTriggerTicket(
  ticket: WriteTicket, inventory: WizardInventory, refreshId?: number,
): Promise<'observed' | 'not_applied' | 'changed' | 'unknown'> {
  const listed = inventory.declarations.filter(declaration =>
    declaration.fileName === ticket.fileName || declaration.installationId === ticket.installationId,
  )
  if (listed.length > 1) return 'changed'
  const path = ticket.sourcePath ?? listed[0]?.sourcePath
  if (!path) {
    return !inventory.loading && inventory.read?.complete === true
      && refreshId !== undefined && inventory.read.id >= refreshId ? 'not_applied' : 'unknown'
  }
  const read = await readDeclaration(path)
  if (!read.ok) return 'unknown'
  const doc = read.value
  if (doc.fileName !== ticket.fileName || doc.installationId !== ticket.installationId || doc.runId !== ticket.runId) {
    return 'changed'
  }
  if (doc.sourceRevision === ticket.revision && doc.messages.length === 0 && doc.enabled === true
    && doc.webhookPorts?.some(binding => binding.id === ticket.bindingId)) return 'observed'
  if (doc.sourceRevision === ticket.baseRevision) return 'not_applied'
  return ticket.revision === null ? 'unknown' : 'changed'
}
