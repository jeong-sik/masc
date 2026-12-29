import { expect, it } from 'vitest'
import { aRound } from '../../test-support/design-worker'
import { answersFor } from './design-hand-in'

const question = (questionId: string, choices: readonly string[]) => ({
  questionId, header: '', prompt: '', mode: 'single' as const, freeTextHint: null,
  choices: choices.map(choiceId => ({ choiceId, label: choiceId, description: null })),
})

// The host asks what the worker of its day lists. A board that is older or newer must not answer for the person.
it('sends nothing when the host asks something that the board does not show, or does not offer what is marked', () => {
  const round = aRound('slow-bread', 3, {}, [4, 2])
  const marks = { which: { kind: 'this' as const, draft: 4 }, because: [], words: '' }
  const which = question('which', ['slow-bread/4', 'slow-bread/2', 'alike', 'none'])

  expect(answersFor(round, [which, question('words', [])], marks, []).ok).toBe(true)
  expect(answersFor(round, [which, question('size', ['large', 'small'])], marks, []).ok).toBe(false)
  expect(answersFor(round, [question('which', ['slow-bread/2', 'none'])], marks, []).ok).toBe(false)
  expect(answersFor(round, [which], { ...marks, because: ['colour'] }, []).ok).toBe(false)
})
