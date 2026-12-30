import type {
  DraftAnchor, DraftDiscussionCommand, DraftDiscussionResponse, DraftFullView,
  DraftMentionReceipt, DraftReply, DraftTarget, DraftThread, InlineSpan,
} from './artifact-drafts'
import { isRecord } from '../lib/type-guards'
import { isCanonicalUuidV7 } from '../lib/uuid'

export interface DiscussionSubmission {
  readonly target: DraftTarget
  readonly request: { readonly id: string; readonly command: DraftDiscussionCommand }
}

function sameAnchor(expected: DraftAnchor, actual: unknown): boolean {
  return isRecord(actual) && expected.block === actual.block && expected.quote === actual.quote
    && expected.prefix === actual.prefix && expected.suffix === actual.suffix
}

function sameBody(expected: string, eventBody: unknown, message: DraftThread | DraftReply): boolean {
  if (message.body_text !== expected || !Array.isArray(eventBody) || message.body.length !== eventBody.length) return false
  let text = ''
  for (const [i, span] of message.body.entries()) {
    const item: unknown = eventBody[i]
    if (!isRecord(item) || item.kind !== span.kind) return false
    if (span.kind === 'text') {
      if (span.text !== item.text) return false
      text += span.text
    } else {
      if (span.keeper !== item.keeper) return false
      text += '@' + span.keeper
    }
  }
  return text === expected
}

// A recorded message survives a delivery lookup failure. Only show delivery
// evidence shared by the event, its thread and this call's delivery report.
function deliveriesFor(
  spans: readonly InlineSpan[],
  eventMentions: readonly unknown[],
  recorded: readonly DraftMentionReceipt[],
  reported: readonly (DraftMentionReceipt | null)[],
): DraftMentionReceipt[] | null {
  const recipients = new Set(spans.flatMap(span => span.kind === 'mention' ? [span.keeper] : []))
  if (recipients.size !== eventMentions.length || recorded.length !== recipients.size) return null
  const events = new Map<string, string>()
  for (const item of eventMentions) {
    if (!isRecord(item) || typeof item.keeper !== 'string' || typeof item.request_id !== 'string'
      || !item.request_id.trim() || !recipients.delete(item.keeper) || events.has(item.request_id)) return null
    events.set(item.request_id, item.keeper)
  }
  const reports = new Map<string, DraftMentionReceipt>()
  const complete = reported.length === recorded.length && reported.every(item => {
    if (!item || reports.has(item.request_id) || events.get(item.request_id) !== item.keeper) return false
    reports.set(item.request_id, item)
    return true
  })
  const deliveries: DraftMentionReceipt[] = []
  for (const item of recorded) {
    if (events.get(item.request_id) !== item.keeper) return null
    events.delete(item.request_id)
    const report = reports.get(item.request_id)?.delivery
    const confirmed = complete && report && item.delivery?.kind === report.kind && item.delivery.reason === report.reason
    deliveries.push(confirmed ? item : { ...item, delivery: null })
  }
  return deliveries
}

export function confirmDiscussion(
  submitted: DiscussionSubmission,
  view: DraftFullView,
  event: unknown,
  replayed: unknown,
  reported: readonly (DraftMentionReceipt | null)[],
): DraftDiscussionResponse | null {
  const { id, command } = submitted.request
  if (view.target.artifact_id !== submitted.target.artifact_id || view.target.generation !== submitted.target.generation
    || !isCanonicalUuidV7(id) || id === view.next_request_id || typeof replayed !== 'boolean'
    || !isRecord(event) || event.event_kind !== 'command' || !isRecord(event.request) || event.request.id !== id
    || typeof event.actor !== 'string' || !event.actor.trim() || typeof event.at !== 'string' || !event.at.trim()
    || !Array.isArray(event.mentions)) return null
  const accepted = event.request.command
  if (!isRecord(accepted) || accepted.kind !== command.kind) return null
  if (command.kind !== 'comment' && accepted.thread_id !== command.thread_id) return null
  if (command.kind !== 'accept' && event.applied_revision !== undefined) return null
  const threadId = command.kind === 'comment' ? id : command.thread_id
  const matches = view.threads.filter(thread => thread.id === threadId)
  const thread = matches[0]
  if (!thread || matches.length !== 1) return null

  let updated = thread
  let mentions: DraftMentionReceipt[] = []
  if (command.kind === 'comment' || command.kind === 'reply') {
    const reply = command.kind === 'reply' ? thread.replies.filter(item => item.id === id) : []
    const message = command.kind === 'comment' ? thread : reply[0]
    if (!message || !sameBody(command.body, accepted.body, message)) return null
    if (command.kind === 'comment') {
      if (!sameAnchor(command.anchor, accepted.anchor) || !sameAnchor(command.anchor, thread.anchor)
        || command.proposal !== accepted.proposal || (command.proposal ?? null) !== thread.proposal
        || event.actor !== thread.author || event.at !== thread.created_at) return null
    } else if (reply.length !== 1 || event.actor !== reply[0]?.actor || event.at !== reply[0]?.at) return null
    const checked = deliveriesFor(message.body, event.mentions, message.mentions, reported)
    if (!checked) return null
    mentions = checked
    updated = command.kind === 'comment'
      ? { ...thread, mentions }
      : { ...thread, replies: thread.replies.map(item => item.id === id ? { ...item, mentions } : item) }
  } else {
    if (event.mentions.length !== 0) return null
    switch (command.kind) {
      case 'accept':
        if (thread.proposal_status !== 'accepted' || thread.applied_revision === null
          || thread.applied_revision < 1 || thread.applied_revision > view.rev
          || event.applied_revision !== thread.applied_revision) return null
        break
      case 'reject':
        if (thread.proposal_status !== 'rejected') return null
        break
      case 'resolve':
      case 'reopen':
        // Replays include today's thread, which may already have been reopened.
        if (!replayed && thread.status !== (command.kind === 'resolve' ? 'resolved' : 'open')) return null
        break
    }
  }
  return {
    view: { ...view, threads: view.threads.map(t => t.id === threadId ? updated : t) },
    replayed,
    mention_deliveries: mentions,
  }
}
