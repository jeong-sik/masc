// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { parseToolBoundary } from './tool-boundary-badge'

describe('tool-boundary-badge', () => {
  it('rejects unknown and future added boundary values strictly', () => {
    expect(parseToolBoundary('INTERNAL_CORE')).toBe('INTERNAL_CORE')
    expect(parseToolBoundary('LANE_ADDON_EXPORT')).toBe('LANE_ADDON_EXPORT')
    expect(() => parseToolBoundary('%future added value')).toThrow()
    expect(() => parseToolBoundary('masc_custom')).toThrow()
    expect(() => parseToolBoundary('')).toThrow()
    expect(() => parseToolBoundary(['PUBLIC_MCP'])).toThrow()
  })
})
