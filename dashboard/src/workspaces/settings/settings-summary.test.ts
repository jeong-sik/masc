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
    expect(splitForTail('debug')).toEqual({ head: '', tail: 'debug' })
  })

  it('counts an emoji as one character and never cuts through it', () => {
    const { head, tail } = splitForTail(`${'a'.repeat(20)}👩‍💻${'b'.repeat(15)}`)
    expect(head).toBe('a'.repeat(20))
    expect(tail).toBe(`👩‍💻${'b'.repeat(15)}`)
  })

  it('keeps a space that falls on the cut', () => {
    expect(splitForTail(`aaaa, ${'b'.repeat(15)}`).tail).toBe(`\u00a0${'b'.repeat(15)}`)
    expect(splitForTail(`aaaa ${'b'.repeat(16)}`).head).toBe('aaaa\u00a0')
  })

  it('reads and copies as the whole value once, with its side for a screen reader', () => {
    const view = render(html`<${ValueOnOneLine} text=${TEAM_A} className="set-change-before" spokenPrefix="기본값 " />`)
    const value = view.container.querySelector('.set-change-before')!
    expect(value.textContent).toBe(`기본값 ${TEAM_A}`)
    expect(value.querySelector('.sr-only')!.textContent).toBe('기본값 ')
    expect(value.getAttribute('title')).toBe(TEAM_A)
  })

  it('adds no hidden prefix for the value now', () => {
    const view = render(html`<${ValueOnOneLine} text="debug" className="set-change-after" spokenPrefix="" />`)
    expect(view.container.querySelector('.set-change-after')!.textContent).toBe('debug')
    expect(view.container.querySelector('.sr-only')).toBeNull()
  })
})
