// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { render } from '@testing-library/react'
import { h } from '../../lib/html'
import {
  ToolBoundaryBadge,
  parseToolBoundary,
} from './tool-boundary-badge'

describe('tool-boundary-badge', () => {
  it('rejects unknown and future added boundary values strictly', () => {
    expect(parseToolBoundary('INTERNAL_CORE')).toBe('INTERNAL_CORE')
    expect(parseToolBoundary('LANE_ADDON_EXPORT')).toBe('LANE_ADDON_EXPORT')
    expect(() => parseToolBoundary('%future added value')).toThrow('알 수 없는 도구 경계 값')
    expect(() => parseToolBoundary('masc_custom')).toThrow('알 수 없는 도구 경계 값')
    expect(() => parseToolBoundary('')).toThrow('알 수 없는 도구 경계 값')
    expect(() => parseToolBoundary(['PUBLIC_MCP'])).toThrow()
  })

  it('renders the badge with semantic data-boundary attribute', () => {
    const view = render(h(ToolBoundaryBadge, { boundary: 'SPAWNED_AGENT_MCP' }))
    const el = view.getByTestId('tool-boundary-SPAWNED_AGENT_MCP')
    expect(el.getAttribute('data-boundary')).toBe('SPAWNED_AGENT_MCP')
    expect(el.textContent?.trim()).toBe('파생 에이전트 MCP')
  })
})
