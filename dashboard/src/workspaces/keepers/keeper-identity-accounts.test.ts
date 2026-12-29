import { describe, expect, it } from 'vitest'
import { appSetupNeeded, decodeProviderApps } from '../../lib/oauth-provider-apps'
import { appNoteFor } from './keeper-identity-accounts'

describe('appNoteFor', () => {
  const app = (account: string, state: 'on_file' | 'none' | 'problem' | 'unknown') => ({ account, state })

  it('names an account its own app, and the default app when it has none', () => {
    const apps = [app('default', 'on_file'), app('work', 'on_file')]
    expect(appNoteFor(apps, 'work')).toBe('own')
    expect(appNoteFor(apps, 'home')).toBe('default')
    expect(appNoteFor(apps, 'default')).toBeNull()
  })

  it('says an app that does not read, the default one included, since the login stops there', () => {
    expect(appNoteFor([app('default', 'on_file'), app('work', 'problem')], 'work')).toBe('check')
    expect(appNoteFor([app('default', 'problem')], 'default')).toBe('check')
    expect(appNoteFor([app('default', 'problem')], 'home')).toBe('default_check')
  })

  it('does not take an account missing from a list that could not be read whole for one without an app', () => {
    const apps = [app('default', 'on_file')]
    expect(appNoteFor(apps, 'work', 'Permission denied')).toBe('check')
    expect(appNoteFor(apps, 'default', 'Permission denied')).toBeNull()
  })

  it('does not read an app state it does not know as no app', () => {
    expect(appNoteFor([app('default', 'on_file'), app('work', 'unknown')], 'work')).toBe('check')
    expect(appNoteFor([app('default', 'unknown')], 'home')).toBe('default_check')
  })

  it('says nothing when no app is on file, where the login registers its own client', () => {
    expect(appNoteFor([app('default', 'none')], 'work')).toBeNull()
    expect(appNoteFor([], 'work')).toBeNull()
  })
})

describe('appSetupNeeded', () => {
  it('distinguishes a missing named registration from an incomplete listing and optional app setup', () => {
    const apps = decodeProviderApps([{ account: 'default', app_state: { kind: 'none' } }])
    expect(appSetupNeeded({ apps }, 'work')).toBeUndefined()
    expect(appSetupNeeded({ apps, app_requirement: 'client_id' }, 'work')).toEqual({ account: 'work', state: 'none' })
    expect(appSetupNeeded({ apps, app_requirement: 'client_id', apps_problem: 'unreadable' }, 'work')).toBeUndefined()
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
