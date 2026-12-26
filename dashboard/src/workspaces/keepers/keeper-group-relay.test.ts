import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { buildSchema, graphql } from 'graphql'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { isRecord } from '../../lib/type-guards'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { moveKeeperToGroup } from './keeper-group-moves'

// Execute the documents sent by the production roster against the server schema.
// Only the two resolver bodies are fixtures. No editor, patch or workspace is loaded.
const schema = buildSchema(readFileSync(resolve('../schema.graphql'), 'utf8'))

type Resolver = (input: Record<string, unknown>) => unknown

function serve(setKeeperGroup: Resolver, saveKeeperGroup: Resolver) {
  const assign = vi.fn(setKeeperGroup)
  const create = vi.fn(saveKeeperGroup)
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = parseGraphqlRequest(input, init)
    if (init?.method !== 'POST' || typeof init.body !== 'string' || !request) throw new Error('Unexpected request')
    const body: unknown = JSON.parse(init.body)
    if (!isRecord(body) || typeof body.query !== 'string') throw new Error('Expected the Relay document')
    const result = await graphql({
      schema, source: body.query, variableValues: request.vars, operationName: request.op,
      rootValue: { setKeeperGroup: assign, saveKeeperGroup: create },
    })
    return Response.json(result)
  })
  return { assign, create }
}

const missing = { __typename: 'KeeperGroupNotFound', id: 'ops' }
const saved = { __typename: 'SaveKeeperGroupSuccess', group: { id: 'ops' } }
const moved = { __typename: 'SetKeeperGroupSuccess', keeperName: 'ada', groupId: 'ops' }
const newGroup = { kind: 'findOrCreate', group: 'ops' } as const

describe('Keeper roster group writes through Relay', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('can only create a missing group and then retry the assignment to that group', async () => {
    let exists = false
    const { assign, create } = serve(() => exists ? moved : missing, () => {
      exists = true
      return saved
    })
    await expect(moveKeeperToGroup('ada', newGroup)).resolves.toEqual({
      ok: true, saved: { kind: 'updated', keeperName: 'ada', groupId: 'ops' },
    })
    expect(assign).toHaveBeenCalledTimes(2)
    expect(create).toHaveBeenCalledTimes(1)
    expect(create.mock.calls[0]?.[0]).toEqual({
      id: 'ops', name: 'ops', createOnly: true, description: '', instructions: '', goals: [],
    })
  })

  it.each([
    { __typename: 'KeeperProfileNotFound', keeperName: 'ada' },
    { __typename: 'KeeperGroupValidationFailure', reason: 'operation refused' },
    { ...moved, groupId: 'a-different-group' },
    missing,
  ])('retains the confirmed creation without claiming membership after %j', async refusal => {
    let exists = false
    const { assign, create } = serve(() => exists ? refusal : missing, () => {
      exists = true
      return saved
    })
    await expect(moveKeeperToGroup('ada', newGroup)).resolves.toEqual({
      ok: false, reason: expect.any(String), created: { kind: 'created', groupId: 'ops' },
    })
    expect(assign).toHaveBeenCalledTimes(2)
    expect(create).toHaveBeenCalledTimes(1)
  })

  it('retains the creation when the next write has no usable response', async () => {
    let exists = false
    const { assign, create } = serve(() => {
      if (exists) throw new Error('could not read the acknowledgement')
      return missing
    }, () => {
      exists = true
      return saved
    })
    await expect(moveKeeperToGroup('ada', newGroup)).resolves.toMatchObject({
      ok: false, created: { kind: 'created', groupId: 'ops' },
    })
    expect(assign).toHaveBeenCalledTimes(2)
    expect(create).toHaveBeenCalledTimes(1)
  })

  it('unassigns with an explicit null and accepts a matching acknowledgement', async () => {
    const { assign, create } = serve(() => ({ ...moved, groupId: null }), () => saved)
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: null })).resolves.toEqual({
      ok: true, saved: { kind: 'updated', keeperName: 'ada', groupId: null },
    })
    expect(assign.mock.calls[0]?.[0]).toEqual({ keeperName: 'ada', groupId: null })
    expect(create).not.toHaveBeenCalled()
  })

  it('does not recreate a group that disappeared while dragging', async () => {
    const { assign, create } = serve(() => missing, () => saved)
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: 'ops' })).resolves.toMatchObject({ ok: false })
    expect(assign).toHaveBeenCalledTimes(1)
    expect(create).not.toHaveBeenCalled()
  })

  it.each([
    { ...missing, id: 'other' },
    { ...moved, keeperName: 'someone-else' },
    { ...moved, groupId: null },
    { __typename: 'KeeperProfileNotFound', keeperName: 'ada' },
    { __typename: 'KeeperGroupValidationFailure', reason: '그룹을 찾을 수 없습니다: ops' },
  ])('never treats a different assignment or a refusal as permission to create (%j)', async result => {
    const { assign, create } = serve(() => result, () => saved)
    await expect(moveKeeperToGroup('ada', newGroup)).resolves.toMatchObject({ ok: false })
    expect(assign).toHaveBeenCalledTimes(1)
    expect(create).not.toHaveBeenCalled()
  })

  it.each([
    { ...saved, group: { id: 'other' } },
    { __typename: 'KeeperGroupValidationFailure', reason: 'already created' },
  ])('stops before reassignment on a creation conflict or a different confirmation (%j)', async result => {
    const { assign, create } = serve(() => missing, () => result)
    await expect(moveKeeperToGroup('ada', newGroup)).resolves.toEqual({ ok: false, reason: expect.any(String) })
    expect(assign).toHaveBeenCalledTimes(1)
    expect(create).toHaveBeenCalledTimes(1)
  })
})
