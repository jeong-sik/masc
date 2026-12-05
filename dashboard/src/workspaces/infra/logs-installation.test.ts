import { describe, expect, it } from 'vitest'
import type { LaneAddonConfiguration, LaneAddonDeclaration } from '../runtime/types'
import { installationIdsOf, installationLogsPath } from './logs-installation'

describe('installationLogsPath', () => {
  it('names one installation, trimmed, in the logs query', () => {
    expect(installationLogsPath('  browser-ego ')).toBe('/api/v1/dashboard/logs?limit=200&installation=browser-ego')
  })

  it('encodes characters that would end the query value', () => {
    expect(installationLogsPath('a b&c=d')).toBe('/api/v1/dashboard/logs?limit=200&installation=a%20b%26c%3Dd')
  })
})

describe('installationIdsOf', () => {
  const declaration = (id: string): LaneAddonDeclaration => ({
    id,
    source_path: `/lane-addons/${id}.toml`,
    enabled: true,
    instance_id: null,
    source_revision: null,
    desired_revision: null,
    application: { kind: 'inactive' },
    title: null,
    ui_category: null,
  })

  it('lists each declared installation once, sorted', () => {
    const configuration: LaneAddonConfiguration = {
      directory: '/lane-addons',
      complete: true,
      issues: [],
      declarations: [declaration('dos-machine'), declaration('browser-ego'), declaration('dos-machine')],
    }
    expect(installationIdsOf(configuration)).toEqual(['browser-ego', 'dos-machine'])
  })

  it('offers nothing before the declarations are read', () => {
    expect(installationIdsOf(null)).toEqual([])
  })
})
