import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  actionSchemaOf,
  actionVariants,
  buildAction,
  LaneAddonActionForm,
  LaneAddonReadings,
  readingValue,
} from './addon-instance-detail'
import type { LaneAddonInstanceRow, LaneAddonReadingSpec } from './types'

const reading = (format: LaneAddonReadingSpec['format'], path: string[] = ['n']): LaneAddonReadingSpec => ({
  lane_id: 'quality', path, label: 'Missing records', unit: 'records', format,
})

const instance = (over: Partial<LaneAddonInstanceRow> = {}): LaneAddonInstanceRow => ({
  instance_id: 'a1', addon_id: 'value-difference', title: 'Values', revision: '1', incarnation: 'a1',
  run_id: 'r', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1,
  action_schema: null,
  package: { presentation: { description: 'Compare rows', readings: [reading('number')] } },
  ...over,
})

const quiz = {
  type: 'object',
  properties: {
    context: { type: 'object' },
    action: {
      type: 'object',
      required: ['kind'],
      properties: {
        kind: { type: 'string', enum: ['compose', 'export'] },
        scenes: { type: 'integer' },
        note: { type: 'string' },
      },
    },
  },
}

let container: HTMLDivElement | null = null
const mount = (vnode: ReturnType<typeof html>) => {
  container = document.createElement('div')
  document.body.appendChild(container)
  render(vnode, { container })
  return container
}
afterEach(() => {
  if (container) {
    render(null, { container })
    container.remove()
    container = null
  }
})

describe('readingValue', () => {
  it('keeps zero and false as values and refuses what it cannot show', () => {
    expect(readingValue(reading('number'), { n: 0 })).toEqual({ kind: 'value', text: '0' })
    expect(readingValue(reading('boolean'), { n: false })).toEqual({ kind: 'value', text: '아니오' })
    expect(readingValue(reading('boolean'), { n: true })).toEqual({ kind: 'value', text: '예' })
    expect(readingValue(reading('number'), {}).kind).toBe('unavailable')
    expect(readingValue(reading('number'), { n: '3' }).kind).toBe('unavailable')
    expect(readingValue(reading('number'), { n: 2 ** 53 }).kind).toBe('unavailable')
    expect(readingValue(reading('json'), { n: { id: 2 ** 53 } }).kind).toBe('unavailable')
  })
})

describe('LaneAddonReadings', () => {
  it('shows only rows owned by the selected instance', () => {
    const el = mount(html`<${LaneAddonReadings} instance=${instance()} rows=${[
      { id: '1', lane_id: 'a1/quality', title: 'mine', observed_at: 1_797_499_906, fields: { n: 4 } },
      { id: '2', lane_id: 'b2/quality', title: 'other', fields: { n: 9 } },
    ]} />`)
    expect(el.textContent).toContain('Compare rows')
    expect(el.textContent).toContain('4 records')
    expect(el.textContent).toContain(`${formatTimestampKo(1_797_499_906)} 기준`)
    expect(el.textContent).not.toContain('other')
  })
})

describe('action form', () => {
  const schema = actionSchemaOf(quiz)!

  it('reads the action member and omits blank optional members', () => {
    const [variant] = actionVariants(schema)!
    expect(buildAction(variant!, { kind: '0', scenes: '3' })).toEqual({ kind: 'compose', scenes: 3 })
    expect(() => buildAction(variant!, {})).toThrow('kind')
    expect(() => buildAction(variant!, { kind: '0', scenes: '1.5' })).toThrow('scenes')
  })

  it('offers one form per oneOf alternative', () => {
    const union = { type: 'object', oneOf: [
      { type: 'object', required: ['kind'], properties: { kind: { type: 'string', const: 'a' } } },
      { type: 'object', required: ['kind'], properties: { kind: { type: 'string', const: 'b' } } },
    ] }
    const variants = actionVariants(union)!
    expect(variants).toHaveLength(2)
    expect(buildAction(variants[1]!, {})).toEqual({ kind: 'b' })
  })

  it('submits the filled inputs', async () => {
    const onSubmit = vi.fn()
    const el = mount(html`<${LaneAddonActionForm} schema=${schema} onSubmit=${onSubmit} onInvalid=${vi.fn()} />`)
    const kind = el.querySelector<HTMLSelectElement>('select[name="kind"]')!
    kind.value = '1'
    kind.dispatchEvent(new Event('change', { bubbles: true }))
    await vi.waitFor(() => expect(kind.value).toBe('1'))
    await new Promise((resolve) => setTimeout(resolve, 0))
    const run = [...el.querySelectorAll('button')].find((b) => b.textContent === '액션 실행')!
    run.click()
    expect(onSubmit).toHaveBeenCalledWith({ kind: 'export' })
  })
})
