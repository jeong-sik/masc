import { fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import type { ConfigNumberUnit } from '../../api/config-schema'
import { html } from '../../lib/html'
import type { InvalidNumberDraft } from './settings-drafts'
import { fittingScale, formatBytes, fromScale, inScale, scalesOf, unitWord, type UnitScales } from './settings-number-format'
import { invalidNumberText, NumberInScale } from './settings-number-input'

const BYTES = scalesOf('bytes')!
const SECONDS = scalesOf('seconds')!
const MIB = 1_048_576
const scale = (scales: UnitScales, label: string) => scales.find((candidate) => candidate.label === label)!
const invalidIn = (value: string, scales: UnitScales | null, label: string): InvalidNumberDraft =>
  ({ op: 'invalid_number', value, scale: scales === null ? null : scale(scales, label) })

function box({ unit = 'bytes', integer = true, written, invalid = null, disabled = false }: {
  unit?: ConfigNumberUnit
  integer?: boolean
  written: number | null
  invalid?: InvalidNumberDraft | null
  disabled?: boolean
}) {
  const onStage = vi.fn()
  const view = render(html`
    <${NumberInScale}
      unit=${unit}
      scales=${scalesOf(unit)!}
      integer=${integer}
      written=${written}
      invalid=${invalid}
      defaultNumber=${null}
      emptyLabel="비어 있음"
      control=${{ id: 'f', 'aria-describedby': 'f-unit' }}
      unitId="f-unit"
      unitLabel="Max Bytes 단위"
      disabled=${disabled}
      onStage=${onStage}
    />
  `)
  const input = view.container.querySelector('input')!
  const select = view.container.querySelector('select')!
  const described = () => view.container.querySelector('#f-unit')!.textContent
  return { ...view, input, select, described, onStage }
}

describe('number in a picked unit', () => {
  it('locks the unit with the number while the field cannot be written', () => {
    const { input, select } = box({ written: 128 * MIB, disabled: true })
    expect(input.disabled).toBe(true)
    expect(select.disabled).toBe(true)
  })

  it('starts in the largest unit the value reads in exactly', () => {
    expect(fittingScale(268_435_456, BYTES).label).toBe('MiB')
    expect(fittingScale(1_610_612_736, BYTES).label).toBe('GiB')
    expect(fittingScale(1_073_741_825, BYTES).label).toBe('B')
    expect(fittingScale(90, SECONDS).label).toBe('분')
    expect(fittingScale(100, SECONDS).label).toBe('초')
    expect(fittingScale(0.25, SECONDS).label).toBe('초')
    expect(fittingScale(86_400, SECONDS).label).toBe('일')
    expect(fittingScale(-90, SECONDS).label).toBe('분')
    expect(fittingScale(null, BYTES).label).toBe('B')
    expect(fittingScale(1_048_576, scalesOf('kibibytes')!).label).toBe('GiB')
    expect(scalesOf('tokens')).toBeNull()
  })

  it('converts without a floating point tail and keeps whole counts exact', () => {
    expect(fromScale(1.1, scale(SECONDS, '시간'))).toBe(3960)
    expect(fromScale(128, scale(BYTES, 'MiB'))).toBe(128 * MIB)
    expect(fromScale(1_234_567_890_123_456, scale(BYTES, 'B'))).toBe(1_234_567_890_123_456)
    expect(fromScale(8191, scale(BYTES, 'TiB'))).toBe(8191 * 1024 ** 4)
    expect(fromScale(1.5, scale(SECONDS, '초'))).toBe(1.5)
    expect(inScale(1_000_000, scale(BYTES, 'KiB'))).toBe(976.5625)
  })

  it('shows bytes in MiB and hands back what is typed with its unit and byte count', () => {
    const { input, select, described, onStage } = box({ written: 256 * MIB })
    expect([input.value, select.value, described()]).toEqual(['256', 'MiB', 'MiB'])
    fireEvent.input(input, { target: { value: '128' } })
    expect(onStage).toHaveBeenLastCalledWith({ text: '128', scale: scale(BYTES, 'MiB'), stored: 128 * MIB })
    fireEvent.input(input, { target: { value: '' } })
    expect(onStage).toHaveBeenLastCalledWith({ text: '', scale: scale(BYTES, 'MiB'), stored: null })
  })

  it('changes only how the box reads when another unit is picked', () => {
    const { input, select, onStage } = box({ written: 256 * MIB })
    fireEvent.change(select, { target: { value: 'GiB' } })
    expect(input.value).toBe('0.25')
    expect(onStage).not.toHaveBeenCalled()
    fireEvent.input(input, { target: { value: '1.5' } })
    expect(onStage).toHaveBeenLastCalledWith({ text: '1.5', scale: scale(BYTES, 'GiB'), stored: 1536 * MIB })
  })

  it('comes back to unreadable text in the unit it was typed in', () => {
    const { input, select } = box({ written: null, invalid: invalidIn('0.3', BYTES, 'GiB') })
    expect([input.value, select.value]).toEqual(['0.3', 'GiB'])
  })

  it('reads unreadable text again in a newly picked unit', () => {
    const { select, onStage } = box({ written: null, invalid: invalidIn('1.5', BYTES, 'B') })
    fireEvent.change(select, { target: { value: 'KiB' } })
    expect(onStage).toHaveBeenLastCalledWith({ text: '1.5', scale: scale(BYTES, 'KiB'), stored: 1536 })
  })

  it('reads a count in its own unit in a larger one beside the box', () => {
    const odd = box({ written: 1_000_000 })
    expect(odd.select.value).toBe('B')
    expect(odd.described()).toContain(unitWord('bytes'))
    expect(odd.described()).toContain(formatBytes(1_000_000))
    odd.unmount()
    const even = box({ written: 256 * MIB })
    expect(even.described()).toBe('MiB')
    fireEvent.change(even.select, { target: { value: 'B' } })
    expect(even.described()).toContain(formatBytes(256 * MIB))
  })

  it('keeps a fraction of a second in seconds and a minute and a half in minutes', () => {
    const quarter = box({ unit: 'seconds', integer: false, written: 0.25 })
    expect([quarter.input.value, quarter.select.value]).toEqual(['0.25', '초'])
    quarter.unmount()
    const minute = box({ unit: 'seconds', integer: false, written: 90 })
    expect(minute.input.value).toBe('1.5')
    fireEvent.input(minute.input, { target: { value: '2' } })
    expect(minute.onStage).toHaveBeenLastCalledWith({ text: '2', scale: scale(SECONDS, '분'), stored: 120 })
  })

  it('tells a fraction of a byte, an oversized count and no number apart', () => {
    const fraction = invalidNumberText(invalidIn('0.1', BYTES, 'MiB'), true, 'bytes')
    const oversized = invalidNumberText(invalidIn('10000', BYTES, 'TiB'), true, 'bytes')
    const blank = invalidNumberText(invalidIn('', BYTES, 'MiB'), true, 'bytes')
    const plainFraction = invalidNumberText(invalidIn('1.5', null, ''), true, 'tokens')
    expect(fraction).toContain(unitWord('bytes'))
    expect(new Set([fraction, oversized, blank]).size).toBe(3)
    expect(blank).toBe(plainFraction)
  })
})
