import { expect, it } from 'vitest'
import { makeExample, makeJob, makeOrder, makeStep } from '../../test-support/model-settings'
import { stuckWords } from './job-gap'

it('names the model of the order while the order answers and a job that follows it does not', () => {
  const steps = [makeStep('codex', 'sol'), makeStep('codex', 'terra')]
  const settings = (answersNow: { readonly step: number; readonly account: string } | null) => makeExample({
    defaultOrder: 'main',
    orders: [makeOrder('main', steps, { answersNow })],
    jobs: [makeJob('follows', steps, { followsDefault: true }), makeJob('own', steps)],
  })
  const calling = settings({ step: 1, account: 'a' })
  expect(stuckWords(calling, 'follows', 0)).toContain('terra')
  expect(stuckWords(calling, 'own', 0)).not.toContain('terra')
  // The card of the order says that nothing in it answers.
  expect(stuckWords(settings(null), 'follows', 0)).toBeNull()
})
