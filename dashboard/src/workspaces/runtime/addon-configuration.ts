/**
 * Lanes → Add-ons: the Lane Add-on declaration folder as the last
 * configuration pass read it (`configuration` in `Query.laneAddons`).
 *
 * A file the pass refused before it became a declaration (a manifest the
 * server does not load, a package it does not carry, an unreadable file) is
 * only an issue. A declaration that loaded but did not attach carries its
 * reasons in `application`, and the same sentence can also be an issue. The
 * view carries every declaration with its state and every reason once, so the
 * rack can say why an installation is missing (#56653).
 */

import type {
  LaneAddonApplication,
  LaneAddonConfiguration,
} from './types'

export interface DeclarationLine {
  readonly id: string
  readonly sourcePath: string
  readonly enabled: boolean
  readonly state: LaneAddonApplication['kind']
  readonly reasons: readonly string[]
}

export interface RefusedFileLine {
  readonly sourcePath: string
  readonly id: string | null
  readonly reasons: readonly string[]
}

export interface ConfigurationView {
  readonly declarations: readonly DeclarationLine[]
  readonly refusedFiles: readonly RefusedFileLine[]
}

/** A source file may carry several distinct issues, including a duplicate declaration ID. */
export function configurationView(configuration: LaneAddonConfiguration): ConfigurationView {
  const issuesByPath = new Map<string, { id: string | null; reasons: Set<string> }>()
  for (const issue of configuration.issues) {
    const existing = issuesByPath.get(issue.source_path)
    if (existing === undefined) {
      issuesByPath.set(issue.source_path, { id: issue.id, reasons: new Set([issue.message]) })
    } else {
      existing.id ??= issue.id
      existing.reasons.add(issue.message)
    }
  }
  const declarations = configuration.declarations.map((declaration): DeclarationLine => {
    const application = declaration.application
    const applicationReasons =
      application.kind === 'failed' || application.kind === 'unknown' ? application.messages : []
    const issueReasons = issuesByPath.get(declaration.source_path)?.reasons ?? []
    issuesByPath.delete(declaration.source_path)
    return {
      id: declaration.id,
      sourcePath: declaration.source_path,
      enabled: declaration.enabled,
      state: application.kind,
      reasons: [...new Set([...applicationReasons, ...issueReasons])],
    }
  })
  const refusedFiles = Array.from(issuesByPath, ([sourcePath, issue]): RefusedFileLine => ({
    sourcePath,
    id: issue.id,
    reasons: [...issue.reasons],
  }))
  return { declarations, refusedFiles }
}

export const DECLARATION_STATE_LABEL: Readonly<Record<LaneAddonApplication['kind'], string>> = {
  applied: '붙음',
  starting: '시작 중',
  cleaning: '정리 중',
  inactive: '꺼짐',
  failed: '실패',
  unknown: '확인 안 됨',
}
