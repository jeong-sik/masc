// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { decodeSourcePayload } from '../../components/common/source-payload'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperSourcePayload } from './keeper-code-outline'

function card(input: unknown, offerOutline = false) {
  const payload = decodeSourcePayload(JSON.stringify(input))
  if (!payload) throw new Error('Missing test source')
  return html`<${KeeperSourcePayload} keeper="studio" offerOutline=${offerOutline} payload=${payload} />`
}

describe('Keeper source reading', () => {
  afterEach(() => { cleanup(); resetAuthStateForTests(); vi.unstubAllGlobals() })

  it('compares an Edit input without manufacturing line numbers or issuing any request', async () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = render(card({ file_path: 'memo.ml', old_string: 'let n = 0\n', new_string: 'let n = 1', replace_all: true }))
    const split = view.getByRole('button', { name: '나란히 보기' })
    fireEvent.click(split)
    const wrap = view.getByRole('button', { name: '줄바꿈' })
    expect(wrap.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(wrap)
    expect(wrap.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(wrap)
    expect(view.getByText('편집 입력')).toBeTruthy()
    expect(view.getByText('변경 전')).toBeTruthy()
    expect(view.getByText('변경 후')).toBeTruthy()
    expect([...view.container.querySelectorAll('.udiff-gutter')].map(x => x.textContent)).toEqual(['-', '-', '+'])
    await waitFor(() => expect(view.container.querySelectorAll('.tok-kw')).toHaveLength(2))
    expect(view.container.querySelector('.udiff-shell')?.classList.contains('is-wrapped')).toBe(true)
    expect(view.getByText('replace_all: true')).toBeTruthy()
    fireEvent.click(split)
    expect(view.queryByText('변경 전')).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })

  it.each([['', 'old'], ['new', '']])('distinguishes an empty side of an edit from lost text (%s/%s)', (oldText, newText) => {
    const view = render(card({ file_path: 'memo', old_string: oldText, new_string: newText }))
    fireEvent.click(view.getByRole('button', { name: '나란히 보기' }))
    expect(view.getByText('빈 문자열')).toBeTruthy()
    expect(view.getByText(oldText || newText)).toBeTruthy()
  })

  it('switches Markdown files between static prose and source without starting an outline or enabling it on writes', () => {
    vi.stubGlobal('fetch', vi.fn())
    authSession.value = makeSignedInSession({ role: 'admin' })
    const md = { file_path: 'notes.MD', content: '## Exhibit\n**Ready**', mode: 'preview' }
    const view = render(card(md))
    expect(view.queryByRole('button', { name: '개요' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(view.getByRole('heading', { name: 'Exhibit' })).toBeTruthy()
    expect(view.getByText('mode: preview')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '소스 보기' }))
    expect(view.container.querySelector('.rich-code-line')?.textContent).toBe('## Exhibit')
    view.rerender(card({ ...md, file_path: 'notes.txt' }, true))
    expect(view.queryByRole('button', { name: '서식 보기' })).toBeNull()
    expect(view.getByRole('button', { name: '개요' })).toBeTruthy()
    expect(fetch).not.toHaveBeenCalled()
  })
})
