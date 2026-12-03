import { signal, type Signal } from '@preact/signals'
import { useEffect, useMemo } from 'preact/hooks'
import { revokeComposerPreviews, type ComposerAttachmentItem } from '../../components/attachments/attachment-composer'
import type { AuthSession } from '../../core/auth'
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

/** A draft belongs to its mounted owner. The workspace holds it across Chat and Wardrobe only. */
export function useKeeperChatDraft(scope: string | null, shared?: KeeperChatDraft): KeeperChatDraft {
  const draft = useMemo(() => shared ?? {
    text: signal(''), attachments: signal<readonly ComposerAttachmentItem[]>([]), focusOnOpen: false,
  }, [scope, shared])
  useEffect(() => () => {
    if (!shared) revokeComposerPreviews(draft.attachments.peek())
  }, [draft, shared])
  return draft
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
