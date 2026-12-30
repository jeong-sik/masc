// The messages that people sent to Keepers, as the server keeps them: one for each id, however often it was sent.
import { chatFrame, chatResponse, runStarted } from './keeper-run-frames'

export interface KeptMessage {
  readonly keeper: string
  readonly message: string
  state: 'Queued' | 'Running' | 'Succeeded' | 'Cancelled'
}

const ONE_OPERATION = /^\/api\/v1\/keepers\/([^/]+)\/chat\/operations\/([^/]+?)(\/cancel)?$/

export function keeperChats() {
  const kept = new Map<string, KeptMessage>()

  function take(init: RequestInit | undefined): Response {
    const { request_id: id, name: keeper, message } = JSON.parse(String(init?.body)) as Readonly<Record<'request_id' | 'name' | 'message', string>>
    const one: KeptMessage = kept.get(id) ?? { keeper, message, state: 'Queued' }
    kept.set(id, one)
    return chatResponse([chatFrame(runStarted({ operationId: id, state: one.state, queuedCount: 1 }))])
  }

  return {
    kept,
    /** Answers what is asked of a Keeper's chat. `undefined` for every other request. */
    fetch(url: string, init?: RequestInit): Response | undefined {
      const path = new URL(url, 'http://localhost').pathname
      if (path === '/api/v1/keepers/chat/stream') return take(init)
      const [, keeper, id, cancels] = ONE_OPERATION.exec(path)?.map(part => part && decodeURIComponent(part)) ?? []
      if (id === undefined) return undefined
      const message = kept.get(id)
      if (message === undefined || message.keeper !== keeper) {
        return Response.json({ error: { code: 'unknown_operation', message: 'unknown Keeper chat operation' } }, { status: 404 })
      }
      if (cancels) {
        if (message.state !== 'Queued') return Response.json({ error: { code: 'not_queued', message: 'not queued' } }, { status: 409 })
        message.state = 'Cancelled'
      }
      return Response.json({
        schema: 'masc.keeper_chat_operation.v1', operation_id: id, state: message.state,
        ...(cancels ? { keeper_name: keeper, mutation: 'cancel', completed_at: 2 } : {}),
      })
    },
  }
}
