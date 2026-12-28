/**
 * Settings: the setups saved under a name (presets)
 *
 * - A preset holds the order of models each Keeper calls, the settings of the internal jobs, the Keepers' own
 *   instructions and the shared prompts someone changed. It is more than prompts, so it has a page of its own.
 * - It is compared with the shared prompts in force, so this page reads those too (`usePromptCatalog`).
 * - What a save, a restore or a delete left is shown here (`preset-writes.ts`), also when the page was closed before
 *   the answer came. A toast tells it on any screen.
 */

import type { ReactNode } from 'react'
import { authSession, canAccessAdmin, canAccessMemberWorkspace } from '../../core'
import { html } from '../../lib/html'
import { PresetsPanel } from './presets-panel'
import { PresetFeedback } from './preset-writes'
import { usePromptCatalog } from './prompts-tab'

/** `title` is the heading of the settings page. */
export function PresetsTab({ title }: { readonly title: ReactNode }) {
  const session = authSession.value
  const canEdit = canAccessAdmin(session)
  const { catalog } = usePromptCatalog()

  if (!canAccessMemberWorkspace(session)) {
    return html`
      <div className="ap-tab-body" data-testid="settings-presets">
        <header className="set-page-head">${title}</header>
        <div className="wka-card" role="status" data-testid="presets-mode-notice" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          작업 공간 구성원(Admin/Worker)만 프리셋을 조회할 수 있습니다.
        </div>
      </div>
    `
  }

  return html`
    <div className="set-panel-fill" data-testid="settings-presets">
      <header className="set-page-head">${title}</header>
      ${!canEdit && html`
        <div className="wka-card" role="status" data-testid="presets-admin-locked" style=${{ flexShrink: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          읽을 수만 있습니다. 저장하고 되돌리는 것은 관리자가 합니다.
        </div>
      `}
      <${PresetFeedback} />
      <div style=${{ flex: '1 1 0%', minHeight: 0 }}>
        <${PresetsPanel} canEdit=${canEdit} catalog=${catalog} />
      </div>
    </div>
  `
}
