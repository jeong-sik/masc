import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchConfigSchemaApi, postConfigPatchApi, type ConfigFieldSpec } from '../../api/config-schema'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeExample } from '../../test-support/model-settings'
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

const order = field('runtime.assignments', 'runtime', { type: 'runtime_target', values: ['main', 'review'] }, null)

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

describe('Keeper creation asks for a name', () => {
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
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  it('asks only for the name, follows the default order, and sends another one when it is picked', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) =>
      Response.json(String(url).includes('modelsScreenQuery') ? { data: { modelSettings: makeExample() } } : {})))
    schema([
      field('keeper', 'name', { type: 'string' }, null),
      order,
      field('keeper', 'activation_mode', { type: 'enum', values: ['manual', 'on_demand', 'autonomous'] }, 'autonomous'),
      field('keeper', 'instructions', { type: 'text' }, ''),
      field('keeper', 'max_context_override', { type: 'integer', unit: 'tokens', range: { min: null, min_exclusive: false, max: null, max_exclusive: false } }, 32768),
    ])
    const { view, create, onCreated } = form()
    expect(await view.findByText('기본 순서를 따름 (main)')).toBeTruthy()
    expect(view.getAllByRole('textbox')).toEqual([view.getByLabelText('이름')])
    expect(view.queryByRole('combobox')).toBeNull()
    expect(view.queryByText('review')).toBeNull()

    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ dryRun: false, changes: [] }))

    fireEvent.click(view.getByRole('button', { name: '다른 순서로 바꾸기' }))
    fireEvent.click(view.getByText('review'))
    expect(view.getByRole('group', { name: '모델 순서' }).textContent).toContain('review')
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(2))
    expect(onCreated).toHaveBeenLastCalledWith('keeper-alpha')
    expect(postConfigPatchApi).toHaveBeenLastCalledWith({
      target: 'keeper_create', keeperName: 'keeper-alpha', dryRun: false,
      changes: [{ op: 'set_string', table: order.table, key: order.key, full_key: order.full_key, value: 'review' }],
    })
  })

  it('says that there is no default order yet, and offers the orders there are', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) =>
      Response.json(String(url).includes('modelsScreenQuery') ? { data: { modelSettings: makeExample({ defaultOrder: null }) } } : {})))
    schema([order])
    const { view } = form()
    expect(await view.findByText('아직 기본 순서가 없습니다. 모델 화면에서 먼저 정하세요.')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '순서 고르기' }))
    fireEvent.click(view.getByText('main'))
    expect(view.getByRole('group', { name: '모델 순서' }).textContent).toContain('main')
  })

  it('gives the reason of the server when no order can be chosen, and creates the Keeper without one', async () => {
    const problem = 'the reason of the server'
    schema([{ ...order, writable: false, problem }])
    const { view, create, onCreated } = form()
    expect(await view.findByText(problem, { exact: false })).toBeTruthy()
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ changes: [] }))
  })

  it('links a missing name to the prompt, keeps the dialog open and focuses the name for correction', async () => {
    schema([order])
    const { view, create } = form()
    const name = view.getByLabelText('이름')
    await view.findByText('기본 모델 순서를 따릅니다.')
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
    schema([order])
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
    schema([order])
    let reject!: () => void
    vi.mocked(postConfigPatchApi).mockImplementationOnce(() => new Promise((resolve) => {
      reject = () => resolve(err({ kind: 'server', message: 'name taken', status: 409, code: null, retryable: false }))
    }))
    const { view, create } = form()
    await view.findByText('기본 모델 순서를 따릅니다.')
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

describe('Keeper creation asks where its commands run', () => {
  const profile = field('keeper', 'sandbox_profile', { type: 'enum', values: ['docker', 'microvm', 'remote_ssh'] }, 'docker')
  const image = field('keeper', 'sandbox_image', { type: 'enum', values: ['base', 'ocaml'] }, null)
  const endpoint = field('keeper', 'remote_endpoint', { type: 'string' }, null)
  const backend = field('keeper', 'microvm_backend', { type: 'enum', values: ['apple_container', 'microsandbox', 'nerdctl_kata'] }, null)
  const set = (f: ConfigFieldSpec, value: string) =>
    ({ op: 'set_string', table: f.table, key: f.key, full_key: f.full_key, value })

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

  it('picks nothing for the operator and asks for an image only for a container profile', async () => {
    schema([order, profile, image])
    const { view, create, onCreated } = form()
    const picker = await view.findByRole('combobox', { name: '실행 환경' }) as HTMLSelectElement
    expect(picker.value).toBe('')
    expect(view.queryByRole('combobox', { name: '샌드박스 이미지' })).toBeNull()

    create()
    expect((await view.findByRole('alert')).textContent).toBe('실행 환경을 골라 주세요.')
    expect(postConfigPatchApi).not.toHaveBeenCalled()

    fireEvent.change(picker, { target: { value: 'docker' } })
    const imagePicker = view.getByRole('combobox', { name: '샌드박스 이미지' }) as HTMLSelectElement
    expect(imagePicker.value).toBe('')
    create()
    expect((await view.findByRole('alert')).textContent).toBe('Docker와 microVM으로 시작하려면 샌드박스 이미지가 필요합니다.')
    expect(postConfigPatchApi).not.toHaveBeenCalled()

    fireEvent.change(imagePicker, { target: { value: 'ocaml' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith({
      target: 'keeper_create', keeperName: 'keeper-alpha', dryRun: false,
      changes: [set(profile, 'docker'), set(image, 'ocaml')],
    })
  })

  it.each(['line', 'list'])('asks remote SSH for its endpoint (%s) and sends no image', async (source) => {
    const connection = source === 'list' ? field('keeper', 'remote_endpoint', { type: 'enum', values: ['lab', 'build'] }, null) : endpoint
    schema([profile, image, connection, backend])
    const { view, create, onCreated } = form()
    const picker = await view.findByRole('combobox', { name: '실행 환경' })
    fireEvent.change(picker, { target: { value: 'docker' } })
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
    fireEvent.change(picker, { target: { value: 'remote_ssh' } })
    expect(view.queryByRole('combobox', { name: '샌드박스 이미지' })).toBeNull()
    create()
    expect((await view.findByRole('alert')).textContent).toBe('원격 SSH로 시작하려면 등록된 연결 이름이 필요합니다.')
    expect(postConfigPatchApi).not.toHaveBeenCalled()
    if (source === 'list') {
      const pick = view.getByRole('combobox', { name: '원격 SSH 연결' }) as HTMLSelectElement
      expect(pick.value).toBe('')
      fireEvent.change(pick, { target: { value: 'lab' } })
    } else {
      fireEvent.input(view.getByLabelText('원격 SSH 연결'), { target: { value: 'lab' } })
    }
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [set(profile, 'remote_ssh'), set(endpoint, 'lab')],
    }))
  })

  it('lets microVM leave its runtime to the host and sends one only when picked', async () => {
    schema([profile, image, endpoint, backend])
    const { view, create, onCreated } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'microvm' } })
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
    const runtimePicker = view.getByRole('combobox', { name: 'microVM 런타임' }) as HTMLSelectElement
    expect(runtimePicker.value).toBe('')
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [set(profile, 'microvm'), set(image, 'base')],
    }))
    fireEvent.change(runtimePicker, { target: { value: 'nerdctl_kata' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(2))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [set(profile, 'microvm'), set(image, 'base'), set(backend, 'nerdctl_kata')],
    }))
  })

  it('takes a typed image name when the server sends a line instead of its list', async () => {
    const line = field('keeper', 'sandbox_image', { type: 'string' }, null)
    schema([profile, line])
    const { view, create, onCreated } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'docker' } })
    fireEvent.input(view.getByLabelText('샌드박스 이미지'), { target: { value: ' base ' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [set(profile, 'docker'), set(line, 'base')],
    }))
  })
})
