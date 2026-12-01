import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

function readCss(relPath: string): string {
  return readFileSync(resolve(process.cwd(), relPath), 'utf8')
}

describe('Extreme-payload layout containment & resize CSS invariants', () => {
  it('keeps chat tool-summary first-child pills shrinkable so long tool names never punch out of chat cards', () => {
    const chatCss = readCss('src/styles/chat.css')
    expect(chatCss).toMatch(/\.kp-block-summary\s*>\s*:first-child[\s\S]*?flex:\s*0\s+1\s+auto/)
    expect(chatCss).toMatch(/\.kp-block-summary\s*>\s*:first-child[\s\S]*?text-overflow:\s*ellipsis/)
    expect(chatCss).toMatch(/\.kp-block-summary\s*>\s*\.kp-pill:not\(:first-child\)/)
    expect(chatCss).not.toMatch(/\.kp-block-summary\s*>\s*\.kp-pill\s*,/)
  })

  it('bounds Keepers chat cards, enforces narrow-screen chat stage height floor, and styles companion SplitHandle', () => {
    const keepersCss = readCss('src/workspaces/keepers/keepers.css')
    expect(keepersCss).toMatch(/\.kp-msg\s*\{[\s\S]*?max-width:\s*min\(var\(--chat-measure,\s*78ch\),\s*100%\)/)
    expect(keepersCss).toMatch(/\.kp-block-card\s*\{[\s\S]*?max-width:\s*100%[\s\S]*?overflow-x:\s*hidden/)
    expect(keepersCss).toMatch(/\.kp-hierarchy-rail\s*\{[\s\S]*?max-width:\s*100%/)
    expect(keepersCss).toMatch(/\.kp-chat-stage\s*\{[\s\S]*?min-height:\s*clamp\(14rem,\s*38dvh,\s*22rem\)/)
    expect(keepersCss).toContain('--kp-companion-w')
  })

  it('wraps mobile L1 subtabs inside viewport width with zero horizontal bleed', () => {
    const shellCss = readCss('src/styles/shell.css')
    expect(shellCss).toMatch(/\.ap-mobile-subtabs\s*\{[\s\S]*?flex-wrap:\s*wrap[\s\S]*?overflow-x:\s*hidden/)
    expect(shellCss).toMatch(/\.ap-mobile-subtabs\s+\.ap-subtab\s*\{[^}]*min-height:\s*var\(--mobile-touch-target-min\)/)
    expect(shellCss).toMatch(/\.ap-mobile-subtabs\s+\.ap-subtab\s*\{[\s\S]*?max-width:\s*100%[\s\S]*?text-overflow:\s*ellipsis/)
  })

  it('provides resizable MasterDetail, Settings nav, mobile-collapsed Logs rows, and foldable Markdown code blocks', () => {
    const primitivesCss = readCss('src/styles/primitives.css')
    expect(primitivesCss).toContain('.md-split[data-resizable="true"]')
    expect(primitivesCss).toContain('--md-master-w')
    expect(primitivesCss).toContain('.rich-code-block[data-collapsed="true"]')
    expect(primitivesCss).toContain('minmax(min(200px, 100%), 1fr)')

    const surfacesCss = readCss('src/styles/surfaces.css')
    expect(surfacesCss).toContain('.set-shell[data-resizable="true"]')
    expect(surfacesCss).toContain('--set-nav-w')
    expect(surfacesCss).toMatch(/\.v2-logs-line\s*>\s*\*\s*\{[\s\S]*?overflow-wrap:\s*anywhere/)
    expect(surfacesCss).toMatch(/\.spv-tree[\s\S]*?overflow-wrap:\s*anywhere/)
  })

  it('guards multi-column auto-fill/auto-fit grids against narrow viewport overflow across workspaces', () => {
    expect(readCss('src/styles/user-prefs.css')).toContain('minmax(min(240px, 100%), 1fr)')
    expect(readCss('src/workspaces/infra/repos-lists.css')).toContain('minmax(min(340px, 100%), 1fr)')
    expect(readCss('src/workspaces/pulse/pulse.css')).toContain('minmax(min(190px, 100%), 1fr)')
    expect(readCss('src/workspaces/knowledge/knowledge.css')).toContain('minmax(min(240px, 100%), 1fr)')
    expect(readCss('src/workspaces/work/work.css')).toContain('max-width: min(360px, 100%)')
  })
})
