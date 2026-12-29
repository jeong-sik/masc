import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { act } from '@testing-library/react'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { startObserverStream, subscribeObserverFrames } from '../../core/observer'
import { isRecord } from '../../lib/type-guards'

export const address = {
  instance_id: 'live-7', questions_lane: 'quiz/questions', topics_lane: 'quiz/topics', measures_lane: 'quiz/measures',
  scorecard_lane: 'quiz/scorecard', sessions_lane: 'quiz/sessions', review_lane: 'quiz/review',
}

// Same generated observation used to check the package and terminal.
const observation: unknown = JSON.parse(readFileSync(resolve(__dirname,
  '../../../../test/fixtures/operator_quiz/grading/observation.json'), 'utf8'))
if (!isRecord(observation) || !Array.isArray(observation.rows)) throw new Error('grading fixture has no rows')
export const rows = observation.rows.map((row: unknown) => {
  if (!isRecord(row) || typeof row.lane_id !== 'string') throw new Error('invalid grading fixture row')
  return { ...row, lane_id: `${address.instance_id}/${row.lane_id}` }
})

type Notice =
  | { dataset: 'dashboard_observation'; topic: 'installation_asks' }
  | { dataset: 'lane_addon_declarations' }
  | { dataset: 'lane_addons'; instance_id: string }
  /** A worker began to serve, or ended. This one is no `workspace_dataset_changed`. */
  | { type: 'lane_addon_exports_changed' }

/** Deliver a real observer frame before allowing the test to finish an
 *  outstanding HTTP lookup. Enqueuing bytes alone does not establish order. */
export function studyEvents() {
  let stream!: ReadableStreamDefaultController<Uint8Array>
  const events = new ReadableStream<Uint8Array>({ start(controller) { stream = controller } })
  const observer = startObserverStream({ autoReconnect: false, fetchImpl: async () => new Response(events, { headers: observerHeaders }) })
  const notice = async (fields: Notice) => {
    const data = JSON.stringify({ type: 'workspace_dataset_changed', ...fields })
    await act(async () => {
      const received = new Promise<void>(done => {
        const off = subscribeObserverFrames(() => { off(); done() })
      })
      stream.enqueue(new TextEncoder().encode(`data: ${data}\n\n`))
      await received
    })
  }
  const close = async () => {
    await act(async () => {
      stream.close()
      await observer
    })
  }
  return { notice, close }
}
