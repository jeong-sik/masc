// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { SettingsSummary, splitForTail, ValueOnOneLine } from './settings-summary'
import { COPY_CONFIG_KEY_FAILURE_MESSAGE } from './use-copy-config-key'

const TEAM_A = '/Users/operator/.config/masc/credentials/team-a.json'
const TEAM_B = '/Users/operator/.config/masc/credentials/team-b.json'

describe('a changed value on one line', () => {
  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.restoreAllMocks()
  })

  it('keeps the end of a long value whole, where two credential paths differ', () => {
    const a = splitForTail(TEAM_A)
    const b = splitForTail(TEAM_B)
    expect(a.head + a.tail).toBe(TEAM_A)
    expect(a.tail).toBe('ials/team-a.json')
    expect(a.tail).not.toBe(b.tail)
  })

  it('draws a short value whole in its tail', () => {
    expect(splitForTail('debug')).toEqual({ head: '', tail: 'debug', tailAfterSpace: false })
  })

  it('counts an emoji as one character and never cuts through it', () => {
    const { head, tail } = splitForTail(`${'a'.repeat(20)}👩‍💻${'b'.repeat(15)}`)
    expect(head).toBe('a'.repeat(20))
    expect(tail).toBe(`👩‍💻${'b'.repeat(15)}`)
  })

  it('never ends the head in a space and marks a tail that starts with one', () => {
    expect(splitForTail(`aaaa, ${'b'.repeat(15)}`))
      .toEqual({ head: 'aaaa,', tail: ` ${'b'.repeat(15)}`, tailAfterSpace: true })
    expect(splitForTail(`aaaa  ${'b'.repeat(16)}`))
      .toEqual({ head: 'aaaa', tail: `  ${'b'.repeat(16)}`, tailAfterSpace: true })
    expect(splitForTail(`   ${'b'.repeat(16)}`))
      .toEqual({ head: '', tail: `   ${'b'.repeat(16)}`, tailAfterSpace: false })
  })

  it('keeps the tail short when every other character is a space', () => {
    for (const text of [
      '가 나 다 라 마 바 사 아 자 차 카 타 파 하 나 다 라 마 바 사 아',
      'a b c d e f g h i j k l m n o p q r s t u v w x y z',
    ]) {
      const { head, tail } = splitForTail(text)
      expect(head + tail).toBe(text)
      expect(head).not.toBe('')
      expect(Array.from(tail).length).toBeLessThanOrEqual(17)
    }
  })

  it('reads and copies as the whole value once, with its side for a screen reader', () => {
    const view = render(html`<${ValueOnOneLine} text=${TEAM_A} className="set-change-before" spokenPrefix="기본값 " />`)
    const value = view.container.querySelector('.set-change-before')!
    expect(value.textContent).toBe(`기본값 ${TEAM_A}`)
    expect(value.querySelector('.sr-only')!.textContent).toBe('기본값 ')
    expect(value.getAttribute('title')).toBe(TEAM_A)
  })

  it('copies a value with a space near the cut exactly as written', () => {
    const written = `alpha, beta, gamma, delta ${'e'.repeat(15)}`
    const view = render(html`<${ValueOnOneLine} text=${written} className="set-change-after" spokenPrefix="" />`)
    expect(view.container.querySelector('.set-change-after')!.textContent).toBe(written)
  })

  it('adds no hidden prefix for the value now', () => {
    const view = render(html`<${ValueOnOneLine} text="debug" className="set-change-after" spokenPrefix="" />`)
    expect(view.container.querySelector('.set-change-after')!.textContent).toBe('debug')
    expect(view.container.querySelector('.sr-only')).toBeNull()
  })

  it('hides dot-path keys on summary cards by default and reveals them when showKeyPath is true', () => {
    const categories = [{
      id: 'general',
      label: '일반 · UI',
      fields: [{
        table: 'server',
        key: 'log_level',
        full_key: 'server.log_level',
        label: '로그 레벨',
        kind: { type: 'enum' as const, values: ['info', 'debug'] },
        current_value: 'debug',
        default_value: 'info',
        provenance: 'project' as const,
        value_state: 'written_unlike_shipped' as const,
        shipped_value: 'info',
        reload_scope: 'hot_reload' as const,
        secret: false,
        writable: true,
        description: '',
        env_var: null,
        unit: null,
      }],
    }]
    const onOpen = vi.fn()
    const hidden = render(html`<${SettingsSummary} categories=${categories} onOpenField=${onOpen} />`)
    expect(hidden.container.querySelector('.set-change-key')).toBeNull()
    const openBtn = hidden.container.querySelector<HTMLButtonElement>('.set-summary-open')!
    expect(openBtn.getAttribute('title')).toBe('일반 · UI · server.log_level')
    expect(hidden.container.querySelector('.set-copy-key-btn')?.getAttribute('aria-label')).toBe('server.log_level 키 경로 복사')
    fireEvent.click(openBtn)
    expect(onOpen).toHaveBeenCalledWith('general', 'server.log_level')

    const shown = render(html`<${SettingsSummary} categories=${categories} onOpenField=${onOpen} showKeyPath=${true} />`)
    expect(shown.container.querySelector('.set-change-key')?.textContent).toBe('일반 · UI · server.log_level')

    const providerView = render(html`<${SettingsSummary}
      categories=${[{
        id: 'providers',
        label: '프로바이더 · 모델',
        fields: [{
          ...categories[0]!.fields[0]!,
          table: 'providers.glm-coding',
          key: 'display_name',
          full_key: 'providers.glm-coding.display_name',
          label: 'Display Name',
          kind: { type: 'string' as const },
          current_value: 'Z.AI Coding',
          default_value: 'GLM Coding Plan',
          shipped_value: 'GLM Coding Plan',
        }],
      }]}
      onOpenField=${onOpen}
    />`)
    expect(providerView.container.querySelector('.set-change-category')?.textContent).toBe('프로바이더 · 모델 · glm-coding')
    expect(providerView.container.querySelector('.set-change-key')).toBeNull()

    const nestedModelView = render(html`<${SettingsSummary}
      categories=${[{
        id: 'providers',
        label: '프로바이더 · 모델',
        fields: [{
          ...categories[0]!.fields[0]!,
          table: 'models.deepseek-v4-pro.capabilities',
          key: 'tool_call',
          full_key: 'models.deepseek-v4-pro.capabilities.tool_call',
          label: 'Tool Call',
          kind: { type: 'boolean' as const },
          current_value: true,
          default_value: false,
          shipped_value: false,
        }],
      }]}
      onOpenField=${onOpen}
    />`)
    expect(nestedModelView.container.querySelector('.set-change-category')?.textContent)
      .toBe('프로바이더 · 모델 · deepseek-v4-pro · capabilities')
    expect(nestedModelView.container.querySelector('.set-change-key')).toBeNull()
  })

  it('shows failure toast without check icon when clipboard copy fails, and shows check icon on success', async () => {
    const categories = [{
      id: 'general',
      label: '일반 · UI',
      fields: [{
        table: 'server',
        key: 'log_level',
        full_key: 'server.log_level',
        label: '로그 레벨',
        kind: { type: 'enum' as const, values: ['info', 'debug'] },
        current_value: 'debug',
        default_value: 'info',
        provenance: 'project' as const,
        value_state: 'written_unlike_shipped' as const,
        shipped_value: 'info',
        reload_scope: 'hot_reload' as const,
        secret: false,
        writable: true,
        description: '',
        env_var: null,
        unit: null,
      }],
    }]

    const prevClipboard = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    const prevExecCommand = Object.getOwnPropertyDescriptor(document, 'execCommand')
    try {
      Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true })
      Object.defineProperty(document, 'execCommand', { value: vi.fn(() => false), configurable: true })

      const view = render(html`<${SettingsSummary} categories=${categories} onOpenField=${vi.fn()} />`)
      const copyBtn = view.container.querySelector<HTMLButtonElement>('.set-copy-key-btn')!
      fireEvent.click(copyBtn)
      await waitFor(() => {
        expect(shellToasts.value.some((toast) => toast.message === COPY_CONFIG_KEY_FAILURE_MESSAGE)).toBe(true)
      })
      expect(copyBtn.querySelector('.lucide-check')).toBeNull()
      expect(copyBtn.querySelector('.lucide-copy')).not.toBeNull()

      resetShellStateForTests()
      const writeText = vi.fn(async () => {})
      Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
      fireEvent.click(copyBtn)
      await waitFor(() => {
        expect(copyBtn.querySelector('.lucide-check')).not.toBeNull()
      })
      expect(writeText).toHaveBeenCalledWith('server.log_level')
      expect(shellToasts.value).toHaveLength(0)
    } finally {
      if (prevClipboard) Object.defineProperty(navigator, 'clipboard', prevClipboard)
      else Reflect.deleteProperty(navigator, 'clipboard')
      if (prevExecCommand) Object.defineProperty(document, 'execCommand', prevExecCommand)
      else Reflect.deleteProperty(document, 'execCommand')
    }
  })
})
