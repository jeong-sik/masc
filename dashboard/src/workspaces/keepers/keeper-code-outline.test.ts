// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { decodeSourcePayload } from '../../components/common/source-payload'
import { authSession, resetAuthStateForTests, resourceCache, type ApiError } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  KeeperSourcePayload,
  OUTLINE_KINDS,
  decodeOutlineData,
  outlineFailureText,
  outlineMark,
  outlineRows,
} from './keeper-code-outline'

const symbol = (over: Record<string, unknown> = {}) => ({
  name: 'run',
  kind: 'function',
  kind_code: 12,
  detail: null,
  line: 3,
  character: 5,
  end_line: 4,
  children: [],
  ...over,
})

const tree = {
  question: 'symbols',
  symbols: [
    symbol({
      name: 'Sandbox', kind: 'module', kind_code: 2, detail: 'sig ... end', line: 1, end_line: 20,
      children: [symbol({ name: 'of_meta', line: 12, end_line: 14 }), symbol({ name: 't', kind: 'type_parameter', kind_code: 26, line: 5 })],
    }),
  ],
  elapsed_ms: { gate: 0, session: 12 },
}

describe('decodeOutlineData', () => {
  it('reads a tree with its kinds, details, lines and children', () => {
    const symbols = decodeOutlineData(tree)
    expect(outlineRows(symbols).map(({ symbol: s, depth }) => [depth, s.kind, s.name, s.line, s.detail]))
      .toEqual([
        [0, 'module', 'Sandbox', 1, 'sig ... end'],
        [1, 'function', 'of_meta', 12, null],
        [1, 'type_parameter', 't', 5, null],
      ])
  })

  it('reads a kind newer than the list as other with its code', () => {
    const [only] = decodeOutlineData({ question: 'symbols', symbols: [symbol({ kind: 'other', kind_code: 99 })] })
    expect([only?.kind, only?.kindCode, only ? outlineMark(only.kind) : '']).toEqual(['other', 99, '?'])
  })

  it('refuses what is not an outline rather than showing a partial one', () => {
    expect(() => decodeOutlineData({ question: 'symbols', symbols: [symbol({ kind: 'lambda' })] })).toThrow(/lambda/)
    expect(() => decodeOutlineData({ question: 'hover', text: 'int' })).toThrow(/question=hover/)
    expect(() => decodeOutlineData({ question: 'symbols', symbols: [symbol({ children: undefined })] })).toThrow(/children/)
    expect(() => decodeOutlineData({ question: 'symbols', symbols: [symbol({ detail: 3 })] })).toThrow(/detail/)
    expect(() => decodeOutlineData({ question: 'symbols' })).toThrow(/symbols/)
  })
})

describe('outlineMark', () => {
  it('marks every kind by family, as the TUI does', () => {
    const marks = Object.fromEntries(OUTLINE_KINDS.map((kind) => [kind, outlineMark(kind)]))
    expect([marks['function'], marks['method'], marks['class'], marks['struct'], marks['module'], marks['variable'], marks['string']])
      .toEqual(['ƒ', 'ƒ', 'τ', 'τ', 'M', 'v', '·'])
    expect(OUTLINE_KINDS).toHaveLength(26)
  })
})

describe('outlineFailureText', () => {
  const error = (kind: ApiError['kind'], message: string): ApiError =>
    ({ kind, status: null, code: null, message, retryable: false })

  it('tells another session the outline is the operator’s', () => {
    expect(outlineFailureText(error('forbidden', 'Forbidden'))).toBe('개요는 운영자 세션에서만 볼 수 있습니다.')
    expect(outlineFailureText(error('server', "the Keeper's sandbox is not reachable"))).toBe("the Keeper's sandbox is not reachable")
  })
})

describe('KeeperSourcePayload', () => {
  let originalFetch: typeof globalThis.fetch
  const asked: string[] = []

  function answer(status: number, body: unknown) {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      asked.push(String(input))
      return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
    }) as typeof fetch
  }

  function readPayload(offset?: number) {
    const lines = Array.from({ length: 30 }, (_, i) => `let line_${i + (offset ?? 1)} = ()`)
    const payload = decodeSourcePayload(JSON.stringify({
      path: 'lib/a.ml',
      content: lines.join('\n'),
      ...(offset === undefined ? {} : { offset }),
    }))
    if (payload === null) throw new Error('fixture is not a source payload')
    return payload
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
    globalThis.fetch = originalFetch
  })

  it('asks for the outline only when opened, then marks the picked line in the text', async () => {
    answer(200, { ok: true, data: tree })
    const { getByTestId, container } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload(1)} offerOutline=${true} />`)
    expect(asked).toEqual([])
    fireEvent.click(getByTestId('code-outline-toggle'))
    await waitFor(() => expect(getByTestId('code-outline-list')).toBeTruthy())
    expect(asked).toEqual(['/api/v1/lsp/question?keeper=ocaml-dev&question=symbols&path=lib%2Fa.ml'])
    const rows = Array.from(container.querySelectorAll<HTMLButtonElement>('.kp-outline-row'))
    expect(rows.map((row) => Array.from(row.querySelectorAll('span'), (span) => span.textContent).join(' ')))
      .toEqual(['M Sandbox 1', 'ƒ of_meta 12', 'τ t 5'])
    fireEvent.click(rows[1]!)
    await waitFor(() => expect(container.querySelector('.rich-code-row.is-marked')?.getAttribute('data-row')).toBe('11'))
  })

  it.each(['keeper', 'file', 'input', 'access'])('forgets a picked symbol and panel after a change of %s', async change => {
    answer(200, { ok: true, data: tree })
    const payload = readPayload(1)
    const view = render(html`<${KeeperSourcePayload} keeper="one" payload=${payload} offerOutline=${true} />`)
    fireEvent.click(view.getByTestId('code-outline-toggle'))
    await waitFor(() => expect(view.getByTestId('code-outline-list')).toBeTruthy())
    fireEvent.click(view.container.querySelectorAll<HTMLButtonElement>('.kp-outline-row')[1]!)
    await waitFor(() => expect(view.container.querySelector('.is-marked')).toBeTruthy())
    if (change === 'access') resetAuthStateForTests()
    const next = change === 'file' ? { ...payload, source: { ...payload.source, path: 'lib/b.ml' } } : payload
    view.rerender(html`<${KeeperSourcePayload} keeper=${change === 'keeper' ? 'two' : 'one'}
      payload=${next} offerOutline=${change !== 'input'} />`)
    expect(view.container.querySelector('.kp-outline, .is-marked, .kp-source-outline.is-open')).toBeNull()
    expect(asked).toHaveLength(1)
  })

  it('says there are no symbols when the server found none', async () => {
    answer(200, { ok: true, data: { question: 'symbols', symbols: [] } })
    const { getByTestId } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload(1)} offerOutline=${true} />`)
    fireEvent.click(getByTestId('code-outline-toggle'))
    await waitFor(() => expect(getByTestId('code-outline-empty').textContent).toBe('심볼이 없습니다.'))
  })

  it('says a refused outline is the operator’s', async () => {
    answer(403, { ok: false, error: 'Forbidden' })
    const { getByTestId } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload(1)} offerOutline=${true} />`)
    fireEvent.click(getByTestId('code-outline-toggle'))
    await waitFor(() => expect(getByTestId('code-outline-failed').textContent).toContain('운영자 세션'))
  })

  it('keeps the picks off when the preview does not number its rows', async () => {
    answer(200, { ok: true, data: tree })
    const { getByTestId, container } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload()} offerOutline=${true} />`)
    fireEvent.click(getByTestId('code-outline-toggle'))
    await waitFor(() => expect(getByTestId('code-outline-list')).toBeTruthy())
    expect(Array.from(container.querySelectorAll<HTMLButtonElement>('.kp-outline-row')).every((row) => row.disabled)).toBe(true)
  })

  it('offers no outline for a tool input, whose text was not read from the file', () => {
    answer(200, { ok: true, data: tree })
    const write = decodeSourcePayload(JSON.stringify({ file_path: 'lib/a.ml', content: 'let x = 1\n' }))
    if (write === null) throw new Error('fixture is not a source payload')
    const { queryByTestId } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${write} offerOutline=${false} />`)
    expect(queryByTestId('code-outline-toggle')).toBeNull()
    expect(queryByTestId('source-payload')).not.toBeNull()
    expect(asked).toEqual([])
  })

  it('says the outline is the file as it is now', async () => {
    answer(200, { ok: true, data: tree })
    const { getByTestId } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload(1)} offerOutline=${true} />`)
    fireEvent.click(getByTestId('code-outline-toggle'))
    await waitFor(() => expect(getByTestId('code-outline-now').textContent).toContain('지금 파일'))
  })

  it('offers no outline to a session the route does not admit', () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    answer(200, { ok: true, data: tree })
    const { queryByTestId } = render(html`<${KeeperSourcePayload} keeper="ocaml-dev" payload=${readPayload(1)} offerOutline=${true} />`)
    expect(queryByTestId('code-outline-toggle')).toBeNull()
    expect(queryByTestId('source-payload')).not.toBeNull()
  })
})
