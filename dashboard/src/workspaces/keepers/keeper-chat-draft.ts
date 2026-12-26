import { signal, type Signal } from '@preact/signals-react'
import { revokeComposerPreviews, type ComposerAttachmentItem } from '../../components/attachments/attachment-composer'
import type { AuthSession } from '../../core/auth'
import { holdUnsaved } from '../../core/unsaved'
import { canAccessKeeperChat, keeperOwnershipKey } from './keeper-access'
import type { KeeperRosterItem } from './types'

export interface KeeperChatDraft {
  readonly text: Signal<string>
  readonly attachments: Signal<readonly ComposerAttachmentItem[]>
  focusOnOpen: boolean
}

export function keeperChatDraftScope(keeper: KeeperRosterItem | null, session: AuthSession, epoch: number): string | null {
  if (!keeper || session.kind !== 'signed_in' || !canAccessKeeperChat(keeper.ownership, session)) return null
  return JSON.stringify([epoch, session.workspaceId, session.accountId, keeper.name, keeperOwnershipKey(keeper.ownership)])
}

const drafts = new Map<string, KeeperChatDraft>()

holdUnsaved({
  isHeld: () => [...drafts.values()].some(({ text, attachments }) =>
    text.peek().trim() !== '' || attachments.peek().length > 0),
  forget: () => {
    for (const { attachments } of drafts.values()) revokeComposerPreviews(attachments.peek())
    drafts.clear()
  },
})

/**
 * The message being written in `scope`. It waits while its composer is away: on another tab, Keeper or screen, and
 * while the roster is read again, which a server that started again makes the page do. Nothing is kept without a scope.
 */
export function keeperChatDraft(scope: string | null): KeeperChatDraft {
  const kept = scope === null ? undefined : drafts.get(scope)
  if (kept) return kept
  const draft: KeeperChatDraft = {
    text: signal(''), attachments: signal<readonly ComposerAttachmentItem[]>([]), focusOnOpen: false,
  }
  if (scope !== null) drafts.set(scope, draft)
  return draft
}

/** The Keeper of `scope` is deleted, so nobody can send or discard its message any more. */
export function forgetKeeperChatDraft(scope: string | null): void {
  const draft = scope === null ? undefined : drafts.get(scope)
  if (scope === null || !draft) return
  revokeComposerPreviews(draft.attachments.peek())
  drafts.delete(scope)
}

export function prepareWardrobeRequest(draft: KeeperChatDraft, request: string): void {
  const text = draft.text.peek()
  // Keep the first line addressed to this Keeper even when the old draft starts with /btw.
  if (text.split('\n')[0]?.trim() !== request) {
    const previous = text.split('\n').filter(line => line.trim() !== request).join('\n')
    draft.text.value = previous ? request + '\n\n' + previous : request
  }
  draft.focusOnOpen = true
}
