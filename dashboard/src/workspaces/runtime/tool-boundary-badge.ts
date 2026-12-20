/**
 * Authoritative Tool Boundary labels and badge derived from GraphQL
 * `DashboardToolBoundary` (never inferred from tool name prefixes).
 */

import { html } from '../../lib/html'

export const TOOL_BOUNDARIES = [
  'INTERNAL_CORE',
  'PUBLIC_MCP',
  'SPAWNED_AGENT_MCP',
  'LANE_ADDON_EXPORT',
] as const

export type ToolBoundary = (typeof TOOL_BOUNDARIES)[number]

export function parseToolBoundary(raw: string): ToolBoundary {
  switch (raw) {
    case 'INTERNAL_CORE':
    case 'PUBLIC_MCP':
    case 'SPAWNED_AGENT_MCP':
    case 'LANE_ADDON_EXPORT':
      return raw
    default:
      throw new Error(`알 수 없는 도구 경계 값: ${raw}`)
  }
}

export function toolBoundaryLabel(boundary: ToolBoundary): string {
  switch (boundary) {
    case 'INTERNAL_CORE':
      return '내부 코어'
    case 'PUBLIC_MCP':
      return '외부·공용 MCP'
    case 'SPAWNED_AGENT_MCP':
      return '파생 에이전트 MCP'
    case 'LANE_ADDON_EXPORT':
      return '애드온 모듈'
  }
}

function boundaryColors(boundary: ToolBoundary): { fg: string; bg: string; border: string } {
  switch (boundary) {
    case 'INTERNAL_CORE':
      return { fg: 'var(--fg-2)', bg: 'var(--bg-2)', border: 'var(--line-2)' }
    case 'PUBLIC_MCP':
      return { fg: 'var(--info-fg)', bg: 'var(--info-soft)', border: 'var(--info-border, var(--line-2))' }
    case 'SPAWNED_AGENT_MCP':
      return { fg: 'var(--warn-fg)', bg: 'var(--warn-soft)', border: 'var(--warn-border, var(--line-2))' }
    case 'LANE_ADDON_EXPORT':
      return { fg: 'var(--ok-fg)', bg: 'var(--ok-soft)', border: 'var(--ok-border, var(--line-2))' }
  }
}

export function ToolBoundaryBadge({ boundary }: { boundary: ToolBoundary }) {
  const colors = boundaryColors(boundary)
  return html`
    <span
      data-testid=${`tool-boundary-${boundary}`}
      data-boundary=${boundary}
      style=${{
        display: 'inline-block',
        padding: '1px var(--sp-2)',
        borderRadius: 'var(--radius-sm)',
        fontSize: 'var(--fs-11)',
        fontWeight: 500,
        lineHeight: 1.4,
        whiteSpace: 'nowrap',
        color: colors.fg,
        background: colors.bg,
        border: `1px solid ${colors.border}`,
      }}
    >
      ${toolBoundaryLabel(boundary)}
    </span>
  `
}
