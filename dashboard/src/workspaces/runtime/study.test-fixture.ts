import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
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
