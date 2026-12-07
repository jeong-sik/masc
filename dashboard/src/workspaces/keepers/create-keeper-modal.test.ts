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

function field(key: string, kind: ConfigFieldSpec['kind'], defaultValue: unknown): ConfigFieldSpec {
  return {
    table: 'keeper', key, full_key: `keeper.${key}`, kind, default_value: defaultValue,
    current_value: defaultValue, provenance: 'default', reload_scope: 'next_turn',
    secret: false, writable: true, description: '',
  }
}

const limit = field('max_context_override', { type: 'integer' }, 32768)
const enabled = field('enabled', { type: 'boolean' }, true)

function schema(fields: readonly ConfigFieldSpec[]) {
  vi.mocked(fetchConfigSchemaApi).mockResolvedValue(ok({
    target: 'keeper_create', file_exists: false, file_sha256: 'new',
    categories: [{ id: 'keeper', title: 'Keeper', field_count: fields.length, fields }],
  }))
}

function form() {
  const onCreated = vi.fn()
  const view = render(html`<${CreateKeeperModal} onCreated=${onCreated} onClose=${vi.fn()} />`)
  fireEvent.input(view.getByLabelText(/Keeper Name/), { target: { value: 'keeper-alpha' } })
  const request = (dryRun: boolean) => fireEvent.click(view.getByRole('button', {
    name: dryRun ? /Dry-Run Diff/ : /Keeper 생성 적용/,
  }))
  return { view, request, onCreated }
}

describe('schema-driven Keeper creation drafts', () => {
  beforeEach(() => {
    vi.resetAllMocks()
    vi.mocked(postConfigPatchApi).mockImplementation(async ({ dryRun }) => ok({
      applied: !dryRun, dry_run: dryRun, target: 'keeper_create', changed: true,
      before_sha256: 'before', new_sha256: 'after', snapshot_id: dryRun ? null : 'snapshot',
      reload_scope: 'next_turn', unified_diff: 'current draft diff',
      diff_hunks: [], validation_warnings: [],
    }))
  })

  afterEach(cleanup)

  it.each([
    [limit, 'large', '65536', 'set_int', 65536],
    [enabled, 'treu', 'false', 'set_bool', false],
  ] as const)('blocks preview and apply of an invalid draft %#, then encodes the corrected value',
    async (spec, invalid, valid, op, value) => {
      schema([spec])
      const { view, request, onCreated } = form()
      const input = await view.findByPlaceholderText(String(spec.default_value))
      fireEvent.input(input, { target: { value: invalid } })
      request(true)
      const alert = await view.findByRole('alert')
      const apply = view.getByRole('button', { name: /Keeper 생성 적용/ })
      expect(alert.textContent).toContain(spec.full_key)
      expect(apply.parentElement?.previousElementSibling).toBe(alert)
      request(false)
      expect(postConfigPatchApi).not.toHaveBeenCalled()

      fireEvent.input(input, { target: { value: valid } })
      request(true)
      await view.findByText('current draft diff')
      request(false)
      await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
      expect(vi.mocked(postConfigPatchApi).mock.calls.map(([payload]) => payload)).toEqual(
        [true, false].map((dryRun) => ({
          target: 'keeper_create', keeperName: 'keeper-alpha', dryRun,
          changes: [{ op, table: spec.table, key: spec.key, full_key: spec.full_key, value }],
        })),
      )
    },
  )

  it('shows an apply rejection next to the action that submitted it', async () => {
    schema([])
    vi.mocked(postConfigPatchApi).mockResolvedValueOnce(err({
      kind: 'server', message: 'keeper already exists', status: 409, code: null, retryable: false,
    }))
    const { view, request, onCreated } = form()
    const apply = view.getByRole('button', { name: /Keeper 생성 적용/ })
    await waitFor(() => expect(apply.hasAttribute('disabled')).toBe(false))
    request(false)
    const alert = await view.findByRole('alert')
    expect(alert.textContent).toContain('keeper already exists')
    expect(apply.parentElement?.previousElementSibling).toBe(alert)
    expect(onCreated).not.toHaveBeenCalled()
  })

  it('includes late writable fields from the schema and permits untouched defaults', async () => {
    const inventory = Array.from({ length: 12 }, (_, i) => field(`option_${i}`, { type: 'string' }, 'default'))
    schema([
      ...inventory, limit,
      { ...field('token', { type: 'string' }, 'hidden'), secret: true },
      { ...field('read_only', { type: 'string' }, 'readonly'), writable: false },
    ])
    const { view, request } = form()
    const input = await view.findByPlaceholderText('32768')
    expect(view.queryByPlaceholderText('hidden')).toBeNull()
    expect(view.queryByPlaceholderText('readonly')).toBeNull()
    request(true)
    await view.findByText('current draft diff')
    expect(postConfigPatchApi).toHaveBeenCalledWith(expect.objectContaining({ changes: [] }))

    fireEvent.input(input, { target: { value: '65536' } })
    expect(view.queryByText('current draft diff')).toBeNull()
    request(true)
    await waitFor(() => expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [{ op: 'set_int', table: 'keeper', key: limit.key, full_key: limit.full_key, value: 65536 }],
    })))
  })

  it('keeps the schema failure visible while the name is edited', async () => {
    vi.mocked(fetchConfigSchemaApi).mockResolvedValue(err({
      kind: 'server', message: 'schema unavailable', status: 503, code: null, retryable: true,
    }))
    const { view, request } = form()
    await view.findByRole('alert')
    fireEvent.input(view.getByLabelText(/Keeper Name/), { target: { value: 'keeper-beta' } })
    expect(view.getByRole('alert').textContent).toContain('schema unavailable')
    request(true)
    request(false)
    expect(postConfigPatchApi).not.toHaveBeenCalled()
  })
})
