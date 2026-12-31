// @vitest-environment happy-dom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render, within } from '@testing-library/react'
import { h } from '../../lib/html'
import type { PatchbayWalk } from '../../patchbay/patchbay-model'
import { WALK_CARD_TEXT, WalkCard, isReviewer, onlyReviews, walkCardFacts, walkMemory } from './patchbay-walk-card'

afterEach(cleanup)

// The two walks of the guide's guest patch: one answers, the other reviews its answers.
const answers: PatchbayWalk = {
  id: 'imp-guest',
  keeper: 'imp',
  tools: ['masc_web_search'],
  memory: 'none',
  review: 'imp-guest-check',
  sites: [],
  runtime: null,
  instructions: 'Answer briefly.\nName your sources.',
}
const checks: PatchbayWalk = {
  id: 'imp-guest-check',
  keeper: 'imp',
  tools: [],
  memory: 'digest',
  review: null,
  sites: [],
  runtime: null,
  instructions: '',
}
const walks = [answers, checks]

/** The label and value of each row directly under `scope`, not those of a declaration nested in it. */
function rowsOf(scope: Element): Record<string, string> {
  const rows: Record<string, string> = {}
  for (const row of scope.querySelectorAll(':scope > .pb-walk-card-rows > .pb-walk-card-row')) {
    rows[row.querySelector('dt')?.textContent ?? ''] = row.querySelector('dd')?.textContent?.trim() ?? ''
  }
  return rows
}

describe('walkCardFacts', () => {
  it('reads the reviewer a walk names from the walks of the patch', () => {
    const facts = walkCardFacts(answers, walks)
    expect(facts.walk).toMatchObject({ id: 'imp-guest', keeper: 'imp', instructions: answers.instructions })
    expect(facts.reviewer).toMatchObject({ id: 'imp-guest-check', declaration: { memory: { kind: 'digest' }, instructions: null } })
    expect(walkCardFacts(checks, walks).reviewer).toBeNull()
  })

  it('keeps the name of a reviewer the patch does not declare, with no declaration', () => {
    expect(walkCardFacts(answers, [answers]).reviewer).toEqual({ id: 'imp-guest-check', declaration: null })
  })

  it('names a tool as the rack names it and keeps the name the file gives it', () => {
    expect(walkCardFacts(answers, walks).walk.tools).toEqual([{ name: 'masc_web_search', label: 'web search' }])
  })
})

describe('onlyReviews', () => {
  it('is true of a walk another walk names as its reviewer and that names none itself', () => {
    expect(onlyReviews(checks, walks, [])).toBe(true)
    expect(onlyReviews(answers, walks, [])).toBe(false)
  })

  // A patch that is switched off is not held to the walk laws, so these shapes reach the screen.
  it('is false of a walk that reviews itself, and of one that is reviewed while it reviews', () => {
    const self = { ...answers, review: answers.id }
    expect(onlyReviews(self, [self], [])).toBe(false)

    const first = { ...answers, id: 'first', review: 'middle' }
    const middle = { ...answers, id: 'middle', review: 'last' }
    const last = { ...checks, id: 'last' }
    const chain = [first, middle, last]
    expect(chain.map((walk) => onlyReviews(walk, chain, []))).toEqual([false, false, true])

    const each = [{ ...answers, id: 'a', review: 'b' }, { ...answers, id: 'b', review: 'a' }]
    expect(each.map((walk) => onlyReviews(walk, each, []))).toEqual([false, false])
  })

  it('is true of a walk a guest answer cable names as its reviewer', () => {
    const lone = { ...checks, id: 'guest-answer-check' }
    const reviewed = [{ review: 'guest-answer-check' }]
    expect(isReviewer(lone, [lone], reviewed)).toBe(true)
    expect(onlyReviews(lone, [lone], reviewed)).toBe(true)
    expect(isReviewer(lone, [lone], [{ review: null }])).toBe(false)
    expect(onlyReviews(lone, [lone], [{ review: null }])).toBe(false)
  })
})

describe('walkMemory', () => {
  it('keeps a value it does not know as sent, and reads it as neither value it knows', () => {
    expect(walkMemory('none')).toEqual({ kind: 'none' })
    expect(walkMemory('digest')).toEqual({ kind: 'digest' })
    expect(walkMemory('everything')).toEqual({ kind: 'unknown', value: 'everything' })
  })
})

describe('WalkCard', () => {
  it('shows what a walk declares and, set in under it, what its reviewer declares', () => {
    const { getByTestId } = render(h(WalkCard, { walk: answers, walks }))
    const card = getByTestId('pb-walk-card-imp-guest')
    expect(rowsOf(card)).toEqual({
      [WALK_CARD_TEXT.keeper]: 'imp',
      [WALK_CARD_TEXT.tools]: 'web search',
      [WALK_CARD_TEXT.memory]: WALK_CARD_TEXT.memoryNone,
    })
    expect(within(card).getByTitle('masc_web_search').textContent).toBe('web search')
    expect(card.querySelector(':scope > .pb-walk-card-instructions p')?.textContent).toBe(answers.instructions)

    const reviewer = getByTestId('pb-walk-card-reviewer-imp-guest')
    expect(reviewer.querySelector('.pb-walk-card-label')?.textContent?.trim()).toBe(`${WALK_CARD_TEXT.reviewer} · imp-guest-check`)
    expect(rowsOf(reviewer)).toEqual({
      [WALK_CARD_TEXT.keeper]: 'imp',
      [WALK_CARD_TEXT.tools]: WALK_CARD_TEXT.none,
      [WALK_CARD_TEXT.memory]: WALK_CARD_TEXT.memoryDigest,
      [WALK_CARD_TEXT.instructions]: WALK_CARD_TEXT.none,
    })
  })

  it('warns under the walk that reads the memory digest, and under no other', () => {
    const { getByTestId, queryByTestId } = render(h(WalkCard, { walk: answers, walks }))
    // The reviewer reads the digest here; the walk that answers reads no memory.
    expect(queryByTestId('pb-walk-card-memory-warning-imp-guest')).toBeNull()
    const warning = getByTestId('pb-walk-card-memory-warning-imp-guest-check')
    expect(warning.textContent?.trim()).toBe(WALK_CARD_TEXT.memoryDigestWarning)
    expect(getByTestId('pb-walk-card-reviewer-imp-guest').contains(warning)).toBe(true)
  })

  it('says a walk nobody reviews has no reviewer, and shows a memory value it does not know as sent', () => {
    const alone: PatchbayWalk = { ...answers, id: 'alone', review: null, memory: 'everything', tools: [] }
    const { getByTestId, queryByTestId } = render(h(WalkCard, { walk: alone, walks: [alone] }))
    expect(rowsOf(getByTestId('pb-walk-card-alone'))[WALK_CARD_TEXT.memory]).toBe('everything')
    const reviewer = getByTestId('pb-walk-card-reviewer-alone')
    expect(reviewer.querySelector('.pb-walk-card-label')?.textContent?.trim()).toBe(WALK_CARD_TEXT.reviewer)
    expect(reviewer.querySelector('.pb-walk-card-note')?.textContent).toBe(WALK_CARD_TEXT.none)
    expect(queryByTestId('pb-walk-card-memory-warning-alone')).toBeNull()
  })

  it('says so when the reviewer a walk names is not declared in the patch', () => {
    const { getByTestId } = render(h(WalkCard, { walk: answers, walks: [answers] }))
    expect(getByTestId('pb-walk-card-reviewer-imp-guest').textContent).toContain(WALK_CARD_TEXT.reviewerUndeclared)
  })
})
