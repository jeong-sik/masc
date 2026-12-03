import { describe, expect, it } from 'vitest'
import { WireParseError } from '../../lib/wire-schema'
import { parseGateConnectorNamesResponse } from './gate-connector-names'

// What the route sends for `scope=server`: the page plus the fields around it
// that this schema does not read.
const page = {
  connector_id: 'discord',
  kind: 'server',
  mapping_scope: 'unscoped_historical',
  total: 2,
  after_id: null,
  next_after_id: '3003',
  has_more: false,
  mappings: [
    { id: '2002', name: 'luna server' },
    { id: '3003', name: 'beta server' },
  ],
}

describe('parseGateConnectorNamesResponse', () => {
  it('reads the mappings and the cursor information the route supplied', () => {
    const names = parseGateConnectorNamesResponse(page)
    expect(names.kind).toBe('server')
    expect(names.has_more).toBe(false)
    expect(names.after_id).toBeNull()
    expect(names.next_after_id).toBe('3003')
    expect(names.mappings).toEqual(page.mappings)
  })

  it.each([
    ['a mapping without a name', { ...page, mappings: [{ id: '2002' }] }],
    ['a mapping with an empty id', { ...page, mappings: [{ id: '', name: 'luna server' }] }],
    ['an unknown kind', { ...page, kind: 'guild' }],
    ['a page that does not say whether it ended the list', { ...page, has_more: undefined }],
    ['a page with a non-string cursor', { ...page, next_after_id: 3003 }],
    ['mappings that are not a list', { ...page, mappings: {} }],
  ])('rejects %s', (_label, body) => {
    expect(() => parseGateConnectorNamesResponse(body)).toThrow(WireParseError)
  })
})
