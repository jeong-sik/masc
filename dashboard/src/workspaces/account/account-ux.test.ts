// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  accountListNavAction,
  matchesAccountQuery,
  nextAccountNavIndex,
} from './account-keyboard'
import { wireEntry, wirePage, HUMAN_AUTHOR, LOCAL_OPERATOR_AUTHOR } from './changes.test-fixture'
import { ChangesTab } from './changes-tab'
import { MembersTab } from './members-tab'
import { PermissionSetsTab } from './permission-sets-tab'

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

const MEMBERS_FIXTURE = {
  members: [
    {
      user_id: 'u-admin-1',
      identity: { provider: 'google', sub: 'google-alice-1' },
      role: 'admin',
      status: 'active',
      held: [],
    },
    {
      user_id: 'u-member-2',
      identity: { provider: 'github', user_id: 2042 },
      role: 'member',
      status: 'active',
      held: [],
    },
    {
      user_id: 'u-member-3',
      identity: { provider: 'google', sub: 'google-carol-3' },
      role: 'member',
      status: 'disabled',
      held: [],
    },
  ],
}

const PERMISSION_SETS_FIXTURE = {
  permission_sets: [
    {
      permission_set_id: 'ps-ro',
      name: '읽기만',
      permissions: ['CanReadState'],
      scope: { runtimes: 'all', allowed_effects: ['read_state'] },
      holders: ['u-member-2'],
      created_at_ms: 1_700_000_000_000,
      revised_at_ms: 1_700_000_000_000,
    },
    {
      permission_set_id: 'ps-claude',
      name: 'Claude 제한',
      permissions: ['CanReadState', 'CanAddTask'],
      scope: { runtimes: ['rt-claude-1'], allowed_effects: 'all' },
      holders: ['u-member-3'],
      created_at_ms: 1_700_000_000_000,
      revised_at_ms: 1_700_000_000_000,
    },
  ],
}

const ACCESS_FIXTURE = {
  user_id: 'u-admin-1',
  role: 'admin',
  status: 'active',
  held: [],
  acts: true,
  permission_set: null,
  permissions: [
    { name: 'CanReadState', held: true, tools: ['masc_status'] },
  ],
  runtimes: [],
  keepers: [],
  open_pats: 0,
}

describe('Account keyboard helpers', () => {
  it('matches multi-token queries case-insensitively and ignores empty fields', () => {
    const fields = ['u-member-2', 'github:2042', '구성원', '활성', null, undefined, '읽기만']
    expect(matchesAccountQuery('', fields)).toBe(true)
    expect(matchesAccountQuery('   ', fields)).toBe(true)
    expect(matchesAccountQuery('GITHUB 읽기만', fields)).toBe(true)
    expect(matchesAccountQuery('u-member-2 비활성', fields)).toBe(false)
  })

  it('steps nav indices cleanly with clamping and handles empty lists', () => {
    expect(nextAccountNavIndex(-1, 0, 'next')).toBe(-1)
    expect(nextAccountNavIndex(-1, 3, 'next')).toBe(0)
    expect(nextAccountNavIndex(-1, 3, 'prev')).toBe(2)
    expect(nextAccountNavIndex(0, 3, 'prev')).toBe(0)
    expect(nextAccountNavIndex(2, 3, 'next')).toBe(2)
    expect(nextAccountNavIndex(0, 3, 'next')).toBe(1)
    expect(nextAccountNavIndex(2, 3, 'prev')).toBe(1)
  })

  it('maps physical KeyJ/KeyK/Enter while guarding IME, modifiers, inputs, modals, and composite widgets', () => {
    const target = document.createElement('div')
    document.body.appendChild(target)
    try {
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ' }))).toBe('next')
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'KeyK', key: 'ㅏ' }))).toBe('prev')
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'Enter', key: 'Enter' }))).toBe('activate')
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'Enter', key: 'Enter', repeat: true }))).toBeNull()
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', ctrlKey: true }))).toBeNull()
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ', isComposing: true }))).toBeNull()
      const legacyIme = new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ' })
      Object.defineProperty(legacyIme, 'keyCode', { value: 229 })
      expect(accountListNavAction(legacyIme)).toBeNull()

      const input = document.createElement('input')
      document.body.appendChild(input)
      const inputEvent = new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true })
      Object.defineProperty(inputEvent, 'target', { value: input })
      expect(accountListNavAction(inputEvent)).toBeNull()
      input.remove()

      const btn = document.createElement('button')
      document.body.appendChild(btn)
      const btnEnter = new KeyboardEvent('keydown', { code: 'Enter', key: 'Enter', bubbles: true })
      Object.defineProperty(btnEnter, 'target', { value: btn })
      expect(accountListNavAction(btnEnter)).toBeNull()
      btn.remove()

      const menu = document.createElement('div')
      menu.setAttribute('role', 'menu')
      const item = document.createElement('div')
      menu.appendChild(item)
      document.body.appendChild(menu)
      const menuEvent = new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true })
      Object.defineProperty(menuEvent, 'target', { value: item })
      expect(accountListNavAction(menuEvent)).toBeNull()
      menu.remove()

      const modal = document.createElement('div')
      modal.setAttribute('role', 'dialog')
      modal.setAttribute('aria-modal', 'true')
      document.body.appendChild(modal)
      expect(accountListNavAction(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j' }))).toBeNull()
      modal.remove()
    } finally {
      target.remove()
    }
  })
})

describe('Account tabs filter & keyboard navigation', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    viewportWidth.value = 1280
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'u-admin-1', csrfToken: 'csrf-tok' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('supports /, filter narrowing, Escape clear/blur, KeyJ/KeyK, and Enter access toggle on MembersTab', async () => {
    const fetchSpy = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.endsWith('/api/v1/auth/members')) return jsonResp(MEMBERS_FIXTURE)
      if (url.endsWith('/api/v1/auth/permission-sets')) return jsonResp(PERMISSION_SETS_FIXTURE)
      if (url.includes('/api/v1/auth/members/u-admin-1/access')) return jsonResp(ACCESS_FIXTURE)
      return jsonResp({ error: `unexpected ${url}` }, 404)
    })
    globalThis.fetch = fetchSpy as typeof fetch

    await act(async () => {
      render(h(MembersTab), { container })
    })

    await waitFor(() => {
      expect(container.querySelectorAll('[data-member-id]')).toHaveLength(3)
    })

    const sub = container.querySelector('.ap-card-sub')?.textContent ?? ''
    expect(sub).toContain('관리자 전용 화면입니다.')
    expect(sub).not.toMatch(/어요|해요|이에요|에요/)

    const search = container.querySelector<HTMLInputElement>('[data-shortcut-search="true"]')!
    expect(container.querySelector('[data-testid="account-filter-count"]')?.textContent?.trim()).toBe('3 / 3')

    // `/` focuses filter input
    fireEvent.keyDown(window, { key: '/', code: 'Slash' })
    expect(document.activeElement).toBe(search)

    // Filter by permission set name
    fireEvent.input(search, { target: { value: '읽기만' } })
    expect(container.querySelectorAll('[data-member-id]')).toHaveLength(1)
    expect(container.querySelector('[data-member-id="u-member-2"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="account-filter-count"]')?.textContent?.trim()).toBe('1 / 3')

    // Filter by status word
    fireEvent.input(search, { target: { value: '비활성' } })
    expect(container.querySelectorAll('[data-member-id]')).toHaveLength(1)
    expect(container.querySelector('[data-member-id="u-member-3"]')).not.toBeNull()

    // Escape clears and blurs
    fireEvent.keyDown(search, { key: 'Escape', code: 'Escape' })
    expect(search.value).toBe('')
    expect(document.activeElement).not.toBe(search)
    expect(container.querySelectorAll('[data-member-id]')).toHaveLength(3)

    // Physical KeyJ / KeyK moves cursor even with Hangul key values
    fireEvent.keyDown(window, { code: 'KeyJ', key: 'ㅓ' })
    expect(container.querySelector('[data-member-id="u-admin-1"]')?.getAttribute('data-kbd-cursor')).toBe('true')

    fireEvent.keyDown(window, { code: 'KeyJ', key: 'ㅓ' })
    expect(container.querySelector('[data-member-id="u-member-2"]')?.getAttribute('data-kbd-cursor')).toBe('true')

    fireEvent.keyDown(window, { code: 'KeyK', key: 'ㅏ' })
    expect(container.querySelector('[data-member-id="u-admin-1"]')?.getAttribute('data-kbd-cursor')).toBe('true')

    // Enter toggles 권한 보기 on highlighted row
    fireEvent.keyDown(window, { code: 'Enter', key: 'Enter' })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="member-access"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="member-access-acts"]')?.textContent).toContain('행동할 수 있습니다.')
  })

  it('filters by name/capabilities/holders and steps rows with KeyJ/KeyK on PermissionSetsTab', async () => {
    globalThis.fetch = vi.fn(async () => jsonResp(PERMISSION_SETS_FIXTURE)) as typeof fetch

    await act(async () => {
      render(h(PermissionSetsTab), { container })
    })

    await waitFor(() => {
      expect(container.querySelectorAll('[data-permission-set-id]')).toHaveLength(2)
    })

    const sub = container.querySelector('.ap-card-sub')?.textContent ?? ''
    expect(sub).toContain('역할 내에서 제한합니다.')
    expect(sub).not.toMatch(/어요|해요|이에요|에요/)

    const search = container.querySelector<HTMLInputElement>('[data-shortcut-search="true"]')!
    fireEvent.input(search, { target: { value: 'rt-claude-1 u-member-3' } })
    expect(container.querySelectorAll('[data-permission-set-id]')).toHaveLength(1)
    expect(container.querySelector('[data-permission-set-id="ps-claude"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="account-filter-count"]')?.textContent?.trim()).toBe('1 / 2')

    fireEvent.keyDown(search, { key: 'Escape', code: 'Escape' })
    expect(search.value).toBe('')
    expect(container.querySelectorAll('[data-permission-set-id]')).toHaveLength(2)

    fireEvent.keyDown(window, { code: 'KeyJ', key: 'j' })
    expect(container.querySelector('[data-permission-set-id="ps-ro"]')?.getAttribute('data-kbd-cursor')).toBe('true')
    fireEvent.keyDown(window, { code: 'KeyJ', key: 'j' })
    expect(container.querySelector('[data-permission-set-id="ps-claude"]')?.getAttribute('data-kbd-cursor')).toBe('true')
  })

  it('filters loaded entries, steps rows with KeyJ/KeyK, and keeps preserved ChangesTab strings verbatim', async () => {
    const page = wirePage([
      wireEntry(30, { kind: 'person_disabled', user_id: 'u-disabled-30' }, HUMAN_AUTHOR),
      wireEntry(29, { kind: 'admin_granted', user_id: 'u-promoted-29' }, LOCAL_OPERATOR_AUTHOR),
    ], { older: true })

    globalThis.fetch = vi.fn(async () => jsonResp(page)) as typeof fetch

    await act(async () => {
      render(h(ChangesTab), { container })
    })

    await waitFor(() => {
      expect(container.querySelectorAll('[data-change-seq]')).toHaveLength(2)
    })

    expect(container.querySelector('.ap-card-sub')?.textContent).toContain('관리자 전용 화면입니다.')
    expect(container.querySelector('[data-testid="account-changes-older"]')?.textContent)
      .toBe('이보다 오래된 기록은 서버의 authz.jsonl 에 있습니다')

    const search = container.querySelector<HTMLInputElement>('[data-shortcut-search="true"]')!
    fireEvent.keyDown(window, { key: '/', code: 'Slash' })
    expect(document.activeElement).toBe(search)

    fireEvent.input(search, { target: { value: 'u-promoted-29' } })
    expect(container.querySelectorAll('[data-change-seq]')).toHaveLength(1)
    expect(container.querySelector('[data-change-seq="29"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="account-filter-count"]')?.textContent?.trim()).toBe('1 / 2')

    fireEvent.keyDown(search, { key: 'Escape', code: 'Escape' })
    expect(search.value).toBe('')
    expect(container.querySelectorAll('[data-change-seq]')).toHaveLength(2)

    fireEvent.keyDown(window, { code: 'KeyJ', key: 'j' })
    expect(container.querySelector('[data-change-seq="30"]')?.getAttribute('data-kbd-cursor')).toBe('true')
    fireEvent.keyDown(window, { code: 'KeyJ', key: 'j' })
    expect(container.querySelector('[data-change-seq="29"]')?.getAttribute('data-kbd-cursor')).toBe('true')
  })

  it('keeps ChangesTab empty message verbatim when no changes exist', async () => {
    globalThis.fetch = vi.fn(async () => jsonResp(wirePage([]))) as typeof fetch

    await act(async () => {
      render(h(ChangesTab), { container })
    })

    await waitFor(() => {
      expect(container.textContent).toContain('접근을 바꾼 기록이 아직 없습니다.')
    })
  })
})
