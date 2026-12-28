import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { formatBytes, formatNumberInUnit, formatSeconds, unitWord } from './settings-number-format'
import { IntervalPicture, NumberPicture, NumberUnitSuffix, sliderScale } from './settings-number-units'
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
    expect(formatSeconds(0.001)).toBe('0.001초')
  })

  // A value that rounds up to a whole unit reads as that unit.
  it('carries a value that rounds to a unit boundary into the larger unit', () => {
    expect(formatSeconds(59.999)).toBe(formatSeconds(60))
    expect(formatSeconds(3599.999)).toBe(formatSeconds(3600))
    expect(formatBytes(1_048_575)).toBe(formatBytes(1_048_576))
    expect(formatNumberInUnit(1023.999, 'kibibytes')).toBe(formatNumberInUnit(1024, 'kibibytes'))
  })

  it('reads bytes in binary prefixes', () => {
    expect(formatBytes(512)).toBe('512 B')
    expect(formatBytes(52_428_800)).toBe('50 MiB')
    expect(formatBytes(1_073_741_824)).toBe('1 GiB')
    expect(formatBytes(1_610_612_736)).toBe('1.5 GiB')
    expect(formatNumberInUnit(1_048_576, 'kibibytes')).toBe('1 GiB')
  })

  it('leaves a count bare and a plain number or one without a unit as the file holds it', () => {
    expect(formatNumberInUnit(4096, 'count')).toBe('4,096')
    expect(formatNumberInUnit(8443, 'plain')).toBe('8443')
    expect(formatNumberInUnit(0.7, null)).toBe('0.7')
    expect(formatNumberInUnit(2, 'per_second')).toBe('초당 2')
  })

  it('keeps a small fraction and every whole digit', () => {
    expect(formatNumberInUnit(0.0004, 'multiple')).toBe('0.0004배')
    expect(formatNumberInUnit(12_345.6, 'percent')).toBe('12,345.6%')
  })

  it('names the unit beside a box whose unit has no larger one, and nothing for a count', () => {
    const { container, rerender } = render(html`<${NumberUnitSuffix} id="u" unit="tokens" />`)
    expect(container.querySelector('#u')?.textContent).toBe(unitWord('tokens'))
    rerender(html`<${NumberUnitSuffix} id="u" unit="count" />`)
    expect(container.innerHTML).toBe('')
  })

  // Both strips share one window, so the shorter interval draws more ticks.
  it('draws how often an interval runs now and after the edit', () => {
    const { container } = render(html`<${IntervalPicture} current=${300} next=${60} />`)
    const figure = container.querySelector('[data-testid="settings-interval-picture"]')!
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

  // An interval longer than the window fires 0 times in it; the picture says
  // how long it waits instead.
  it('says how long an interval waits when it is longer than the window', () => {
    const { container } = render(html`<${IntervalPicture} current=${30} next=${7200} />`)
    const rows = container.querySelectorAll('.set-interval-row')
    expect(rows).toHaveLength(2)
    expect(rows[1]!.querySelectorAll('.set-interval-tick')).toHaveLength(0)
    expect(rows[1]!.querySelector('.set-interval-count')?.textContent).toContain(formatSeconds(7200))
  })
})

describe('sliderScale', () => {
  const float = (min: number, max: number) =>
    ({ type: 'float', unit: 'multiple', range: { min, min_exclusive: false, max, max_exclusive: false } }) as const

  it('steps a float range by a power of ten and snaps a position onto that grid', () => {
    const scale = sliderScale(float(0.1, 2), 1)!
    expect(scale.step).toBe(0.01)
    expect(sliderScale(float(0.5, 300), 5)!.snap(0.5)).toBe(0.5)
    expect(scale.snap(0.30000000000000004)).toBe(0.3)
    expect(scale.snap(0.05)).toBe(0.1)
    expect(scale.stepFrom(0.3, 1)).toBe(0.31)
    expect(scale.stepFrom(0.3, -1)).toBe(0.29)
  })

  // 15..3600 steps by 10. 15 is off the grid: one step up lands on 20, and a
  // position past either bound comes back to it.
  it('steps from an off-grid value to the next grid point and keeps inside the field bounds', () => {
    const scale = sliderScale({ type: 'integer', unit: 'seconds', range: { min: 15, min_exclusive: false, max: 3600, max_exclusive: false } }, 30)!
    expect(scale.step).toBe(10)
    expect(scale.snap(15)).toBe(15)
    expect(scale.snap(34)).toBe(30)
    expect(scale.snap(3600)).toBe(3600)
    const wide = sliderScale({ type: 'integer', unit: 'pixels', range: { min: 256, min_exclusive: false, max: 8192, max_exclusive: false } }, 2048)!
    expect([wide.step, wide.snap(8192), wide.snap(256)]).toEqual([10, 8192, 256])
    expect(scale.stepFrom(15, 1)).toBe(20)
    expect(scale.stepFrom(15, -1)).toBe(15)
    expect(scale.stepFrom(20, 10)).toBe(120)
    expect(scale.stepFrom(3595, 1)).toBe(3600)
  })

  it('gives no slider to a plain number or a range far wider than the value', () => {
    expect(sliderScale({ type: 'integer', unit: 'plain', range: { min: 1, min_exclusive: false, max: 65_535, max_exclusive: false } }, 8935)).toBeNull()
    expect(sliderScale({ type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 86_400, max_exclusive: false } }, 60)).toBeNull()
  })

  // A drag to either end writes that bound, which an exclusive bound refuses.
  it('gives no slider to a range with an exclusive bound', () => {
    expect(sliderScale(float(0, 1), 0.5)).not.toBeNull()
    expect(sliderScale({ type: 'float', unit: 'multiple', range: { min: 0, min_exclusive: false, max: 1, max_exclusive: true } }, 0.5)).toBeNull()
    expect(sliderScale({ type: 'float', unit: 'multiple', range: { min: 0, min_exclusive: true, max: 1, max_exclusive: false } }, 0.5)).toBeNull()
  })
})

describe('NumberPicture', () => {
  afterEach(() => vi.restoreAllMocks())

  it('gives a bounded number a slider with the default marked and stages what it moves to', () => {
    const onChange = vi.fn()
    const { container } = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 60, max_exclusive: false } }}
        current=${10}
        written=${10}
        after=${10}
        defaultValue=${10}
        labelledBy="label"
        disabled=${false}
        onChange=${onChange}
      />
    `)
    const slider = container.querySelector<HTMLInputElement>('input[type="range"]')!
    expect(slider.getAttribute('aria-valuetext')).toBe(formatNumberInUnit(10, 'seconds'))
    // The thumb stands at the value the field holds, so the ends are the
    // field's bounds and the browser does not round to a step.
    expect([slider.getAttribute('min'), slider.getAttribute('max'), slider.getAttribute('step')]).toEqual(['1', '60', 'any'])
    const ticks = container.querySelector(`datalist#${CSS.escape(slider.getAttribute('list')!)}`)!
    expect(ticks.querySelector('option')?.getAttribute('value')).toBe('10')
    fireEvent.input(slider, { target: { value: '30' } })
    expect(onChange).toHaveBeenLastCalledWith(30)
    fireEvent.keyDown(slider, { key: 'ArrowRight' })
    expect(onChange).toHaveBeenLastCalledWith(11)
    fireEvent.keyDown(slider, { key: 'PageDown' })
    expect(onChange).toHaveBeenLastCalledWith(1)
    fireEvent.keyDown(slider, { key: 'ArrowRight', shiftKey: true })
    expect(onChange).toHaveBeenLastCalledWith(11)
    fireEvent.keyDown(slider, { key: 'PageUp', shiftKey: true })
    expect(onChange).toHaveBeenLastCalledWith(20)
  })

  it('draws nothing for bytes or an open range that does not repeat', () => {
    const bytes = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'bytes', range: { min: 1, min_exclusive: false, max: 1_073_741_824, max_exclusive: false } }}
        current=${1} written=${1} after=${1} defaultValue=${1} labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(bytes.container.innerHTML).toBe('')
    const open = render(html`
      <${NumberPicture}
        kind=${{ type: 'float', unit: 'seconds', range: { min: 0, min_exclusive: true, max: null, max_exclusive: false } }}
        current=${1} written=${1} after=${1} defaultValue=${1} labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(open.container.innerHTML).toBe('')
  })

  // A slider at the default would claim a value the field does not hold.
  it('draws no slider while the field holds no number', () => {
    const { container } = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 60, max_exclusive: false } }}
        current=${null} written=${null} after=${null} defaultValue=${10}
        labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(container.querySelector('input[type="range"]')).toBeNull()
  })

  it('draws no slider for a value outside its range', () => {
    const kind = { type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 60, max_exclusive: false } } as const
    for (const value of [0, 90]) {
      const { container, unmount } = render(html`
        <${NumberPicture}
          kind=${kind} current=${value} written=${value} after=${value} defaultValue=${10}
          labelledBy="label" disabled=${false} onChange=${vi.fn()}
        />
      `)
      expect(container.querySelector('input[type="range"]'), String(value)).toBeNull()
      unmount()
    }
  })

  // A variable that wins over the file keeps deciding how often it runs.
  it('draws what the server uses after the save, not what the file holds', () => {
    const { container } = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'seconds_between', range: { min: 1, min_exclusive: false, max: null, max_exclusive: false } }}
        current=${300} written=${60} after=${300} defaultValue=${300}
        labelledBy="label" disabled=${false} onChange=${vi.fn()}
      />
    `)
    expect(container.querySelectorAll('.set-interval-strip')).toHaveLength(1)
  })

  // The same number staged would still write the key into the file.
  it('stages nothing when a key or drag lands on the value the file will hold', () => {
    const onChange = vi.fn()
    const { container } = render(html`
      <${NumberPicture}
        kind=${{ type: 'integer', unit: 'seconds', range: { min: 1, min_exclusive: false, max: 60, max_exclusive: false } }}
        current=${60} written=${60} after=${60} defaultValue=${10}
        labelledBy="label" disabled=${false} onChange=${onChange}
      />
    `)
    const slider = container.querySelector<HTMLInputElement>('input[type="range"]')!
    fireEvent.keyDown(slider, { key: 'ArrowRight' })
    fireEvent.keyDown(slider, { key: 'PageUp' })
    fireEvent.input(slider, { target: { value: '60' } })
    expect(onChange).not.toHaveBeenCalled()
    fireEvent.keyDown(slider, { key: 'ArrowLeft' })
    expect(onChange).toHaveBeenLastCalledWith(59)
  })
})

describe('changeValueText', () => {
  it('reads a number in its unit on the change cards', () => {
    const field = {
      kind: { type: 'integer', unit: 'seconds_between', range: { min: null, min_exclusive: false, max: null, max_exclusive: false } },
      secret: false,
    } as unknown as ConfigFieldSpec
    expect(changeValueText(field, 300)).toBe(formatSeconds(300))
  })
})
