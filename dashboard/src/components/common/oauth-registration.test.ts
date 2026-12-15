// @vitest-environment happy-dom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { AddIdentityAccount } from '../../workspaces/keepers/keeper-identity-accounts'
import { OAuthConnectButton } from './oauth-client'

afterEach(cleanup)

describe.each(['default', 'work'])('registration choices for %s', account => {
  const names = ['MASC', 'MASC Work']
  function setup() {
    const login = vi.fn()
    const form = (available: string[], hasApp: boolean) => {
      const apps = [{ account: 'default', state: hasApp ? 'on_file' : 'none' }]
      return account === 'default'
        ? html`<${OAuthConnectButton} providerLabel="Workspace" names=${available} apps=${apps}
            onLogin=${(choice?: string) => login('default', choice)} />`
        : html`<${AddIdentityAccount} id="new-account" providerLabel="Workspace" held=${[]}
            registrationNames=${available} apps=${apps} onLogin=${login} onCancel=${vi.fn()} />`
    }
    const view = render(form(names, true))
    const ui = within(view.container)
    if (account !== 'default') fireEvent.input(ui.getByLabelText('계정 이름'), { target: { value: account } })
    const picker = () => ui.getByRole<HTMLSelectElement>('combobox', { name: 'Workspace 등록 이름' })
    return {
      login, picker,
      refresh: (available: string[], hasApp: boolean) => view.rerender(form(available, hasApp)),
      submit: () => fireEvent.click(ui.getByRole('button', { name: account === 'default' ? 'Workspace 연결' : '로그인' })),
    }
  }

  it('distinguishes automatic identification from explicit registration without an app', () => {
    const { login, picker, refresh, submit } = setup()
    refresh(['MASC'], false)
    submit()
    expect(login).toHaveBeenLastCalledWith(account, undefined)
    fireEvent.change(picker(), { target: { value: 'MASC' } })
    submit()
    expect(login).toHaveBeenLastCalledWith(account, 'MASC')
    fireEvent.change(picker(), { target: { value: '' } })
    submit()
    expect(login).toHaveBeenLastCalledWith(account, undefined)
    refresh(names, true)
    expect(picker().value).toBe('')
  })

  it('retains a valid choice across refresh, but never revives a removed one', () => {
    const { login, picker, refresh, submit } = setup()
    fireEvent.change(picker(), { target: { value: 'MASC Work' } })
    refresh([...names], false)
    submit()
    expect(login).toHaveBeenLastCalledWith(account, 'MASC Work')
    refresh([], false)
    refresh(names, true)
    expect(picker().value).toBe('')
    submit()
    expect(login).toHaveBeenLastCalledWith(account, undefined)
  })

  it.each([
    { reordered: ['MASC Work', 'MASC'] },
    { reordered: ['MASC Work'] },
  ])('keeps an explicit registration when its name moves to first in $reordered', ({ reordered }) => {
    const { login, picker, refresh, submit } = setup()
    fireEvent.change(picker(), { target: { value: 'MASC Work' } })
    refresh(reordered, false)
    submit()
    expect(login).toHaveBeenLastCalledWith(account, 'MASC Work')
    refresh(names, false)
    expect(picker().value).toBe('MASC Work')
  })
})
