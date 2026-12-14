import { describe, expect, it } from 'vitest'
import { observedValue, type Observed } from '../../core/resource-cache'
import type { IdentityConnection, KeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import { memberQualification, qualificationNote, qualificationRank } from './patchbay-group-qualification'

function read(byKeeper: Record<string, readonly IdentityConnection[]>): Observed<KeeperIdentityConnections> {
  return observedValue({ byKeeper: new Map(Object.entries(byKeeper)) })
}

function on(providerId: string): IdentityConnection {
  return { providerId, providerLabel: providerId, state: { kind: 'on' } }
}

function off(providerId: string): IdentityConnection {
  return { providerId, providerLabel: providerId, state: { kind: 'off' } }
}

function unreadable(providerId: string): IdentityConnection {
  return { providerId, providerLabel: providerId, state: { kind: 'unreadable', detail: 'catalog: bad json' } }
}

const REQUIRED = ['cloudflare', 'github'] as const

describe('memberQualification', () => {
  it('says nothing when the group asks for nothing', () => {
    expect(memberQualification([], read({ alpha: [] }), 'alpha')).toEqual({ kind: 'silent' })
  })

  it('says nothing while the first read is out', () => {
    expect(memberQualification(REQUIRED, { kind: 'loading' }, 'alpha')).toEqual({ kind: 'silent' })
  })

  it('counts a Keeper with every service on as qualified', () => {
    expect(memberQualification(REQUIRED, read({ alpha: [on('github'), on('cloudflare'), on('slack')] }), 'alpha'))
      .toEqual({ kind: 'qualified' })
  })

  it('names the services a Keeper lacks or has switched off, in the group order', () => {
    expect(memberQualification(REQUIRED, read({ alpha: [off('github')] }), 'alpha')).toEqual({
      kind: 'short',
      missing: [
        { providerId: 'cloudflare', switchedOff: false },
        { providerId: 'github', switchedOff: true },
      ],
    })
  })

  it('does not count what it cannot read as missing', () => {
    expect(memberQualification(REQUIRED, read({ alpha: [on('cloudflare'), unreadable('github')] }), 'alpha'))
      .toEqual({ kind: 'unread' })
    expect(memberQualification(REQUIRED, read({ beta: [] }), 'alpha')).toEqual({ kind: 'unread' })
    const failed: Observed<KeeperIdentityConnections> = {
      kind: 'failed',
      retryable: true,
      error: { kind: 'server', status: 503, code: 'unavailable', message: 'down', retryable: true },
    }
    expect(memberQualification(REQUIRED, failed, 'alpha')).toEqual({ kind: 'unread' })
  })

  it('still names a missing service when another one does not read', () => {
    expect(memberQualification(REQUIRED, read({ alpha: [unreadable('github')] }), 'alpha')).toEqual({
      kind: 'short',
      missing: [{ providerId: 'cloudflare', switchedOff: false }],
    })
  })
})

describe('qualificationNote and qualificationRank', () => {
  it('writes the shortfall and orders qualified Keepers first', () => {
    const short = memberQualification(REQUIRED, read({ alpha: [off('github')] }), 'alpha')
    expect(qualificationNote(short)).toBe('자격 모자람 · cloudflare, github(꺼짐)')
    expect(qualificationNote({ kind: 'unread' })).toBe('자격 읽지 못함')
    expect(qualificationNote({ kind: 'qualified' })).toBeNull()
    const ranks = [short, { kind: 'unread' } as const, { kind: 'qualified' } as const].map(qualificationRank)
    expect(ranks).toEqual([2, 1, 0])
  })
})
