import { describe, expect, it } from 'vitest'
import { personConnectRows, refusalWords } from './person-connect'
import type { MultiAccountIntegration, PersonIntegrationCalls } from '../runtime/types'

function integration(
  overrides: { readonly integration_id?: string; readonly display_name?: string; readonly connect?: readonly string[] } = {},
  calls: PersonIntegrationCalls = { calls: 'allowed' },
): MultiAccountIntegration {
  return {
    integration_id: 'claude_code',
    display_name: 'Claude Code',
    connect: ['login'],
    models: [],
    ...overrides,
    ...calls,
  }
}

describe('personConnectRows', () => {
  it('keeps the server order and marks the providers the person already connected', () => {
    const rows = personConnectRows(
      [integration(), integration({ integration_id: 'ollama_cloud', display_name: 'Ollama Cloud', connect: ['key'] })],
      new Set(['ollama_cloud']),
    )
    expect(rows.map((row) => [row.integrationId, row.ways, row.connected])).toEqual([
      ['claude_code', ['login'], false],
      ['ollama_cloud', ['key'], true],
    ])
  })

  it('shows a way it does not know without offering a button for it', () => {
    const [row] = personConnectRows([integration({ connect: ['login', 'device_code', 'login'] })], new Set())
    expect(row?.ways).toEqual(['login'])
    expect(row?.unknownWays).toEqual(['device_code'])
  })

  it('keeps why the server refuses a service', () => {
    const rows = personConnectRows(
      [integration({}, { calls: 'refused', refusal: 'person_homes_unread' }), integration()],
      new Set(),
    )
    expect(rows.map((row) => row.refusal)).toEqual(['person_homes_unread', null])
  })
})

describe('refusalWords', () => {
  it.each([
    ['native_unpublished', '아직 준비되지 않았습니다'],
    ['native_tools_reach_other_homes', '다른 사람의 계정 파일을 읽을 수 있어'],
    ['native_tools_reach_person_homes', '다른 사람의 계정 파일을 읽을 수 있어'],
    ['person_homes_unread', '계정 폴더를 읽지 못해'],
  ] as const)('says %s in words', (why, words) => {
    expect(refusalWords(why)).toContain(words)
  })
})
