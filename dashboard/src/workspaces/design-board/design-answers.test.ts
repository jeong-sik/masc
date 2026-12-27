// The worker's own test reads this file, too (test/design_studio_board_shapes.ml). A word or a field that only one side
// knows stops one of the two tests.

import { expect, it } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { readers } from './design-answers'

it('reads everything that the worker can say', () => {
  const { board, design, since, picture, pin, reader } = answers
  // The reader leaves out a field that it does not know, so that one would be missing here.
  expect({
    board: readers.board(board), design: readers.design(design), since: readers.since(since), picture: readers.picture(picture),
    pin: readers.pin(pin), reader: readers.reader(reader),
  }).toEqual(answers)
})
