// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ArtifactFormat } from '../../api/artifact-format'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ArtifactExportMenu } from './artifact-export-menu'

const ID = `artifact-${'a'.repeat(32)}`

function refusal(status: number, code: string): Response {
  return Response.json({ code, error: `server words for ${code}` }, { status })
}

describe('ArtifactExportMenu', () => {
  let saved: { name: string; blob: Blob }[]

  beforeEach(() => {
    authSession.value = makeSignedInSession()
    saved = []
    let last: Blob | null = null
    URL.createObjectURL = (blob) => { last = blob as Blob; return 'blob:export' }
    URL.revokeObjectURL = () => {}
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      saved.push({ name: this.download, blob: last! })
    })
  })
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resetShellStateForTests()
  })

  function open(format: ArtifactFormat) {
    const view = render(html`<${ArtifactExportMenu} artifactId=${ID} revision=${3} format=${format} />`)
    fireEvent.click(view.getByTestId('artifact-export-trigger'))
    return view
  }

  it('saves the converted revision under the name the server gives', async () => {
    let answer!: (response: Response) => void
    const fetchMock = vi.fn((_url: string) => new Promise<Response>((resolve) => { answer = resolve }))
    vi.stubGlobal('fetch', fetchMock)
    const view = open('html')
    fireEvent.click(view.getByTestId('artifact-export-hwp'))

    // A second press while the first is converted asks for nothing.
    await waitFor(() => expect(view.getByTestId('artifact-export-trigger').getAttribute('aria-disabled')).toBe('true'))
    fireEvent.click(view.getByTestId('artifact-export-trigger'))
    expect(view.queryByTestId('artifact-export-menu')).toBeNull()

    answer(new Response('hwp bytes', { headers: {
      'content-type': 'application/x-hwp',
      'content-disposition': `attachment; filename="artifact"; filename*=UTF-8''${encodeURIComponent('12월 보고-r3.hwp')}`,
    } }))
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(saved[0]!.name).toBe('12월 보고-r3.hwp')
    expect(await saved[0]!.blob.text()).toBe('hwp bytes')
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const asked = new URL(fetchMock.mock.calls[0]![0])
    expect(asked.pathname.endsWith(`/api/v1/published-artifact-exports/${ID}`)).toBe(true)
    expect(Object.fromEntries(asked.searchParams)).toEqual({ format: 'hwp', revision: '3' })
    await waitFor(() => expect(view.getByTestId('artifact-export-trigger').getAttribute('aria-disabled')).toBeNull())
  })

  it('leaves out the format that 「다운로드」 already saves', () => {
    const page = open('html')
    expect(page.queryByTestId('artifact-export-html')).toBeNull()
    expect(page.queryByTestId('artifact-export-markdown')).not.toBeNull()
    page.unmount()
    const text = open('markdown')
    expect(text.queryByTestId('artifact-export-markdown')).toBeNull()
    expect(text.queryByTestId('artifact-export-html')).not.toBeNull()
  })

  it.each([
    [422, 'no_table', '표가 없어'],
    [429, 'artifact_export_in_progress', '앞서 요청한 파일'],
    [503, 'image_missing', 'masc document-renderer-setup'],
    [503, 'artifact_unavailable', 'server words for artifact_unavailable'],
  ])('says why status %i %s gave no file, and can be asked again', async (status, code, said) => {
    vi.stubGlobal('fetch', vi.fn(async () => refusal(status, code)))
    const view = open('html')
    fireEvent.click(view.getByTestId('artifact-export-xlsx'))
    await waitFor(() => expect(shellToasts.value.some((toast) => toast.message.includes(said))).toBe(true))
    expect(saved).toHaveLength(0)
    expect(view.getByTestId('artifact-export-trigger').getAttribute('aria-disabled')).toBeNull()
  })

  it('offers no HTML file of a page that carries scripts', () => {
    const view = open('html_with_scripts')
    expect(view.queryByTestId('artifact-export-html')).toBeNull()
    expect(view.getByTestId('artifact-export-pdf')).toBeTruthy()
  })
})
