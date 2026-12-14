import { describe, expect, it } from 'vitest'
import { decodeProviderApps } from '../../lib/oauth-provider-apps'
import { appNoteFor } from './keeper-identity-accounts'

describe('appNoteFor', () => {
  const app = (account: string, state: 'on_file' | 'none' | 'problem') => ({ account, state })

  it('names an account its own app, and the default app when it has none', () => {
    const apps = [app('default', 'on_file'), app('work', 'on_file')]
    expect(appNoteFor(apps, 'work')).toBe('자기 앱')
    expect(appNoteFor(apps, 'home')).toBe('default 앱')
    expect(appNoteFor(apps, 'default')).toBeNull()
  })

  it('says an app that does not read, the default one included, since the login stops there', () => {
    expect(appNoteFor([app('default', 'on_file'), app('work', 'problem')], 'work')).toBe('앱 확인 필요')
    expect(appNoteFor([app('default', 'problem')], 'default')).toBe('앱 확인 필요')
    expect(appNoteFor([app('default', 'problem')], 'home')).toBe('default 앱 확인 필요')
  })

  it('says nothing when no app is on file, where the login registers its own client', () => {
    expect(appNoteFor([app('default', 'none')], 'work')).toBeNull()
    expect(appNoteFor([], 'work')).toBeNull()
  })
})

describe('decodeProviderApps', () => {
  it('keeps the entries it can read and leaves out the rest', () => {
    expect(decodeProviderApps([
      { account: 'default', app_state: { kind: 'on_file' } },
      { account: 'work', app_state: { kind: 'problem', problem: 'bad json' } },
      { account: 'odd', app_state: { kind: 'later' } },
      { app_state: { kind: 'none' } },
      'default',
    ])).toEqual([
      { account: 'default', state: 'on_file' },
      { account: 'work', state: 'problem' },
    ])
    expect(decodeProviderApps(undefined)).toEqual([])
  })
})
