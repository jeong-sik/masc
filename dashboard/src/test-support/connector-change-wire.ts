import { vi } from 'vitest'
import { OBSERVER_IDLE_TIMEOUT_HEADER, OBSERVER_INSTANCE_HEADER } from '../lib/observer-protocol'
import type { Observation } from '../workspaces/keepers/connector-change-stream'

export const instance = 'test.epoch-1'
export const available = { account: 'work', revision: 'selected-login', discovered_at: 1734150312, tools: 5 }
export const target = { keeper: 'studio', provider: 'github' }
export const picker = { ...target, instance, limits: { max_resources: 3, max_uri_bytes: 128 }, accounts: [available] }
export const selected: Observation = { ...target, ...available, instance, resources: ['docs://north/1', 'urn:team:private'] }
export const ready = (s: Observation = selected) => ({
  keeper: s.keeper, provider: s.provider, account: s.account, revision: s.revision,
  tools: true, prompts: false, resources: false, slots: [1],
})
export const change = (seq: number) => ({ kind: 'tools', at: 1734150312 + seq, seq })
export const event = (name: string, payload: unknown) => 'event: ' + name + '\r\ndata: ' + JSON.stringify(payload) + '\r\n\r\n'
export const ack = (value = ready()) => event('ready', value)
export const update = (seq: number) => event('change', change(seq))
export const end = event('end', { reason: 'completed' })

export function sse(body: BodyInit, owner = instance) {
  return new Response(body, { headers: { 'content-type': 'text/event-stream', [OBSERVER_INSTANCE_HEADER]: owner,
    [OBSERVER_IDLE_TIMEOUT_HEADER]: '60000' } })
}

export function socket(owner = instance) {
  let writer: ReadableStreamDefaultController<Uint8Array>
  const cancel = vi.fn()
  const body = new ReadableStream<Uint8Array>({ start(controller) { writer = controller }, cancel })
  return { cancel, send: (text: string) => writer.enqueue(new TextEncoder().encode(text)), response: sse(body, owner) }
}
