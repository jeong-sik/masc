import { html } from '../../lib/html'
import type { WorkspaceViewProps } from '../types'
import { ModelsScreen } from './models-screen'

export function ModelsWorkspace({ onNavigate }: WorkspaceViewProps) {
  return html`<${ModelsScreen} onNavigate=${onNavigate} />`
}
