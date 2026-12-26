/**
 * Lets the Keepers workspace draw the parts of the Models screen: who answers a Keeper and why, a change that is on its
 * way, the way back. It reads the settings and follows them for as long as it stands.
 */

import { useEffect, type ReactNode } from 'react'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { useStoreRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { readInstantMs } from '../../lib/format-time'
import { html } from '../../lib/html'
import { navigate } from '../../routes/router'
import type { ModelSettings } from '../models/model-types'
import { followModelSettings, isReadBehind, modelsRead } from '../models/models-read'
import { ModelsContext, useModelsView } from '../models/models-view'
import { useReturns } from '../models/use-returns'
import { say } from '../models/words'
import { modelSettings } from '../runtime/model-names'
import '../models/models.css'
import '../models/models-edit.css'
import './model-parts.css'

/** What stands there without settings: while they are read, or with the reason they could not be. */
type WithoutSettings = (trouble: string | null) => ReactNode

function readAtOf({ generatedAt }: ModelSettings): number {
  const readAtMs = readInstantMs(generatedAt)
  if (readAtMs === null) throw new Error(`modelSettings.generatedAt: ${generatedAt}`)
  return readAtMs / 1000
}

function Returns({ stored }: { readonly stored: ModelSettings }) {
  useReturns(stored, readAtOf(stored))
  return null
}

/** Keeps the settings as they are now for what only names a Keeper's next call. It draws nothing. */
export function ModelsFollower() {
  const stored = modelSettings.value
  useEffect(followModelSettings, [])
  return stored && html`<${Returns} stored=${stored} />`
}

function Settings({ stored, isBehind, children }: {
  readonly stored: ModelSettings
  readonly isBehind: boolean
  readonly children?: ReactNode
}) {
  const now = readAtOf(stored)
  useReturns(stored, now)
  const view = useModelsView({ stored, now, mayChange: canManageWorkspaceContent(authSession.value), isBehind, onNavigate: navigate })
  return html`<${ModelsContext.Provider} value=${view}>${children}<//>`
}

export function ModelParts({ without = () => null, children }: { readonly without?: WithoutSettings; readonly children?: ReactNode }) {
  const opening = useStoreRead(modelsRead)
  const stored = modelSettings.value
  useEffect(followModelSettings, [])
  switch (opening.kind) {
    case 'reading':
      return without(null)
    case 'not_permitted':
      return without(say('관리자만 볼 수 있습니다.', 'Only an administrator can see them.'))
    case 'unreadable':
      return without(opening.read.kind === 'failed' ? opening.read.error.message : '')
    case 'readable':
      return stored === null ? without(null) : html`
        <${StoreReadBoundary} read=${modelsRead} unnamed=${say('알 수 없는 응답입니다. 페이지를 새로고침하세요.', 'Unknown response. Reload the page.')} fallback=${without}>
          <${Settings} stored=${stored} isBehind=${opening.refreshError !== null || isReadBehind()}>${children}<//>
        <//>
      `
  }
}
