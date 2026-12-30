// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { readyRuntimeMetrics, type ReadyRuntimeMetrics } from '../../test-support/runtime-metrics'
import { TokensSection } from './quotas-tokens'

const NOW = 1_794_500_000

function readyMetrics(overrides: Parameters<typeof readyRuntimeMetrics>[0] = {}): ReadyRuntimeMetrics {
  const runtimes = Array.from({ length: 10 }, (_, idx) => ({
    runtime_id: idx === 9 ? 'z-hidden.gemini-flash' : `rt-${idx}.model`,
    entry_count: idx + 1,
    reading_count: idx + 1,
    error_count: idx === 1 || idx === 9 ? 2 : 0,
    total_input_tokens: (10 - idx) * 1_000,
    total_output_tokens: 100,
  }))
  return readyRuntimeMetrics({ observedAt: NOW, runtimes, ...overrides })
}

describe('TokensSection', () => {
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
    metrics: ReadyRuntimeMetrics,
    formatRuntimeName?: (runtimeId: string) => string,
  ) => {
    act(() => {
      render(
        html`<${TokensSection} metrics=${{ kind: 'ready', data: metrics }} formatRuntimeName=${formatRuntimeName} />`,
        { container: host },
      )
    })
  }

  it('distinguishes a warm cache from a complete hit after refresh', () => {
    const measured = (read: number) => readyMetrics({ runtimes: [{
      runtime_id: 'warm', entry_count: 1, reading_count: 1, total_input_tokens: 100_000,
      cached_input: { input_tokens: 100_000, cache_read_tokens: read, sample_count: 1 },
    }] })
    draw(measured(99_740))
    expect(host.textContent).toContain('캐시 99.74%')
    draw(measured(99_999))
    expect(host.textContent).toContain('캐시 >99.99%')
    draw(measured(100_000))
    expect(host.textContent).toContain('캐시 100%')
    draw(measured(100_001))
    expect(host.textContent).not.toContain('캐시 100%')
  })

  it('distinguishes zero, unreported and partial input, then updates the hovered hour and table on refresh', () => {
    const hour = 3600
    const base = Math.floor(NOW / hour) * hour
    const read = (secondInput: number | null) => readyMetrics({
      observedAt: base + 60, bucketMinutes: 60, windowMinutes: 120,
      runtimes: [
        {
          runtime_id: 'rt-a', entry_count: 3,
          buckets: [
            { ts_start: base - 2 * hour, entry_count: 1, input_tokens: 0 },
            { ts_start: base - hour, entry_count: 1 },
            { ts_start: base, entry_count: 1, input_tokens: 12, output_tokens: 2 },
          ],
        },
        {
          runtime_id: 'rt-b', entry_count: 1,
          buckets: [{ ts_start: base, entry_count: 1, input_tokens: secondInput, output_tokens: 5 }],
        },
      ],
    })
    draw(read(null))
    const toggle = host.querySelector('[data-testid="qo-tokens-table-toggle"]')
    if (!toggle) throw new Error('expected a table toggle')
    fireEvent.click(toggle)
    const [zero, unreported, partial] = host.querySelectorAll('[data-testid="qo-tokens-chart"] .qo-hit')
    if (!zero || !unreported || !partial) throw new Error('expected three hourly slots')
    expect(zero.parentElement?.textContent).not.toMatch(/[?*]/)
    expect(unreported.parentElement?.textContent).toContain('?')
    expect(partial.parentElement?.textContent).toContain('*')
    const tipInput = () => host.querySelector('.qo-tip dd')?.textContent
    fireEvent.mouseEnter(zero)
    expect(tipInput()).toBe('0')
    fireEvent.mouseEnter(unreported)
    expect(tipInput()).toBe('보고 없음')
    fireEvent.mouseEnter(partial)
    expect(tipInput()).toBe('12 (일부)')

    const latest = (label: string) => host.querySelector(`table tbody tr td[data-label="${label}"]`)?.textContent
    expect(latest('입력')).toBe('12 (일부)')
    expect(latest('출력')).toBe('7')
    draw(read(8))
    expect(tipInput()).toBe('20')
    expect(latest('입력')).toBe('20')
    expect(partial.parentElement?.textContent).not.toContain('*')
  })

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
    expect(host.querySelector('[data-testid="qo-tokens-empty-filter"]')?.textContent).toContain('검색 조건에 맞는 모델이 없습니다.')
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

  it('recovers from 0-match query or errorsOnly filter via 1-click reset CTA and restores search focus', async () => {
    draw(readyMetrics())

    const search = host.querySelector<HTMLInputElement>('[data-testid="qo-tokens-search"]')!
    const errBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-errors-only"]')!

    // 1. Search-only empty state offers "검색어 지우기" and restores focus to search.
    act(() => {
      fireEvent.change(search, { target: { value: 'does-not-exist' } })
    })
    const clearSearchBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-filter-reset"]')!
    expect(clearSearchBtn).not.toBeNull()
    expect(clearSearchBtn.textContent?.trim()).toBe('검색어 지우기')

    clearSearchBtn.focus()
    act(() => {
      clearSearchBtn.click()
    })
    await Promise.resolve()
    expect(search.value).toBe('')
    expect(host.querySelector('[data-testid="qo-tokens-empty-filter"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).not.toBeNull()
    expect(document.activeElement).toBe(search)

    // 2. Combined errorsOnly + 0-match query offers "필터 초기화" and clears both filters.
    act(() => {
      errBtn.click()
      fireEvent.change(search, { target: { value: 'rt-0' } })
    })
    expect(errBtn.getAttribute('aria-pressed')).toBe('true')
    const resetAllBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-filter-reset"]')!
    expect(resetAllBtn).not.toBeNull()
    expect(resetAllBtn.textContent?.trim()).toBe('필터 초기화')

    resetAllBtn.focus()
    act(() => {
      resetAllBtn.click()
    })
    await Promise.resolve()
    expect(search.value).toBe('')
    expect(errBtn.getAttribute('aria-pressed')).toBe('false')
    expect(host.querySelector('[data-testid="qo-tokens-empty-filter"]')).toBeNull()
    expect(host.querySelector('[data-testid="qo-runtime-rest"]')).not.toBeNull()
    expect(document.activeElement).toBe(search)

    // 3. Stale errorsOnly after error runtimes vanish offers "필터 초기화" and recovers cleanly.
    act(() => {
      errBtn.click()
    })
    draw(readyMetrics({
      runtimes: [
        { runtime_id: 'rt-clean', entry_count: 2, reading_count: 2, error_count: 0, total_input_tokens: 500 },
      ],
    }))
    const staleResetBtn = host.querySelector<HTMLButtonElement>('[data-testid="qo-tokens-filter-reset"]')!
    expect(staleResetBtn).not.toBeNull()
    expect(staleResetBtn.textContent?.trim()).toBe('필터 초기화')

    staleResetBtn.focus()
    act(() => {
      staleResetBtn.click()
    })
    await Promise.resolve()
    expect(errBtn.getAttribute('aria-pressed')).toBe('false')
    expect(host.querySelector('[data-testid="qo-runtime-rt-clean"]')).not.toBeNull()
    expect(document.activeElement).toBe(search)
  })
})
