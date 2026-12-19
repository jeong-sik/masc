import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { formatBytes, formatNumberInUnit, formatSeconds, IntervalPicture, NumberPicture, NumberUnitSuffix } from './settings-number-units'
import { changeValueText } from './settings-change-preview'
import type { ConfigFieldSpec } from '../../api/config-schema'

describe('number units', () => {
  it('reads seconds in the two largest parts and marks a dropped part', () => {
    expect(formatSeconds(0.5)).toBe('0.5초')
    expect(formatSeconds(45)).toBe('45초')
    expect(formatSeconds(300)).toBe('5분')
    expect(formatSeconds(90)).toBe('1분 30초')
    expect(formatSeconds(3600)).toBe('1시간')
    expect(formatSeconds(3661)).toBe('약 1시간 1분')
    expect(formatSeconds(90_000)).toBe('1일 1시간')
  })

  it('reads bytes in binary prefixes', () => {
    expect(formatBytes(512)).toBe('512 B')
    expect(formatBytes(52_428_800)).toBe('50 MiB')
    expect(formatBytes(1_073_741_824)).toBe('1 GiB')
    expect(formatBytes(1_610_612_736)).toBe('1.5 GiB')
    expect(formatNumberInUnit(1_048_576, 'kibibytes')).toBe('1 GiB')
  })

  it('leaves a count, a plain number and a number without a unit bare', () => {
    expect(formatNumberInUnit(4096, 'count')).toBe('4,096')
    expect(formatNumberInUnit(8443, 'plain')).toBe('8,443')
    expect(formatNumberInUnit(0.7, null)).toBe('0.7')
    expect(formatNumberInUnit(2, 'per_second')).toBe('초당 2')
  })

  it('shows the larger reading beside the box only when it says more', () => {
    const { container, rerender } = render(html`<${NumberUnitSuffix} value=${300} unit="seconds_between" />`)
    expect(container.textContent).toBe('초 · 5분')
    rerender(html`<${NumberUnitSuffix} value=${30} unit="seconds" />`)
    expect(container.textContent).toBe('초')
    rerender(html`<${NumberUnitSuffix} value=${7} unit="count" />`)
    expect(container.textContent).toBe('')
  })

  // Both strips share one window, so the shorter interval draws more ticks.
  it('draws how often an interval runs now and after the edit', () => {
    const { container } = render(html`<${IntervalPicture} current=${300} next=${60} />`)
    const figure = container.querySelector('[data-testid="settings-interval-picture"]')!
    expect(figure.getAttribute('aria-label')).toBe('지금 1시간에 12번, 바꾼 뒤 1시간에 60번 실행합니다')
    const strips = figure.querySelectorAll('.set-interval-strip')
    expect(strips).toHaveLength(2)
    expect(strips[0]!.querySelectorAll('.set-interval-tick')).toHaveLength(12)
    expect(strips[1]!.querySelectorAll('.set-interval-tick')).toHaveLength(60)
  })

  it('draws a band instead of ticks when the interval runs more often than a strip can show', () => {
    const { container } = render(html`<${IntervalPicture} current=${0.5} next=${0.5} />`)
    expect(container.querySelectorAll('.set-interval-strip')).toHaveLength(1)
    expect(container.querySelector('.set-interval-band')).not.toBeNull()
    expect(container.textContent).toContain('120번')
  })
})

describe('NumberPicture', () => {
  afterEach(() => vi.restoreAllMocks())

  it('gives a bounded number a slider with the default marked and stages what it moves to', () => {
    const onChange = vi.fn()
    const { container } = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 60 } }}
        current=${10}
        next=${10}
        defaultValue=${10}
        labelledBy="label"
        disabled=${false}
        onChange=${onChange}
      />
    `)
    const slider = container.querySelector<HTMLInputElement>('input[type="range"]')!
    expect(slider.getAttribute('aria-valuetext')).toBe('10초')
    const ticks = container.querySelector(`datalist#${CSS.escape(slider.getAttribute('list')!)}`)!
    expect(ticks.querySelector('option')?.getAttribute('value')).toBe('10')
    expect(container.textContent).toContain('기본값 10초')
    fireEvent.input(slider, { target: { value: '30' } })
    expect(onChange).toHaveBeenCalledWith(30)
  })

  it('draws nothing for bytes or an open range that does not repeat', () => {
    const bytes = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'bytes', range: { min: 1, min_exclusive: false, max: 1_073_741_824 } }}
        current=${1} next=${1} defaultValue=${1} labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(bytes.container.innerHTML).toBe('')
    const open = render(html`
      <${NumberPicture}
        kind=${{ type: 'float', unit: 'seconds', range: { min: 0, min_exclusive: true, max: null } }}
        current=${1} next=${1} defaultValue=${1} labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(open.container.innerHTML).toBe('')
  })
})

describe('changeValueText', () => {
  it('reads a number in its unit on the change cards', () => {
    const field = {
      kind: { type: 'integer', unit: 'seconds_between', range: { min: null, min_exclusive: false, max: null } },
      secret: false,
    } as unknown as ConfigFieldSpec
    expect(changeValueText(field, 300)).toBe('5분')
  })
})
