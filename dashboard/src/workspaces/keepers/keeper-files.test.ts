// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, keeperRosterSources, resetAuthStateForTests, resourceCache, type ApiError } from '../../core'
import { ok } from '../../lib/result'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { loadKeeperSharedStorageSummary } from '../shared-storage'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  FILE_ABSENT_TEXT,
  TREE_ABSENT_TEXT,
  decodeFileRead,
  decodeNameAnswer,
  decodeTreeLevel,
  fileExtension,
  fileFailureText,
  languageServerCovers,
  namesOnLine,
  startsBefore,
  treeFailureText,
} from './keeper-files-api'
import { KeeperFilesTab, fileLines } from './keeper-files-tab'
import type { KeeperOwnership } from './types'

const error = (over: Partial<ApiError>): ApiError =>
  ({ kind: 'server', status: null, code: null, message: 'boom', retryable: false, ...over })

describe('namesOnLine', () => {
  it('lists each name once, in line order, at its first whole-word start', () => {
    expect(namesOnLine('let open_file t = open_file t.code')).toEqual([
      { name: 'let', occurrence: 1 },
      { name: 'open_file', occurrence: 1 },
      // "t" first starts inside "let".
      { name: 't', occurrence: 2 },
      { name: 'code', occurrence: 1 },
    ])
  })

  it('counts a name’s starts as the server does, inside other names too', () => {
    // "ab" starts inside "cab" before it starts as a word.
    expect(namesOnLine('cab ab')).toEqual([
      { name: 'cab', occurrence: 1 },
      { name: 'ab', occurrence: 2 },
    ])
    // Overlapping starts count: "aa" starts at 0 and 1 in "aaa".
    expect(startsBefore('aaa aa', 'aa', 4)).toBe(2)
    expect(namesOnLine('aaa aa').find((n) => n.name === 'aa')?.occurrence).toBe(3)
  })

  it('reads ASCII identifiers with digits and primes inside, not numbers or symbols', () => {
    expect(namesOnLine("x' = 42 + y2 |> _z").map((n) => n.name)).toEqual(["x'", 'y2', '_z'])
    expect(namesOnLine('  -- 123 ++ ')).toEqual([])
  })
})

describe('decoders', () => {
  it('reads a tree level and refuses a malformed one', () => {
    expect(decodeTreeLevel([{ path: 'lib', label: 'lib', depth: 0, parent: '', hasChildren: true, diff: null }]))
      .toEqual([{ path: 'lib', label: 'lib', hasChildren: true }])
    expect(() => decodeTreeLevel({ nodes: [] })).toThrow(/노드 목록/)
    expect(() => decodeTreeLevel([{ path: 'lib', label: 'lib' }])).toThrow(/hasChildren/)
  })

  it('reads a file', () => {
    expect(decodeFileRead({ ok: true, content: 'a\n', revision: 'r1' })).toEqual({ content: 'a\n', revision: 'r1' })
    expect(() => decodeFileRead({ ok: true, content: 3, revision: 'r1' })).toThrow(/content/)
  })

  it('reads hover and location answers, and nothing else', () => {
    expect(decodeNameAnswer({ question: 'hover', text: 'int -> int' })).toEqual({ kind: 'hover', text: 'int -> int' })
    expect(decodeNameAnswer({ question: 'hover', text: null })).toEqual({ kind: 'hover', text: null })
    expect(decodeNameAnswer({
      question: 'references',
      locations: [{ path: 'a.py', in_workspace: true, line: 3, character: 5 }],
    })).toEqual({
      kind: 'locations',
      question: 'references',
      locations: [{ path: 'a.py', inWorkspace: true, line: 3, character: 5 }],
    })
    expect(() => decodeNameAnswer({ question: 'symbols', symbols: [] })).toThrow(/question=symbols/)
    expect(() => decodeNameAnswer({ question: 'definition', locations: [{ path: 'a', line: 1 }] })).toThrow(/in_workspace/)
  })
})

describe('failure texts', () => {
  it('tells a sandbox that is not running from one that could not be read', () => {
    const notRunning = error({ status: 503, code: 'workspace_sandbox_not_running' })
    const notRead = error({ status: 503, code: 'workspace_sandbox_not_read' })
    for (const text of [treeFailureText, fileFailureText]) {
      expect(new Set([text(notRunning), text(notRead), text(error({ status: 503 }))]).size).toBe(3)
    }
  })

  it('tells the server starting up from a sandbox that is not running', () => {
    const booting = error({ status: 503, code: 'server_booting', message: '서버가 시작 중입니다' })
    expect(treeFailureText(booting)).toBe('서버가 시작 중입니다')
    expect(fileFailureText(booting)).toBe('서버가 시작 중입니다')
  })

  it('says what a file read was refused for', () => {
    expect(fileFailureText(error({ kind: 'validation', status: 413 }))).toBe('파일이 읽기 한도보다 큽니다.')
    expect(fileFailureText(error({ kind: 'validation', status: 400 }))).toBe('경로가 올바르지 않습니다.')
  })

  it('numbers lines as the code block does', () => {
    expect(fileLines('a\r\nb\nc')).toEqual(['a', 'b', 'c'])
  })
})

describe('language server coverage', () => {
  it('reads an extension as the server does', () => {
    expect(['lib/a.ML', 'x/.bashrc', 'Makefile', 'a.tar.gz', 'b.'].map(fileExtension))
      .toEqual(['.ml', '', '', '.gz', ''])
  })

  it('covers the server’s extensions and nothing else', () => {
    expect(['a.ml', 'b.tsx', 'c.md', 'd.yaml', 'e.cs'].every(languageServerCovers)).toBe(true)
    expect(['notes.txt', 'Makefile', 'a.tar.gz', 'x.toml'].some(languageServerCovers)).toBe(false)
  })
})

describe('KeeperFilesTab', () => {
  let originalFetch: typeof globalThis.fetch
  const asked: string[] = []
  type Route = (url: string) => { status: number; body: unknown }

  function serve(route: Route) {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      asked.push(url)
      const { status, body } = route(url)
      return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
    }) as typeof fetch
  }

  const node = (path: string, hasChildren: boolean) =>
    ({ path, label: path.split('/').pop(), depth: path.split('/').length - 1, parent: '', hasChildren, diff: null, keeperId: null, hueIndex: null })

  const source = 'import os\n\ndef run():\n    return os.getcwd()\n'

  function workspace(url: string): { status: number; body: unknown } {
    if (url.startsWith('/api/v1/workspace/children?keeper=ocaml-dev&path=&')) {
      return { status: 200, body: [node('lib', true), node('a.py', false)] }
    }
    if (url.startsWith('/api/v1/workspace/children?keeper=ocaml-dev&path=lib&')) {
      return { status: 200, body: [node('lib/b.py', false)] }
    }
    if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=a.py')) {
      return { status: 200, body: { ok: true, content: source, revision: 'r1' } }
    }
    if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=lib%2Fb.py')) {
      return { status: 200, body: { ok: true, content: 'x = 1\n', revision: 'r2' } }
    }
    if (url.includes('question=symbols')) {
      return {
        status: 200,
        body: { ok: true, data: { question: 'symbols', symbols: [
          { name: 'run', kind: 'function', kind_code: 12, detail: null, line: 3, character: 5, end_line: 4, children: [] },
        ] } },
      }
    }
    if (url.includes('question=definition')) {
      return {
        status: 200,
        body: { ok: true, data: { question: 'definition', locations: [
          { path: 'lib/b.py', in_workspace: true, line: 1, character: 1 },
          { path: '/usr/lib/python3/os.py', in_workspace: false, line: 9, character: 1 },
        ] } },
      }
    }
    return { status: 404, body: { ok: false, error: `unexpected ${url}` } }
  }

  beforeEach(() => {
    originalFetch = globalThis.fetch
    asked.length = 0
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
  })

  it('opens a file from the tree, shows its outline, and jumps to a picked symbol', async () => {
    serve(workspace)
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    expect(view.container.querySelector('[data-path="lib"] .kp-files-label')?.getAttribute('title')).toBe('lib')
    expect(view.container.querySelector('[data-path="a.py"] .kp-files-label')?.getAttribute('title')).toBe('a.py')
    fireEvent.click(view.container.querySelector('[data-path="lib"]')!)
    await waitFor(() => expect(view.container.querySelector('[data-path="lib/b.py"]')).not.toBeNull())
    expect(view.container.querySelector('[data-path="lib/b.py"] .kp-files-label')?.getAttribute('title')).toBe('b.py')
    fireEvent.click(view.container.querySelector('[data-path="a.py"]')!)
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    expect(view.getByTestId('files-open-path').textContent).toBe('a.py')
    expect(asked.some((url) => url.includes('question=symbols'))).toBe(false)
    fireEvent.click(view.getByTestId('files-outline-ask'))
    await waitFor(() => expect(view.getByTestId('code-outline-list')).toBeTruthy())
    fireEvent.click(view.container.querySelector('.kp-outline-row')!)
    await waitFor(() => expect(view.container.querySelector('.rich-code-row.is-marked')?.getAttribute('data-row')).toBe('2'))
    expect(view.getByTestId('files-ask').textContent).toContain('3줄')
  })

  it('asks about a name on a picked line and opens an answer inside the tree', async () => {
    serve(workspace)
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    fireEvent.click(view.container.querySelector('[data-path="a.py"]')!)
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    fireEvent.click(view.container.querySelector('[data-row="2"] .rich-code-line')!)
    const names = await waitFor(() => {
      const found = Array.from(view.container.querySelectorAll<HTMLButtonElement>('.kp-files-name'))
      expect(found.map((b) => b.textContent)).toEqual(['def', 'run'])
      return found
    })
    const definition = view.container.querySelector<HTMLButtonElement>('[data-question="definition"]')!
    expect(definition.disabled).toBe(true)
    fireEvent.click(names[1]!)
    fireEvent.click(definition)
    await waitFor(() => expect(view.getByTestId('files-answer-locations')).toBeTruthy())
    expect(asked).toContain(
      '/api/v1/lsp/question?keeper=ocaml-dev&question=definition&path=a.py&line=3&symbol=run&occurrence=1',
    )
    expect(view.container.querySelector('.kp-files-location.is-outside')?.textContent).toBe('/usr/lib/python3/os.py:9')
    fireEvent.click(view.container.querySelector('button.kp-files-location')!)
    await waitFor(() => expect(view.getByTestId('files-open-path').textContent).toBe('lib/b.py'))
    await waitFor(() => expect(view.container.querySelector('.rich-code-row.is-marked')?.getAttribute('data-row')).toBe('0'))
  })

  it('asks no language server while files are opened, nor about a file none covers', async () => {
    serve((url) => {
      if (url.startsWith('/api/v1/workspace/children')) {
        return { status: 200, body: [node('a.py', false), node('notes.txt', false)] }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=notes.txt')) {
        return { status: 200, body: { ok: true, content: 'run the tests\n', revision: 'r3' } }
      }
      return workspace(url)
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="notes.txt"]')).not.toBeNull())
    for (const path of ['a.py', 'notes.txt', 'a.py', 'notes.txt']) {
      fireEvent.click(view.container.querySelector(`[data-path="${path}"]`)!)
      await waitFor(() => expect(view.getByTestId('files-open-path').textContent).toBe(path))
    }
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    expect(view.getByTestId('files-outline-no-server').textContent).toBe('.txt 파일은 언어 서버가 없습니다.')
    expect(view.queryByTestId('files-outline-ask')).toBeNull()
    fireEvent.click(view.container.querySelector('[data-row="0"] .rich-code-line')!)
    await waitFor(() => expect(view.getByTestId('files-no-language-server')).toBeTruthy())
    expect(view.container.querySelector('[data-question]')).toBeNull()
    expect(asked.some((url) => url.startsWith('/api/v1/lsp/'))).toBe(false)
  })

  it('says a missing workspace and a missing file in its own words, with a retry', async () => {
    serve((url) => {
      if (url.startsWith('/api/v1/workspace/children?keeper=gone')) {
        return { status: 404, body: { ok: false, error: 'The selected workspace is unavailable' } }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=a.py')) {
        return { status: 404, body: { ok: false, error: 'File not found' } }
      }
      return workspace(url)
    })
    const gone = render(html`<${KeeperFilesTab} keeperName="gone" />`)
    await waitFor(() => expect(gone.getByTestId('files-tree-absent').textContent).toContain(TREE_ABSENT_TEXT))
    gone.unmount()
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    fireEvent.click(view.container.querySelector('[data-path="a.py"]')!)
    const absent = await waitFor(() => view.getByTestId('files-file-absent'))
    expect(absent.textContent).toContain(FILE_ABSENT_TEXT)
    expect(absent.textContent).not.toContain('File not found')
    const fileReads = () => asked.filter((url) => url.startsWith('/api/v1/workspace/file?')).length
    const before = fileReads()
    fireEvent.click(absent.querySelector('button')!)
    await waitFor(() => expect(fileReads()).toBe(before + 1))
  })

  // The server says 404 to everybody the files are not for, and to its own people when the workspace is not there.
  it.each<[string, 'admin' | 'worker', KeeperOwnership, string]>([
    ['somebody else of a Keeper of the operator', 'worker', { kind: 'operator' }, 'files-tree-not-yours'],
    ['somebody else of a person’s Keeper', 'worker', { kind: 'person', ownerAccountId: 'u-owner' }, 'files-tree-not-yours'],
    ['its owner', 'worker', { kind: 'person', ownerAccountId: 'u-reader' }, 'files-tree-absent'],
    ['an Admin', 'admin', { kind: 'person', ownerAccountId: 'u-owner' }, 'files-tree-absent'],
    ['a Member of a Keeper whose owner is not known', 'worker', { kind: 'unknown' }, 'files-tree-absent'],
  ])('answers a tree that is not there to %s, with a retry only where it can help', async (_who, role, ownership, shown) => {
    authSession.value = makeSignedInSession({ role, accountId: 'u-reader' })
    await resourceCache.fetch(keeperRosterSources.listing, async () =>
      ok({ rows: [{ name: 'gone', ownership }], observerInstance: null }))
    serve(() => ({ status: 404, body: { ok: false, error: 'The selected workspace is unavailable' } }))
    const view = render(html`<${KeeperFilesTab} keeperName="gone" />`)
    const note = await waitFor(() => view.getByTestId(shown))
    expect(note.querySelector('button') !== null).toBe(shown === 'files-tree-absent')
    if (shown === 'files-tree-absent') {
      expect(note.getAttribute('role')).toBeNull()
      const alert = note.querySelector<HTMLElement>('[role="alert"]')
      expect(alert).not.toBeNull()
      expect(alert!.contains(note.querySelector('button')!)).toBe(false)
    }
  })

  it('shows a sandbox that is not running as a fact with a retry, not an empty tree', async () => {
    serve(() => ({
      status: 503,
      body: { ok: false, code: 'workspace_sandbox_not_running', error: "The Keeper's sandbox is not running" },
    }))
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const failed = await waitFor(() => view.getByTestId('files-tree-failed'))
    expect(failed.getAttribute('role')).toBeNull()
    const failedAlert = failed.querySelector<HTMLElement>('[role="alert"]')
    const retryBtn = failed.querySelector<HTMLButtonElement>('button')
    expect(failedAlert).not.toBeNull()
    expect(retryBtn).not.toBeNull()
    expect(failedAlert!.contains(retryBtn!)).toBe(false)
    expect(view.queryByTestId('files-tree-empty')).toBeNull()
  })

  it('keeps the tree and file for another session but leaves the language server to the operator', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    serve(workspace)
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    fireEvent.click(view.container.querySelector('[data-path="a.py"]')!)
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    expect(view.getByTestId('files-outline-operator-only')).toBeTruthy()
    fireEvent.click(view.container.querySelector('[data-row="2"] .rich-code-line')!)
    await waitFor(() => expect(view.getByTestId('files-ask').textContent).toContain('운영자 세션에서만'))
    expect(view.container.querySelector('[data-question]')).toBeNull()
    expect(asked.some((url) => url.startsWith('/api/v1/lsp/'))).toBe(false)
  })

  it('uses lightweight shared-storage summary without presets and browses granted shared files inline', async () => {
    let granted = true
    const gqlOps: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      asked.push(url)
      if (url.startsWith('/graphql')) {
        const parsed = typeof init?.body === 'string'
          ? JSON.parse(init.body) as { operationName?: string; variables?: Record<string, unknown> }
          : {}
        const op = new URL(url, 'http://localhost').searchParams.get('operationName') ?? parsed.operationName ?? ''
        const vars = parsed.variables
          ?? (() => {
            const raw = new URL(url, 'http://localhost').searchParams.get('variables')
            return raw ? JSON.parse(raw) as Record<string, unknown> : {}
          })()
        gqlOps.push(op)
        if (op === 'KeeperSharedStorageSummaryQuery') {
          return new Response(JSON.stringify({
            data: {
              sharedStorage: [
                {
                  name: 'r2-assets',
                  backend: 'S3',
                  directoryVerified: true,
                  grants: granted
                    ? [{ keeperName: 'ocaml-dev', access: 'READ_WRITE', identity: 'CURRENT' }]
                    : [],
                },
                {
                  name: 'offline-drive',
                  backend: 'LOCAL',
                  directoryVerified: false,
                  grants: [{ keeperName: 'ocaml-dev', access: 'READ', identity: 'CURRENT' }],
                },
              ],
            },
          }), { status: 200, headers: { 'content-type': 'application/json' } })
        }
        if (op === 'SharedStorageEntriesQuery') {
          const dir = (vars['directory'] as string[] | undefined) ?? []
          const payload = dir.length === 0
            ? {
                storage: 'r2-assets',
                directory: [],
                directories: ['docs'],
                files: [{ name: 'README.md', bytes: 24 }],
                unavailable: [],
              }
            : {
                storage: 'r2-assets',
                directory: ['docs'],
                directories: [],
                files: [{ name: 'audio.wav', bytes: 4096 }],
                unavailable: [],
              }
          return new Response(JSON.stringify({ data: { sharedStorageEntries: payload } }), {
            status: 200,
            headers: { 'content-type': 'application/json' },
          })
        }
        if (op === 'SharedStorageFileQuery') {
          const name = String(vars['name'] ?? '')
          const payload = name === 'README.md'
            ? {
                storage: 'r2-assets',
                directory: [],
                name: 'README.md',
                bytes: 24,
                sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                binary: false,
                content: '# Hello shared storage\n',
              }
            : {
                storage: 'r2-assets',
                directory: ['docs'],
                name: 'audio.wav',
                bytes: 4096,
                sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
                binary: true,
                content: null,
              }
          return new Response(JSON.stringify({ data: { sharedStorageFile: payload } }), {
            status: 200,
            headers: { 'content-type': 'application/json' },
          })
        }
      }
      const { status, body } = workspace(url)
      return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
    }) as typeof fetch

    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const rootBtn = await waitFor(() => {
      const el = view.container.querySelector<HTMLButtonElement>('[data-shared-root="r2-assets"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(gqlOps).toContain('KeeperSharedStorageSummaryQuery')
    expect(gqlOps).not.toContain('SharedStorageQuery')
    expect(rootBtn.textContent).toContain('S3 · 읽기 · 추가')
    expect(rootBtn.querySelector('.kp-files-label')?.getAttribute('title')).toBe('r2-assets')
    expect(view.container.querySelector('[data-shared-root="offline-drive"]')).toBeNull()
    expect(view.container.textContent).toContain('offline-drive · 경로 확인 필요')

    fireEvent.click(rootBtn)
    const readmeBtn = await waitFor(() => {
      const el = view.container.querySelector<HTMLButtonElement>('[data-shared-file="r2-assets/README.md"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(readmeBtn.querySelector('.kp-files-label')?.getAttribute('title')).toBe('README.md')
    expect(view.container.querySelector('[data-shared-dir="r2-assets/docs"] .kp-files-label')?.getAttribute('title')).toBe('docs')
    fireEvent.click(readmeBtn)
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    expect(view.getByTestId('files-open-path').textContent).toContain('r2-assets/README.md')
    expect(view.getByTestId('files-outline-shared')).toBeTruthy()
    expect(asked.some((url) => url.startsWith('/api/v1/lsp/'))).toBe(false)

    fireEvent.click(view.container.querySelector('[data-shared-dir="r2-assets/docs"]')!)
    const binBtn = await waitFor(() => {
      const el = view.container.querySelector<HTMLButtonElement>('[data-shared-file="r2-assets/docs/audio.wav"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(binBtn.querySelector('.kp-files-label')?.getAttribute('title')).toBe('audio.wav')
    fireEvent.click(binBtn)
    await waitFor(() => expect(view.getByTestId('files-shared-binary')).toBeTruthy())
    expect(view.getByTestId('files-shared-binary').textContent).toContain('4.0 KB')

    // Revoking the grant removes stale file preview immediately once summary refreshes
    granted = false
    await loadKeeperSharedStorageSummary('manual')
    await waitFor(() => expect(view.getByTestId('files-shared-revoked')).toBeTruthy())
    expect(view.queryByTestId('files-shared-binary')).toBeNull()
  })

  it('selects a line via the keyboard line-jump form and asks the language server without clicking code rows', async () => {
    serve(workspace)
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    fireEvent.click(view.container.querySelector('[data-path="a.py"]')!)
    await waitFor(() => expect(view.getByTestId('files-line-jump')).toBeTruthy())
    const input = view.getByLabelText('줄 선택') as HTMLInputElement
    fireEvent.change(input, { target: { value: '3' } })
    fireEvent.submit(view.getByTestId('files-line-jump'))
    await waitFor(() => expect(view.container.querySelector('.rich-code-row.is-marked')?.getAttribute('data-row')).toBe('2'))
    expect(view.getByTestId('files-ask').textContent).toContain('3줄')
    const names = Array.from(view.container.querySelectorAll<HTMLButtonElement>('.kp-files-name'))
    expect(names.map((b) => b.textContent)).toEqual(['def', 'run'])
    fireEvent.click(names[1]!)
    fireEvent.click(view.container.querySelector<HTMLButtonElement>('[data-question="definition"]')!)
    await waitFor(() => expect(view.getByTestId('files-answer-locations')).toBeTruthy())
    expect(asked).toContain(
      '/api/v1/lsp/question?keeper=ocaml-dev&question=definition&path=a.py&line=3&symbol=run&occurrence=1',
    )
  })

  it('opens the lazy Symbol/Grep drawer in KeeperFilesTab, jumps to path:line, and shows read-only notice when caller cannot steer', async () => {
    await resourceCache.fetch(
      keeperRosterSources.listing,
      async () => ok({
        rows: [{
          name: 'other-personal',
          ownership: { kind: 'person', ownerAccountId: 'other-owner' } satisfies KeeperOwnership,
        }],
        observerInstance: null,
        hasCandleProjection: false,
        readOrder: 1,
      }),
      { ttlMs: 60_000, reason: 'manual' },
    )

    serve((url) => {
      if (url.startsWith('/api/v1/workspace/children?keeper=other-personal')) {
        return { status: 200, body: [node('a.py', false)] }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=other-personal&path=a.py')) {
        return { status: 200, body: { ok: true, content: source, revision: 'r1' } }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=other-personal&path=lib%2Fb.py')) {
        return { status: 200, body: { ok: true, content: 'line1 = 1\nline2 = 2\nline3 = 3\n', revision: 'r2' } }
      }
      if (url.startsWith('/api/v1/lsp/symbol-lookup')) {
        return {
          status: 200,
          body: {
            ok: true,
            data: {
              symbol: 'line2',
              path: null,
              definitions: [{ path: 'lib/b.py', line: 2, declaration: 'line2 = 2', comment: null }],
              other_places: [],
              truncated: false,
              definitions_complete: true,
              notes: [],
            },
          },
        }
      }
      if (url.startsWith('/api/v1/git/checkouts')) {
        return { status: 200, body: { folders: [], complete: true } }
      }
      if (url.startsWith('/api/v1/git/log')) {
        return { status: 200, body: { ok: true, commits: [] } }
      }
      return { status: 404, body: { ok: false, error: 'not found' } }
    })

    const view = render(html`<${KeeperFilesTab} keeperName="other-personal" />`)
    await waitFor(() => expect(view.getByTestId('files-symbol-grep-toggle')).toBeTruthy())

    fireEvent.click(view.getByTestId('files-symbol-grep-toggle'))
    const queryInput = await view.findByTestId('symgrep-query-input')
    // Drawer mounts outside the scrolling file pane and ahead of .kp-files-left (stays visible on scroll & mobile)
    const drawerSlot = view.getByTestId('files-symbol-grep-slot')
    const filePaneEl = view.container.querySelector('.kp-files-file-pane')!
    const leftColEl = view.container.querySelector('.kp-files-left')!
    expect(filePaneEl.contains(drawerSlot)).toBe(false)
    expect(drawerSlot.compareDocumentPosition(leftColEl) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(document.activeElement).toBe(queryInput)
    fireEvent.change(queryInput, { target: { value: 'line2' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    const hit = await view.findByTestId('symbol-def-item')
    fireEvent.click(hit)

    await waitFor(() => {
      expect(view.getByTestId('files-open-path').textContent).toBe('lib/b.py')
      expect(view.container.querySelector('.rich-code-row.is-marked[data-row="1"]')).not.toBeNull()
    })

    // Closing drawer restores focus to the Symbol/Grep toggle button
    fireEvent.click(view.getByTestId('symgrep-close-btn'))
    expect(view.queryByTestId('files-symbol-grep-slot')).toBeNull()
    expect(document.activeElement).toBe(view.getByTestId('files-symbol-grep-toggle'))

    // Admin viewing another person's Person Keeper cannot steer chat -> honest read-only notice, no dead buttons
    expect(view.getByTestId('ide-steer-readonly-notice').textContent).toContain('읽기 전용')
    expect(view.queryByTestId('code-line-steer-btn')).toBeNull()
    expect(view.queryByTestId('code-line-select-btn')).toBeNull()
  })

  it('clears line selection and inline added checkmarks immediately when switching between two byte-identical files in KeeperFilesTab', async () => {
    await resourceCache.fetch(
      keeperRosterSources.listing,
      async () => ok({
        rows: [{ name: 'ocaml-dev', ownership: { kind: 'operator' } satisfies KeeperOwnership }],
        observerInstance: null,
        hasCandleProjection: false,
        readOrder: 1,
      }),
      { ttlMs: 60_000, reason: 'manual' },
    )

    const identicalBody = 'let x = 1\nlet y = 2\n'
    serve((url) => {
      if (url.startsWith('/api/v1/workspace/children?keeper=ocaml-dev')) {
        return { status: 200, body: [node('copy_a.ml', false), node('copy_b.ml', false)] }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=copy_a.ml')) {
        return { status: 200, body: { ok: true, content: identicalBody, revision: 'rev-a' } }
      }
      if (url.startsWith('/api/v1/workspace/file?keeper=ocaml-dev&path=copy_b.ml')) {
        return { status: 200, body: { ok: true, content: identicalBody, revision: 'rev-b' } }
      }
      if (url.startsWith('/api/v1/git/checkouts')) {
        return { status: 200, body: { folders: [], complete: true } }
      }
      if (url.startsWith('/api/v1/git/log')) {
        return { status: 200, body: { ok: true, commits: [] } }
      }
      return { status: 404, body: { ok: false, error: 'not found' } }
    })

    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-path="copy_a.ml"]')).not.toBeNull())

    // Open copy_a.ml, select a line and click quick-steer `+`
    fireEvent.click(view.container.querySelector('[data-path="copy_a.ml"]')!)
    await waitFor(() => expect(view.getAllByTestId('code-line-select-btn').length).toBeGreaterThan(0))

    fireEvent.click(view.getAllByTestId('code-line-select-btn')[0]!)
    fireEvent.click(view.getAllByTestId('code-line-steer-btn')[0]!)
    expect(view.getByTestId('code-line-batch-bar')).toBeTruthy()
    expect(view.getAllByTestId('code-line-steer-btn')[0]!.getAttribute('data-added')).toBe('true')

    // Switch to byte-identical copy_b.ml -> selection & inline ✓ clear immediately
    fireEvent.click(view.container.querySelector('[data-path="copy_b.ml"]')!)
    await waitFor(() => expect(view.getByTestId('files-open-path').textContent).toBe('copy_b.ml'))
    await waitFor(() => expect(view.getAllByTestId('code-line-select-btn').length).toBeGreaterThan(0))

    expect(view.queryByTestId('code-line-batch-bar')).toBeNull()
    expect(view.container.querySelectorAll('.rich-code-row.is-line-selected')).toHaveLength(0)
    expect(view.getAllByTestId('code-line-steer-btn')[0]!.getAttribute('data-added')).toBeNull()
    expect(view.getAllByTestId('code-line-steer-btn')[0]!.textContent).toBe('+')
  })
})
