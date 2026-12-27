import { describe, expect, it } from 'vitest'
import { lengthParts, lengthText } from '../duration'
import { fitLines, fitName, spanOf, sumOf, type Measure } from './words'

const measure: Measure = (text, font) => [...text].length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 12) * 0.5
const SIZES = { from: 20, to: 12 }
const font = (size: number) => `${size}px`
const wide = (text: string, size: number) => measure(text, font(size))

describe('fitName', () => {
  const name = 'night-shift.reader.archive-of-letters-07'

  it.each([60, 90, 140, 200])('fits %i pixels and keeps the ending that tells names apart', (room) => {
    const { head, tail, size } = fitName(name, room, SIZES, font, measure)
    expect(wide(head + tail, size)).toBeLessThanOrEqual(room)
    expect(tail).toBe('07')
  })

  it('knows which name was shortened even when both show the same suffix', () => {
    const fit = (name: string) => fitName(name, 18, SIZES, font, measure)
    const full = fit('…yz'), short = fit('axyz')
    expect(full.head + full.tail).toBe(short.head + short.tail)
    expect([full.clipped, short.clipped]).toEqual([false, true])
  })

  it('leaves a name whole when a smaller size is enough', () => {
    const { head, tail, size } = fitName(name, 260, SIZES, font, measure)
    expect(head + tail).toBe(name)
    expect(size).toBeLessThan(SIZES.from)
  })
})

describe('fitLines', () => {
  it('tracks omitted characters separately from punctuation on one or two lines', () => {
    const fit = (text: string, most: 1 | 2 = 1) => fitLines(text, 18, SIZES, most, font, measure)
    const full = fit('AB…'), short = fit('ABCD')
    expect(full.lines).toEqual(short.lines)
    expect([full.clipped, short.clipped]).toEqual([false, true])
    expect(fit('ABCDEF', 2)).toMatchObject({ lines: ['ABC', 'DEF'], clipped: false })
    expect(fit('ABCDEFG', 2)).toMatchObject({ lines: ['ABC', 'DE…'], clipped: true })
    const narrow = fitLines('A', 1, SIZES, 1, font, measure)
    expect(narrow.clipped).toBe(true)
    expect(narrow.lines.every(line => wide(line, narrow.size) <= 1)).toBe(true)
  })

  it.each([70, 120, 200, 400])('fits %i pixels and loses only the end', (room) => {
    const text = 'every question from a guest goes to the desk'
    const { lines, size } = fitLines(text, room, SIZES, 2, font, measure)
    for (const line of lines) expect(wide(line, size)).toBeLessThanOrEqual(room)
    const whole = lines.join(' ').replace(/…$/, '')
    expect(text.replaceAll(' ', '').startsWith(whole.replaceAll(' ', ''))).toBe(true)
  })
})

it('sumOf never takes what is not known for none', () => {
  expect([[2, 3], [2, null], [null, null], []].map(sumOf)).toEqual([{ n: 5, least: false }, { n: 2, least: true }, null, { n: 0, least: false }])
})

it('retains the clock field while the sentence drops zero minutes or residual seconds', () => {
  expect([59.9, 60, 3599, 3600, 3661, 86400].map(lengthText)).toEqual(['59초', '1분', '59분', '1시간', '1시간 1분', '24시간'])
  expect(lengthParts(3600).map(part => part.digits)).toEqual(['1', '00'])
  expect(lengthParts(61).map(part => part.digits)).toEqual(['1', '01'])
})

it('spanOf counts whole units', () => {
  expect([59, 60, 3599, 3600, 90_000].map((s) => spanOf(s).n)).toEqual([59, 1, 59, 1, 1])
})
