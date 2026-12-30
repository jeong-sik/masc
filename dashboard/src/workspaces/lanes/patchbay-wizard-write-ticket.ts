import { authSession, canWriteWorkspaceContent, resolveWorkspaceUrl } from '../../core/auth'
import { DECLARATION_PATH } from '../runtime/addon-declaration'
import { readDeclaration } from '../runtime/addon-declaration-api'
import { isRecord } from '../../lib/type-guards'
import type { PendingTrigger } from './patchbay-wizard-connect'
import type { WizardInventory } from './patchbay-wizard-draft'

interface WriteTicket {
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

export async function makeTriggerTicket(pending: PendingTrigger, bindingId: string): Promise<WriteTicket> {
  const { change } = pending
  let revision: string | null = null
  try {
    const data = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(change.sourceText))
    revision = Array.from(new Uint8Array(data), byte => byte.toString(16).padStart(2, '0')).join('')
  } catch {
    // An unidentified result stays pending when a digest is unavailable.
  }
  return {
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
    return { fileName, sourcePath, installationId, runId, bindingId, revision }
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

export async function observeTriggerTicket(ticket: WriteTicket, inventory: WizardInventory): Promise<boolean> {
  const path = ticket.sourcePath ?? inventory.declarations.find(declaration =>
    declaration.fileName === ticket.fileName && declaration.installationId === ticket.installationId,
  )?.sourcePath
  if (!path || ticket.revision === null) return false
  const read = await readDeclaration(path)
  if (!read.ok) return false
  const doc = read.value
  return doc.fileName === ticket.fileName && doc.installationId === ticket.installationId
    && doc.runId === ticket.runId && doc.sourceRevision === ticket.revision
    && doc.messages.length === 0 && doc.enabled === true
    && doc.webhookPorts?.some(binding => binding.id === ticket.bindingId) === true
}
