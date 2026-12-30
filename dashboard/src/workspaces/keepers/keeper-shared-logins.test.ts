import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { decodeSharedLoginChange, sharingProblem } from '../../core/shared-login-change'
import { html } from '../../lib/html'
import { dismissShellToast, pushShellToast, shellToasts } from '../../shell/shell-state'
import { AddIdentityAccount } from './keeper-identity-accounts'
import { SharedLogins, canShareOwnLogin, sharedLoginUsedBy, type SharedLoginsProps } from './keeper-shared-logins'
import type { KeeperAttachedProvider, SharedLogin } from './types'

const known = (account: string, keepers: readonly string[], loginEndedAt?: number): SharedLogin =>
  ({ kind: 'known', account, keepers, loginEndedAt })

const gmail = (over: Partial<KeeperAttachedProvider> = {}): KeeperAttachedProvider => ({
  provider: 'gmail',
  provider_label: 'Gmail',
  attached: false,
  accounts: [],
  several_accounts: true,
  login_kept_here: true,
  shared_logins: [],
  apps: [],
  ...over,
})

const held = (account = 'default', loginEndedAt?: number) =>
  ({ kind: 'held', account, toolCount: 3, loginEndedAt }) as const

const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json' } })

const choices = [
  { keeper: 'alpha', login: 'none' },
  { keeper: 'beta', login: 'none' },
  { keeper: 'delta', login: 'shared' },
  { keeper: 'gamma', login: 'its_own' },
  { keeper: 'omega', problem: 'Permission denied' },
]

/** Answers the reads; [answer] answers every write, which is kept with its body. */
function serve(
  answer: unknown = {},
  status = 200,
  choicesOf: (account: string) => Response | Promise<Response> = () => json({ keepers: choices }),
) {
  const writes: Array<{ path: string, body: unknown }> = []
  const asked: string[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), 'http://localhost')
    if (url.pathname.endsWith('/oauth/share-choices')) {
      asked.push(url.search)
      return choicesOf(url.searchParams.get('account') ?? 'default')
    }
    if (url.pathname.includes('/graphql')) {
      return json({ data: { keeperGroups: {
        __typename: 'KeeperGroupsSnapshot',
        groups: [
          { name: 'office', keepers: ['alpha', 'beta', 'gamma', 'delta'] },
          { name: null, keepers: ['omega'] },
        ],
        configuredKeeperNames: ['alpha', 'beta', 'gamma', 'delta', 'omega'],
      } } })
    }
    writes.push({ path: url.pathname, body: JSON.parse(String(init?.body)) })
    return json(answer, status)
  })
  return { writes, asked }
}

function show(prov: KeeperAttachedProvider, over: Partial<SharedLoginsProps> = {}) {
  const onProblem = vi.fn()
  const onChanged = vi.fn()
  const onCloseSharingOwn = vi.fn()
  const runChange: SharedLoginsProps['runChange'] = async send => {
    const outcome = await send()
    if (outcome.close === 'own') onCloseSharingOwn()
    if (outcome.toast !== undefined) pushShellToast(outcome.toast, 'success')
    onProblem(outcome.problem)
    onChanged()
    return outcome
  }
  const view = render(html`
    <${SharedLogins}
      prov=${prov} keeper="alpha" canChange=${true} busy=${false} sharingOwn=${null}
      onCloseSharingOwn=${onCloseSharingOwn} runChange=${runChange} ...${over}
    />
  `)
  return { view, onProblem, onChanged, onCloseSharingOwn }
}

/** What the card was last told to show. */
const lastTold = (onProblem: ReturnType<typeof vi.fn>) => String(onProblem.mock.lastCall?.[0])

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  for (const toast of shellToasts.value) dismissShellToast(toast.id)
})

describe('what a Keeper may do with a login', () => {
  it('finds the shared login that the Keeper uses, and none that only others use', () => {
    const prov = gmail({ shared_logins: [known('default', ['beta']), known('work', ['alpha', 'beta'])] })
    expect(sharedLoginUsedBy(prov, 'alpha', 'work')?.keepers).toEqual(['alpha', 'beta'])
    expect(sharedLoginUsedBy(prov, 'alpha', 'default')).toBeNull()
  })

  it('offers its own login only when it works, masc keeps it, and the name is free', () => {
    expect(canShareOwnLogin(gmail({ accounts: [held()] }), 'default')).toBe(true)
    expect(canShareOwnLogin(gmail({ accounts: [held('default', 1)] }), 'default')).toBe(false)
    expect(canShareOwnLogin(gmail({ accounts: [held()], login_kept_here: false }), 'default')).toBe(false)
    expect(canShareOwnLogin(gmail({ accounts: [held()], shared_logins: [known('default', ['beta'])] }), 'default')).toBe(false)
    expect(canShareOwnLogin(gmail({ accounts: [held()], shared_logins_problem: 'denied' }), 'default')).toBe(false)
    expect(canShareOwnLogin(gmail(), 'default')).toBe(false)
  })

  it('says who was not added, and any other trouble, but nothing when all went through', () => {
    const problemIn = (answer: Record<string, unknown>) => sharingProblem(decodeSharedLoginChange({ keepers: ['alpha'], ...answer }))
    expect(problemIn({ not_added: [], without_tools: [] })).toBeNull()
    const left = problemIn({ not_added: ['beta', 'gamma'], stopped: 'disk full' })
    for (const told of ['beta', 'gamma', 'disk full']) expect(left).toContain(told)
    const toolless = problemIn({ not_added: [], without_tools: [{ keeper: 'delta', reason: 'its list is gone' }] })
    for (const told of ['delta', 'its list is gone']) expect(toolless).toContain(told)
  })
})

describe('SharedLogins', () => {
  it('draws nothing where no login is shared', () => {
    serve()
    expect(show(gmail()).view.container.textContent).toBe('')
  })

  it('says who uses each login, which one ended, and which one cannot be read', () => {
    serve()
    const { view } = show(gmail({
      accounts: [held()],
      shared_logins: [
        known('default', ['beta', 'gamma'], 1_798_110_180),
        known('home', []),
        { kind: 'unreadable', account: 'work', problem: 'denied' },
      ],
    }))
    const [first, home, work] = view.getAllByRole('listitem')
    expect([first, home, work].map(row => row!.dataset.state)).toEqual(['ended', 'known', 'unreadable'])
    for (const told of ['beta', 'gamma']) expect(first!.textContent).toContain(told)
    expect(work!.textContent).toContain('denied')
    // Who uses it is not known, so it is not offered as if this Keeper did not.
    expect(within(work!).queryByRole('button', { name: 'Gmail work 계정 로그인을 이 Keeper도 쓰기' })).toBeNull()
  })

  it('only shows the logins to a session that may not change them', () => {
    serve()
    const { view } = show(gmail({ shared_logins: [known('default', ['beta'])] }), { canChange: false })
    expect(view.queryAllByRole('button')).toEqual([])
    expect(view.container.textContent).toContain('beta')
  })

  it('lets this Keeper use a login that others have, with no login window', async () => {
    const { writes } = serve({ keepers: ['alpha', 'beta'], added: ['alpha'], not_added: [] })
    const { view, onProblem, onChanged } = show(gmail({ shared_logins: [known('work', ['beta'])] }))
    fireEvent.click(view.getByRole('button', { name: 'Gmail work 계정 로그인을 이 Keeper도 쓰기' }))
    await waitFor(() => expect(onChanged).toHaveBeenCalled())
    expect(writes).toEqual([
      { path: '/api/v1/keepers/oauth/share', body: { provider: 'gmail', account: 'work', keepers: ['alpha'] } },
    ])
    expect(onProblem).toHaveBeenLastCalledWith(null)
    expect(shellToasts.value).toHaveLength(1)
  })

  it('shares this Keeper\'s own login with the chosen ones, saying whose login it replaces', async () => {
    const { writes, asked } = serve({ keepers: ['alpha', 'beta', 'gamma'], not_added: [] })
    const { view, onCloseSharingOwn } = show(gmail({ accounts: [held()] }), { sharingOwn: 'default' })
    const form = within(await view.findByRole('form', { name: 'Gmail 로그인 같이 쓰기' }))
    const submit = form.getByRole('button', { name: '같이 쓰기' })
    expect(submit.getAttribute('aria-disabled')).toBe('true')
    const gamma = await form.findByRole('checkbox', { name: /gamma/ })
    expect(asked).toEqual(['?provider=gmail'])
    const notes = form.getAllByRole('checkbox').map(box => {
      const label = box.closest('label')!
      return [label.querySelector('span')!.textContent, label.querySelector<HTMLElement>('[data-note]')?.dataset.note]
    })
    // The Keeper itself is not a choice, and a login that would be replaced is marked.
    expect(Object.fromEntries(notes)).toEqual({ beta: undefined, gamma: 'its_own', delta: 'shared', omega: 'unknown' })
    expect((form.getByRole('checkbox', { name: /delta/ }) as HTMLInputElement).disabled).toBe(true)
    // The group brings its Keepers that can be chosen, and takes them back.
    const office = await form.findByRole('button', { name: /office/ })
    fireEvent.click(office)
    expect((gamma as HTMLInputElement).checked).toBe(true)
    expect(office.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(submit)
    await waitFor(() => expect(onCloseSharingOwn).toHaveBeenCalled())
    expect(writes).toEqual([
      { path: '/api/v1/keepers/oauth/share', body: { provider: 'gmail', keeper: 'alpha', keepers: ['beta', 'gamma'] } },
    ])
  })

  it('keeps on the screen who could not be added', async () => {
    serve({ keepers: ['alpha', 'beta'], not_added: ['gamma'], stopped: 'disk full' })
    const { view, onProblem } = show(gmail({ shared_logins: [known('default', ['alpha'])] }))
    fireEvent.click(view.getByRole('button', { name: 'Gmail 로그인에 Keeper 더하기' }))
    fireEvent.click(await view.findByRole('checkbox', { name: /gamma/ }))
    fireEvent.click(view.getByRole('button', { name: '같이 쓰기' }))
    await waitFor(() => expect(onProblem).toHaveBeenCalled())
    for (const told of ['gamma', 'disk full']) expect(lastTold(onProblem)).toContain(told)
    expect(shellToasts.value).toEqual([])
  })

  it.each([false, true])('handles Escape in the deletion confirmation when busy is %s', busy => {
    const { writes } = serve()
    const { view } = show(gmail({ shared_logins: [known('default', ['alpha'])] }), { busy })
    fireEvent.click(view.getByRole('button', { name: 'Gmail 로그인 지우기' }))
    const name = 'Gmail 로그인 지우기 확인'
    fireEvent.keyDown(view.getByRole('group', { name }), { key: 'Escape' })

    expect(view.queryByRole('group', { name }) !== null).toBe(busy)
    expect(writes).toEqual([])
  })

  it('names the Keepers a deletion cuts off, and asks the service to revoke only when chosen', async () => {
    const { writes } = serve({ keepers: ['alpha', 'beta'], revocation: { kind: 'failed', detail: 'HTTP 503' } })
    const { view, onProblem } = show(gmail({ shared_logins: [known('default', ['alpha', 'beta'])] }))
    fireEvent.click(view.getByRole('button', { name: 'Gmail 로그인 지우기' }))
    // Nothing is deleted by the first press.
    expect(writes).toEqual([])
    const asks = view.getByRole('group', { name: 'Gmail 로그인 지우기 확인' })
    for (const cutOff of ['alpha', 'beta']) expect(asks.textContent).toContain(cutOff)
    const confirm = within(asks)
    fireEvent.click(confirm.getByRole('checkbox', { name: 'Gmail 지울 때 서비스에도 폐기 요청' }))
    fireEvent.click(confirm.getByRole('button', { name: '로그인 지우기' }))
    await waitFor(() => expect(writes).toEqual([
      { path: '/api/v1/keepers/oauth/logins/delete', body: { provider: 'gmail', revoke: true } },
    ]))
    await waitFor(() => expect(onProblem).toHaveBeenCalledWith(expect.stringContaining('HTTP 503')))
  })

  it('says who still uses a login that could not be deleted whole', async () => {
    serve({ keepers: ['alpha'], stopped: 'disk full', still_used_by: ['beta'], revocation: { kind: 'not_asked' } })
    const { view, onProblem, onChanged } = show(gmail({ shared_logins: [known('default', ['alpha', 'beta'])] }))
    fireEvent.click(view.getByRole('button', { name: 'Gmail 로그인 지우기' }))
    fireEvent.click(view.getByRole('button', { name: '로그인 지우기' }))
    await waitFor(() => expect(onProblem).toHaveBeenCalled())
    for (const told of ['beta', 'disk full']) expect(lastTold(onProblem)).toContain(told)
    // alpha was taken off, so the list is read again.
    expect(onChanged).toHaveBeenCalled()
    expect(shellToasts.value).toEqual([])
  })

  it('leaves the form open and says why when the server refuses', async () => {
    serve({ error: 'nothing was changed' }, 400)
    const { view, onProblem } = show(gmail({ shared_logins: [known('default', ['alpha'])] }))
    fireEvent.click(view.getByRole('button', { name: 'Gmail 로그인에 Keeper 더하기' }))
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.click(view.getByRole('button', { name: '같이 쓰기' }))
    await waitFor(() => expect(onProblem).toHaveBeenCalledWith(expect.stringContaining('nothing was changed')))
    expect(view.getByRole('form', { name: 'Gmail 로그인 같이 쓰기' })).toBeTruthy()
  })
})

describe('logging in for several Keepers', () => {
  const form = (over: Record<string, unknown> = {}) => {
    const onLogin = vi.fn()
    const view = render(html`
      <${AddIdentityAccount}
        id="add" providerLabel="Gmail" held=${['work']} sharedBy=${(account: string) => account === 'work' ? 3 : null}
        sharing=${{ provider: 'gmail', keeper: 'alpha' }} onLogin=${onLogin} onCancel=${() => {}} ...${over}
      />
    `)
    return { view, onLogin }
  }

  it('logs in with the chosen Keepers, inside the click', async () => {
    serve()
    const { view, onLogin } = form({ sharing: { provider: 'gmail', keeper: 'alpha', startWith: 'default' } })
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(onLogin).toHaveBeenCalledWith('default', undefined, ['beta'])
  })

  it('takes nobody along when the choice was closed again', async () => {
    serve()
    const { view, onLogin } = form({ sharing: { provider: 'gmail', keeper: 'alpha', startWith: 'default' } })
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.click(view.getByRole('checkbox', { name: '다른 Keeper와 같이 쓰기' }))
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(onLogin).toHaveBeenCalledWith('default', undefined)
  })

  it('asks for a Keeper rather than making a login that nobody shares', async () => {
    serve()
    const { view, onLogin } = form({ sharing: { provider: 'gmail', keeper: 'alpha', startWith: 'default' } })
    await view.findByRole('checkbox', { name: /beta/ })
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(view.getByRole('alert')).toBeTruthy()
    expect(onLogin).not.toHaveBeenCalled()
  })

  it('never sends a choice before it knows what the login would replace under the name now typed', async () => {
    let release: () => void = () => {}
    const held = new Promise<void>(resolve => { release = resolve })
    serve({}, 200, async account => {
      if (account !== 'work') return json({ keepers: choices })
      await held
      return json({ keepers: [{ keeper: 'alpha', login: 'none' }, { keeper: 'beta', login: 'its_own' }] })
    })
    const { view, onLogin } = form({ sharing: { provider: 'gmail', keeper: 'alpha', startWith: 'default' } })
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.input(view.getByLabelText('계정 이름'), { target: { value: 'work' } })
    // The list of the other name is gone at once.
    expect(view.queryByRole('checkbox', { name: /beta/ })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(view.getByRole('alert')).toBeTruthy()
    expect(onLogin).not.toHaveBeenCalled()
    release()
    const beta = await view.findByRole('checkbox', { name: /beta/ }) as HTMLInputElement
    expect(beta.checked).toBe(true)
    expect(beta.closest('label')!.querySelector('[data-note=its_own]')).toBeTruthy()
    expect(view.queryByRole('alert')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(onLogin).toHaveBeenCalledWith('work', undefined, ['beta'])
  })

  it('does not log in for others while the list cannot be read, and reads it again when asked', async () => {
    let broken = true
    serve({}, 200, () => broken ? json({ keepers: 'none' }) : json({ keepers: choices }))
    const { view, onLogin } = form({ sharing: { provider: 'gmail', keeper: 'alpha', startWith: 'default' } })
    // An answer of another shape is not an empty list.
    const again = await view.findByRole('button', { name: '목록 다시 불러오기' })
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(onLogin).not.toHaveBeenCalled()
    broken = false
    fireEvent.click(again)
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    expect(onLogin).toHaveBeenCalledWith('default', undefined, ['beta'])
  })

  it('says first that a new login changes it for everybody who shares it', () => {
    serve()
    const { view } = form()
    fireEvent.input(view.getByLabelText('계정 이름'), { target: { value: 'work' } })
    expect(view.container.querySelector('[data-note=held]')?.textContent).toContain('3')
  })
})
