import type { ConfigReloadScope as ReloadScope } from '../../api/config-schema'
import { RELOAD_SCOPE_COPY, resolveCopy, type UiLang } from '../../lib/copy'

export function reloadScopeNotice(
  scope: ReloadScope,
  lang?: UiLang,
): { label: string; detail: string; tone: 'ok' | 'info' | 'warn' } {
  const entry = RELOAD_SCOPE_COPY[scope]
  return {
    label: resolveCopy(entry.label, lang),
    detail: resolveCopy(entry.detail, lang),
    tone: entry.tone,
  }
}
