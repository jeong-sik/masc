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
    table, key, full_key: `${table}.${key}`, kind, default_value: defaultValue,
    current_value: defaultValue, provenance: 'default', reload_scope: 'next_turn',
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
  const request = (dryRun: boolean) => fireEvent.click(view.getByRole('button', {
    name: dryRun ? '미리보기' : '만들기',
  }))
  return { view, request, onCreated }
}

describe('Keeper creation asks for a name and a runtime', () => {
  beforeEach(() => {
    vi.resetAllMocks()
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({}, { status: 503 })))
    vi.mocked(postConfigPatchApi).mockImplementation(async ({ dryRun }) => ok({
      applied: !dryRun, dry_run: dryRun, target: 'keeper_create', changed: true,
      before_sha256: 'before', new_sha256: 'after', snapshot_id: dryRun ? null : 'snapshot',
      reload_scope: 'next_turn', unified_diff: 'current draft diff',
      diff_hunks: [], validation_warnings: [],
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
      field('keeper', 'max_context_override', { type: 'integer' }, 32768),
    ])
    const { view, request, onCreated } = form()
    const picker = await view.findByRole('combobox', { name: '런타임' })
    expect(view.getAllByRole('textbox')).toEqual([view.getByLabelText('이름')])
    expect(view.getAllByRole('combobox')).toEqual([picker])

    request(true)
    await view.findByText('current draft diff')
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ changes: [] }))

    fireEvent.change(picker, { target: { value: 'lane-b' } })
    request(false)
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith({
      target: 'keeper_create', keeperName: 'keeper-alpha', dryRun: false,
      changes: [{ op: 'set_string', table: runtime.table, key: runtime.key, full_key: runtime.full_key, value: 'lane-b' }],
    })
  })

  it('shows an apply rejection next to the action that submitted it', async () => {
    schema([runtime])
    vi.mocked(postConfigPatchApi).mockResolvedValueOnce(err({
      kind: 'server', message: 'keeper already exists', status: 409, code: null, retryable: false,
    }))
    const { view, request, onCreated } = form()
    const apply = view.getByRole('button', { name: '만들기' })
    await waitFor(() => expect(apply.hasAttribute('disabled')).toBe(false))
    request(false)
    const alert = await view.findByRole('alert')
    expect(alert.textContent).toContain('keeper already exists')
    expect(apply.parentElement?.previousElementSibling).toBe(alert)
    expect(onCreated).not.toHaveBeenCalled()
  })

  it('keeps the schema failure visible while the name is edited', async () => {
    vi.mocked(fetchConfigSchemaApi).mockResolvedValue(err({
      kind: 'server', message: 'schema unavailable', status: 503, code: null, retryable: true,
    }))
    const { view, request } = form()
    await view.findByRole('alert')
    fireEvent.input(view.getByLabelText('이름'), { target: { value: 'keeper-beta' } })
    expect(view.getByRole('alert').textContent).toContain('schema unavailable')
    request(true)
    request(false)
    expect(postConfigPatchApi).not.toHaveBeenCalled()
  })
})
