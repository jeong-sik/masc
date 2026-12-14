import { describe, expect, it } from 'vitest'
import { decodeProviderApps } from '../../lib/oauth-provider-apps'
import { appNoteFor } from './keeper-identity-accounts'

describe('appNoteFor', () => {
  const app = (account: string, state: 'on_file' | 'none' | 'problem' | 'unknown') => ({ account, state })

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

  it('does not take an account missing from a list that could not be read whole for one without an app', () => {
    const apps = [app('default', 'on_file')]
    expect(appNoteFor(apps, 'work', 'Permission denied')).toBe('앱 확인 필요')
    expect(appNoteFor(apps, 'default', 'Permission denied')).toBeNull()
  })

  it('does not read an app state it does not know as no app', () => {
    expect(appNoteFor([app('default', 'on_file'), app('work', 'unknown')], 'work')).toBe('앱 확인 필요')
    expect(appNoteFor([app('default', 'unknown')], 'home')).toBe('default 앱 확인 필요')
  })

  it('says nothing when no app is on file, where the login registers its own client', () => {
    expect(appNoteFor([app('default', 'none')], 'work')).toBeNull()
    expect(appNoteFor([], 'work')).toBeNull()
  })
})

describe('decodeProviderApps', () => {
  it('keeps every named entry, a state it does not know as unknown, and leaves out the rest', () => {
    expect(decodeProviderApps([
      { account: 'default', app_state: { kind: 'on_file' } },
      { account: 'work', app_state: { kind: 'problem', problem: 'bad json' } },
      { account: 'odd', app_state: { kind: 'later' } },
      { app_state: { kind: 'none' } },
      'default',
    ])).toEqual([
      { account: 'default', state: 'on_file' },
      { account: 'work', state: 'problem' },
      { account: 'odd', state: 'unknown' },
    ])
    expect(decodeProviderApps(undefined)).toEqual([])
  })
})
