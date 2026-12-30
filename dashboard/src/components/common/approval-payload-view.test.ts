// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ApprovalInputPreview, GateInputPreview } from '../../workspaces/work/approval-input-preview'
import { outsideTextQuestion } from '../../workspaces/work/outside-text-question'
import {
  ApprovalPayloadView,
  formatLosslessJson,
  parseApprovalPayload,
} from './approval-payload-view'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

describe('parseApprovalPayload and formatLosslessJson', () => {
  it('unwraps double-encoded outside_text keeper_surface_post payloads with real newlines, JSON 문자열 badge, pills, and ShortId', () => {
    const fingerprint = 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90'
    const scope = 'f0e1d2c3b4a5968778695a4b3c2d1e0ff0e1d2c3b4a5968778695a4b3c2d1e0f'
    const innerArgs = JSON.stringify({
      channel_id: 'C12345',
      content: '첫 문단입니다.\n\n둘째 문단입니다.',
    })
    const envelope = JSON.stringify({
      tool: 'keeper_surface_post',
      arguments: innerArgs,
      fingerprint,
      effect: 'posts_elsewhere',
      sources: ['slack_account', 'bot_app'],
      scope,
    })

    const view = render(html`<${ApprovalPayloadView} source=${envelope} />`)
    expect(view.container.querySelector('[data-field="tool"] dt')?.textContent).toContain('도구')
    expect(view.container.querySelector('[data-field="arguments"] .aip-badge--info')?.textContent).toBe('JSON 문자열')
    expect(view.container.querySelector('[data-field="channel_id"] dd')?.textContent).toBe('C12345')
    expect(view.container.querySelector('[data-field="content"] dd')?.textContent)
      .toBe('첫 문단입니다.\n\n둘째 문단입니다.')

    const pills = [...view.container.querySelectorAll('[data-field="sources"] .aip-pill')]
      .map((node) => node.textContent)
    expect(pills).toEqual(['slack_account', 'bot_app'])

    const shortIds = [...view.container.querySelectorAll('.ap-short-id code')]
      .map((node) => node.getAttribute('title'))
    expect(shortIds).toEqual([fingerprint, scope])
    expect(view.container.querySelector('[data-field="fingerprint"] dt')?.textContent).toContain('요청 지문')
    expect(view.container.querySelector('[data-field="scope"] dt')?.textContent).toContain('승인 범위')

    // Inline toggle exposes exact wire string token of double-encoded JSON string.
    const rawStrBtn = view.getByRole('button', { name: '문자열 원문' })
    fireEvent.click(rawStrBtn)
    expect(rawStrBtn.getAttribute('aria-pressed')).toBe('true')
    expect(view.container.querySelector('[data-field="arguments"] dd')?.textContent)
      .toBe(JSON.stringify(innerArgs))
    fireEvent.click(view.getByRole('button', { name: '구조 보기' }))
    expect(view.container.querySelector('[data-field="content"] dd')?.textContent)
      .toBe('첫 문단입니다.\n\n둘째 문단입니다.')
    cleanup()

    // Non-envelope tool arguments with a `scope` field (even hash-valued) do not receive the envelope-only "승인 범위" label.
    const searchArgs = render(html`<${ApprovalPayloadView} source=${JSON.stringify({ query: 'foo', scope: 'workspace' })} />`)
    expect(searchArgs.container.querySelector('[data-field="scope"] dt')?.textContent?.trim()).toBe('scope')
    cleanup()
    const hashScopeArgs = render(html`<${ApprovalPayloadView} source=${JSON.stringify({ query: 'foo', scope })} />`)
    expect(hashScopeArgs.container.querySelector('[data-field="scope"] dt')?.textContent?.trim()).toBe('scope')
    expect(hashScopeArgs.container.querySelector('[data-field="scope"] .ap-short-id code')?.getAttribute('title')).toBe(scope)
  })

  it('rejects duplicate keys (outer or nested) to lossless raw fallback and hardens outsideTextQuestion', () => {
    expect(parseApprovalPayload('{"id":1,"id":2}')).toEqual({
      kind: 'unformattable',
      reason: 'duplicate_key',
    })
    expect(parseApprovalPayload('{"outer":{"k":"safe","k":"evil"}}')).toEqual({
      kind: 'unformattable',
      reason: 'duplicate_key',
    })
    expect(parseApprovalPayload('{"items":[{"k":1,"k":2}]}')).toEqual({
      kind: 'unformattable',
      reason: 'duplicate_key',
    })

    // Double-encoded JSON string with duplicate keys refuses to unwrap and preserves both keys verbatim.
    const dupInner = JSON.stringify({ arguments: '{"k":"safe","k":"evil"}' })
    const dupView = render(html`<${ApprovalPayloadView} source=${dupInner} />`)
    expect(dupView.container.querySelector('.aip-badge--info')).toBeNull()
    expect(dupView.container.querySelector('[data-field="arguments"] dd')?.textContent)
      .toBe('"{\\"k\\":\\"safe\\",\\"k\\":\\"evil\\"}"')
    cleanup()

    // Double-encoded JSON string with leading/trailing whitespace or unseen bidi refuses to unwrap.
    const paddedInner = JSON.stringify({ arguments: ' {"channel":"general"}' })
    const paddedView = render(html`<${ApprovalPayloadView} source=${paddedInner} />`)
    expect(paddedView.container.querySelector('.aip-badge--info')).toBeNull()
    cleanup()

    const bidiInner = JSON.stringify({ arguments: '{"channel":"a\u202eb"}' })
    const bidiView = render(html`<${ApprovalPayloadView} source=${bidiInner} />`)
    expect(bidiView.container.querySelector('.aip-badge--info')).toBeNull()
    expect(bidiView.container.querySelector('[data-field="arguments"] dd')?.textContent).toContain('\\u{202e}')
    cleanup()

    // Double-encoded JSON array of objects unwraps cleanly with JSON 문자열 badge.
    const arrInner = JSON.stringify({ payload: JSON.stringify([{ path: 'a.ts', lines: 12 }]) })
    const arrView = render(html`<${ApprovalPayloadView} source=${arrInner} />`)
    expect(arrView.container.querySelector('[data-field="payload"] .aip-badge--info')?.textContent).toBe('JSON 문자열')
    expect(arrView.container.querySelector('[data-field="path"] dd')?.textContent).toBe('a.ts')
    expect(arrView.container.querySelector('[data-field="lines"] dd')?.textContent).toBe('12')
    cleanup()

    // formatLosslessJson preserves duplicate keys and 64-bit integer precision verbatim.
    const dupRaw = '{"id":9223372036854775807,"id":9007199254740993,"esc":"X-AP\\u0049-KEY"}'
    const indented = formatLosslessJson(dupRaw)
    expect(indented).toContain('9223372036854775807')
    expect(indented).toContain('9007199254740993')
    expect(indented).toContain('"X-AP\\u0049-KEY"')

    // outsideTextQuestion refuses to unwrap duplicate-key envelopes.
    expect(outsideTextQuestion('outside_text', '{"tool":"safe","tool":"evil","arguments":"{\\"a\\":1}"}')).toEqual({
      tool: null,
      effect: null,
      args: null,
      sources: [],
    })
  })

  it('preserves exact 64-bit integer digits, quotes ambiguous strings and single-line trailing newlines, keeps multiline trailing-newline text readable, and renders explicit empty/null tokens', () => {
    const json = '{"big":9223372036854775807,"boolStr":"true","empty":"","padded":" x ","arrStr":"[1]","plainCmd":"cmd","trailingNlCmd":"cmd\\n","multilinePlain":"첫 줄\\n둘째 줄","multilineTrailing":"첫 줄\\n둘째 줄\\n","multilineDouble":"첫 줄\\n둘째 줄\\n\\n","multilineCrlf":"첫 줄\\r\\n둘째 줄\\r\\n","multilineTrailSpace":"첫 줄\\n둘째 줄 \\n","items":["cmd","cmd\\n"],"emptyObj":{},"emptyArr":[],"nil":null,"flag":false,"secret":"[REDACTED]"}'
    const view = render(html`<${ApprovalPayloadView} source=${json} />`)
    const fieldText = (name: string) => view.container.querySelector(`[data-field="${name}"] dd`)?.textContent

    expect(fieldText('big')).toBe('9223372036854775807')
    expect(fieldText('boolStr')).toBe('"true"')
    expect(fieldText('empty')).toBe('""')
    expect(fieldText('padded')).toBe('" x "')
    expect(fieldText('arrStr')).toBe('"[1]"')
    expect(fieldText('plainCmd')).toBe('cmd')
    expect(fieldText('trailingNlCmd')).toBe('"cmd\\n"')
    expect(fieldText('plainCmd')).not.toBe(fieldText('trailingNlCmd'))
    expect(fieldText('multilinePlain')).toBe('첫 줄\n둘째 줄')
    expect(fieldText('multilineTrailing')).toBe('첫 줄\n둘째 줄\n끝 줄바꿈 1개')
    expect(fieldText('multilineDouble')).toBe('첫 줄\n둘째 줄\n끝 줄바꿈 2개')
    expect(fieldText('multilinePlain')).not.toBe(fieldText('multilineTrailing'))
    expect(view.container.querySelector('[data-field="multilineTrailing"] [data-trailing-newlines]')?.textContent)
      .toContain('끝 줄바꿈 1개')
    // Ambiguous trailing whitespace or CR still falls back to exact quoted wire JSON.
    expect(fieldText('multilineCrlf')).toBe('"첫 줄\\r\\n둘째 줄\\r\\n"')
    expect(fieldText('multilineTrailSpace')).toBe('"첫 줄\\n둘째 줄 \\n"')
    const itemPills = [...view.container.querySelectorAll('[data-field="items"] .aip-pill')]
      .map((node) => node.textContent)
    expect(itemPills).toEqual(['cmd', '"cmd\\n"'])
    expect(fieldText('emptyObj')).toBe('{}')
    expect(fieldText('emptyArr')).toBe('[]')
    expect(fieldText('nil')).toBe('null')
    expect(fieldText('flag')).toBe('false')
    expect(view.container.querySelector('[data-field="secret"] .aip-badge--redacted')?.textContent).toBe('[REDACTED]')
  })

  it('renders unseen bidi/zero-width characters and 40-line padding visibly in both Pretty and Raw modes', () => {
    const gapText = `ls build # safe${'\n'.repeat(40)}rm -rf /`
    const payload = `{"path":"a\u202egpj.exe","note":"hi\u200bthere","command":${JSON.stringify(gapText)}}`

    const view = render(html`
      <${GateInputPreview}
        input=${payload}
        inputMasked=${false}
        original=${null}
        label="입력 페이로드"
        testId="bidi-preview"
      />
    `)

    // Pretty mode shows code points and gap length note.
    expect(view.container.querySelector('[data-field="path"] dd')?.textContent).toBe('"a\\u{202e}gpj.exe"')
    expect(view.container.querySelector('[data-field="note"] dd')?.textContent).toBe('"hi\\u{200b}there"')
    expect(view.container.querySelector('[data-field="command"] dd')?.textContent).toContain('빈 줄 39개')
    expect(view.container.querySelector('[data-field="command"] dd')?.textContent).toContain('rm -rf /')

    // Raw JSON mode also flags unseen characters visibly.
    fireEvent.click(view.getByRole('button', { name: '원문 JSON' }))
    const rawCode = view.container.querySelector('.aip-raw-code')?.textContent ?? ''
    expect(rawCode).toContain('\\u{202e}')
    expect(rawCode).toContain('\\u{200b}')
    expect(rawCode).toContain('rm -rf /')
  })

  it('falls back cleanly for depth > 3, malformed outer/inner JSON, non-JSON strings, empty {}, and expands huge payloads without truncation', () => {
    // Depth > 3 lossless raw fallback explicitly marked as raw JSON fallback.
    const deep = '{"l1":{"l2":{"l3":{"l4":{"leaf":9007199254740993}}}}}'
    const deepView = render(html`<${ApprovalPayloadView} source=${deep} />`)
    const deepBlock = deepView.container.querySelector('[data-field="l4"] .aip-text-block')
    expect(deepBlock?.textContent).toContain('"leaf": 9007199254740993')
    expect(deepBlock?.getAttribute('data-raw-fallback')).toBe('true')
    expect(deepView.container.querySelector('[data-field="l4"] .aip-badge--raw')?.textContent)
      .toBe('원문 JSON · 깊이 제한')
    cleanup()

    // Invalid nested JSON string renders as plain readable text.
    const badInner = JSON.stringify({ arguments: '{"unclosed": true' })
    const badInnerView = render(html`<${ApprovalPayloadView} source=${badInner} />`)
    expect(badInnerView.container.querySelector('.aip-badge--info')).toBeNull()
    expect(badInnerView.container.querySelector('[data-field="arguments"] dd')?.textContent)
      .toBe('{"unclosed": true')
    cleanup()

    // Empty {} says in words there are no arguments.
    const emptyView = render(html`<${ApprovalPayloadView} source="{}" />`)
    expect(emptyView.container.textContent).toBe('함께 보내는 값이 없습니다.')
    cleanup()

    // Malformed / non-JSON shell string renders clean <pre> fallback + raw badge + copy button.
    const nonJson = 'curl -H Cookie:[REDACTED] https://example.test; ./run.sh'
    const rawFallback = render(html`
      <${ApprovalInputPreview} source=${nonJson} label="도구 인자" testId="non-json" />
    `)
    expect(rawFallback.container.querySelector('dl')).toBeNull()
    expect(rawFallback.container.querySelector('pre')?.textContent).toBe(nonJson)
    expect(rawFallback.container.querySelector('.aip-badge--raw')?.textContent).toBe('원문 표시')
    expect(rawFallback.container.querySelector('.aip-badge--raw')?.getAttribute('data-raw-reason')).toBe('not_json')
    expect(rawFallback.getByRole('button', { name: '복사' })).toBeTruthy()
    cleanup()

    // Duplicate-key fallback also shows explicit raw-only badge (including inside `요청 전체`).
    const dupFallback = render(html`
      <${GateInputPreview}
        input=${'{"id":1,"id":2}'}
        inputMasked=${false}
        original=${null}
        whole=${{ masked: '{"tool":"a","tool":"b"}', original: null }}
        label="입력 페이로드"
        testId="dup-raw"
      />
    `)
    expect(dupFallback.container.querySelector('.aip-bar .aip-badge--raw')?.textContent).toBe('원문 표시')
    expect(dupFallback.container.querySelector('.aip-bar .aip-badge--raw')?.getAttribute('data-raw-reason')).toBe('duplicate_key')
    const wholeDup = [...dupFallback.container.querySelectorAll('details')]
      .find((details) => details.querySelector(':scope > summary')?.textContent === '요청 전체')!
    expect(wholeDup.querySelector('.aip-badge--raw')?.textContent).toBe('원문 표시')
    expect(wholeDup.querySelector('.aip-badge--raw')?.getAttribute('data-raw-reason')).toBe('duplicate_key')
    cleanup()

    // Huge 5000-char payload keeps full text in DOM (zero silent truncation) and toggles height.
    const longBody = `${'A'.repeat(2500)}MIDDLE${'Z'.repeat(2500)}`
    const hugeView = render(html`<${ApprovalPayloadView} source=${JSON.stringify({ content: longBody })} />`)
    const textBlock = hugeView.container.querySelector<HTMLElement>('.aip-text-block')!
    expect(textBlock.textContent).toBe(longBody)
    expect(textBlock.getAttribute('data-scrollable')).toBe('true')
    expect(textBlock.getAttribute('data-expanded')).toBeNull()

    const expandBtn = hugeView.getByRole('button', { name: '전체 높이' })
    expect(expandBtn.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(expandBtn)
    expect(textBlock.getAttribute('data-expanded')).toBe('true')
    expect(hugeView.getByRole('button', { name: '기본 높이' }).getAttribute('aria-expanded')).toBe('true')
  })

  it('copies masked text while unrevealed, original only while revealed, and resets state across A -> B -> A and whole updates', async () => {
    const writeText = vi.fn(async () => {})
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText },
    })

    const maskedA = '{"command":"deploy --token [REDACTED]","target":"prod"}'
    const originalA = '{"command":"deploy --token real-secret-A","target":"prod"}'
    const wholeA1 = { masked: '{"tool":"exec","arguments":"[REDACTED]","seq":1}', original: '{"tool":"exec","arguments":"secret-1","seq":1}' }
    const wholeA2 = { masked: '{"tool":"exec","arguments":"[REDACTED]","seq":2}', original: '{"tool":"exec","arguments":"secret-2","seq":2}' }
    const maskedB = '{"command":"echo ok","target":"staging"}'
    const originalB = '{"command":"echo secret-B","target":"staging"}'

    const view = render(html`
      <${GateInputPreview}
        input=${maskedA}
        inputMasked=${true}
        original=${originalA}
        whole=${wholeA1}
        label="입력 페이로드"
        testId="state-reset"
      />
    `)

    // Copy while unrevealed copies masked only (never leaks original).
    fireEvent.click(view.getByRole('button', { name: '복사' }))
    await waitFor(() => expect(writeText).toHaveBeenLastCalledWith(maskedA))

    // Toggle to Raw JSON mode and wrap off.
    fireEvent.click(view.getByRole('button', { name: '원문 JSON' }))
    expect(view.getByRole('button', { name: '원문 JSON' }).getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(view.getByRole('button', { name: '줄바꿈' }))
    expect(view.getByRole('button', { name: '줄바꿈' }).getAttribute('aria-pressed')).toBe('false')
    expect(view.container.querySelector('.aip-raw-code .tok-key')?.textContent).toBe('"command"')

    // Reveal original, then copy copies original.
    fireEvent.click(view.getByRole('button', { name: '민감값 표시' }))
    expect(view.container.querySelector('pre')?.textContent).toBe(originalA)
    fireEvent.click(view.getByRole('button', { name: '복사' }))
    await waitFor(() => expect(writeText).toHaveBeenLastCalledWith(originalA))

    // Updating `whole` alone resets revealed, mode, and wrap back to defaults.
    view.rerender(html`
      <${GateInputPreview}
        input=${maskedA}
        inputMasked=${true}
        original=${originalA}
        whole=${wholeA2}
        label="입력 페이로드"
        testId="state-reset"
      />
    `)
    expect(view.container.textContent).not.toContain('real-secret-A')
    expect(view.container.textContent).not.toContain('secret-2')
    expect(view.getByRole('button', { name: '보기 좋게' }).getAttribute('aria-pressed')).toBe('true')
    expect(view.getByRole('button', { name: '민감값 표시' }).getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(view.getByRole('button', { name: '원문 JSON' }))
    expect(view.getByRole('button', { name: '줄바꿈' }).getAttribute('aria-pressed')).toBe('true')

    // Mutate state on A again, switch to B, then return to A (A -> B -> A round-trip must stay reset).
    fireEvent.click(view.getByRole('button', { name: '줄바꿈' }))
    expect(view.getByRole('button', { name: '줄바꿈' }).getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(view.getByRole('button', { name: '민감값 표시' }))
    expect(view.getByRole('button', { name: '민감값 숨기기' }).getAttribute('aria-pressed')).toBe('true')

    view.rerender(html`
      <${GateInputPreview}
        input=${maskedB}
        inputMasked=${true}
        original=${originalB}
        whole=${null}
        label="입력 페이로드"
        testId="state-reset"
      />
    `)
    expect(view.container.textContent).not.toContain('secret-B')
    expect(view.getByRole('button', { name: '보기 좋게' }).getAttribute('aria-pressed')).toBe('true')
    expect(view.getByRole('button', { name: '민감값 표시' }).getAttribute('aria-pressed')).toBe('false')
    expect(view.container.querySelector('[data-field="target"] dd')?.textContent).toBe('staging')

    view.rerender(html`
      <${GateInputPreview}
        input=${maskedA}
        inputMasked=${true}
        original=${originalA}
        whole=${wholeA2}
        label="입력 페이로드"
        testId="state-reset"
      />
    `)
    expect(view.container.textContent).not.toContain('real-secret-A')
    expect(view.getByRole('button', { name: '보기 좋게' }).getAttribute('aria-pressed')).toBe('true')
    expect(view.getByRole('button', { name: '민감값 표시' }).getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(view.getByRole('button', { name: '원문 JSON' }))
    expect(view.getByRole('button', { name: '줄바꿈' }).getAttribute('aria-pressed')).toBe('true')
  })
})
