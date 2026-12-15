import { describe, expect, it } from 'vitest'
import type { LaneAddonConfiguration, LaneAddonDeclaration } from '../runtime/types'
import { installationIdsOf, trimmedInstallation } from './logs-installation'

describe('trimmedInstallation', () => {
  it('names one installation without the spaces around it', () => {
    expect(trimmedInstallation('  browser-ego ')).toBe('browser-ego')
  })

  it('asks for nothing when the box is blank', () => {
    expect(trimmedInstallation('')).toBeNull()
    expect(trimmedInstallation(' \t ')).toBeNull()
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
