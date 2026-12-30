// @vitest-environment jsdom
import { fireEvent, render, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import type { ConfigSchemaData } from '../../api/config-schema'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isKeeperSandboxGqlUrl, keeperSandboxFoundGqlBody } from '../../test-support/sandboxes-graphql'

const { fetchSchema, postPatch } = vi.hoisted(() => ({ fetchSchema: vi.fn(), postPatch: vi.fn() }))

vi.mock(import('../../api/config-schema'), async (importOriginal) => ({
  ...(await importOriginal()), fetchConfigSchemaApi: fetchSchema, postConfigPatchApi: postPatch,
}))

import { setUpKeeperScreens } from './keeper-screens.test-fixture'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'

type SandboxAnswer = { -readonly [K in keyof SandboxBody]?: SandboxBody[K] }
type SandboxBody = Parameters<typeof keeperSandboxFoundGqlBody>[0]

describe("internet access on the Keeper's own page", () => {
  setUpKeeperScreens()

  const open = (sandbox: SandboxAnswer) => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => Response.json(
      isKeeperSandboxGqlUrl(String(input), 'alpha')
        ? keeperSandboxFoundGqlBody({ keeper: 'alpha', ...sandbox })
        : { tasks: [], entries: [], tools: [] })))
    return render(html`
      <${KeeperWorkSandboxTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
  }

  it('opens with one press for an administrator', async () => {
    fetchSchema.mockResolvedValue(ok({
      target: 'keeper:alpha', keeper: 'alpha', file_exists: true, file_sha256: 'sha-alpha',
      categories: [{
        id: 'sandbox_infra', title: '', field_count: 1,
        fields: [{
          table: 'keeper', key: 'network_mode', full_key: 'keeper.network_mode', env: null,
          kind: { type: 'enum', values: ['none', 'inherit', 'policy'] }, current_value: 'none',
          default_value: 'none', provenance: 'project', value_state: 'written_unshipped', shipped_value: null,
          reload_scope: 'hot_reload', secret: false, writable: true, description: '', entity: null,
        }],
      }],
    } satisfies ConfigSchemaData))
    const sandbox: SandboxAnswer = { backend: 'microvm', guestBackend: 'apple_container', networkMode: 'NONE' }
    postPatch.mockImplementation(async () => {
      sandbox.networkMode = 'INHERIT'
      return ok({})
    })
    const view = open(sandbox)
    const toggle = await view.findByRole('switch', { name: /alpha/ })
    expect(toggle.getAttribute('aria-checked')).toBe('false')
    fireEvent.click(toggle)
    await waitFor(() => expect(postPatch).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
      target: 'keeper:alpha', expectedSha256: 'sha-alpha', changes: [expect.objectContaining({ value: 'inherit' })],
    })))
    // It is read back from the file.
    await waitFor(() => expect(toggle.getAttribute('aria-busy')).toBe('false'))
    expect(toggle.getAttribute('aria-checked')).toBe('true')
  })

  it.each([
    ['a member who may only read', 'worker', { backend: 'microvm', guestBackend: 'apple_container' }],
    ['a managed Firecracker workspace', 'admin', { backend: 'ssh_bound', channel: 'FIRECRACKER_DEFAULT' }],
    ['a machine over SSH', 'admin', { backend: 'ssh_bound', channel: 'SHELL' }],
  ] as const)('only tells it to %s', async (_, role, sandbox) => {
    authSession.value = makeSignedInSession({ role })
    const view = open(sandbox)
    expect((await view.findByTestId('keeper-internet')).textContent).not.toBe('인터넷 접근')
    expect(view.queryByRole('switch', { name: /alpha/ })).toBeNull()
  })
})
