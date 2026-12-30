import { authSession, canWriteWorkspaceContent, resolveWorkspaceUrl } from '../../core/auth'
import { DECLARATION_PATH, type DeclarationDocument } from '../runtime/addon-declaration'
import { readCreatedDeclaration, readDeclaration } from '../runtime/addon-declaration-api'
import { isRecord } from '../../lib/type-guards'
import type { CheckedDraft, PendingTrigger } from './patchbay-wizard-connect'
import { WIZARD_TRIGGER_CHOICES } from '../runtime/addon-trigger-choices'
import { inDirection, newDraft, type WizardDraft, type WizardInventory } from './patchbay-wizard-draft'

export interface WriteTicket {
  readonly choiceId: string | null
  readonly baseRevision: string | null
  readonly port: string | null
  readonly direction: 'inbound' | 'outbound' | null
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

export async function makeTriggerTicket(pending: PendingTrigger, checked: CheckedDraft): Promise<WriteTicket> {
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
    installationId: pending.installationId, runId: pending.runId, bindingId: checked.webhookId, revision,
    baseRevision: change.mode === 'save' ? change.from.sourceRevision : null,
    choiceId: checked.draft.choice.id, direction: checked.spec.direction,
    port: checked.spec.direction === 'inbound' ? checked.spec.outputId : checked.spec.actionId,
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
    return {
      fileName, sourcePath, installationId, runId, bindingId, revision,
      choiceId: typeof value.choiceId === 'string' ? value.choiceId : null,
      baseRevision: typeof value.baseRevision === 'string' ? value.baseRevision : null,
      port: typeof value.port === 'string' ? value.port : null,
      direction: value.direction === 'inbound' || value.direction === 'outbound' ? value.direction : null,
    }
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

export type TicketState = 'observed' | 'not_applied' | 'changed' | 'unknown'

/** An inventory may skip a file that has errors. Read the file even when
 * it has not appeared there. A generic 404 from a gateway proves nothing. */
export async function readTriggerFile(
  ticket: Pick<WriteTicket, 'fileName' | 'sourcePath' | 'installationId' | 'runId'>, inventory: WizardInventory,
): Promise<DeclarationDocument | 'changed' | 'unknown' | 'not_applied'> {
  const listed = inventory.declarations.filter(d => d.fileName === ticket.fileName || d.installationId === ticket.installationId)
  if (listed.length > 1 || listed.some(d => d.fileName !== ticket.fileName)) return 'changed'
  const path = ticket.sourcePath ?? listed[0]?.sourcePath
  const read = path ? await readDeclaration(path) : await readCreatedDeclaration(ticket.fileName)
  if (!read.ok) {
    if (read.error.status !== 404 || read.error.code !== 'not_found') return 'unknown'
    if (ticket.sourcePath !== null) return 'changed'
    return 'not_applied'
  }
  const doc = read.value
  if (doc.fileName !== ticket.fileName || doc.installationId !== ticket.installationId
    || doc.runId !== ticket.runId || doc.messages.length !== 0) return 'changed'
  return doc
}

export async function observeTriggerTicket(ticket: WriteTicket, inventory: WizardInventory): Promise<TicketState> {
  const doc = await readTriggerFile(ticket, inventory)
  if (typeof doc === 'string') return doc
  if (ticket.sourcePath !== null && doc.sourceRevision === ticket.baseRevision) return 'not_applied'
  if (ticket.revision === null) return 'unknown'
  return doc.sourceRevision === ticket.revision && doc.enabled === true
    && doc.webhookPorts?.some(binding => binding.id === ticket.bindingId
      && (ticket.port === null || binding.port === ticket.port)
      && (ticket.direction === null || binding.direction === ticket.direction)) === true
    ? 'observed' : 'changed'
}

/** Restoring a target is never permission to write. A fresh form generates
 * its own keys and requires the operator to enter any destination again. */
export function draftForTicket(ticket: WriteTicket, inventory: WizardInventory): WizardDraft | null {
  const choice = WIZARD_TRIGGER_CHOICES.find(item => item.id === ticket.choiceId)
  if (!choice || !ticket.direction || !ticket.port) return null
  const existing = ticket.sourcePath === null ? null : inventory.open.find(d =>
    d.installationId === ticket.installationId && d.fileName === ticket.fileName
      && d.sourcePath === ticket.sourcePath && d.sourceRevision === ticket.baseRevision)
  if (existing === undefined || (existing === null && ticket.fileName !== ticket.installationId + '.toml')) return null
  return {
    ...inDirection(newDraft(choice, existing), ticket.direction, existing),
    bindingId: ticket.bindingId, port: ticket.port,
    retry: { mode: existing === null ? 'create' : 'save', id: ticket.installationId },
    notice: '이전 요청의 파일과 연결을 선택했습니다. 키와 세부 설정은 다시 확인한 뒤 저장하세요.',
  }
}
