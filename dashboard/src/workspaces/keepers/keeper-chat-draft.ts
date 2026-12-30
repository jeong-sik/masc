import { signal, type Signal } from '@preact/signals-react'
import { revokeComposerPreviews, type ComposerAttachmentItem } from '../../components/attachments/attachment-composer'
import { createLocalPreviewUrl } from '../../components/attachments/validation'
import type { AuthSession } from '../../core/auth'
import { holdUnsaved } from '../../core/unsaved'
import { canAccessKeeperChat, keeperOwnershipKey } from './keeper-access'
import type { KeeperRosterItem } from './types'

/** A message that is not on its way any more, as it was written. */
interface UnsentMessage {
  readonly operationId: string
  readonly text: string
  readonly attachments: readonly ComposerAttachmentItem[]
  /** Why it did not go out. Null for one that its writer cancelled. */
  readonly reason: string | null
}

export interface KeeperChatDraft {
  readonly text: Signal<string>
  readonly attachments: Signal<readonly ComposerAttachmentItem[]>
  /** Why what is written has not gone out. */
  readonly problem: Signal<string | null>
  /** Messages that came back while another one was being written. */
  readonly unsent: Signal<readonly UnsentMessage[]>
  /** The message that came back to the box, as it was put there. */
  returned: Omit<UnsentMessage, 'reason'> | null
  focusOnOpen: boolean
  /** The question being written beside the conversation. It stays when its box closes. */
  readonly sideQuestion: Signal<string>
  /** The question that came back to its box, as it was sent, while its request can still be answered. */
  returnedQuestion: { readonly operationId: string; readonly message: string } | null
  readonly isSideOpen: Signal<boolean>
  /** The person opened the side box, so what is typed next goes there. */
  focusSideOnOpen: boolean
}

export function keeperChatDraftScope(keeper: KeeperRosterItem | null, session: AuthSession, epoch: number): string | null {
  if (!keeper || session.kind !== 'signed_in' || !canAccessKeeperChat(keeper.ownership, session)) return null
  return JSON.stringify([epoch, session.workspaceId, session.accountId, keeper.name, keeperOwnershipKey(keeper.ownership)])
}

const drafts = new Map<string, KeeperChatDraft>()

holdUnsaved({
  isHeld: () => [...drafts.values()].some((draft) =>
    !isBoxEmpty(draft) || draft.unsent.peek().length > 0 || draft.sideQuestion.peek().trim() !== ''),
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
    text: signal(''),
    attachments: signal<readonly ComposerAttachmentItem[]>([]),
    problem: signal<string | null>(null),
    unsent: signal<readonly UnsentMessage[]>([]),
    returned: null,
    focusOnOpen: false,
    sideQuestion: signal(''),
    returnedQuestion: null,
    isSideOpen: signal(false),
    focusSideOnOpen: false,
  }
  if (scope !== null) drafts.set(scope, draft)
  return draft
}

/** Capture only the draft present at confirmation. Messages returned to the
 * composer or edits made while a deletion is in progress must survive. */
export function captureDraftForDeletion(scope: string | null): () => void {
  const draft = scope === null ? undefined : drafts.get(scope)
  if (scope === null || !draft) return () => {}
  const text = draft.text.peek()
  const attachments = draft.attachments.peek()
  const unsent = draft.unsent.peek()
  const question = draft.sideQuestion.peek()
  const returned = draft.returned
  const returnedQuestion = draft.returnedQuestion
  return () => {
    if (drafts.get(scope) !== draft || draft.text.peek() !== text
      || draft.attachments.peek() !== attachments || draft.unsent.peek() !== unsent
      || draft.sideQuestion.peek() !== question || draft.returned !== returned
      || draft.returnedQuestion !== returnedQuestion) return
    revokeComposerPreviews(attachments)
    drafts.delete(scope)
  }
}

function isBoxEmpty({ text, attachments }: KeeperChatDraft): boolean {
  return text.peek().trim() === '' && attachments.peek().length === 0
}

/**
 * Takes a message back to its box. It waits beside the box while something else is written there:
 * text that changes under the hand that types it breaks the syllable being composed.
 */
export function returnMessage(draft: KeeperChatDraft, message: UnsentMessage): void {
  if (isBoxEmpty(draft)) writeAgain(draft, message)
  else draft.unsent.value = [...draft.unsent.peek(), message]
}

/** Puts the message in the box, in front of what is written there. */
export function writeAgain(draft: KeeperChatDraft, message: UnsentMessage): void {
  const isAlone = isBoxEmpty(draft)
  const text = isAlone ? message.text : [message.text, draft.text.peek()].filter(Boolean).join('\n\n')
  // The server refuses a message that has one file twice.
  const inBox = new Set(draft.attachments.peek().map((item) => item.ref?.attachment_id))
  const missing = message.attachments.filter((item) => item.ref === null || !inBox.has(item.ref.attachment_id))
  // Its previews were let go when it went out.
  const files = missing.map((item) => item.file === null
    ? item
    : { ...item, previewUrl: createLocalPreviewUrl(item.file, item.mimeType) })
  const attachments = [...files, ...draft.attachments.peek()]
  discardUnsent(draft, message)
  draft.text.value = text
  draft.attachments.value = attachments
  draft.problem.value = message.reason
  // The server does not run a cancelled request again, so that message goes out as another one.
  const isSameRequest = isAlone && message.reason !== null
  draft.returned = isSameRequest ? { operationId: message.operationId, text, attachments } : null
}

/** What the person typed. A message written in an empty box is a new one, also when it says what the last one said. */
export function typeMessage(draft: KeeperChatDraft, text: string): void {
  draft.text.value = text
  draft.problem.value = null
  if (isBoxEmpty(draft)) draft.returned = null
}

/** The same for a question beside the conversation. */
export function typeSideQuestion(draft: KeeperChatDraft, question: string): void {
  draft.sideQuestion.value = question
  if (question.trim() === '') draft.returnedQuestion = null
}

export function discardUnsent(draft: KeeperChatDraft, message: UnsentMessage): void {
  draft.unsent.value = draft.unsent.peek().filter((waiting) => waiting !== message)
}

/**
 * The request a message that came back went out as, while it is in the box unchanged. The server records a request
 * once, so sending it again as the same request cannot post twice a message the server has after all.
 */
export function returnedOperationId({ returned, text, attachments }: KeeperChatDraft): string | null {
  return returned?.text === text.peek() && returned.attachments === attachments.peek() ? returned.operationId : null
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
