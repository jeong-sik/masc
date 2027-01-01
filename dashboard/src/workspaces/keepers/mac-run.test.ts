import { describe, expect, it } from 'vitest'
import { failedAnswer } from './browser-run.test-fixture'
import { macRun, mayBeMacRun } from './mac-run'
import {
  answerOf, newNote, noPicture, noteAnswer, noteCall, noteOutcome, pictureBlock, pictureShows,
} from './mac-run.test-fixture'
import type { StepPicture, StepRun } from './step-run'

const read = (input: unknown, answer: unknown, name = 'mac_run'): StepRun => {
  const run = macRun(name, input, answer)
  if (!run) throw new Error('expected a run')
  return run
}
const standings = (run: StepRun) => run.steps.map((step) => step.standing)
const shown = (picture: StepPicture | null | undefined) =>
  (picture?.kind === 'stored' ? picture.attachment.url.at(-1) : picture?.kind ?? null)

describe('macRun', () => {
  it('puts each picture at the step that took it, and the last one at the end', () => {
    const run = read(JSON.stringify(noteCall), JSON.stringify(noteAnswer))
    expect(standings(run)).toEqual(['done', 'done', 'done', 'done', 'done'])
    expect(run.steps.map((step) => shown(step.picture))).toEqual([null, 'a', null, null, null])
    expect(shown(run.end?.picture)).toBe('b')
    const [near, whole] = [run.steps[1]?.picture, run.end?.picture]
      .map((picture) => (picture?.kind === 'stored' ? picture.marks : []))
    // The first picture shows a 400×300 part of the window.
    expect(near).toEqual([{ steps: [1], element: newNote.element, xPercent: 10, yPercent: 10 }])
    expect(whole).toEqual([{ steps: [3], element: 'text area', xPercent: 62.5, yPercent: 50 }])
  })

  it('warns of a step that may not have gone as it was meant, and of no other', () => {
    const warned = read(noteCall, noteAnswer).steps.filter((step) => step.notes.some((note) => note.tone === 'warn'))
    expect(warned.map((step) => step.number)).toEqual([4])
  })

  it('keeps an unconfirmed input and locates the action withheld after it', () => {
    const reasons = [
      ['value_hidden', '가려서'], ['hidden_empty', '빈 값'], ['value_unsaid', '읽지 못했습니다'],
      ['insertion_unsaid', '글이 들어갔는지'],
    ] as const
    for (const [reason, message] of reasons) {
      const kind = reason === 'insertion_unsaid' ? 'keyboard.type' : 'fill'
      const input = { window: 12, steps: [{ kind, element: 3, text: 'A' }, { kind: 'keyboard.press', key: 'Enter' }] }
      const run = read(input, answerOf([], {
        completed: [{ index: 0, kind, doubt: { kind: reason } }],
        pictures: [],
        failure: { index: 1, kind: 'keyboard.press', message: 'Check the previous input' },
      }))
      expect(standings(run)).toEqual(['done', 'stopped'])
      expect(run.stop?.at).toBe(2)
      expect(run.steps[0]?.notes).toEqual([{ tone: 'warn', text: expect.stringContaining(message) }])
    }
  })

  it('says of a picture that is not there whether something is missing', () => {
    const why = 'macOS took no picture'
    const run = read(undefined, answerOf([pictureBlock('b')], {
      completed: [0, 1, 2].map((index) => ({ index, kind: 'screenshot' })),
      pictures: [
        { ...pictureShows(0, []), missing: 'no_room' }, pictureShows(1, []), noPicture(2, 'same'),
        noPicture(null, 'untaken', { why }),
      ],
    }))
    expect(run.steps.map((step) => shown(step.picture))).toEqual(['missing', 'b', 'missing'])
    const noteOf = (picture: StepPicture | null | undefined) => (picture?.kind === 'missing' ? picture.note : null)
    expect(run.steps.map((step) => noteOf(step.picture)?.tone)).toEqual(['warn', undefined, 'plain'])
    expect(noteOf(run.end?.picture)?.tone).toBe('warn')
    expect(noteOf(run.end?.picture)?.text).toContain(why)
  })

  it('says where a run stopped, and why a call that ran nothing did not', () => {
    const message = '[7] text area is disabled'
    const stopped = read(noteCall, answerOf([pictureBlock('b')], {
      completed: noteOutcome.completed.slice(0, 2),
      pictures: [pictureShows(null, [])],
      failure: { index: 2, kind: 'fill', message },
    }))
    expect(standings(stopped)).toEqual(['done', 'done', 'stopped', 'skipped', 'skipped'])
    expect(stopped.stop).toEqual({ at: 3, message, dialog: null })
    expect(shown(stopped.end?.picture)).toBe('b')
    const refused = read(noteCall, failedAnswer('there is no window 12'))
    expect(standings(refused)).toEqual(Array.from(noteCall.steps, () => 'planned'))
    expect(refused).toMatchObject({ answered: true, stop: { at: 'before', message: 'there is no window 12' } })
    expect(read(noteCall, undefined)).toMatchObject({ answered: false, stop: null })
  })

  it('shows what a look saw, and why one saw nothing', () => {
    const look = answerOf([pictureBlock('c')], { completed: [], pictures: [pictureShows(null, [])] })
    const run = read({ window: 12 }, look, 'mac_look')
    expect(run.steps).toEqual([])
    expect(shown(run.end?.picture)).toBe('c')
    expect(read({ window: 12 }, undefined, 'mac_look')).toMatchObject({ answered: false, stop: null, end: null })
    const message = 'there is no window 12'
    expect(read({ window: 12 }, failedAnswer(message), 'mac_look'))
      .toMatchObject({ answered: true, stop: { at: 'before', message }, end: null })
  })

  it('leaves alone a look that read a text, one at a menu and other calls', () => {
    const look = answerOf([pictureBlock('c')], { completed: [], pictures: [pictureShows(null, [])] })
    const words = answerOf([{ type: 'text', text: '우유, 달걀, 식빵' }], undefined)
    expect(macRun('mac_look', { window: 12, element: 7, from: 0 }, words)).toBeNull()
    expect(macRun('mac_look', { window: 12, menu: [] }, undefined)).toBeNull()
    expect(macRun('mac_windows', {}, look)).toBeNull()
    expect([{ window: 12 }, { window: 12, menu: [] }, undefined].map((input) => mayBeMacRun('mac_look', input)))
      .toEqual([true, false, true])
  })
})
