import { fireEvent, render, waitFor, within } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { parse as parseToml } from 'smol-toml'
import { h } from '../../lib/html'
import { newCable } from '../../patchbay/patchbay-model'
import { patchbayManualPath } from '../../routes/paths'
import { Handbook } from './handbook/reader'
import { PatchbayManualButton } from './patchbay-manual'

describe('handbook at the rack', () => {
  it('opens on the selected tool cable, keeps navigation local and closes without dismissing the inspector', async () => {
    const cable = newCable([], 'keeper:dawn.out.tool_input', 'keeper:dawn.in.tool_run')
    const windowKey = vi.fn()
    const { container, getByRole, getByTestId } = render(h('div', null,
      h('input', { 'aria-label': '패치 ID' }),
      h(PatchbayManualButton, { cable, practice: null }),
    ))
    const trigger = getByTestId('pb-open-manual')
    const input = getByRole('textbox', { name: '패치 ID' })
    input.focus()
    fireEvent.click(trigger)
    const reading = () => container.querySelector('article')?.dataset.reading
    await waitFor(() => expect(reading()).toBe('judges'))
    const book = within(getByTestId('pb-handbook'))
    const sample = () => within(getByTestId('pb-handbook')).getByRole('region', { name: '예시로 실습' })
    const outcome = () => sample().querySelector('[role="status"]')?.getAttribute('data-outcome')
    expect(outcome()).toBe('original')
    fireEvent.click(book.getByRole('button', { name: '초안에서 분리' }))
    expect(outcome()).toBe('moved')
    fireEvent.click(book.getByRole('button', { name: '다른 대화에 게시' }))
    expect(outcome()).toBe('original')
    fireEvent.click(book.getByRole('button', { name: '코드 실행' }))
    expect(outcome()).toBe('moved')
    const oldHash = location.hash
    const contents = within(book.getByRole('navigation', { name: '매뉴얼 목차' }))
    fireEvent.click(contents.getByRole('button', { name: /작업 겹침 풀기/ }))
    expect(reading()).toBe('overlap')
    expect(location.hash).toBe(oldHash)
    expect(book.getByRole<HTMLAnchorElement>('link', { name: /이 장을 새 탭/ }).hash).toBe('#' + patchbayManualPath('overlap'))
    const search = book.getByRole('searchbox')
    window.addEventListener('keydown', windowKey)
    try {
      fireEvent.keyDown(search, { key: 'Escape' })
      expect(windowKey).not.toHaveBeenCalled()
      expect(container.querySelector('dialog')).toBeNull()
      expect(document.activeElement).toBe(trigger)
    } finally {
      window.removeEventListener('keydown', windowKey)
    }
    input.focus()
    fireEvent.click(trigger)
    await waitFor(() => expect(reading()).toBe('judges'))
    expect(outcome()).toBe('original')
    fireEvent.click(getByRole('button', { name: '닫기' }))
    expect(document.activeElement).toBe(trigger)
  })

  it('rejects an incompatible target, then traces a closed, open and unknown condition on one cable', () => {
    const { getByRole, container } = render(h(Handbook, { first: 'rack' }))
    const click = (name: RegExp) => fireEvent.click(getByRole('button', { name }))
    const result = () => container.querySelector('p[data-outcome]')?.getAttribute('data-outcome')
    const run = getByRole('button', { name: '제출 신호 보내기' })
    click(/작업 제출/)
    click(/채널로 답장/)
    expect(run.matches(':disabled')).toBe(true)
    expect(result()).toBe('armed')
    click(/디자인 검수팀/)
    expect(run.matches(':disabled')).toBe(false)
    fireEvent.click(getByRole('checkbox'))
    fireEvent.click(run)
    expect(result()).toBe('closed')
    for (const [value, expected] of [['any', 'passed'], ['approval', 'dynamic']]) {
      fireEvent.change(getByRole('combobox'), { target: { value } })
      expect(result()).toBe('linked')
      fireEvent.click(run)
      expect(result()).toBe(expected)
    }
    click(/예시 초기화/)
    expect(result()).toBe('empty')
  })

  it('checks the saved scope until the sample is saved, and a past decision stays independent', () => {
    const { getByRole, container } = render(h(Handbook, { first: 'approval' }))
    const signal = (outcome: string) => {
      fireEvent.click(getByRole('button', { name: '신호 시험' }))
      expect(container.querySelector('p[data-outcome]')?.getAttribute('data-outcome')).toBe(outcome)
    }
    fireEvent.click(getByRole('checkbox', { name: '다른 대화에 게시' }))
    signal('matched')
    fireEvent.click(getByRole('button', { name: /승인 규칙 보기/ }))
    fireEvent.click(getByRole('button', { name: '예시 저장' }))
    signal('unmatched')
    fireEvent.change(getByRole('combobox'), { target: { value: 'answers_here' } })
    signal('matched')
    fireEvent.change(getByRole('combobox'), { target: { value: 'reply' } })
    signal('reply')
    fireEvent.click(getByRole('button', { name: /승인 기록 따라가기/ }))
    const note = () => container.querySelector('.bench [aria-live]')?.getAttribute('data-verdict')
    expect(note()).toBe('reject')
    fireEvent.change(getByRole('combobox'), { target: { value: 'waiting' } })
    expect(note()).toBe('waiting')
    expect(container.querySelectorAll('.records button')).toHaveLength(1)
    fireEvent.change(getByRole('combobox'), { target: { value: 'all' } })
    expect(container.querySelectorAll('.records button')).toHaveLength(3)
  })

  it('finds a term inside an example, respects composition and exposes complete disabled patches', () => {
    const { getByRole, container } = render(h(Handbook, { first: 'start' }))
    const search = getByRole('searchbox')
    fireEvent.input(search, { target: { value: 'no-matching-module' } })
    fireEvent.keyDown(search, { key: 'Enter' })
    expect(container.querySelector('[data-reading="start"]')).not.toBeNull()
    expect(container.querySelector('nav button')).toBeNull()
    fireEvent.input(search, { target: { value: 'RADAR-FEED' } })
    fireEvent.keyDown(search, { key: 'Enter', isComposing: true })
    expect(container.querySelector('[data-reading="start"]')).not.toBeNull()
    fireEvent.keyDown(search, { key: 'Enter' })
    const opened = container.querySelector('details[open] code')
    expect(parseToml(opened!.textContent!).cables).toContainEqual(expect.objectContaining({
      from: 'group:watch-analysts.out.all_idle', to: 'addon:ops/radar-feed.in.refresh',
    }))
    const files = container.querySelectorAll('details pre code')
    expect(files).toHaveLength(7)
    for (const file of files) {
      const document = parseToml(file.textContent!)
      expect(document.patch).toMatchObject({ enabled: false })
      expect(document.cables).toBeInstanceOf(Array)
      const card = file.closest('details')!
      const summary = card.querySelector('.pb-book-cables')!
      expect(summary).not.toBeNull()
      // Summary chips sit right above <pre> and never use <code> so raw TOML queries stay unambiguous.
      expect(summary.nextElementSibling?.tagName).toBe('PRE')
      expect(summary.querySelector('code')).toBeNull()
      expect(summary.querySelectorAll('.pb-book-cable')).toHaveLength((document.cables as unknown[]).length)
    }
    const card05 = container.querySelector('[data-testid="pb-book-cables-05"] [data-cable-id="c-task-done-coordinator"]')!
    expect(card05.textContent).toContain('목표 release-1')
    expect(card05.textContent).toContain('즉시 깨움')
    const card06 = container.querySelector('[data-testid="pb-book-cables-06"] [data-cable-id="c-task-tick"]')!
    expect(card06.textContent).toContain('주기마다 모아서')
    const card07Req = container.querySelector('[data-testid="pb-book-cables-07"] [data-cable-id="c-approval-requested-audit"]')!
    expect(card07Req.textContent).toContain('도구 masc_lane_act')
    const card07Carry = container.querySelector('[data-testid="pb-book-cables-07"] [data-cable-id="c-approval-rejected-carry"]')!
    expect(card07Carry.textContent).toContain('다음 턴에 동봉')
    // Earlier chapters cite chapter 10 and mention judges before the reader reaches them.
    for (const [term, id] of [['10장', 'save'], ['심판', 'judges']]) {
      fireEvent.input(search, { target: { value: term } })
      fireEvent.keyDown(search, { key: 'Enter' })
      expect(container.querySelector('article')?.dataset.reading).toBe(id)
    }
  })
})
