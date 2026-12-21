// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { decodeRuntimeMetrics24h, type RuntimeMetrics24hSnapshot } from './quota-scope-view'
import { TokensSection } from './quotas-tokens'

const NOW = 1_794_500_000

function readyMetrics(overrides: Record<string, unknown> = {}): Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }> {
  const runtimes = Array.from({ length: 10 }, (_, idx) => ({
    runtime_id: idx === 9 ? 'z-hidden.gemini-flash' : `rt-${idx}.model`,
    entry_count: idx + 1,
    reading_count: idx + 1,
    error_count: idx === 1 || idx === 9 ? 2 : 0,
    total_input_tokens: (10 - idx) * 1_000,
    total_output_tokens: 100,
    total_cache_read_tokens: null,
    cached_input: null,
    buckets: [],
  }))
  const decoded = decodeRuntimeMetrics24h({
    history: {
      state: 'ready',
      window_minutes: 1440,
      observed_at: NOW,
      runtimes,
      ...overrides,
    },
  })
  if (decoded.state !== 'ready') throw new Error(`expected ready metrics, got ${decoded.reason}`)
  return decoded
}

describe('TokensSection keyboard search and error filtering', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const draw = (
    metrics: Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }>,
    formatRuntimeName?: (runtimeId: string) => string,
  ) => {
    act(() => {
      render(
        html`<${TokensSection} metrics=${{ kind: 'ready', data: metrics }} formatRuntimeName=${formatRuntimeName} />`,
        { container: host },
      )
    })
  }

  it('focuses search on `/`, finds a runtime hidden inside ranks.rest, and restores the fold on Escape', () => {
    draw(readyMetrics(), (id) => (id === 'z-hidden.gemini-flash' ? 'Gemini Flash (숨김)' : id))

    expect(host.textContent).toContain('이 서버는 시간당 기록을 보내지 않습니다.')
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).not.toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-z-hidden.gemini-flash"]')).toBeNull()

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-tokens-search"]')!
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(search)

    act(() => {
      fireEvent.change(search, { target: { value: 'gemini flash' } })
    })
    expect(host.querySelector('[data-testid="qo-runtime-z-hidden.gemini-flash"]')).not.toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rt-0.model"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')?.textContent?.trim()).toBe('1 / 10')

    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(search.value).toBe('')
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).not.toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-z-hidden.gemini-flash"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')).toBeNull()

    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(document.activeElement).not.toBe(search)
  })

  it('filters both the ranked list and the runtime DataTable with 오류 있음 (N)', () => {
    draw(readyMetrics())

    const errBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-errors-only"]')!
    expect(errBtn.textContent).toBe('오류 있음 (2)')
    expect(errBtn.getAttribute('aria-pressed')).toBe('false')
    expect(errBtn.disabled).toBe(false)

    act(() => {
      errBtn.click()
    })
    expect(errBtn.getAttribute('aria-pressed')).toBe('true')
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')?.textContent?.trim()).toBe('2 / 10')
    expect(host.querySelectorAll('.qo-ranks [role="listitem"]')).toHaveLength(2)
    expect(host.querySelector('[data-testid="qo-runtime-rt-1.model"]')).not.toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-z-hidden.gemini-flash"]')).not.toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).toBeNull()

    act(() => {
      host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-table-toggle"]')!.click()
    })
    const tableRows = host.querySelectorAll('table tbody tr')
    expect(tableRows).toHaveLength(2)

    // Combining with a non-matching query displays the empty-filter notice.
    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-tokens-search"]')!
    act(() => {
      fireEvent.change(search, { target: { value: 'does-not-exist' } })
    })
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')?.textContent?.trim()).toBe('0 / 10')
    expect(host.querySelector('[data-testid="qo-tokens-empty-filter"]')?.textContent).toContain('검색 조건에 맞는 런타임이 없습니다.')
    expect(host.querySelectorAll('.qo-ranks [role="listitem"]')).toHaveLength(0)
  })

  it('disables 오류 있음 (0) when no runtime has errors', () => {
    const clean = readyMetrics({
      runtimes: [
        { runtime_id: 'rt-clean', entry_count: 2, reading_count: 2, error_count: 0, total_input_tokens: 500 },
      ],
    })
    draw(clean)

    const errBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-errors-only"]')!
    expect(errBtn.textContent).toBe('오류 있음 (0)')
    expect(errBtn.disabled).toBe(true)
  })

  it('step-clears query, then errorsOnly, then blurs on repeated Escape', () => {
    draw(readyMetrics())

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-tokens-search"]')!
    const errBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-errors-only"]')!

    act(() => {
      errBtn.click()
      search.focus()
      fireEvent.change(search, { target: { value: 'rt-1' } })
    })
    expect(document.activeElement).toBe(search)
    expect(errBtn.getAttribute('aria-pressed')).toBe('true')
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')?.textContent?.trim()).toBe('1 / 10')
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).toBeNull()

    // 1st Escape clears query while keeping errorsOnly active.
    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(search.value).toBe('')
    expect(errBtn.getAttribute('aria-pressed')).toBe('true')
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')?.textContent?.trim()).toBe('2 / 10')
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).toBeNull()
    expect(document.activeElement).toBe(search)

    // 2nd Escape clears errorsOnly and restores the folded runtime list.
    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(errBtn.getAttribute('aria-pressed')).toBe('false')
    expect(host.querySelector('[data-testid="qo-tokens-filter-count"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).not.toBeNull()
    expect(document.activeElement).toBe(search)

    // 3rd Escape blurs the search input.
    act(() => {
      fireEvent.keyDown(search, { key: 'Escape' })
    })
    expect(document.activeElement).not.toBe(search)
  })
})
