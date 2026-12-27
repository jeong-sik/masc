import { describe, expect, it } from 'vitest'
import {
  RECORDED_SINCE_MS,
  UNUSED,
  wireCredentials,
  wirePat,
  wirePerson,
  wirePlayerCredential,
  wireServiceCredential,
  wireSession,
  wireSlackGuest,
  wireSlackGuestCount,
} from './credentials.test-fixture'
import { decodeSessionsList, decodeStandingCredentials } from './credentials-wire'
import { decodePatsList } from './wire'
import { formatUtcTime, lastUseWords } from './words'

const sessions = (...rows: readonly unknown[]) => ({ recorded_since_ms: RECORDED_SINCE_MS, sessions: rows })
const pats = (...rows: readonly unknown[]) => ({ recorded_since_ms: RECORDED_SINCE_MS, pats: rows })

describe('the lists of sessions, tokens and credentials', () => {
  it.each<[string, () => unknown]>([
    ['no list', () => decodeSessionsList({ recorded_since_ms: RECORDED_SINCE_MS })],
    ['no time since which uses are recorded', () => decodeSessionsList({ sessions: [] })],
    ['a session that does not say whether it is this browser', () => decodeSessionsList(sessions(wireSession('s-1', { current: undefined })))],
    ['a session without an end', () => decodeSessionsList(sessions(wireSession('s-1', { expires_at_ms: null })))],
    ['a last use that is no time', () => decodeSessionsList(sessions(wireSession('s-1', { last_used_at_ms: 'today' })))],
    ['a client that is no text', () => decodeSessionsList(sessions(wireSession('s-1', { client: 7 })))],
    ['one session twice', () => decodeSessionsList(sessions(wireSession('s-1'), wireSession('s-1')))],
    ['a token without a word on its name', () => decodePatsList(pats(wirePat('p-1', { name: undefined })))],
    ['a token with an empty name', () => decodePatsList(pats(wirePat('p-1', { name: '' })))],
    ['tokens without the time since which uses are recorded', () => decodePatsList({ pats: [] })],
    ['a session of nobody', () => decodeStandingCredentials(wireCredentials({ sessions: [wireSession('s-1')] }))],
    ['a token of nobody', () => decodeStandingCredentials(wireCredentials({ pats: [wirePat('p-1')] }))],
    ['a session of somebody it does not name', () => decodeStandingCredentials(wireCredentials({
      people: [wirePerson('u-a')],
      sessions: [wireSession('s-1', { user_id: 'u-b' })],
    }))],
    ['no list of Service credentials', () => decodeStandingCredentials(wireCredentials({ service_credentials: undefined }))],
    ['a player without a name', () =>
      decodeStandingCredentials(wireCredentials({ player_credentials: [wirePlayerCredential('c-1', { player_name: '' })] }))],
    ['no list of Slack guests', () => decodeStandingCredentials(wireCredentials({ slack_guests: undefined }))],
    ['a Slack guest of no Keeper', () =>
      decodeStandingCredentials(wireCredentials({ slack_guests: [wireSlackGuest('g-1', { keeper: undefined })] }))],
  ])('refuses %s', (_what, decode) => {
    expect(decode).toThrow()
  })

  it('reads a state of a newer server as one it does not know, not as an open one', () => {
    const states = ['open', 'revocation_pending', 'a state of a newer server']
    const everybodys = decodeStandingCredentials(wireCredentials({
      service_credentials: states.map((status, i) => wireServiceCredential(`c-${i}`, { status })),
      player_credentials: states.map((status, i) => wirePlayerCredential(`c-${i}`, { status })),
      slack_guests: states.map((status, i) => wireSlackGuest(`g-${i}`, { status })),
    }))
    for (const rows of [
      decodeSessionsList(sessions(...states.map((status, i) => wireSession(`s-${i}`, { status })))).sessions,
      decodePatsList(pats(...states.map((status, i) => wirePat(`p-${i}`, { status })))).pats,
      everybodys.services,
      everybodys.players,
      everybodys.slackGuests.flatMap((row) => (row.kind === 'guest' ? [row] : [])),
    ]) {
      expect(rows.map((row) => row.status)).toEqual(['open', 'revocation_pending', 'unrecognised'])
    }
  })

  // Whoever holds a stolen cookie writes the client. It must not be able to take the list away from its owner.
  it('keeps the list when a program calls itself nothing', () => {
    const list = decodeSessionsList(sessions(wireSession('s-1', { client: '' }), wireSession('s-2')))
    expect(list.sessions.map((session) => session.id)).toEqual(['s-1', 's-2'])
  })

  // Whoever makes a token picks its end. It must not be able to take everybody's list away from the Admin.
  it('keeps the list when a token ends later than any date', () => {
    const { people } = decodeStandingCredentials(wireCredentials({
      people: [wirePerson('u-a'), wirePerson('u-b')],
      pats: [
        wirePat('p-far', { user_id: 'u-a', expires_at_ms: Number.MAX_SAFE_INTEGER }),
        wirePat('p-other', { user_id: 'u-b' }),
      ],
    }))
    const [far, other] = people.flatMap((person) => person.pats)
    expect([far?.id, other?.id]).toEqual(['p-far', 'p-other'])
    expect(() => formatUtcTime(far!.expiresAtMs!)).not.toThrow()
  })

  // Whoever makes a Keeper picks its name. It must not be able to take everybody's list away from the Admin.
  it('keeps the list when a Keeper is called like the grant of another one', () => {
    const { slackGuests } = decodeStandingCredentials(wireCredentials({
      slack_guests: [wireSlackGuest('g-1'), wireSlackGuestCount('g-1', 'u-a', 2)],
    }))
    expect(slackGuests.map((row) => row.kind)).toEqual(['guest', 'count'])
  })

  it('puts every session and token under the person who has it, and leaves out who has none', () => {
    const { people, services, players } = decodeStandingCredentials(wireCredentials({
      people: ['u-a', 'u-b', 'u-c', 'u-without'].map((id) => wirePerson(id)),
      sessions: [wireSession('s-b', { user_id: 'u-b' }), wireSession('s-a', { user_id: 'u-a' })],
      pats: [wirePat('p-a', { user_id: 'u-a' }), wirePat('p-c', { user_id: 'u-c' })],
      service_credentials: [wireServiceCredential('c-service')],
      player_credentials: [wirePlayerCredential('c-player')],
    }))
    expect(people.map((person) => [person.userId, person.sessions.map((s) => s.id), person.pats.map((p) => p.id)])).toEqual([
      ['u-a', ['s-a'], ['p-a']],
      ['u-b', ['s-b'], []],
      ['u-c', [], ['p-c']],
    ])
    expect(services.map((service) => service.id)).toEqual(['c-service'])
    expect(players.map((player) => player.id)).toEqual(['c-player'])
  })
})

describe('a credential without a use', () => {
  it('says since when, and claims nothing when nobody records', () => {
    const [unused] = decodeSessionsList(sessions(wireSession('s-1', UNUSED))).sessions
    expect(unused?.lastUse).toBeNull()
    expect(lastUseWords(null, RECORDED_SINCE_MS)).toContain(formatUtcTime(RECORDED_SINCE_MS))
    expect(lastUseWords(null, null)).not.toContain('쓴 적 없음')
  })
})
