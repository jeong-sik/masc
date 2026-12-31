/**
 * Which server reads a notice on the observer stream says changed, and the one way a read follows them
 * (RFC a-notice-names-the-read-that-changed §3.3).
 *
 * The server announces a change by name and sends no rows. The pure notice tables live in
 * `observer-topics.ts` (held equal to `lib/sse_event/sse_event.atd` by `observer-notice.test.ts`),
 * keeping the module graph strictly acyclic (`observer-topics.ts` <- `observer.ts` <- `observer-notice.ts`).
 */

import { isRecord } from '../lib/type-guards'
import { subscribeObserverFrames, subscribeObserverReconnect } from './observer'
import {
  DATASET_READS,
  noticeNamesFor,
  readNotice,
  TOPIC_READS,
  type NoticeReading,
  type ServerRead,
} from './observer-topics'

export {
  DATASET_READS,
  noticeNamesFor,
  readNotice,
  TOPIC_READS,
  type NoticeReading,
  type ServerRead,
}

export type RereadCause =
  /** A notice names the read, or has a name this build cannot place, so any read may be meant. */
  | 'changed'
  /** The stream came back without every frame since the last one. */
  | 'maybe_behind'

/**
 * Calls `reread` with those of `reads` that may have a new answer. It is not called when the stream drops:
 * the stream that follows says whether frames were lost, and that is when a read can catch up. The server's
 * gap frame is not listened for either, since it only comes right after a handshake that said the same.
 */
export function followReads(
  reads: readonly ServerRead[],
  reread: (due: readonly ServerRead[], cause: RereadCause) => void,
  keeper?: string | null,
): () => void {
  const unsubscribeFrames = subscribeObserverFrames(({ data }) => {
    const notice = readNotice(data)
    // Only an explicit, different Keeper on a known topic rules out
    // a change. Workspace notices, unknown names and gaps still reach us.
    if (keeper && notice.kind === 'reads' && isRecord(data) && data.type === 'workspace_dataset_changed'
      && data.dataset === 'dashboard_observation'
      && Array.isArray(data.scope) && data.scope[0] === 'keeper'
      && typeof data.scope[1] === 'string' && data.scope[1].length > 0 && data.scope[1] !== keeper) return
    const due = notice.kind === 'unknown_name' ? reads : reads.filter((read) => notice.reads.includes(read))
    if (due.length > 0) reread(due, 'changed')
  })
  const unsubscribeReconnect = subscribeObserverReconnect(() => reread(reads, 'maybe_behind'))
  return () => {
    unsubscribeFrames()
    unsubscribeReconnect()
  }
}
