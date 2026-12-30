import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchConfigSchemaApi, postConfigPatchApi, type ConfigFieldSpec } from '../../api/config-schema'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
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
const instructions = field('keeper', 'instructions', { type: 'text' }, '')
const profile = field('keeper', 'sandbox_profile', { type: 'enum', values: ['docker', 'microvm', 'remote_ssh'] }, null)
const image = field('keeper', 'sandbox_image', { type: 'enum', values: ['base', 'ocaml'] }, null)
const mode = field('keeper', 'activation_mode', { type: 'enum', values: ['manual', 'on_demand', 'autonomous'] }, 'autonomous')
const role = '변경 내용을 읽고\n  "위험"과 이유를 알려 주세요.'
const set = (f: ConfigFieldSpec, value: string) =>
  ({ op: 'set_string', table: f.table, key: f.key, full_key: f.full_key, value })
const withRole = set(instructions, role)
const docker = [set(profile, 'docker'), set(image, 'base')]

function schema(fields: readonly ConfigFieldSpec[] = [instructions, profile, image, order]) {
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
  const enterRole = () => fireEvent.input(view.getByLabelText('개별 지시문'), { target: { value: role } })
  const chooseDocker = async () => {
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'docker' } })
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
  }
  return { view, create, onCreated, enterRole, chooseDocker }
}

describe('Keeper creation asks for a name and a role', () => {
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

  it('sends the role in the same request as the environment, with or without a chosen order', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) =>
      Response.json(String(url).includes('modelsScreenQuery') ? { data: { modelSettings: makeExample() } } : {})))
    schema([
      field('keeper', 'name', { type: 'string' }, null),
      instructions, profile, image, order,
      mode,
      field('keeper', 'max_context_override', { type: 'integer', unit: 'tokens', range: { min: null, min_exclusive: false, max: null, max_exclusive: false } }, 32768),
    ])
    const { view, create, onCreated, chooseDocker, enterRole } = form()
    expect(await view.findByText('기본 순서를 따름 (main)')).toBeTruthy()
    await chooseDocker()
    enterRole()
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    const byDefault = [withRole, ...docker, set(mode, 'autonomous')]
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ dryRun: false, changes: byDefault }))

    fireEvent.click(view.getByRole('button', { name: '다른 순서로 바꾸기' }))
    fireEvent.click(view.getByText('review'))
    expect(view.getByRole('group', { name: '모델 순서' }).textContent).toContain('review')
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(2))
    expect(onCreated).toHaveBeenLastCalledWith('keeper-alpha')
    expect(postConfigPatchApi).toHaveBeenLastCalledWith({
      target: 'keeper_create', keeperName: 'keeper-alpha', dryRun: false,
      changes: [set(order, 'review'), ...byDefault],
    })
  })

  it('asks when the Keeper works, starting from the default of the server, and sends the answer', async () => {
    schema([instructions, profile, image, mode])
    const { view, chooseDocker, enterRole, create, onCreated } = form()
    await chooseDocker()
    enterRole()
    const picker = view.getByRole('combobox', { name: '언제 일하나' }) as HTMLSelectElement
    expect(picker.value).toBe('autonomous')
    fireEvent.change(picker, { target: { value: 'on_demand' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, ...docker, set(mode, 'on_demand')],
    }))
  })

  it('creates the Keeper without asking when it works if the server does not offer the setting', async () => {
    schema([instructions, profile, image, { ...mode, writable: false }])
    const { view, chooseDocker, enterRole, create, onCreated } = form()
    await chooseDocker()
    enterRole()
    expect(view.queryByRole('combobox', { name: '언제 일하나' })).toBeNull()
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ changes: [withRole, ...docker] }))
  })

  it('keeps the chosen environment while the operator supplies missing instructions', async () => {
    schema()
    const { view, chooseDocker, enterRole, create, onCreated } = form()
    await chooseDocker()
    const input = view.getByLabelText('개별 지시문')
    for (const value of ['', '  \n\t ']) {
      fireEvent.input(input, { target: { value } })
      create()
      expect(postConfigPatchApi).not.toHaveBeenCalled()
      expect(document.activeElement).toBe(input)
      expect(input.getAttribute('aria-describedby')).toBe(view.getByRole('alert').id)
    }
    enterRole()
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
    expect(postConfigPatchApi).toHaveBeenCalledWith(expect.objectContaining({ changes: [withRole, ...docker] }))
  })

  it('does not offer an incomplete write when the server cannot save instructions', async () => {
    schema([profile, image, { ...instructions, writable: false }])
    const { view, create } = form()
    await view.findByRole('alert')
    create()
    expect(postConfigPatchApi).not.toHaveBeenCalled()
  })

  it('ties the server refusal to the instructions and lets the operator correct them', async () => {
    schema()
    vi.mocked(postConfigPatchApi).mockResolvedValueOnce(err({
      kind: 'validation', status: 422, code: 'validation_failed', retryable: false,
      field: instructions.full_key, message: 'The server refusal can be translated.',
    }))
    const { view, chooseDocker, enterRole, create, onCreated } = form()
    await chooseDocker()
    const input = view.getByLabelText('개별 지시문')
    fireEvent.input(input, { target: { value: 'OPERATOR_TODO' } })
    create()
    const alert = await view.findByRole('alert')
    expect(input.getAttribute('aria-invalid')).toBe('true')
    expect(input.getAttribute('aria-describedby')).toBe(alert.id)
    expect(onCreated).not.toHaveBeenCalled()
    enterRole()
    expect(input.hasAttribute('aria-invalid')).toBe(false)
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
  })

  it('does not open a Keeper from a previous session when its write finishes late', async () => {
    schema()
    const { view, chooseDocker, enterRole, create, onCreated } = form()
    await chooseDocker()
    enterRole()
    create()
    expect(postConfigPatchApi).toHaveBeenCalledOnce()
    bumpSessionEpoch()
    await waitFor(() => expect(view.getByRole('button', { name: '만들기' }).hasAttribute('disabled')).toBe(false))
    expect(onCreated).not.toHaveBeenCalled()
  })

  it('says that there is no default order yet, and offers the orders there are', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) =>
      Response.json(String(url).includes('modelsScreenQuery') ? { data: { modelSettings: makeExample({ defaultOrder: null }) } } : {})))
    schema()
    const { view } = form()
    expect(await view.findByText('아직 기본 순서가 없습니다. 모델 화면에서 먼저 정하세요.')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '순서 고르기' }))
    fireEvent.click(view.getByText('main'))
    expect(view.getByRole('group', { name: '모델 순서' }).textContent).toContain('main')
  })

  it('gives the reason of the server when no order can be chosen, and creates the Keeper without one', async () => {
    const problem = 'the reason of the server'
    schema([instructions, profile, image, { ...order, writable: false, problem }])
    const { view, create, onCreated, chooseDocker, enterRole } = form()
    expect(await view.findByText(problem, { exact: false })).toBeTruthy()
    await chooseDocker()
    enterRole()
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({ changes: [withRole, ...docker] }))
  })

  it('links a missing name to the prompt, keeps the dialog open and focuses the name for correction', async () => {
    schema()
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
    schema()
    vi.mocked(postConfigPatchApi).mockResolvedValueOnce(err({
      kind: 'server', message: 'keeper already exists', status: 409, code: null, retryable: false,
    }))
    const { view, create, onCreated, chooseDocker, enterRole } = form()
    await chooseDocker()
    enterRole()
    const apply = view.getByRole('button', { name: '만들기' })
    await waitFor(() => expect(apply.hasAttribute('disabled')).toBe(false))
    create()
    const alert = await view.findByRole('alert')
    expect(alert.textContent).toContain('keeper already exists')
    expect(document.activeElement).toBe(alert)
    expect(apply.parentElement?.previousElementSibling).toBe(alert)
    expect((view.getByLabelText('개별 지시문') as HTMLTextAreaElement).value).toBe(role)
    expect(onCreated).not.toHaveBeenCalled()
  })

  it.each([false, true])('keeps keyboard focus inside while creating and respects movement before failure (%s)', async (moved) => {
    schema()
    let reject!: () => void
    vi.mocked(postConfigPatchApi).mockImplementationOnce(() => new Promise((resolve) => {
      reject = () => resolve(err({ kind: 'server', message: 'name taken', status: 409, code: null, retryable: false }))
    }))
    const { view, create, chooseDocker, enterRole } = form()
    await chooseDocker()
    enterRole()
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
  const endpoint = field('keeper', 'remote_endpoint', { type: 'string' }, null)
  const backend = field('keeper', 'microvm_backend', { type: 'enum', values: ['apple_container', 'microsandbox', 'nerdctl_kata', 'firecracker'] }, null)
  const network = {
    ...field('keeper', 'network_mode', { type: 'enum', values: ['none', 'inherit', 'policy'] }, 'none'),
    policy_backends: ['firecracker', 'apple_container'],
  }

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
    schema()
    const { view, create, onCreated, enterRole } = form()
    const picker = await view.findByRole('combobox', { name: '실행 환경' }) as HTMLSelectElement
    enterRole()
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
      changes: [withRole, set(profile, 'docker'), set(image, 'ocaml')],
    })
  })

  it.each(['use', 'override'])('offers the installed workspace pool and respects the chosen sandbox (%s)', async (choice) => {
    const pool = { ...field('keeper', 'remote_endpoint', { type: 'enum', values: ['lab', 'pool'] }, 'pool'), workspace_pools: ['pool'] }
    schema([instructions, { ...profile, default_value: 'remote_ssh' }, image, pool])
    const { view, create, onCreated, enterRole, chooseDocker } = form()
    const selected = await view.findByRole('combobox', { name: '원격 SSH 연결' }) as HTMLSelectElement
    expect(selected.value).toBe('pool')
    expect(selected.selectedOptions[0]?.textContent).toBe('pool · Firecracker · 오프라인')
    expect(view.getByText(/새 Keeper 기본 · Firecracker 작업 공간/)).toBeTruthy()
    enterRole()
    if (choice === 'override') {
      await chooseDocker()
      expect(view.queryByText(/Firecracker 작업 공간/)).toBeNull()
    }
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: choice === 'override' ? [withRole, ...docker] : [withRole, set(profile, 'remote_ssh'), set(pool, 'pool')],
    }))
  })

  it.each(['line', 'list'])('asks remote SSH for its endpoint (%s) and sends no image', async (source) => {
    const connection = source === 'list'
      ? { ...field('keeper', 'remote_endpoint', { type: 'enum', values: ['lab', 'build'] }, null), workspace_pools: ['build'] }
      : endpoint
    schema([instructions, profile, image, connection, backend])
    const { view, create, onCreated, enterRole } = form()
    const picker = await view.findByRole('combobox', { name: '실행 환경' })
    enterRole()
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
      fireEvent.change(pick, { target: { value: 'build' } })
      expect(view.getByText(/게스트에서 인터넷에 연결할 수 없습니다/)).toBeTruthy()
      fireEvent.change(pick, { target: { value: 'lab' } })
      expect(view.queryByText(/게스트에서 인터넷에 연결할 수 없습니다/)).toBeNull()
    } else {
      fireEvent.input(view.getByLabelText('원격 SSH 연결'), { target: { value: 'lab' } })
    }
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, set(profile, 'remote_ssh'), set(endpoint, 'lab')],
    }))
  })

  it('lets microVM leave its runtime to the host and sends one only when picked', async () => {
    schema([instructions, profile, image, endpoint, backend, network])
    const { view, create, onCreated, enterRole } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'microvm' } })
    enterRole()
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
    const runtimePicker = view.getByRole('combobox', { name: 'microVM 런타임' }) as HTMLSelectElement
    expect(runtimePicker.value).toBe('')
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, set(profile, 'microvm'), set(image, 'base')],
    }))
    for (const runtime of ['nerdctl_kata', 'firecracker']) {
      onCreated.mockClear()
      fireEvent.change(runtimePicker, { target: { value: runtime } })
      create()
      await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
      expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
        changes: [withRole, set(profile, 'microvm'), set(image, 'base'), set(backend, runtime)],
      }))
    }
  })

  it('opens the internet for a new Docker Keeper, and asks remote SSH nothing', async () => {
    schema([instructions, profile, image, endpoint, network])
    const { view, create, onCreated, enterRole, chooseDocker } = form()
    await chooseDocker()
    enterRole()
    const access = view.getByRole('combobox', { name: '인터넷 접근' }) as HTMLSelectElement
    expect([...access.options].map(option => option.value)).toEqual(['', 'none', 'inherit'])
    fireEvent.change(access, { target: { value: 'inherit' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, ...docker, set(network, 'inherit')],
    }))

    fireEvent.change(view.getByRole('combobox', { name: '실행 환경' }), { target: { value: 'remote_ssh' } })
    expect(view.queryByRole('combobox', { name: '인터넷 접근' })).toBeNull()
    fireEvent.input(view.getByLabelText('원격 SSH 연결'), { target: { value: 'lab' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(2))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, set(profile, 'remote_ssh'), set(endpoint, 'lab')],
    }))
  })

  it('uses the advertised host default for policy without writing it to the new Keeper', async () => {
    schema([instructions, profile, image, { ...backend, default_value: 'apple_container' }, network])
    const { view, create, onCreated, enterRole } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'microvm' } })
    enterRole()
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
    fireEvent.change(view.getByRole('combobox', { name: '인터넷 접근' }), { target: { value: 'policy' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
    expect(postConfigPatchApi).toHaveBeenCalledWith(expect.objectContaining({
      changes: [withRole, set(profile, 'microvm'), set(image, 'base'), set(network, 'policy')],
    }))
  })

  it('sends an explicit Firecracker policy and blocks a conflicting runtime change', async () => {
    schema([instructions, profile, image, backend, { ...network, policy_backends: ['firecracker'] }])
    const { view, create, onCreated, enterRole } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'microvm' } })
    enterRole()
    fireEvent.change(view.getByRole('combobox', { name: '샌드박스 이미지' }), { target: { value: 'base' } })
    const runtime = view.getByRole('combobox', { name: 'microVM 런타임' })
    const access = view.getByRole('combobox', { name: '인터넷 접근' }) as HTMLSelectElement
    expect([...access.options].some(option => option.value === 'policy')).toBe(false)
    fireEvent.change(runtime, { target: { value: 'firecracker' } })
    fireEvent.change(access, { target: { value: 'policy' } })
    fireEvent.change(runtime, { target: { value: '' } })
    create()
    expect(postConfigPatchApi).not.toHaveBeenCalled()
    for (const value of ['apple_container', 'nerdctl_kata']) {
      fireEvent.change(runtime, { target: { value } })
      expect(access.value).toBe('policy')
      create()
      expect(postConfigPatchApi).not.toHaveBeenCalled()
    }
    fireEvent.change(runtime, { target: { value: 'firecracker' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith('keeper-alpha'))
    expect(postConfigPatchApi).toHaveBeenCalledWith(expect.objectContaining({
      changes: [withRole, set(profile, 'microvm'), set(image, 'base'), set(backend, 'firecracker'), set(network, 'policy')],
    }))
  })

  it('takes a typed image name when the server sends a line instead of its list', async () => {
    const line = field('keeper', 'sandbox_image', { type: 'string' }, null)
    schema([instructions, profile, line])
    const { view, create, onCreated, enterRole } = form()
    fireEvent.change(await view.findByRole('combobox', { name: '실행 환경' }), { target: { value: 'docker' } })
    enterRole()
    fireEvent.input(view.getByLabelText('샌드박스 이미지'), { target: { value: ' base ' } })
    create()
    await waitFor(() => expect(onCreated).toHaveBeenCalledTimes(1))
    expect(postConfigPatchApi).toHaveBeenLastCalledWith(expect.objectContaining({
      changes: [withRole, ...docker],
    }))
  })
})
