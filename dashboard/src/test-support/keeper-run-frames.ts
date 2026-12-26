// The run frames of a Keeper chat response as the server writes them
// (RFC-agui-1-0-conformance D2; apps/fixtures/keeper_chat/agui_frames.json):
// RUN_STARTED with the acceptance in metadata.masc, the turn CUSTOMs, and
// the run end built from the operation record.
import type { KeeperRunAcceptance } from '../lib/keeper-chat-stream-contract'

const THREAD_ID = 'keeper:fixture'
const RUN_ID = 'keeper-operation-run-fixture'
const TIMESTAMP_MS = 1_795_821_563_250

export function runStarted(acceptance: {
  readonly operationId: string
  readonly state: KeeperRunAcceptance['state']
  readonly queuedCount: number
}) {
  return {
    type: 'RUN_STARTED',
    timestamp: TIMESTAMP_MS,
    threadId: THREAD_ID,
    runId: RUN_ID,
    protocolVersion: '1.0',
    metadata: { masc: acceptance },
  }
}

export function runFinished(outcome: 'success' | 'cancelled' = 'success') {
  return { type: 'RUN_FINISHED', timestamp: TIMESTAMP_MS, threadId: THREAD_ID, runId: RUN_ID, outcome: { type: outcome } }
}

export function turnStarted() {
  return {
    type: 'CUSTOM',
    timestamp: TIMESTAMP_MS,
    name: 'masc.KEEPER_TURN_STARTED',
    value: {},
    metadata: { masc: { threadId: THREAD_ID, runId: RUN_ID } },
  }
}

/** An event of a chat response as the server sends it. One that is in the journal has its position there as `id`. */
export function chatFrame(event: object, id?: string) {
  return new TextEncoder().encode(`${id === undefined ? '' : `id: ${id}\n`}data: ${JSON.stringify(event)}\n\n`)
}

/** A chat response that ends with the last of `frames`, or stays open after it until `signal` aborts. */
export function chatResponse(frames: readonly ReturnType<typeof chatFrame>[], signal?: AbortSignal) {
  const body = new ReadableStream({
    start(controller) {
      for (const frame of frames) controller.enqueue(frame)
      if (signal) signal.addEventListener('abort', () => controller.error(signal.reason))
      else controller.close()
    },
  })
  return new Response(body, { headers: { 'Content-Type': 'text/event-stream' } })
}
