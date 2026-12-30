import { cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData, type LaneAddonFixturePayload } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'

/** One question as `Keeper_ask_operator_projection.ask_question_json` writes it. */
export const question = (id: string, fields: Record<string, unknown> = {}) => ({
  question_id: id, header: `Header ${id}`, prompt: `Prompt ${id}`, mode: 'single', free_text: { allowed: true }, choices: [], ...fields,
})
export const choice = (id: string, description: string | null = null) => ({ choice_id: id, label: `Label ${id}`, description })
export const ask = (declarationId: string, title: string, questions: readonly unknown[], context: string | null = null) => ({
  declaration_id: declarationId, title, ask_id: 'round-1', asked_at: 1_700_000_000, context, questions, resolution: { state: 'open' },
})

export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })

interface Submission { declaration_id: string; ask_id: string; answers: readonly unknown[] }
interface AskServer {
  rack?: LaneAddonFixturePayload
  asks: readonly unknown[]
  answered: Submission[]
  record: (reply: Submission) => Promise<Response>
}

export function setupAskServer(): AskServer {
  const originalFetch = globalThis.fetch
  async function record(reply: Submission) {
    server.asks = server.asks.slice(1)
    return json({ recorded: true, declaration_id: reply.declaration_id, ask_id: reply.ask_id, answer_count: reply.answers.length })
  }
  const server: AskServer = { asks: [], answered: [], record }

  beforeEach(() => {
    bumpSessionEpoch()
    server.rack = undefined
    server.asks = []
    server.answered = []
    server.record = record
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/ask-answer') {
        const reply: Submission = JSON.parse(String(init?.body))
        server.answered.push(reply)
        return server.record(reply)
      }
      if (url === '/api/v1/lane-addons/asks') return json({ asks: server.asks })
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(server.rack ?? {}))
      if (url === '/api/v1/lane-addons/subscriptions') return json({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return json({ ok: false, error: 'not attached' }, 503)
      return json({})
    }) as typeof fetch
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
    globalThis.fetch = originalFetch
  })
  return server
}

export function openTab(role: 'admin' | 'worker' = 'admin', installationId?: string) {
  authSession.value = makeSignedInSession({ role })
  return render(html`<${RoutedScreen} screen=${AddonsTab} entityId=${installationId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
}
