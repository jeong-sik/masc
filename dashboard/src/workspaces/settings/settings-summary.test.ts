// @vitest-environment jsdom
import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { splitForTail, ValueOnOneLine } from './settings-summary'

const TEAM_A = '/Users/operator/.config/masc/credentials/team-a.json'
const TEAM_B = '/Users/operator/.config/masc/credentials/team-b.json'

describe('a changed value on one line', () => {
  afterEach(cleanup)

  it('keeps the end of a long value whole, where two credential paths differ', () => {
    const a = splitForTail(TEAM_A)
    const b = splitForTail(TEAM_B)
    expect(a.head + a.tail).toBe(TEAM_A)
    expect(a.tail).toBe('ials/team-a.json')
    expect(a.tail).not.toBe(b.tail)
  })

  it('draws a short value whole in its tail', () => {
    expect(splitForTail('debug')).toEqual({ head: '', tail: 'debug', tailAfterSpace: false })
  })

  it('counts an emoji as one character and never cuts through it', () => {
    const { head, tail } = splitForTail(`${'a'.repeat(20)}👩‍💻${'b'.repeat(15)}`)
    expect(head).toBe('a'.repeat(20))
    expect(tail).toBe(`👩‍💻${'b'.repeat(15)}`)
  })

  it('never ends the head in a space and marks a tail that starts with one', () => {
    expect(splitForTail(`aaaa, ${'b'.repeat(15)}`))
      .toEqual({ head: 'aaaa,', tail: ` ${'b'.repeat(15)}`, tailAfterSpace: true })
    expect(splitForTail(`aaaa  ${'b'.repeat(16)}`))
      .toEqual({ head: 'aaaa', tail: `  ${'b'.repeat(16)}`, tailAfterSpace: true })
    expect(splitForTail(`   ${'b'.repeat(16)}`))
      .toEqual({ head: '', tail: `   ${'b'.repeat(16)}`, tailAfterSpace: false })
  })

  it('keeps the tail short when every other character is a space', () => {
    for (const text of [
      '가 나 다 라 마 바 사 아 자 차 카 타 파 하 나 다 라 마 바 사 아',
      'a b c d e f g h i j k l m n o p q r s t u v w x y z',
    ]) {
      const { head, tail } = splitForTail(text)
      expect(head + tail).toBe(text)
      expect(head).not.toBe('')
      expect(Array.from(tail).length).toBeLessThanOrEqual(17)
    }
  })

  it('reads and copies as the whole value once, with its side for a screen reader', () => {
    const view = render(html`<${ValueOnOneLine} text=${TEAM_A} className="set-change-before" spokenPrefix="기본값 " />`)
    const value = view.container.querySelector('.set-change-before')!
    expect(value.textContent).toBe(`기본값 ${TEAM_A}`)
    expect(value.querySelector('.sr-only')!.textContent).toBe('기본값 ')
    expect(value.getAttribute('title')).toBe(TEAM_A)
  })

  it('copies a value with a space near the cut exactly as written', () => {
    const written = `alpha, beta, gamma, delta ${'e'.repeat(15)}`
    const view = render(html`<${ValueOnOneLine} text=${written} className="set-change-after" spokenPrefix="" />`)
    expect(view.container.querySelector('.set-change-after')!.textContent).toBe(written)
  })

  it('adds no hidden prefix for the value now', () => {
    const view = render(html`<${ValueOnOneLine} text="debug" className="set-change-after" spokenPrefix="" />`)
    expect(view.container.querySelector('.set-change-after')!.textContent).toBe('debug')
    expect(view.container.querySelector('.sr-only')).toBeNull()
  })
})
