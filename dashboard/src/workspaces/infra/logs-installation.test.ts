import { describe, expect, it } from 'vitest'
import { installationLogsPath } from './logs-installation'

describe('installationLogsPath', () => {
  it('names one installation, trimmed, in the logs query', () => {
    expect(installationLogsPath('  browser-ego ')).toBe('/api/v1/dashboard/logs?limit=200&installation=browser-ego')
  })

  it('encodes characters that would end the query value', () => {
    expect(installationLogsPath('a b&c=d')).toBe('/api/v1/dashboard/logs?limit=200&installation=a%20b%26c%3Dd')
  })
})
