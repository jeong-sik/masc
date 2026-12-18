// @vitest-environment jsdom
import { html } from '../../lib/html'
import { cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resourceCache } from '../../core/resource-cache'
import { runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { NOTHING_ANSWERED_NOTICE, NO_RUNTIME_ASSIGNMENT_LABEL, RuntimeTargetSelect } from './runtime-target-select'
import { standingStateLabel } from './standing-view'

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })

const runtime = (id: string, state: 'verified' | 'unverified' | 'blocked') => ({
  id,
  provider: 'Provider',
  provider_id: 'provider',
  model: 'm',
  effective_max_context: 128_000,
  max_context_source: 'capability',
  max_output_tokens: null,
  is_local: false,
  is_default: false,
  quota_rest: null,
  standing: { state, cause: state === 'blocked' ? 'connection' : null, until: null, until_by: null },
  last_success: null,
})

const document = {
  config_path: null,
  default_route: null,
  default_runtime: null,
  runtimes: [runtime('rt-a', 'blocked'), runtime('rt-b', 'verified')],
  lanes: [],
  exact_lanes: { state: 'read', lanes: [] },
  assignments: [],
}

function drawSelect(value: string, values: readonly string[] = ['rt-a', 'rt-b']) {
  return render(html`
    <${RuntimeTargetSelect}
      className="kp-input"
      label="runtime"
      values=${values}
      value=${value}
      emptyLabel=${NO_RUNTIME_ASSIGNMENT_LABEL}
      emptySelectable=${false}
      onChange=${vi.fn()}
    />
  `)
}

describe('RuntimeTargetSelect', () => {
  beforeEach(() => resourceCache.clearAll())
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
  })

  // Until the document is read the field must stay usable, and the value the
  // Keeper holds must still be the one selected once the offer replaces the
  // flat list, even when it is not known to answer.
  it('lists the values as sent while the document loads, then offers what answers and keeps the held value', async () => {
    const gate: { release: (() => void) | null } = { release: null }
    vi.stubGlobal('fetch', vi.fn(async () => {
      await new Promise<void>((resolve) => { gate.release = resolve })
      return json(runtimeResolvedGqlBody(document))
    }))
    const view = drawSelect('rt-a')
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    expect([...select.querySelectorAll('option')].map((option) => option.value)).toEqual(['rt-a', 'rt-b'])
    expect(select.querySelector('optgroup')).toBeNull()
    expect(select.value).toBe('rt-a')

    // The read starts after the first paint; hold it until it has.
    await waitFor(() => expect(gate.release).not.toBeNull())
    gate.release!()
    await waitFor(() => expect(select.querySelector('optgroup')).not.toBeNull())
    expect([...select.querySelectorAll('option')].map((option) => option.value)).toEqual(['rt-a', 'rt-b'])
    expect(select.querySelector('option[value="rt-a"]')?.textContent).toContain('막힘')
    expect(select.querySelector('optgroup option[value="rt-a"]')).toBeNull()
    expect(select.value).toBe('rt-a')
  })

  it('does not offer a runtime that is not known to answer', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json(runtimeResolvedGqlBody(document))))
    const view = drawSelect('')
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    await waitFor(() => expect(select.querySelector('optgroup')).not.toBeNull())
    expect([...select.querySelectorAll('option')].map((option) => option.value)).toEqual(['', 'rt-b'])
  })

  // After a restart nothing reads verified. A select has no search, so the
  // declared lanes not known to answer are offered by readiness; without them
  // nothing could be assigned here until something had called it. Runtimes
  // not known to answer, a few hundred, stay out.
  const restarted = {
    ...document,
    runtimes: [runtime('rt-a', 'blocked'), runtime('rt-c', 'unverified')],
    lanes: [
      { id: 'lane-new', declared: true, runtime_ids: ['rt-c'] },
      { id: 'lane-dead', declared: true, runtime_ids: ['rt-a'] },
    ],
  }
  const restartedValues = ['rt-a', 'rt-c', 'lane-new', 'lane-dead']

  it('offers the declared lanes not known to answer in a group per readiness, and needs no notice', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json(runtimeResolvedGqlBody(restarted))))
    const view = drawSelect('', restartedValues)
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    await waitFor(() => expect(select.querySelector('optgroup option[value="lane-new"]')).not.toBeNull())
    expect([...select.querySelectorAll('option')].map((option) => option.value)).toEqual(['', 'lane-new', 'lane-dead'])
    const groupOf = (id: string) => select.querySelector(`option[value="${id}"]`)?.parentElement
    expect(groupOf('lane-new')).not.toBe(groupOf('lane-dead'))
    expect(view.queryByRole('status')).toBeNull()
  })

  // A closed select shows only the chosen option, not its group.
  it('says why on the option of a held lane not answered yet', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json(runtimeResolvedGqlBody(restarted))))
    const view = drawSelect('lane-new', restartedValues)
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    await waitFor(() => expect(select.querySelector('optgroup option[value="lane-new"]')).not.toBeNull())
    expect(select.value).toBe('lane-new')
    expect(select.selectedOptions[0]?.textContent).toContain(standingStateLabel('unverified'))
  })

  // The server keeps answers in process memory, so after a restart nothing
  // reads verified until a runtime is called. The field says why it offers
  // nothing instead of showing an empty select.
  it('says why when nothing is known to answer', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json(runtimeResolvedGqlBody({ ...document, runtimes: [runtime('rt-a', 'blocked')] }))))
    const view = drawSelect('')
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    await waitFor(() => expect(view.getByRole('status').textContent).toBe(NOTHING_ANSWERED_NOTICE))
    expect([...select.querySelectorAll('option')].map((option) => option.value)).toEqual([''])
  })

  it('says so, and keeps the flat list, when the document cannot be read', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json({ error: 'down' }, 500)))
    const view = drawSelect('')
    const select = view.getByLabelText('runtime') as HTMLSelectElement

    await waitFor(() => expect(view.getByRole('status').textContent).toContain('읽지 못해'))
    expect(select.querySelector('optgroup')).toBeNull()
    expect([...select.querySelectorAll('option')].map((option) => option.textContent))
      .toEqual([NO_RUNTIME_ASSIGNMENT_LABEL, 'rt-a', 'rt-b'])
    // The notice sits beside the select in one element, not as a sibling of it.
    expect(select.parentElement?.contains(view.getByRole('status'))).toBe(true)
  })
})
