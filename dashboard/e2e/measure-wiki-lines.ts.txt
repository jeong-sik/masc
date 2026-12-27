import { diffLines } from 'diff'
import type { DraftHunk } from '../../api/artifact-drafts'
import type { LineDiffChunk } from './types'

/**
 * Computes line-by-line diff between server's latest Wiki markdown and operator's
 * local draft for explicit `409 conflict_cas` reload-and-diff recovery.
 */
export function computeMarkdownLineDiff(serverText: string, localText: string): readonly LineDiffChunk[] {
  return diffLines(serverText, localText).map((part) => ({
    kind: part.added ? 'added' : part.removed ? 'removed' : 'equal',
    text: part.value,
  }))
}

export type HunkChoice = 'ours' | 'theirs' | 'both' | 'base'

/**
 * Resolves a server-provided 3-way diff hunk list (`Draft_block_diff3.hunk`)
 * into a single merged text string using the operator's per-hunk selections.
 */
export function resolveDiff3Hunks(
  hunks: readonly DraftHunk[],
  choices: Readonly<Record<number, HunkChoice>>,
): string {
  const out: string[] = []
  for (let i = 0; i < hunks.length; i += 1) {
    const h = hunks[i]!
    if (h.kind === 'same') {
      out.push(...h.lines)
    } else {
      const choice = choices[i] ?? 'ours'
      switch (choice) {
        case 'ours':
          out.push(...h.ours)
          break
        case 'theirs':
          out.push(...h.theirs)
          break
        case 'both':
          out.push(...h.ours, ...h.theirs)
          break
        case 'base':
          out.push(...h.base)
          break
      }
    }
  }
  return out.join('\n')
}
