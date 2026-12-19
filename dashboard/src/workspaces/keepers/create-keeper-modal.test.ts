import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchConfigSchemaApi, postConfigPatchApi, type ConfigFieldSpec } from '../../api/config-schema'
import { err, ok } from '../../lib/result'
import { CreateKeeperModal } from './create-keeper-modal'

vi.mock('../../api/config-schema', async (importOriginal) => ({
  ...await importOriginal<typeof import('../../api/config-schema')>(),
  fetchConfigSchemaApi: vi.fn(),
  postConfigPatchApi: vi.fn(),
}))

function field(table: string, key: string, kind: ConfigFieldSpec['kind'], defaultValue: unknown): ConfigFieldSpec {
  return {
    table, key, full_key: `${table}.${key}`, env: null, entity: null, kind, default_value: defaultValue,
    current_value: defaultValue, provenance: 'default', value_state: 'inherited', shipped_value: null, reload_scope: 'next_turn',
    secret: false, writable: true, description: 'server description',
  }
}

const runtime = field('runtime.assignments', 'runtime', { type: 'runtime_target', values: ['lane-a', 'lane-b'] }, null)

function schema(fields: readonly ConfigFieldSpec[]) {
  vi.mocked(fetchConfigSchemaApi).mockResolvedValue(ok({
    target: 'keeper_create', file_exists: false, file_sha256: 'new',
    categories: [{ id: 'keeper', title: 'Keeper', field_count: fields.length, fields }],
  }))
}

function form() {
  const onCreated = vi.fn()
  const view = render(html`<${CreateKeeperModal} onCreated=${onCreated} onClose=${vi.fn()} />`)
  fireEvent.input(view.getByLabelText('이름'), { target: { value: 'keeper-alpha' } })
  const create = () => fireEvent.click(view.getByRole('button', { name: '만들기' }))
  return { view, create, onCreated }
}

describe('Keeper creation asks for a name and a runtime', () => {
  beforeEach(() => {
    vi.resetAllMocks()
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({}, { status: 503 })))
    vi.mocked(postConfigPatchApi).mockResolvedValue(ok({
      applied: true, dry_run: false, target: 'keeper_create', changed: true,
      before_sha256: 'before', new_sha256: 'after', snapshot_id: 'snapshot',
      reload_scope: 'next_turn', unified_diff: '', diff_hunks: [], validation_warnings: [],
    }))
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
  })

  it('shows only the name and the runtime, and sends only the runtime it picked', async () => {
    schema([
      field('keeper', 'name', { type: 'string' }, null),
      runtime,
      field('keeper', 'activation_mode', { type: 'enum', values: ['manual', 'on_demand', 'autonomous'] }, 'autonomous'),
      field('keeper', 'instructions', { type: 'text' }, ''),
      field('keeper', 'max_context_override', { type: 'integer', unit: 'tokens', range: { min: null, min_exclusive: false, max: null, max_exclusive: false } }, 32768),
    ])
    const { view, create, onCreated } = form()
    const picker = await view.findByRole('combobox', { name: '런타임' })
    expect(view.getAllByRole('textbox')).toEqual([view.getByLabelText('이름')])
    expect(view.getAllByRole('combobox')).toEqual([picker])

    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ dryRun: false, changes: [] }))

    fireEvent.change(picker, { target: { value: 'lane-b' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(2))
    expect(onCreated).toHaveBeenLastCalledWith('keeper-alpha')
    expect(postConfigPatchApi).toHaveBeenLastCalledWith({
      target: 'keeper_create', keeperName: 'keeper-alpha', dryRun: false,
      changes: [{ op: 'set_string', table: runtime.table, key: runtime.key, full_key: runtime.full_key, value: 'lane-b' }],
    })
  })

  it('links a missing name to the prompt, keeps the dialog open and focuses the name for correction', async () => {
    schema([runtime])
    const { view, create } = form()
    const name = view.getByLabelText('이름')
    const runtimeInput = await view.findByRole('combobox', { name: '런타임' }) as HTMLSelectElement
    expect(runtimeInput.labels?.[0]?.control).toBe(runtimeInput)
    fireEvent.input(name, { target: { value: '  ' } })
    view.getByRole('button', { name: '만들기' }).focus()
    create()
    expect(document.activeElement).toBe(name)
    expect(name.getAttribute('aria-invalid')).toBe('true')
    expect(name.getAttribute('aria-describedby')).toBe(view.getByRole('alert').id)
    expect(postConfigPatchApi).not.toHaveBeenCalled()
    fireEvent.input(name, { target: { value: 'valid' } })
    expect(name.hasAttribute('aria-invalid')).toBe(false)
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('shows an apply rejection next to the action that submitted it', async () => {
    schema([runtime])
    vi.mocked(postConfigPatchApi).mockResolvedValueOnce(err({
      kind: 'server', message: 'keeper already exists', status: 409, code: null, retryable: false,
    }))
    const { view, create, onCreated } = form()
    const apply = view.getByRole('button', { name: '만들기' })
    await waitFor(() => expect(apply.hasAttribute('disabled')).toBe(false))
    create()
    const alert = await view.findByRole('alert')
    expect(alert.textContent).toContain('keeper already exists')
    expect(document.activeElement).toBe(alert)
    expect(apply.parentElement?.previousElementSibling).toBe(alert)
    expect(onCreated).not.toHaveBeenCalled()
  })

  it.each([false, true])('keeps keyboard focus inside while creating and respects movement before failure (%s)', async (moved) => {
    schema([runtime])
    let reject!: () => void
    vi.mocked(postConfigPatchApi).mockImplementationOnce(() => new Promise((resolve) => {
      reject = () => resolve(err({ kind: 'server', message: 'name taken', status: 409, code: null, retryable: false }))
    }))
    const { view, create } = form()
    await view.findByRole('combobox')
    const close = view.getByRole('button', { name: '닫기' })
    const button = view.getByRole('button', { name: '만들기' })
    button.focus()
    create()
    expect(button.matches(':disabled')).toBe(true)
    expect(view.getByRole('dialog').contains(document.activeElement)).toBe(true)
    expect(document.activeElement?.matches(':disabled')).toBe(false)
    if (moved) close.focus()
    reject()
    const alert = await view.findByRole('alert')
    expect(document.activeElement).toBe(moved ? close : alert)
    expect(postConfigPatchApi).toHaveBeenCalledTimes(1)
  })

  it('keeps the schema failure visible while the name is edited', async () => {
    vi.mocked(fetchConfigSchemaApi).mockResolvedValue(err({
      kind: 'server', message: 'schema unavailable', status: 503, code: null, retryable: true,
    }))
    const { view, create } = form()
    await view.findByRole('alert')
    fireEvent.input(view.getByLabelText('이름'), { target: { value: 'keeper-beta' } })
    expect(view.getByRole('alert').textContent).toContain('schema unavailable')
    create()
    expect(postConfigPatchApi).not.toHaveBeenCalled()
  })
})
