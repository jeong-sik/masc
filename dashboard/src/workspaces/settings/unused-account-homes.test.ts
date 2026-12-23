// @vitest-environment jsdom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { UnusedAccountHomes } from './unused-account-homes'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const UNUSED = '/api/v1/setup/host-accounts/unused'

const codexHome = {
  client: 'codex', account_id: 'codex-login-1', modified_at: '2026-12-19T09:00:00Z', integration_id: 'codex',
  account: { state: 'read', email: 'codex@example.com', plan: ['pro'] },
}
const claudeHome = {
  client: 'claude', account_id: 'claude-login-1', modified_at: '2026-12-18T09:00:00Z', integration_id: 'claude-code',
  account: { state: 'not_read', cause: 'source_unavailable' },
}
const pendingHome = {
  client: 'claude', account_id: 'pending-login', modified_at: '2026-12-19T10:00:00Z', integration_id: 'claude-code',
  account: { state: 'not_read', cause: 'source_unavailable' },
}

interface Server {
  readonly posts: { readonly url: string; readonly body: unknown }[]
  listReads: number
}

function serve(homes: () => readonly unknown[], answers: Readonly<Record<string, () => Response>> = {}): Server {
  const server: Server = { posts: [], listReads: 0 }
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (init?.method === 'POST') {
      server.posts.push({ url, body: JSON.parse(String(init.body)) })
      const answer = answers[url]
      return answer === undefined ? jsonResponse({ error: 'unexpected' }, 500) : answer()
    }
    if (url === UNUSED) {
      server.listReads += 1
      return jsonResponse({ accounts: homes() })
    }
    if (url === '/api/v1/setup/host-accounts/models/codex') {
      return jsonResponse({
        integration_id: 'codex',
        account_availability_verified: false,
        models: [
          { id: 'gpt-6', max_context: 400_000, supports_image_input: true },
          { id: 'gpt-5.6', max_context: 272_000, supports_image_input: null },
        ],
      })
    }
    return jsonResponse({})
  }) as typeof fetch
  return server
}

const row = (root: ParentNode, key: string) =>
  root.querySelector<HTMLElement>(`[data-testid="unused-account-home-${key}"]`)

const button = (root: ParentNode, testId: string) => root.querySelector<HTMLButtonElement>(`[data-testid="${testId}"]`)

describe('Settings → Providers & Models: account folders runtime.toml does not declare', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-unused' })
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const mount = (props: { readonly pendingLoginId?: string | null; readonly onChanged?: () => void } = {}) =>
    render(html`
      <${UnusedAccountHomes} revision=${0} pendingLoginId=${props.pendingLoginId ?? null}
        onChanged=${props.onChanged ?? vi.fn()} />
    `, { container })

  it('lists the folders, leaves out the login whose models are being chosen, and checks one', async () => {
    const server = serve(() => [pendingHome, codexHome, claudeHome], {
      [`${UNUSED}/check`]: () => jsonResponse({ authenticated: true }),
    })
    mount({ pendingLoginId: 'pending-login' })
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    expect(row(container, 'claude/claude-login-1')).not.toBeNull()
    expect(row(container, 'claude/pending-login')).toBeNull()
    expect(container.textContent).toContain('쓰이지 않는 계정 폴더 2개')

    button(codex, 'unused-account-home-check')!.click()
    await vi.waitFor(() => expect(codex.textContent).toContain('로그인됨'))
    expect(server.posts).toEqual([{ url: `${UNUSED}/check`, body: { client: 'codex', account_id: 'codex-login-1' } }])
  })

  it("names each folder's account from its login file, or why it was not read", async () => {
    serve(() => [codexHome, claudeHome])
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    const line = (item: ParentNode) => item.querySelector('[data-testid="unused-account-home-account"]')?.textContent?.trim()
    expect(line(codex)).toBe('codex@example.com · pro')
    expect(line(row(container, 'claude/claude-login-1')!)).toBe('계정 미확인 (로그인 파일을 읽지 못함)')
    expect(container.querySelector('[data-testid="unused-account-homes"] h3')?.textContent).toBe('쓰이지 않는 계정 폴더 2개')
  })

  it('refuses the list when a folder names a cause the server does not spell', async () => {
    serve(() => [codexHome, { ...claudeHome, account: { state: 'not_read', cause: 'unavailable' } }])
    mount()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="unused-account-homes-failed"]')).not.toBeNull())
    expect(row(container, 'codex/codex-login-1')).toBeNull()
  })

  it('tells a folder with no account from a client that gave no answer', async () => {
    const answers = [
      () => jsonResponse({ authenticated: false }),
      () => jsonResponse({ error: 'The official client gave no answer about this home.' }, 503),
    ]
    serve(() => [codexHome, claudeHome], { [`${UNUSED}/check`]: () => answers.shift()!() })
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(codex, 'unused-account-home-check')!.click()
    await vi.waitFor(() => expect(codex.textContent).toContain('로그인 안 됨'))
    const claude = row(container, 'claude/claude-login-1')!
    button(claude, 'unused-account-home-check')!.click()
    await vi.waitFor(() => expect(claude.textContent).toContain('확인 실패'))
    expect(claude.textContent).not.toContain('로그인 안 됨')
  })

  it("says each folder's client, id, account and check answer on its closed line", async () => {
    serve(() => [codexHome, claudeHome], {
      [`${UNUSED}/check`]: () => jsonResponse({ error: 'The official client gave no answer about this home.' }, 503),
    })
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    const summary = codex.querySelector('summary')!
    expect(codex.tagName).toBe('DETAILS')
    expect((codex as HTMLDetailsElement).open).toBe(false)
    expect(summary.querySelector('.set-provider-name')?.textContent).toBe('Codex')
    expect(summary.querySelector('.set-provider-id')?.textContent).toBe('codex-login-1')
    expect(summary.querySelector('.set-provider-account')?.textContent).toBe('codex@example.com · pro')
    expect(summary.querySelector('button')).toBeNull()
    expect(button(codex, 'unused-account-home-remove')!.getAttribute('aria-label')).toBe('삭제 · Codex (codex-login-1)')

    button(codex, 'unused-account-home-check')!.click()
    // A failed check still marks the closed line, apart from a folder never checked.
    await vi.waitFor(() => expect(summary.textContent).toContain('확인 실패'))
    expect(row(container, 'claude/claude-login-1')!.querySelector('summary')!.textContent).not.toContain('확인 실패')
  })

  it('adds a folder with the models chosen, then reads the list again', async () => {
    let homes: readonly unknown[] = [codexHome]
    const server = serve(() => homes, {
      [`${UNUSED}/add`]: () => {
        homes = []
        return jsonResponse({ ok: true, provider_id: 'codex_9f8e7d6c', runtime_ids: ['codex_9f8e7d6c.gpt-5.6_aa'], commit: {} })
      },
    })
    const onChanged = vi.fn()
    mount({ onChanged })
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(codex, 'unused-account-home-add')!.click()
    const picker = await vi.waitFor(() => {
      const group = container.querySelector<HTMLElement>('[data-testid="host-account-models"]')
      expect(group?.querySelectorAll('input[type="checkbox"]').length).toBe(2)
      return group!
    })
    fireEvent.click(picker.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')[1]!)
    const add = button(picker, 'host-account-add')!
    await vi.waitFor(() => expect(add.disabled).toBe(false))
    add.click()

    await vi.waitFor(() => expect(container.querySelector('[data-testid="unused-account-homes"]')).toBeNull())
    expect(server.posts).toEqual([
      { url: `${UNUSED}/add`, body: { client: 'codex', account_id: 'codex-login-1', models: ['gpt-5.6'] } },
    ])
    expect(onChanged).toHaveBeenCalledTimes(1)
    expect(server.listReads).toBe(2)
  })

  it('removes a folder only after the second click, saying the keychain entry stays', async () => {
    let homes: readonly unknown[] = [claudeHome]
    const server = serve(() => homes, {
      [`${UNUSED}/remove`]: () => {
        homes = []
        return jsonResponse({ ok: true })
      },
    })
    mount()
    const claude = await vi.waitFor(() => {
      const found = row(container, 'claude/claude-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(claude, 'unused-account-home-remove')!.click()
    const confirm = await vi.waitFor(() => {
      const go = button(claude, 'unused-account-home-remove-go')
      expect(go).not.toBeNull()
      return go!
    })
    expect(claude.textContent).toContain('Claude Code 키체인 항목은 남습니다.')
    expect(server.posts).toEqual([])
    confirm.click()

    await vi.waitFor(() => expect(container.querySelector('[data-testid="unused-account-homes"]')).toBeNull())
    expect(server.posts).toEqual([{ url: `${UNUSED}/remove`, body: { client: 'claude', account_id: 'claude-login-1' } }])
  })

  it('keeps a lost addition\'s warning after its folder leaves the list', async () => {
    let homes: readonly unknown[] = [codexHome]
    serve(() => homes, {
      // The server wrote runtime.toml, but the answer never came back whole.
      [`${UNUSED}/add`]: () => {
        homes = []
        return jsonResponse({ error: 'upstream closed' }, 502)
      },
    })
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(codex, 'unused-account-home-add')!.click()
    const picker = await vi.waitFor(() => {
      const group = container.querySelector<HTMLElement>('[data-testid="host-account-models"]')
      expect(group?.querySelectorAll('input[type="checkbox"]').length).toBe(2)
      return group!
    })
    fireEvent.click(picker.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')[0]!)
    const add = button(picker, 'host-account-add')!
    await vi.waitFor(() => expect(add.disabled).toBe(false))
    add.click()

    await vi.waitFor(() => expect(row(container, 'codex/codex-login-1')).toBeNull())
    const card = container.querySelector('[data-testid="unused-account-homes"]')
    expect(card?.querySelector('[role="alert"]')?.textContent).toContain('다시 추가하기 전에 목록을 확인하세요')
  })

  it('names an addition the server refused before writing, and does not read the list again', async () => {
    const onChanged = vi.fn()
    const server = serve(() => [codexHome], {
      [`${UNUSED}/add`]: () => jsonResponse(
        { error: 'The official client could not be started.', code: 'runtime_config_not_written' },
        503,
      ),
    })
    mount({ onChanged })
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(codex, 'unused-account-home-add')!.click()
    const picker = await vi.waitFor(() => {
      const group = container.querySelector<HTMLElement>('[data-testid="host-account-models"]')
      expect(group?.querySelectorAll('input[type="checkbox"]').length).toBe(2)
      return group!
    })
    fireEvent.click(picker.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')[0]!)
    const add = button(picker, 'host-account-add')!
    await vi.waitFor(() => expect(add.disabled).toBe(false))
    const readsBefore = server.listReads
    add.click()

    const card = container.querySelector('[data-testid="unused-account-homes"]')
    await vi.waitFor(() =>
      expect(card?.querySelector('[role="alert"]')?.textContent).toBe('계정 추가 실패: The official client could not be started.'))
    expect(server.listReads).toBe(readsBefore)
    expect(onChanged).not.toHaveBeenCalled()
    expect(row(container, 'codex/codex-login-1')).not.toBeNull()
  })

  it('keeps a failed removal\'s reason after its folder leaves the list', async () => {
    let homes: readonly unknown[] = [claudeHome]
    serve(() => homes, {
      [`${UNUSED}/remove`]: () => {
        homes = []
        return jsonResponse({ error: 'The account home is no longer on disk.' }, 404)
      },
    })
    mount()
    const claude = await vi.waitFor(() => {
      const found = row(container, 'claude/claude-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(claude, 'unused-account-home-remove')!.click()
    const confirm = await vi.waitFor(() => {
      const go = button(claude, 'unused-account-home-remove-go')
      expect(go).not.toBeNull()
      return go!
    })
    confirm.click()

    await vi.waitFor(() => expect(row(container, 'claude/claude-login-1')).toBeNull())
    const card = container.querySelector('[data-testid="unused-account-homes"]')
    expect(card?.querySelector('[role="alert"]')?.textContent).toContain('계정 폴더 삭제 실패')
  })

  it('closes the model picker of a folder once that folder is removed', async () => {
    let homes: readonly unknown[] = [codexHome]
    serve(() => homes, {
      [`${UNUSED}/remove`]: () => {
        homes = []
        return jsonResponse({ ok: true })
      },
    })
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    button(codex, 'unused-account-home-add')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="host-account-models"]')).not.toBeNull())
    button(codex, 'unused-account-home-remove')!.click()
    const confirm = await vi.waitFor(() => {
      const go = button(codex, 'unused-account-home-remove-go')
      expect(go).not.toBeNull()
      return go!
    })
    confirm.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="host-account-models"]')).toBeNull())
  })

  it('offers no addition for a folder whose client has no setup row', async () => {
    serve(() => [{ ...codexHome, integration_id: null }])
    mount()
    const codex = await vi.waitFor(() => {
      const found = row(container, 'codex/codex-login-1')
      expect(found).not.toBeNull()
      return found!
    })
    expect(button(codex, 'unused-account-home-add')!.disabled).toBe(true)
    expect(button(codex, 'unused-account-home-remove')!.disabled).toBe(false)
  })
})
