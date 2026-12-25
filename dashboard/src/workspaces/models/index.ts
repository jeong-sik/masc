import { html } from '../../lib/html'
import type { WorkspaceViewProps } from '../types'
import { ModelsScreen } from './models-screen'

export function ModelsWorkspace({ route, onNavigate }: WorkspaceViewProps) {
  return html`<${ModelsScreen} linkedJob=${route.query.job} linkedAccount=${route.query.account} onNavigate=${onNavigate} />`
}
