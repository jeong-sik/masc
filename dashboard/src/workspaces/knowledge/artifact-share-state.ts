import type { RelayPublishedArtifactDocument } from '../../api/published-artifacts'
import type { ArtifactReaderLink, ArtifactShareSnapshot, ArtifactShareState } from './types'

export function artifactReaderPath(id: string): string {
  return `/shared/artifacts/${encodeURIComponent(id)}`
}

function readerLink(id: string, address: string | null | undefined): ArtifactReaderLink {
  if (address == null) return 'workspace'
  let parsed: URL
  try {
    parsed = new URL(address)
  } catch {
    return 'invalid'
  }
  // The server's public base is an HTTP origin. A link to the dashboard,
  // credentials, query parameters or another document cannot be copied.
  if ((parsed.protocol !== 'https:' && parsed.protocol !== 'http:')
    || parsed.href !== parsed.origin + artifactReaderPath(id)) return 'invalid'
  return { href: parsed.href }
}

export function shareSnapshot(
  id: string, shared: boolean, version: number, address: string | null | undefined,
): ArtifactShareSnapshot {
  return shared ? { shared, version, reader: readerLink(id, address) } : { shared, version }
}

export function documentShare(id: string, doc: RelayPublishedArtifactDocument): ArtifactShareState {
  if (typeof doc.shared !== 'boolean' || !Number.isSafeInteger(doc.shareVersion) || doc.shareVersion < 0) {
    return 'unknown'
  }
  return shareSnapshot(id, doc.shared, doc.shareVersion, doc.shareUrl)
}

/** List refreshes, changes and manual rechecks can finish in any order. */
export function latestShare(previous: ArtifactShareState, next: ArtifactShareState): ArtifactShareState {
  if (previous === 'unknown' || next === 'unknown') return next
  if (previous.version === next.version && previous.shared !== next.shared) return 'unknown'
  return previous.version > next.version ? previous : next
}
