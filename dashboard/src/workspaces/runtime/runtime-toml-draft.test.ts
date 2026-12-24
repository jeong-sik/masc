import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { committedRuntimeTomlConfigFixture } from '../../lib/runtime-config-receipt.test-fixture'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RuntimeConfigTab } from './runtime-config-tab'

const path = '/ws/runtime.toml'
const file = { revision: '1'.repeat(64), text: '[runtime]\n' }

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  Object.assign(file, { revision: '1'.repeat(64), text: '[runtime]\n' })
})

afterEach(() => {
  cleanup()
  bumpSessionEpoch()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
})

/** `saved` holds back the answer to a save. */
function serve(saved: Promise<void> = Promise.resolve()) {
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url.includes('RuntimeConfigRaw')) {
      return Response.json({ data: { runtimeConfigRaw: { path, sourceRevision: file.revision, sourceText: file.text, matchesLoadedConfig: true } } })
    }
    if (url.endsWith('/raw/preview')) {
      const validation = { valid: true, schema_version: 1, current_schema_version: 1, forward_schema: false, issues: [] }
      return Response.json({ ok: true, validation, can_save: true, runtime_validation: null, exact_output_warnings: [] })
    }
    if (url.endsWith('/raw')) {
      await saved
      file.text = String(JSON.parse(String(init?.body)).source_text)
      const receipt = committedRuntimeTomlConfigFixture({ ok: true, path, file_name: 'runtime.toml', source_text: file.text })
      file.revision = receipt.source_revision
      return Response.json(receipt)
    }
    return Response.json({})
  }))
}

const open = async () => {
  const view = render(html`<${RuntimeConfigTab} section="toml" />`)
  await waitFor(() => expect(field().readOnly).toBe(false))
  return view
}
const field = () => screen.getByLabelText<HTMLTextAreaElement>('runtime.toml 원문')
const write = (value: string) => fireEvent.input(field(), { target: { value } })
const asksBeforeLeaving = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

it('keeps text nobody saved while the editor is away, and asks before the tab closes', async () => {
  serve()
  const view = await open()
  expect(asksBeforeLeaving()).toBe(false)
  write('[runtime]\n# mine\n')
  view.unmount()
  expect(asksBeforeLeaving()).toBe(true)
  await open()
  expect(field().value).toBe('[runtime]\n# mine\n')
  expect(screen.getByRole('button', { name: '변경 미리보기' })).toHaveProperty('disabled', false)
})

it('compares that text with a file that was saved meanwhile, and writes over neither', async () => {
  serve()
  const view = await open()
  write('[runtime]\n# mine\n')
  view.unmount()
  Object.assign(file, { revision: '2'.repeat(64), text: '[runtime]\n# theirs\n' })
  await open()
  expect(await screen.findByRole('region', { name: '원문 변경 비교' })).toBeTruthy()
  expect(field().value).toBe('[runtime]\n# mine\n')
})

it('takes the text for saved when the file holds it already', async () => {
  serve()
  const view = await open()
  write('[runtime]\n# mine\n')
  view.unmount()
  Object.assign(file, { revision: '2'.repeat(64), text: '[runtime]\n# mine\n' })
  await open()
  expect(screen.queryByRole('region', { name: '원문 변경 비교' })).toBeNull()
  expect(asksBeforeLeaving()).toBe(false)
})

it('reads the file again when nothing was changed in it', async () => {
  serve()
  const view = await open()
  view.unmount()
  Object.assign(file, { revision: '2'.repeat(64), text: '[runtime]\n# theirs\n' })
  await open()
  expect(field().value).toBe('[runtime]\n# theirs\n')
})

it('knows that the text is saved when the answer comes while the editor is away', async () => {
  let answer = () => {}
  serve(new Promise((resolve) => { answer = resolve }))
  const view = await open()
  write('[runtime]\n# mine\n')
  fireEvent.click(screen.getByRole('button', { name: '변경 미리보기' }))
  await waitFor(() => expect(screen.getByRole('button', { name: '설정 저장' })).toHaveProperty('disabled', false))
  fireEvent.click(screen.getByRole('button', { name: '설정 저장' }))
  await waitFor(() => expect(vi.mocked(fetch).mock.calls.some(([url]) => String(url).endsWith('/raw'))).toBe(true))
  view.unmount()
  expect(asksBeforeLeaving()).toBe(true)
  answer()
  await waitFor(() => expect(asksBeforeLeaving()).toBe(false))
  await open()
  expect(screen.queryByRole('region', { name: '원문 변경 비교' })).toBeNull()
})

it('drops the text with the session it was written in', async () => {
  serve()
  const view = await open()
  write('[runtime]\n# mine\n')
  view.unmount()
  bumpSessionEpoch()
  await open()
  expect(field().value).toBe('[runtime]\n')
})
