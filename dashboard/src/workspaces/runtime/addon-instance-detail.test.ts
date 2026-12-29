import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  actionSchemaOf,
  actionVariants,
  buildAction,
  currentPages,
  LaneAddonActionForm,
  LaneAddonReadings,
  readingValue,
} from './addon-instance-detail'
import type { LaneAddonInstanceRow, LaneAddonReadingSpec } from './types'
import { pageAddress, pageHref } from './addon-page'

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
  it('opens only the current URL declared by the serving worker and never contacts it on render', () => {
    const address = 'https://viewer.example.test/feeds/active'
    const fetcher = vi.spyOn(globalThis, 'fetch')
    try {
      const worker = instance({ stopping: false, package: { presentation: {
        description: null, readings: [{ ...reading('url'), label: 'Viewer' }, reading('text', ['title'])],
      } } })
      const row = { id: 'new', lane_id: 'a1/quality', kind: 'value', observed_at: 3,
        fields: { n: address, title: 'https://viewer.example.test/text' } }
      const el = mount(html`<${LaneAddonReadings} instance=${worker} rows=${[
        { ...row, id: 'old', observed_at: 2, fields: { n: 'https://viewer.example.test/old' } },
        { ...row, id: 'other', lane_id: 'b2/quality', observed_at: 4 }, row,
      ]} />`)
      const links = [...el.querySelectorAll('a')]
      expect(links.map(link => link.href)).toEqual([address])
      expect(links[0]?.target).toBe('_blank')
      expect(links[0]?.rel.split(' ')).toEqual(expect.arrayContaining(['noopener', 'noreferrer']))
      expect(fetcher).not.toHaveBeenCalled()
    } finally {
      fetcher.mockRestore()
    }
  })

  it('withdraws a page on a missing or ambiguous latest value, irrespective of event order', () => {
    const worker = instance({ stopping: false, package: { presentation: {
      description: null, readings: [reading('url')],
    } } })
    const row = { lane_id: 'a1/quality', kind: 'value', observed_at: 3,
      fields: { n: 'https://viewer.example.test/old' } }
    const withdrawn = { ...row, fields: {} }
    expect(currentPages(worker, [withdrawn, row])).toEqual([])
    expect(currentPages(worker, [row, { ...withdrawn, observed_at: 4 }])).toEqual([])
    expect(currentPages(worker, [row, { ...withdrawn, kind: 'event', observed_at: 4 }])).toEqual([
      { label: 'Missing records', address: row.fields.n },
    ])
  })

  it('keeps a loopback page local to a direct local dashboard', () => {
    const address = 'http://127.0.0.1:9010/view'
    const page = pageAddress(address)
    if (!page) throw new Error('Expected a page URL')
    expect(pageHref(page, 'localhost', true)).toBe(address)
    expect(pageHref(page, 'dashboard.example.test', true)).toBeNull()
    expect(pageHref(page, '127.0.0.1', false)).toBeNull()
    expect(pageHref(new URL('http://viewer.example.test'), 'localhost', true)).toBeNull()
  })

  it.each(['javascript:open()', 'https://user@viewer.example.test', 'https://viewer.example.test/path?',
    'https://viewer.example.test/path#', 'https://viewer.example.test/a\tb', 'https://viewer.example.test/%0a',
    'https://viewer.example.test/\\other', 'http://127.1/view', 'http://viewer.example.test/view', 'http://localhost/view'])('rejects a non-public page %s', address => {
    expect(readingValue(reading('url'), { n: address }).kind).toBe('unavailable')
  })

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

  it.each([false, true])('checks the final payload for rounded nested numbers (raw editor %s)', async raw => {
    const onSubmit = vi.fn()
    const onInvalid = vi.fn()
    const operation = { type: 'object', properties: { rows: { type: 'array' } } }
    const view = render(html`<${LaneAddonActionForm} schema=${raw ? {} : operation} onSubmit=${onSubmit} onInvalid=${onInvalid} />`)
    const submit = (number: string) => {
      const rows = `[{"id":${number}}]`
      fireEvent.input(view.container.querySelector('textarea')!, { target: { value: raw ? `{"rows":${rows}}` : rows } })
      fireEvent.click(view.container.querySelector('.btn-primary')!)
    }
    submit('9007199254740993')
    submit('1e400')
    expect(onInvalid).toHaveBeenCalledTimes(2)
    expect(onSubmit).not.toHaveBeenCalled()
    submit('9007199254740991')
    await waitFor(() => expect(onSubmit).toHaveBeenCalledExactlyOnceWith({ rows: [{ id: Number.MAX_SAFE_INTEGER }] }))
    view.unmount()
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

  it('supplies the command, sends the value behind a named choice and prevents a second pending request', async () => {
    const operation = { type: 'object', required: ['kind', 'then'], properties: {
      kind: { const: 'then' }, ruleset: { enum: ['basic'] },
      then: { type: 'string', oneOf: [
        { type: 'string', const: 'next', title: 'Open the next one' }, { type: 'string', const: 'design', title: 'Open a design' },
      ] },
    } }
    let settle!: () => void
    const pending = new Promise<void>(resolve => { settle = resolve })
    const onSubmit = vi.fn(() => pending)
    const el = mount(html`<${LaneAddonActionForm} schema=${operation} onSubmit=${onSubmit} onInvalid=${vi.fn()} />`)
    expect(el.querySelector('[name="kind"]')).toBeNull()
    expect(el.querySelector('[name="ruleset"]')).toBeTruthy()
    fireEvent.change(el.querySelector('[name="then"]')!, { target: { value: '1' } })
    const submit = el.querySelector<HTMLButtonElement>('.btn-primary')!
    fireEvent.click(submit)
    fireEvent.click(submit)
    expect(onSubmit).toHaveBeenCalledTimes(1)
    expect(onSubmit).toHaveBeenCalledWith({ kind: 'then', then: 'design' })
    expect(submit.disabled).toBe(true)
    settle()
    await waitFor(() => expect(submit.disabled).toBe(false))
  })

  it('does not submit an unavailable target through the advanced input', () => {
    const onSubmit = vi.fn()
    const el = mount(html`<${LaneAddonActionForm} unavailable="읽기 전용" schema=${schema} onSubmit=${onSubmit} onInvalid=${vi.fn()} />`)
    fireEvent.click(el.querySelector('details button')!)
    fireEvent.input(el.querySelector('textarea')!, { target: { value: '{"kind":"export"}' } })
    fireEvent.click(el.querySelector('.btn-primary')!)
    expect(onSubmit).not.toHaveBeenCalled()
  })
})
