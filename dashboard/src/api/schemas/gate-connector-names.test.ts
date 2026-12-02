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
  has_more: false,
  mappings: [
    { id: '2002', name: 'luna server' },
    { id: '3003', name: 'beta server' },
  ],
}

describe('parseGateConnectorNamesResponse', () => {
  it('reads the id and name of each mapping and whether the page ended the list', () => {
    const names = parseGateConnectorNamesResponse(page)
    expect(names.kind).toBe('server')
    expect(names.has_more).toBe(false)
    expect(names.mappings).toEqual(page.mappings)
  })

  it.each([
    ['a mapping without a name', { ...page, mappings: [{ id: '2002' }] }],
    ['a mapping with an empty id', { ...page, mappings: [{ id: '', name: 'luna server' }] }],
    ['an unknown kind', { ...page, kind: 'guild' }],
    ['a page that does not say whether it ended the list', { ...page, has_more: undefined }],
    ['mappings that are not a list', { ...page, mappings: {} }],
  ])('rejects %s', (_label, body) => {
    expect(() => parseGateConnectorNamesResponse(body)).toThrow(WireParseError)
  })
})
