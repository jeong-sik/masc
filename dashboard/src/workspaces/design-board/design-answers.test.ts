// The worker's own test reads this file, too (test/design_studio_board_shapes.ml). A word or a field that only one side
// knows stops one of the two tests.

import { expect, it } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { readers } from './design-answers'

it('reads everything that the worker can say', () => {
  const { board, design, picture, pin, reader, inspect } = answers
  // The reader leaves out a field that it does not know, so that one would be missing here.
  expect({
    board: readers.board(board), design: readers.design(design), picture: readers.picture(picture),
    pin: readers.pin(pin), reader: readers.reader(reader), inspect: readers.inspect(inspect),
    import: answers.import.map(brought => readers.import(brought)),
  }).toEqual(answers)
})

it('rejects invalid dimensions and arbitrary styles in the inspection response', () => {
  const element = answers.inspect.path[0]
  for (const extra of [{ width: -1 }, { y: NaN }, { fill: 'url(https://example.org)' }]) {
    expect(() => readers.inspect({ path: [{ ...element, ...extra }] })).toThrow()
  }
  expect(readers.inspect({ path: [] }).path).toEqual([])
})
