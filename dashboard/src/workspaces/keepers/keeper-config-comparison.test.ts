// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import {
  fetchConfigSchemaApi, postConfigPatchApi, type ConfigFieldSpec, type ConfigSchemaData,
} from '../../api/config-schema'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KeeperConfigComparison } from './keeper-config-comparison'

vi.mock('../../api/config-schema', async (importOriginal) => ({
  ...await importOriginal<typeof import('../../api/config-schema')>(),
  fetchConfigSchemaApi: vi.fn(),
  postConfigPatchApi: vi.fn(),
}))

type Answer = Awaited<ReturnType<typeof postConfigPatchApi>>

const role: ConfigFieldSpec = {
  table: 'keeper', key: 'instructions', full_key: 'keeper.instructions',
  kind: { type: 'text' }, current_value: 'Read\nthe file', default_value: '',
  env: null, entity: null, provenance: 'keeper', value_state: 'written_unshipped',
  shipped_value: null, reload_scope: 'next_turn', secret: false, writable: true, description: '',
}
const image: ConfigFieldSpec = {
  ...role, key: 'sandbox_image', full_key: 'keeper.sandbox_image',
  kind: { type: 'string' }, current_value: 'base',
}

function schema(name: string, revision: string, fields = [role, image]): ConfigSchemaData {
  return {
    target: `keeper:${name}`, keeper: name, file_exists: true, file_sha256: revision,
    categories: [{ id: 'keepers_autonomy', title: 'Keeper', field_count: fields.length, fields }],
  }
}

function diff(text: string, revision = 'first'): Answer {
  return ok({
    applied: false, dry_run: true, target: 'keepers/alpha.toml', changed: true,
    before_sha256: revision, new_sha256: 'result', snapshot_id: null,
    reload_scope: 'next_turn', unified_diff: `+${text}`, diff_hunks: [], validation_warnings: [],
  })
}

const refused: Answer = err({
  kind: 'validation', code: 'validation_failed', status: 422, retryable: false, message: 'Missing role',
})

// Let the server answer even after cancellation, in the order chosen by the test.
function submit(view: ReturnType<typeof render>) {
  const patch = vi.mocked(postConfigPatchApi)
  const answers: Array<(answer: Answer) => void> = []
  patch.mockImplementationOnce(() => new Promise<Answer>((resolve) => answers.push(resolve)))
  fireEvent.click(view.getByRole('button', { name: 'Dry-Run Diff 계산' }))
  const call = patch.mock.calls.at(-1)
  const resolve = answers[0]
  if (!call || !resolve) throw new Error('No config preview requested')
  const [request, signal] = call
  expect(request.dryRun).toBe(true)
  return { request, signal, answer: (result: Answer) => act(async () => { resolve(result) }) }
}

function panel(name = 'alpha') {
  return html`<${KeeperDebugCompanion}
    keeperName=${name} ownership=${{ kind: 'operator' }}
    focusTurn=${{ turnRef: 'config', tab: 'config-diff', seq: 1 }}
    onInspect=${vi.fn()} onClose=${vi.fn()}
  />`
}

const result = { name: '설정 변경 미리보기' }
const editor = { name: '새 값' }

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.mocked(fetchConfigSchemaApi).mockResolvedValue(ok(schema('alpha', 'first')))
})

afterEach(() => {
  cleanup()
  vi.resetAllMocks()
  resetAuthStateForTests()
})

it('retires a displayed result and a pending refusal when the operator edits the role or changes field', async () => {
  const view = render(panel())
  const input = await view.findByRole('textbox', editor)
  const text = 'Review\n  the file'
  fireEvent.input(input, { target: { value: text } })
  const preview = submit(view)
  expect(preview.request).toEqual({
    target: 'keeper:alpha', expectedSha256: 'first', dryRun: true,
    changes: [{ op: 'set_string', table: role.table, key: role.key, full_key: role.full_key, value: text }],
  })
  await preview.answer(diff('review'))
  expect(view.getByRole('region', result).textContent).toContain('review')
  fireEvent.input(input, { target: { value: 'edited' } })
  expect(view.queryByRole('region', result)).toBeNull()
  const pending = submit(view)
  fireEvent.change(view.getByRole('combobox'), { target: { value: image.full_key } })
  expect(pending.signal?.aborted).toBe(true)
  await pending.answer(refused)
  expect(view.queryByRole('alert')).toBeNull()
  const changed = submit(view)
  expect(changed.request.changes).toEqual([expect.objectContaining({ key: image.key, value: 'base' })])
  await changed.answer(refused)
  expect(view.getByRole('alert').textContent).toContain('Missing role')
  fireEvent.input(view.getByRole('textbox', editor), { target: { value: 'ocaml' } })
  expect(view.queryByRole('alert')).toBeNull()
})

it('uses only the latest answer even when the two submitted previews are identical', async () => {
  const view = render(panel())
  await view.findByRole('textbox', editor)
  const first = submit(view)
  const second = submit(view)
  expect(first.request).toEqual(second.request)
  expect(first.signal?.aborted).toBe(true)
  await second.answer(diff('latest'))
  await first.answer(diff('earlier'))
  expect(view.getByRole('region', result).textContent).toContain('latest')
  const pending = submit(view)
  fireEvent.input(view.getByRole('textbox', editor), { target: { value: 'different' } })
  await pending.answer(diff('late'))
  expect(view.queryByRole('region', result)).toBeNull()
})

it('keeps the draft across tabs and compares against the file read on return', async () => {
  const comparison = (active: boolean) => html`<${KeeperConfigComparison} keeperName="alpha" active=${active} />`
  const view = render(comparison(false))
  expect(fetchConfigSchemaApi).not.toHaveBeenCalled()
  view.rerender(comparison(true))
  fireEvent.input(await view.findByRole('textbox', editor), { target: { value: 'my change' } })
  const old = submit(view)
  view.rerender(comparison(false))
  expect(old.signal?.aborted).toBe(true)
  vi.mocked(fetchConfigSchemaApi).mockResolvedValue(ok(schema('alpha', 'second')))
  view.rerender(comparison(true))
  await view.findByRole('textbox', editor)
  const current = submit(view)
  expect(current.request.expectedSha256).toBe('second')
  expect(current.request.changes[0]?.value).toBe('my change')
  await current.answer(diff('reloaded', 'second'))
  await old.answer(refused)
  expect(view.queryByRole('alert')).toBeNull()
  expect(view.getByRole('region', result).textContent).toContain('reloaded')
})

it('does not carry the previous Keeper’s typed instructions into a new comparison', async () => {
  const view = render(panel())
  fireEvent.input(await view.findByRole('textbox', editor), { target: { value: 'alpha only' } })
  const old = submit(view)
  vi.mocked(fetchConfigSchemaApi).mockResolvedValue(ok(schema('beta', 'next', [image])))
  view.rerender(panel('beta'))
  await view.findByRole('textbox', editor)
  await old.answer(diff('alpha only'))
  expect(view.queryByRole('region', result)).toBeNull()
  const next = submit(view)
  expect(next.request.target).toBe('keeper:beta')
  expect(next.request.changes).toEqual([expect.objectContaining({ key: image.key, value: 'base' })])
  await next.answer(refused)
})
