import { html } from '../../lib/html'
import assert from 'node:assert/strict'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { ConfigFieldSpec, ConfigPatchChange, ConfigSchemaData } from '../../api/config-schema'
import {
  KeeperGroupSettings,
  groupSettingsChanges,
  groupSettingsDraft,
  groupSettingsTarget,
  type GroupSettingsTransport,
} from './keeper-group-settings'

const INSTRUCTIONS = 'Cite exact lines.\nSign off.'

function field(
  key: string,
  kind: ConfigFieldSpec['kind'],
  currentValue: unknown,
): ConfigFieldSpec {
  return {
    table: 'group',
    key,
    full_key: `group.${key}`,
    env: null,
    entity: null,
    current_value: currentValue,
    default_value: null,
    provenance: 'project',
    value_state: 'written_unshipped',
    shipped_value: null,
    reload_scope: 'next_turn',
    secret: false,
    writable: true,
    description: '',
    kind,
  }
}

function reviewersSchema(): ConfigSchemaData {
  return {
    target: 'group:reviewers',
    keeper: null,
    file_exists: true,
    file_sha256: 'sha-1',
    categories: [
      {
        id: 'keepers_autonomy',
        title: 'Keepers & Autonomy',
        field_count: 4,
        fields: [
          field('name', { type: 'string' }, 'Reviewers'),
          field('description', { type: 'text' }, 'PR reviews'),
          field('instructions', { type: 'text' }, INSTRUCTIONS),
          field('goals', { type: 'string_list' }, ['g-1', 'g-2']),
        ],
      },
    ],
  }
}

type PatchCall = {
  readonly target: string
  readonly expectedSha256: string
  readonly dryRun: boolean
  readonly changes: readonly ConfigPatchChange[]
}

function transportAnswering(read: () => Result<ConfigSchemaData, ApiError>) {
  const patches: PatchCall[] = []
  let nextPatch: Result<unknown, ApiError> = ok({ applied: true })
  const transport: GroupSettingsTransport = {
    loadSchema: vi.fn(() => Promise.resolve(read())),
    patch: vi.fn((params: PatchCall) => {
      patches.push(params)
      return Promise.resolve(nextPatch)
    }),
  }
  return {
    transport,
    patches,
    answerPatchWith: (result: Result<unknown, ApiError>): void => {
      nextPatch = result
    },
    loadCalls: () => vi.mocked(transport.loadSchema).mock.calls.length,
  }
}

function apiError(kind: ApiError['kind'], message: string, status: number): ApiError {
  return { kind, status, code: null, message, retryable: false }
}

describe('KeeperGroupSettings', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    resetAuthStateForTests()
  })

  it('names the group file as the target', () => {
    expect(groupSettingsTarget('reviewers')).toBe('group:reviewers')
  })

  it('opens the draft on the file values and sends nothing for an untouched form', () => {
    const schema = reviewersSchema()
    expect(groupSettingsDraft(schema)).toEqual({
      'group.name': 'Reviewers',
      'group.description': 'PR reviews',
      'group.instructions': INSTRUCTIONS,
      'group.goals': 'g-1, g-2',
    })
    expect(groupSettingsChanges(schema, groupSettingsDraft(schema))).toEqual([])
  })

  it('turns a changed field into one op and splits goals on commas', () => {
    const schema = reviewersSchema()
    const changes = groupSettingsChanges(schema, {
      ...groupSettingsDraft(schema),
      'group.name': 'Review crew',
      'group.goals': ' g-2 , g-3 ,, ',
    })
    expect(changes).toEqual([
      { op: 'set_string', table: 'group', key: 'name', full_key: 'group.name', value: 'Review crew' },
      { op: 'set_string_array', table: 'group', key: 'goals', full_key: 'group.goals', value: ['g-2', 'g-3'] },
    ])
  })

  it('preserves unsaved changes on Escape until discard is confirmed', async () => {
    const server = transportAnswering(() => ok(reviewersSchema()))
    const onClose = vi.fn()
    const view = render(html`<${KeeperGroupSettings} groupId="reviewers" transport=${server.transport} onClose=${onClose} />`)
    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement
    fireEvent.input(name, { target: { value: 'Review crew' } })
    fireEvent.keyDown(name, { key: 'Escape' })
    fireEvent.click(view.getByRole('button', { name: '계속 편집' }))
    expect(onClose).not.toHaveBeenCalled()
    expect(name.value).toBe('Review crew')
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    fireEvent.click(view.getByRole('button', { name: '버리고 닫기' }))
    expect(onClose).toHaveBeenCalledOnce()
    expect(server.patches).toEqual([])
  })

  it('reads the group file and saves only what changed', async () => {
    const server = transportAnswering(() => ok(reviewersSchema()))
    const onSaved = vi.fn()
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="reviewers" transport=${server.transport} onSaved=${onSaved} />`)

    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement
    expect(name.value).toBe('Reviewers')
    expect((view.getByTestId('kgb-settings-instructions') as HTMLTextAreaElement).value).toBe(INSTRUCTIONS)
    expect((view.getByTestId('kgb-settings-goals') as HTMLInputElement).value).toBe('g-1, g-2')
    expect(server.loadCalls()).toBe(1)
    expect(server.transport.loadSchema).toHaveBeenCalledWith('group:reviewers', expect.any(AbortSignal))
    expect((view.getByTestId('kgb-settings-save') as HTMLButtonElement).disabled).toBe(true)

    fireEvent.input(name, { target: { value: 'Review crew' } })
    fireEvent.click(view.getByTestId('kgb-settings-save'))

    await waitFor(() => expect(view.getByTestId('kgb-settings-status').textContent).toBe('저장됨'))
    expect(server.patches).toEqual([
      {
        target: 'group:reviewers',
        expectedSha256: 'sha-1',
        dryRun: false,
        changes: [
          { op: 'set_string', table: 'group', key: 'name', full_key: 'group.name', value: 'Review crew' },
        ],
      },
    ])
    expect(onSaved).toHaveBeenCalledTimes(1)
    await waitFor(() => expect(server.loadCalls()).toBe(2))
  })

  it('shows the reason the server refused and keeps the draft', async () => {
    const server = transportAnswering(() => ok(reviewersSchema()))
    server.answerPatchWith(err(apiError(
      'validation', 'group config parse failed: [group].name must not be blank', 422,
    )))
    const onSaved = vi.fn()
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="reviewers" transport=${server.transport} onSaved=${onSaved} />`)
    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement

    fireEvent.input(name, { target: { value: '  ' } })
    fireEvent.click(view.getByTestId('kgb-settings-save'))

    const status = await view.findByTestId('kgb-settings-status')
    expect(status.textContent).toBe('저장 실패: group config parse failed: [group].name must not be blank')
    expect((view.getByTestId('kgb-settings-name') as HTMLInputElement).value).toBe('  ')
    expect(server.patches).toHaveLength(1)
    expect(server.loadCalls()).toBe(1)
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('reports a file changed elsewhere, keeps the draft, and rereads on request', async () => {
    const server = transportAnswering(() => ok(reviewersSchema()))
    server.answerPatchWith(err(apiError('conflict_cas', 'configuration changed on disk', 409)))
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="reviewers" transport=${server.transport} />`)
    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement

    fireEvent.input(name, { target: { value: 'Review crew' } })
    fireEvent.click(view.getByTestId('kgb-settings-save'))

    expect((await view.findByTestId('kgb-settings-status')).textContent)
      .toBe('다른 곳에서 이 그룹 파일이 바뀌었습니다. 다시 읽은 뒤 덮어쓰세요.')
    expect((view.getByTestId('kgb-settings-name') as HTMLInputElement).value).toBe('Review crew')

    fireEvent.click(view.getByTestId('kgb-settings-reload'))
    expect(server.loadCalls()).toBe(1)
    fireEvent.click(view.getByRole('button', { name: '버리고 새로고침' }))
    await waitFor(() =>
      expect((view.getByTestId('kgb-settings-name') as HTMLInputElement).value).toBe('Reviewers'))
    expect(server.loadCalls()).toBe(2)
  })

  it('says when the group has no file to read', async () => {
    const server = transportAnswering(() => err(apiError('not_found', 'group config ghost not found', 404)))
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="ghost" transport=${server.transport} />`)

    expect((await view.findByTestId('kgb-settings-error')).textContent)
      .toBe('그룹 설정을 읽지 못했습니다: group config ghost not found')
    expect(server.loadCalls()).toBe(1)
    expect(view.queryByTestId('kgb-settings')).toBeNull()
  })

  it('opens a file the server reports as not writable read-only and sends nothing for it', async () => {
    const schema = reviewersSchema()
    const goals = schema.categories[0]!.fields.find((field) => field.key === 'goals')
    assert(goals !== undefined)
    expect(groupSettingsChanges({ ...schema, categories: [{ ...schema.categories[0]!, fields: [{ ...goals, writable: false }] }] }, {
      ...groupSettingsDraft(schema),
      'group.goals': 'g-9',
    })).toEqual([])

    const notWritable: ConfigSchemaData = {
      ...schema,
      categories: [{ ...schema.categories[0]!, fields: schema.categories[0]!.fields.map((field) => ({ ...field, writable: false })) }],
    }
    const server = transportAnswering(() => ok(notWritable))
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="reviewers" transport=${server.transport} />`)
    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement

    expect(name.disabled).toBe(true)
    expect(name.value).toBe('Reviewers')
    expect((view.getByTestId('kgb-settings-save') as HTMLButtonElement).disabled).toBe(true)
    expect(view.getByTestId('kgb-settings-readonly').textContent).toContain('[group] 머리글')
    expect(server.patches).toHaveLength(0)
  })

  it('lets an operator who cannot admin read and not write', async () => {
    authSession.value = makeSignedInSession({ role: 'player' })
    const server = transportAnswering(() => ok(reviewersSchema()))
    const view = render(html`<${KeeperGroupSettings} onClose=${vi.fn()} groupId="reviewers" transport=${server.transport} />`)

    const name = await view.findByTestId('kgb-settings-name') as HTMLInputElement
    expect(name.disabled).toBe(true)
    expect((view.getByTestId('kgb-settings-instructions') as HTMLTextAreaElement).disabled).toBe(true)
    expect((view.getByTestId('kgb-settings-save') as HTMLButtonElement).disabled).toBe(true)
    expect(view.getByText('읽기 전용')).toBeTruthy()
    expect(server.patches).toHaveLength(0)
  })
})
