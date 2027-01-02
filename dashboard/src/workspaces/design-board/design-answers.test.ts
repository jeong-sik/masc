// The worker's own test reads this file, too (test/design_studio_board_shapes.ml). A word or a field that only one side
// knows stops one of the two tests.

import { expect, it } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { readers } from './design-answers'

it('reads everything that the worker can say', () => {
  const { board, project, design, pictures, pin, reader, let_in, elements, flow, hand_preview, hand_apply, code, release_files } = answers
  // The reader leaves out a field that it does not know, so that one would be missing here.
  expect({
    board: readers.board(board), project: readers.project(project), design: readers.design(design),
    pictures: readers.pictures(pictures),
    pin: readers.pin(pin), reader: readers.reader(reader), let_in: readers.let_in(let_in), elements: readers.elements(elements),
    flow: readers.flow(flow), hand_preview: readers.hand_preview(hand_preview), hand_apply: readers.hand_apply(hand_apply),
    code: readers.code(code), release_files: readers.release_files(release_files),
  }).toEqual(answers)
})

it('reads a design that is in no project, of which the worker then says nothing', () => {
  const alone: unknown = JSON.parse(JSON.stringify({ ...answers.design, project: undefined }))
  expect(readers.design(alone)).toEqual(alone)
})

it('rejects invalid dimensions, arbitrary styles and a box that comes before the one around it', () => {
  const [page, title] = answers.elements.elements
  const read = (...elements: unknown[]) => readers.elements({ ...answers.elements, elements })
  for (const extra of [{ width: -1 }, { y: NaN }, { fill: 'url(https://example.org)' }, { room: { width: 'wide' } }, { room: { pads: [1, 2] } }]) {
    expect(() => read({ ...page, ...extra })).toThrow()
  }
  expect(() => read(title, page)).toThrow()
  expect(read().elements).toEqual([])
})
