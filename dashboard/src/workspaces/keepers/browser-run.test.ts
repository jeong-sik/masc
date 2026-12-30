import { describe, expect, it } from 'vitest'
import { browserRun, mayBeBrowserRun } from './browser-run'
import { failedAnswer, pictureRow, signInAnswer, signInButton, signInCall } from './browser-run.test-fixture'
import type { StepPicture, StepRun } from './step-run'

const read = (input: unknown, answer: unknown): StepRun => {
  const run = browserRun('BrowserInteract', input, answer)
  if (!run) throw new Error('expected a run')
  return run
}
const standings = (run: StepRun) => run.steps.map((step) => step.standing)
const stored = (picture: StepPicture | null | undefined) => {
  if (picture?.kind !== 'stored') throw new Error('expected a stored picture')
  return picture
}

describe('browserRun', () => {
  it('puts each picture at the step that took it, and each click on the picture it is marked on', () => {
    const run = read(JSON.stringify(signInCall), JSON.stringify(signInAnswer))
    expect(standings(run)).toEqual(['done', 'done', 'done', 'done', 'done'])
    expect(run.steps.flatMap(({ number, picture }) => picture ? [number] : [])).toEqual([2, 5])
    // The first picture shows a 400×200 part of the page from (200, 100).
    expect(stored(run.steps[1]?.picture).marks).toEqual([
      { steps: [3], element: signInButton.element, xPercent: 25, yPercent: 25 },
    ])
    expect(stored(run.steps[4]?.picture).marks).toEqual([])
    expect(run.stop).toBeNull()
    // The last picture already shows the page that it ended on.
    expect(run.place).toBe(signInAnswer.title)
    expect(run.end).toBeNull()
    expect(read(signInCall, { ...signInAnswer, title: '로그인' }).end?.title).toBe('로그인')
  })

  it('marks a place that several steps clicked once', () => {
    const again = { index: 3, method: 'mouse.click', receipt: {}, landed: signInButton }
    const beside = { index: 3, method: 'mouse.click', receipt: {}, landed: { ...signInButton, x: 340 } }
    const clicksOf = (second: typeof again) => {
      const run = read(undefined, {
        completed: [...signInAnswer.completed.slice(0, 3), second, ...signInAnswer.completed.slice(4)],
        pictures: [{ ...pictureRow(4, 'b', '목록'), clicks: [2, 3] }],
      })
      return stored(run.steps[4]?.picture).marks.map((mark) => mark.steps)
    }
    expect(clicksOf(again)).toEqual([[3, 4]])
    expect(clicksOf(beside)).toEqual([[3], [4]])
  })

  it('warns of a click that the page did not take, and of a page that kept moving', () => {
    const tones = (landed: object, quiet: object) => {
      const completed = signInAnswer.completed.map((row) =>
        row.index === 2 ? { ...row, landed } : row.index === 3 ? { ...row, receipt: quiet } : row)
      const run = read(signInCall, { ...signInAnswer, completed })
      return run.steps.slice(2, 4).map(({ notes }) => notes.map((note) => note.tone))
    }
    const quiet = { quiet: true, waitedMs: 420 }
    expect(tones(signInButton, quiet)).toEqual([['plain'], ['plain']])
    expect(tones({ outcome: 'left' }, quiet)).toEqual([['plain'], ['plain']])
    expect(tones({ outcome: 'unseen', element: 'div#cover' }, { quiet: false, waitedMs: 3000, still: ['network'] }))
      .toEqual([['warn'], ['warn']])
    expect(tones({ ...signInButton, outcome: 'pressed' }, quiet)).toEqual([['warn'], ['plain']])
  })

  it('says where a run stopped, and keeps what it had done and seen', () => {
    const stoppedAt = (index: number, method: string) => read(signInCall, failedAnswer('ignored', {
      completed: signInAnswer.completed.slice(0, index), pictures: signInAnswer.pictures.slice(0, 1),
      failure: { index, method, message: 'no element took the press' },
    }))
    const click = stoppedAt(2, 'mouse.click')
    expect(standings(click)).toEqual(['done', 'done', 'stopped', 'skipped', 'skipped'])
    expect(click.stop).toEqual({ at: 3, message: 'no element took the press', dialog: null })
    expect(stored(click.steps[1]?.picture).attachment.url).toBe(signInAnswer.pictures[0]?.attachment_url)
    // Reading the page after the last step is not a step of the call.
    const last = stoppedAt(5, 'snapshot')
    expect(standings(last)).toEqual(['done', 'done', 'done', 'done', 'done'])
    expect(last.stop?.at).toBe('after')
    expect(last.end).not.toBeNull()
  })

  it('blames trouble right after a step on that step, and trouble before the first one on none', () => {
    const stopped = (index: number, method: string) => read(signInCall, failedAnswer('ignored', {
      completed: signInAnswer.completed.slice(0, index), failure: { index, method, message: 'a dialog is open' },
    }))
    const after = stopped(3, 'observation')
    expect(after.stop?.at).toBe(3)
    expect(standings(after)).toEqual(['done', 'done', 'stopped', 'skipped', 'skipped'])
    const before = stopped(0, 'initialUrl')
    expect(before.stop?.at).toBe('before')
    expect(standings(before)).toEqual(Array.from(signInCall.steps, () => 'skipped'))
  })

  it('claims nothing of the steps while the answer is missing, cut or a refusal', () => {
    const planned = Array.from(signInCall.steps, () => 'planned')
    for (const answer of [undefined, JSON.stringify(signInAnswer).slice(0, 200), failedAnswer('the tab moved on')]) {
      expect(standings(read(signInCall, answer))).toEqual(planned)
    }
    expect(read(signInCall, JSON.stringify(signInAnswer).slice(0, 200)).answered).toBe(false)
    expect(read(signInCall, failedAnswer('the tab moved on'))).toMatchObject({
      answered: true, stop: { at: 'before', message: 'the tab moved on' },
    })
  })

  it('reads a run whose call was not recorded, and leaves other calls alone', () => {
    const run = read(undefined, signInAnswer)
    expect(run.steps.map((step) => step.target)).toEqual([null, null, null, null, null])
    expect(stored(run.steps[1]?.picture).marks).toHaveLength(1)
    expect(browserRun('BrowserInteract', undefined, undefined)).toBeNull()
    expect(browserRun('BrowserInteract', { action: 'click', selector: 'button' }, { ok: true })).toBeNull()
    expect(browserRun('BrowserRead', signInCall, signInAnswer)).toBeNull()
  })

  it('leaves a call open whose input is missing or cut, until its answer is read', () => {
    const asked = [undefined, JSON.stringify(signInCall).slice(0, 40), signInCall, { action: 'click', selector: 'button' }]
    expect(asked.map((input) => mayBeBrowserRun('BrowserInteract', input))).toEqual([true, true, true, false])
    expect(mayBeBrowserRun('BrowserRead', undefined)).toBe(false)
  })

  it('refuses a picture whose address is not its own', () => {
    const first = pictureRow(1, 'a', '로그인')
    for (const row of [
      { ...first, attachment_url: pictureRow(1, 'b', '').attachment_url },
      { ...first, attachment_url: 'https://elsewhere.example.org/a.png' },
      { index: 1, unavailable: 'the page moved while it was taken' },
    ]) {
      const run = read(signInCall, { ...signInAnswer, pictures: [row] })
      expect(run.steps[1]?.picture?.kind).toBe('missing')
    }
  })
})
