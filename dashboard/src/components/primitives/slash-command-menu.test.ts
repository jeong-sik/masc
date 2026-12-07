// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import { extractCommandTrigger } from './command-search'
import { SlashCommandMenu, type SlashCommandItem } from './slash-command-menu'

describe('extractCommandTrigger', () => {
  it('extracts slash and mention tokens at start or after whitespace', () => {
    expect(extractCommandTrigger('/diff', 5)).toEqual({
      trigger: '/',
      query: 'diff',
      start: 0,
      end: 5,
    })
    expect(extractCommandTrigger('ask @sangsu', 11)).toEqual({
      trigger: '@',
      query: 'sangsu',
      start: 4,
      end: 11,
    })
    expect(extractCommandTrigger('foo/bar', 7)).toBeNull()
    expect(extractCommandTrigger('/diff next', 10)).toBeNull()
  })
})

describe('SlashCommandMenu', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  const items: SlashCommandItem[] = [
    {
      id: 'providers',
      label: '/providers',
      description: '프로바이더 · 모델 설정 이동',
      category: 'Categories',
      keywords: ['openai', 'anthropic', '모델'],
      onSelect: vi.fn(),
    },
    {
      id: 'diff',
      label: '/diff',
      description: '변경 미리보기 열기',
      category: 'Actions',
      shortcut: '⌘D',
      onSelect: vi.fn(),
    },
  ]

  it('renders nothing when closed', () => {
    render(
      html`<${SlashCommandMenu} items=${items} query="" open=${false} activeIndex=${0} ariaLabel="Commands" />`,
      { container },
    )
    expect(container.querySelector('[role="listbox"]')).toBeNull()
  })

  it('filters Korean & Latin queries, highlights matches, and triggers onSelect', () => {
    const onSelect = vi.fn()
    const itemSpy = vi.fn()
    const liveItems = items.map((it) => ({ ...it, onSelect: itemSpy }))

    render(
      html`<${SlashCommandMenu}
        items=${liveItems}
        query="diff"
        open=${true}
        activeIndex=${0}
        onSelect=${onSelect}
        ariaLabel="Slash commands"
      />`,
      { container },
    )

    const listbox = container.querySelector('[role="listbox"]')!
    expect(listbox.classList.contains('ap-scroll-shadow')).toBe(true)
    const options = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="option"]'))
    expect(options).toHaveLength(1)
    expect(options[0]!.classList.contains('is-selected')).toBe(true)
    expect(options[0]!.getAttribute('data-active')).toBe('true')
    expect(options[0]!.querySelector('mark.ap-cmdk-mark')?.textContent?.toLowerCase()).toBe('diff')
    options[0]!.click()
    expect(itemSpy).toHaveBeenCalledOnce()
    expect(onSelect).toHaveBeenCalledOnce()
  })

  it('renders EmptyState when no commands match', () => {
    render(
      html`<${SlashCommandMenu}
        items=${items}
        query="zzzz-no-match"
        open=${true}
        activeIndex=${0}
        ariaLabel="Slash commands"
      />`,
      { container },
    )
    expect(container.querySelector('[data-feedback-kind="empty"]')).not.toBeNull()
  })
})
