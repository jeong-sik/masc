// @vitest-environment jsdom

import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { RuntimeWorkspace } from './index'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise(resolve => setTimeout(resolve, ms))
}

function graphqlOp(url: string): string | null {
  if (!url.includes('/graphql?')) return null
  return new URL(url, 'http://localhost').searchParams.get('operationName')
}

function prompt(key: string, overrides: Record<string, unknown> = {}) {
  return {
    key,
    overrideDefaultMoved: false,
    category: 'keeper',
    operatorSurface: 'PRIMARY',
    authoringIssues: [],
    description: `${key} 설명`,
    effective: '<world>\n</world>',
    fileValue: '<world>\n</world>',
    overrideValue: null,
    filePath: '/workspace/.masc/config/prompts/keeper.md',
    fileExists: true,
    source: 'FILE',
    hasOverride: false,
    charCount: 16,
    requiredFile: false,
    templateVariables: [],
    ...overrides,
  }
}

interface Post { readonly url: string; readonly body: unknown }

function serve(
  prompts: readonly unknown[],
  answer: (body: unknown) => Response | Promise<Response>,
  heldBack: readonly unknown[] = [],
) {
  const posts: Post[] = []
  let catalogReads = 0
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (init?.method === 'POST') {
      const body: unknown = JSON.parse(String(init.body))
      posts.push({ url, body })
      return answer(body)
    }
    if (graphqlOp(url) === 'PromptsTabCatalogQuery') {
      catalogReads += 1
      return jsonResponse({ data: { prompts: { prompts, heldBack } } })
    }
    return jsonResponse({})
  }) as typeof fetch
  return { posts, catalogReads: () => catalogReads }
}

const applied = (key: string, source: string) => jsonResponse({
  ok: true,
  message: `Override saved for ${key}`,
  key,
  source,
  effective: 'x',
  curator_refresh: null,
})

describe('Runtime → Prompts', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    resetShellStateForTests()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    // Drafts and requests outlast the tab within a session; a new one starts empty.
    bumpSessionEpoch()
    resetShellStateForTests()
    container.remove()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const mount = (subroute = 'prompts') =>
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
  const lastToast = () => shellToasts.value.at(-1)
  const listKeys = () => Array.from(container.querySelectorAll('[role="listitem"] .mono')).map(n => n.textContent)
  const pick = async (key: string) => {
    const row = await vi.waitFor(() => {
      const found = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="listitem"] button'))
        .find(b => b.querySelector('.mono')?.textContent === key)
      expect(found).toBeDefined()
      return found!
    })
    row.click()
    await flushUi()
  }
  const click = (selector: string) => {
    const el = container.querySelector<HTMLButtonElement>(selector)
    expect(el).not.toBeNull()
    el!.click()
  }
  const type = async (text: string) => {
    const area = container.querySelector<HTMLTextAreaElement>('textarea')!
    area.value = text
    area.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
  }

  it('lists the prompts an operator writes, and the fragments only when asked', async () => {
    serve([prompt('keeper.worldview'), prompt('keeper.world.active_goals.row', { operatorSurface: 'FRAGMENT' })], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.worldview']))
    container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.worldview', 'keeper.world.active_goals.row']))
  })

  it('saves the edited text as the override and reads the catalog again', async () => {
    const server = serve([prompt('keeper.worldview')], () => applied('keeper.worldview', 'override'))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>\n증거를 남긴 일을 잘한 일로 친다\n</world>')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.catalogReads()).toBe(2))
    expect(server.posts).toEqual([{
      url: '/api/v1/prompts',
      body: { action: 'set', key: 'keeper.worldview', value: '<world>\n증거를 남긴 일을 잘한 일로 친다\n</world>' },
    }])
    expect(container.querySelector('textarea')).toBeNull()
  })

  it('sends clear for an override and keeps a draft the operator has not saved', async () => {
    const server = serve(
      [prompt('judge.board', { category: 'judge', source: 'OVERRIDE', overrideValue: 'mine', hasOverride: true, effective: 'mine' })],
      () => applied('judge.board', 'file'),
    )
    mount()
    await pick('judge.board')
    click('[data-view="edit"]')
    await flushUi()
    await type('my unsaved draft')
    click('[data-testid="prompt-clear"]')
    await vi.waitFor(() => expect(server.posts).toEqual([{ url: '/api/v1/prompts', body: { action: 'clear', key: 'judge.board' } }]))
    await vi.waitFor(() => expect(server.catalogReads()).toBe(2))
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('my unsaved draft')
  })

  it('holds the editor read-only while a save is in flight', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve([prompt('keeper.worldview')], () => new Promise<Response>(resolve => { release = resolve }))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('first')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(1))
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(true)
    release(applied('keeper.worldview', 'override'))
    await vi.waitFor(() => expect(container.querySelector('textarea')).toBeNull())
  })

  it('keeps a prompt read-only while its save is in flight, after another prompt is picked and back', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve(
      [prompt('keeper.worldview'), prompt('keeper.identity')],
      () => new Promise<Response>(resolve => { release = resolve }),
    )
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('first')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(1))
    await pick('keeper.identity')
    await pick('keeper.worldview')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(true)
    release(applied('keeper.worldview', 'override'))
    await vi.waitFor(() => expect(server.catalogReads()).toBe(2))
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(false)
    expect(Array.from(container.querySelectorAll('[role="listitem"]')).some(n => n.textContent?.includes('저장 안 함'))).toBe(false)
    expect(server.posts).toEqual([{ url: '/api/v1/prompts', body: { action: 'set', key: 'keeper.worldview', value: 'first' } }])
  })

  it('tells a refusal that arrives while another prompt is open, and shows it again on return', async () => {
    let release: (r: Response) => void = () => {}
    serve(
      [prompt('keeper.worldview'), prompt('keeper.identity')],
      () => new Promise<Response>(resolve => { release = resolve }),
    )
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>{{goal}}</world>')
    click('[data-testid="prompt-save"]')
    await pick('keeper.identity')
    release(jsonResponse({ ok: false, error: 'SERVER-REASON' }, 400))
    await vi.waitFor(() =>
      expect(shellToasts.value.some(t => t.tone === 'error' && t.message.includes('keeper.worldview') && t.message.includes('SERVER-REASON'))).toBe(true))
    await pick('keeper.worldview')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>{{goal}}</world>')
  })

  it('tells a refusal that arrives after leaving the Prompts tab, and shows it with the draft on return', async () => {
    let release: (r: Response) => void = () => {}
    serve([prompt('keeper.worldview')], () => new Promise<Response>(resolve => { release = resolve }))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>{{goal}}</world>')
    click('[data-testid="prompt-save"]')
    await flushUi()
    mount('tools')
    await flushUi()
    expect(container.querySelector('[data-testid="runtime-prompts-tab"]')).toBeNull()
    release(jsonResponse({ ok: false, error: 'SERVER-REASON' }, 400))
    await vi.waitFor(() => expect(lastToast()?.message).toContain('SERVER-REASON'))
    expect(lastToast()?.tone).toBe('error')
    expect(lastToast()?.message).toContain('keeper.worldview')
    mount()
    await pick('keeper.worldview')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>{{goal}}</world>')
  })

  it('sends one request per prompt, from the editor or the held-back banner', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve(
      [prompt('keeper.worldview')],
      () => new Promise<Response>(resolve => { release = resolve }),
      [{ key: 'keeper.worldview', bytes: 12, reason: 'template variable {{post}} is no longer declared' }],
    )
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('second')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(1))
    const clear = container.querySelector<HTMLButtonElement>('[data-testid="prompts-held-back-clear"]')!
    expect(clear.disabled).toBe(true)
    clear.click()
    await flushUi()
    expect(server.posts).toHaveLength(1)
    release(applied('keeper.worldview', 'override'))
    await vi.waitFor(() => expect(container.querySelector('textarea')).toBeNull())
  })

  it('says the outcome is unknown, keeps the draft and reads the catalog again when no answer came back', async () => {
    const server = serve([prompt('keeper.worldview')], () => { throw new TypeError('Failed to fetch') })
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>maybe</world>')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('결과를 알 수 없습니다'))
    expect(server.catalogReads()).toBe(2)
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>maybe</world>')
  })

  it('keeps the editor until the catalog read after a save answers', async () => {
    let releaseRead: (r: Response) => void = () => {}
    let wrote = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        wrote = true
        return applied('keeper.worldview', 'override')
      }
      if (graphqlOp(String(input)) === 'PromptsTabCatalogQuery') {
        const catalog = { data: { prompts: { prompts: [prompt('keeper.worldview', wrote ? { effective: 'NEW TEXT', source: 'OVERRIDE' } : {})], heldBack: [] } } }
        return wrote ? new Promise<Response>(resolve => { releaseRead = () => resolve(jsonResponse(catalog)) }) : jsonResponse(catalog)
      }
      return jsonResponse({})
    }) as typeof fetch
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('NEW TEXT')
    click('[data-testid="prompt-save"]')
    await flushUi(50)
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(true)
    releaseRead(jsonResponse({}))
    await vi.waitFor(() => expect(container.querySelector('textarea')).toBeNull())
    expect(container.textContent).toContain('NEW TEXT')
  })

  it('tells the operator, without naming the prompt, that a session change lost the answer of a request in flight', async () => {
    serve([prompt('keeper.worldview')], () => new Promise<Response>(() => {}))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('lost')
    click('[data-testid="prompt-save"]')
    await flushUi()
    bumpSessionEpoch()
    await vi.waitFor(() => expect(lastToast()?.message).toContain('세션이 바뀌어서'))
    expect(lastToast()?.tone).toBe('warning')
    expect(lastToast()?.message).not.toContain('keeper.worldview')
  })

  it('tells a refusal in a toast even while that prompt is open in the edit view, whatever pane the screen shows', async () => {
    serve(
      [prompt('keeper.worldview')],
      () => jsonResponse({ ok: false, error: 'SERVER-REASON' }, 400),
      [{ key: 'keeper.worldview', bytes: 12, reason: 'template variable {{post}} is no longer declared' }],
    )
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    click('[data-testid="prompts-held-back-clear"]')
    await vi.waitFor(() => expect(lastToast()?.message).toContain('SERVER-REASON'))
    expect(lastToast()?.tone).toBe('error')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
  })

  it('tells a refused held-back clear in a toast while that prompt is open in the text view', async () => {
    serve(
      [prompt('keeper.worldview')],
      () => jsonResponse({ ok: false, error: 'SERVER-REASON' }, 400),
      [{ key: 'keeper.worldview', bytes: 12, reason: 'template variable {{post}} is no longer declared' }],
    )
    mount()
    await pick('keeper.worldview')
    expect(container.querySelector('textarea')).toBeNull()
    click('[data-testid="prompts-held-back-clear"]')
    await vi.waitFor(() => expect(lastToast()?.message).toContain('SERVER-REASON'))
    expect(lastToast()?.tone).toBe('error')
    expect(lastToast()?.message).toContain('override 를 지우지 못했습니다')
  })

  it('tells an unknown outcome in a toast when the catalog cannot be read again either', async () => {
    let wrote = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        wrote = true
        throw new TypeError('Failed to fetch')
      }
      if (graphqlOp(String(input)) === 'PromptsTabCatalogQuery') {
        if (wrote) throw new TypeError('Failed to fetch')
        return jsonResponse({ data: { prompts: { prompts: [prompt('keeper.worldview')], heldBack: [] } } })
      }
      return jsonResponse({})
    }) as typeof fetch
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>maybe</world>')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(lastToast()?.message).toContain('결과를 알 수 없습니다'))
    expect(lastToast()?.tone).toBe('warning')
    expect(lastToast()?.message).toContain('목록도 다시 읽지 못했습니다')
  })

  it('keeps an earlier save going until a later save replaces its catalog read and that read answers', async () => {
    const held: Array<() => void> = []
    let posts = 0
    const catalog = () => ({
      data: {
        prompts: {
          prompts: [
            prompt('keeper.worldview', posts > 0 ? { effective: 'WORLD NEW', source: 'OVERRIDE' } : {}),
            prompt('keeper.identity', posts > 1 ? { effective: 'IDENTITY NEW', source: 'OVERRIDE' } : {}),
          ],
          heldBack: [],
        },
      },
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        posts += 1
        const body = JSON.parse(String(init.body)) as { key: string }
        return applied(body.key, 'override')
      }
      if (graphqlOp(String(input)) === 'PromptsTabCatalogQuery') {
        if (posts === 0) return jsonResponse(catalog())
        return new Promise<Response>(resolve => { held.push(() => resolve(jsonResponse(catalog()))) })
      }
      return jsonResponse({})
    }) as typeof fetch
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('WORLD NEW')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(held).toHaveLength(1))
    await pick('keeper.identity')
    click('[data-view="edit"]')
    await flushUi()
    await type('IDENTITY NEW')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(held).toHaveLength(2))
    await pick('keeper.worldview')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(true)
    held[1]!()
    await vi.waitFor(() => expect(container.querySelector<HTMLTextAreaElement>('textarea')?.readOnly).toBe(false))
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('WORLD NEW')
  })

  it('names no prompt of the old session when the session changes while the catalog is read again', async () => {
    let releaseRead: () => void = () => {}
    let wrote = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        wrote = true
        return applied('keeper.worldview', 'override')
      }
      if (graphqlOp(String(input)) === 'PromptsTabCatalogQuery') {
        const body = { data: { prompts: { prompts: [prompt('keeper.worldview')], heldBack: [] } } }
        return wrote ? new Promise<Response>(resolve => { releaseRead = () => resolve(jsonResponse(body)) }) : jsonResponse(body)
      }
      return jsonResponse({})
    }) as typeof fetch
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('x')
    click('[data-testid="prompt-save"]')
    await flushUi(50)
    bumpSessionEpoch()
    releaseRead()
    await flushUi(100)
    expect(shellToasts.value.some(t => t.message.includes('세션이 바뀌어서'))).toBe(true)
    expect(shellToasts.value.some(t => t.message.includes('keeper.worldview'))).toBe(false)
  })

  it('keeps a draft when another prompt is picked and back again', async () => {
    serve([prompt('keeper.worldview'), prompt('keeper.identity')], () => jsonResponse({}))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>draft</world>')
    await pick('keeper.identity')
    expect(container.querySelector('textarea')).toBeNull()
    await pick('keeper.worldview')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>draft</world>')
  })

  it('clears an override the server holds back from the banner', async () => {
    const server = serve(
      [prompt('keeper.worldview')],
      () => applied('judge.board', 'file'),
      [{ key: 'judge.board', bytes: 812, reason: 'template variable {{post}} is no longer declared' }],
    )
    mount()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompts-held-back-clear"]')).not.toBeNull())
    click('[data-testid="prompts-held-back-clear"]')
    await vi.waitFor(() => expect(server.posts).toEqual([{ url: '/api/v1/prompts', body: { action: 'clear', key: 'judge.board' } }]))
  })

  it('reads the catalog again when the server applied the change but its answer does not decode', async () => {
    const server = serve([prompt('keeper.worldview')], () => jsonResponse({ ok: true, message: 'saved' }))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>x</world>')
    click('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.catalogReads()).toBe(2))
    expect(container.querySelector('[data-testid="prompt-refusal"]')).toBeNull()
  })

  it('keeps the draft and the server reason when the override is refused', async () => {
    serve([prompt('keeper.worldview')], () => jsonResponse({ ok: false, error: 'unexpected template variable {{goal}}' }, 400))
    mount()
    await pick('keeper.worldview')
    click('[data-view="edit"]')
    await flushUi()
    await type('<world>{{goal}}</world>')
    click('[data-testid="prompt-save"]')
    const refusal = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="prompt-refusal"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(refusal.textContent).toContain('unexpected template variable {{goal}}')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>{{goal}}</world>')
  })

  it('offers no editor to a worker session that lacks admin permission', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const server = serve([prompt('keeper.worldview')], () => applied('keeper.worldview', 'override'))
    mount()
    await pick('keeper.worldview')
    expect(container.querySelector('[data-view="edit"]')).toBeNull()
    expect(container.querySelector('[data-testid="prompts-admin-locked"]')).not.toBeNull()
    expect(server.posts).toEqual([])
  })

  it.each([
    ['player', () => makePlayerSession()],
    ['signed_out', () => makeSignedOutSession()],
  ] as const)(
    'gates /api/v1/prompts and /api/v1/presets for %s sessions with zero fetches',
    async (_label, makeSession) => {
      authSession.value = makeSession()
      const fetchSpy = vi.fn(async () => jsonResponse({ error: 'not found' }, 404))
      globalThis.fetch = fetchSpy as typeof fetch

      mount()
      await flushUi(40)

      expect(container.querySelector('[data-testid="prompts-mode-notice"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="prompts-admin-locked"]')).toBeNull()
      expect(fetchSpy).not.toHaveBeenCalled()
    },
  )

  it('wires data-shortcut-search and IME-safe KeyJ/KeyK/Enter selection on the prompt list', async () => {
    serve([prompt('keeper.first'), prompt('keeper.second')], () => applied('keeper.first', 'override'))
    mount()
    await vi.waitFor(() => {
      expect(listKeys()).toEqual(['keeper.first', 'keeper.second'])
    })
    expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    const promptSearch = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    expect(document.activeElement).toBe(promptSearch)
    promptSearch.blur()

    // Composing IME keydown must be ignored.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', isComposing: true, bubbles: true, cancelable: true }))
    expect(container.querySelector('[data-kbd-cursor="true"]')).toBeNull()

    // Non-composing Korean IME KeyJ moves cursor to index 0, then KeyJ moves to index 1.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[0]?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('data-kbd-cursor')).toBe('true')
    })

    // Enter on an interactive control must NOT be hijacked.
    const tabBtn = document.createElement('div')
    tabBtn.setAttribute('role', 'tab')
    container.appendChild(tabBtn)
    const tabEnter = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    tabBtn.dispatchEvent(tabEnter)
    expect(tabEnter.defaultPrevented).toBe(false)
    expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('aria-current')).toBeNull()
    tabBtn.remove()

    // Enter on non-interactive body selects keeper.second.
    document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('aria-current')).toBe('true')
    })
  })

  it('clears search then blurs on Escape, ignoring IME composing Escape', async () => {
    serve([prompt('keeper.alpha'), prompt('keeper.beta')], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.alpha', 'keeper.beta']))

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"][aria-label="프롬프트 검색"]')!
    searchInput.focus()
    searchInput.value = 'beta'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.beta']))

    // IME composing Escape must not clear or blur.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true }))
    await flushUi()
    expect(searchInput.value).toBe('beta')
    expect(document.activeElement).toBe(searchInput)

    // First Escape clears the query and keeps focus.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.alpha', 'keeper.beta']))
    expect(searchInput.value).toBe('')
    expect(document.activeElement).toBe(searchInput)

    // Second Escape blurs the search input.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await flushUi()
    expect(document.activeElement).not.toBe(searchInput)
  })

  it('surfaces issue, moved, missing, and drafted fragment prompts via prompts-attention-only', async () => {
    serve([
      prompt('keeper.clean'),
      prompt('keeper.moved', { overrideDefaultMoved: true, source: 'OVERRIDE', overrideValue: 'v', hasOverride: true }),
      prompt('keeper.world.issue_fragment', {
        operatorSurface: 'FRAGMENT',
        authoringIssues: [{ code: 'INVALID_OPERATOR_SURFACE', field: 'operator_surface', value: 'bad', sourceFile: 'keeper.md' }],
      }),
      prompt('keeper.world.draft_fragment', { operatorSurface: 'FRAGMENT' }),
      prompt('keeper.world.missing_fragment', { operatorSurface: 'FRAGMENT', source: 'MISSING', fileExists: false }),
      prompt('keeper.world.clean_fragment', { operatorSurface: 'FRAGMENT' }),
    ], () => jsonResponse({}))
    const rowKeys = () => Array.from(container.querySelectorAll('[role="listitem"] button')).map(b => b.querySelector('.mono')?.textContent)
    mount()
    await vi.waitFor(() => expect(rowKeys()).toEqual(['keeper.clean', 'keeper.moved']))

    const attentionBtn = container.querySelector<HTMLButtonElement>('[data-testid="prompts-attention-only"]')!
    expect(attentionBtn.textContent?.trim()).toBe('주의 · 이슈 (3)')
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('false')
    expect(attentionBtn.disabled).toBe(false)

    // Show fragments briefly to create a draft on keeper.world.draft_fragment, then hide fragments again.
    const fragmentToggle = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    fragmentToggle.click()
    await pick('keeper.world.draft_fragment')
    click('[data-view="edit"]')
    await flushUi()
    await type('unsaved fragment draft')
    expect(attentionBtn.textContent?.trim()).toBe('주의 · 이슈 (4)')
    fragmentToggle.click()
    await vi.waitFor(() => expect(rowKeys()).toEqual(['keeper.clean', 'keeper.moved']))

    // Enabling attention-only automatically surfaces matching fragments even while fragments toggle is off.
    attentionBtn.click()
    await vi.waitFor(() => {
      expect(rowKeys()).toEqual([
        'keeper.moved',
        'keeper.world.issue_fragment',
        'keeper.world.draft_fragment',
        'keeper.world.missing_fragment',
      ])
    })
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('true')

    // Toggling off restores the default primary-only list.
    attentionBtn.click()
    await vi.waitFor(() => expect(rowKeys()).toEqual(['keeper.clean', 'keeper.moved']))
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('false')
  })

  it('moves the keyboard cursor to first/last prompt with unmodified Home and End', async () => {
    serve([prompt('keeper.first'), prompt('keeper.middle'), prompt('keeper.last')], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.first', 'keeper.middle', 'keeper.last']))

    const buttons = () => Array.from(container.querySelectorAll<HTMLButtonElement>('[role="listitem"] button'))

    // End jumps to the last item and renders a visible cursor indicator.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(buttons()[2]?.getAttribute('data-kbd-cursor')).toBe('true'))
    expect(buttons()[2]?.style.outline).not.toBe('')

    // Home jumps back to the first item.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true'))
    expect(buttons()[2]?.getAttribute('data-kbd-cursor')).toBeNull()

    // Modified Home/End and editable Home/End must be ignored.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', shiftKey: true, bubbles: true, cancelable: true }))
    await flushUi()
    expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true')

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!
    searchInput.focus()
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await flushUi()
    expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true')
    searchInput.blur()
  })
})
