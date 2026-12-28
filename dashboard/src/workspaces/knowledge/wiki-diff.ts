import { diffArrays, lineDiff } from 'diff'
import type { DraftHunk } from '../../api/artifact-drafts'

export interface LineDiffChunk {
  readonly kind: 'equal' | 'added' | 'removed'
  readonly text: string
}

function nextShared(lines: readonly string[], start: number, other: ReadonlySet<string>): number {
  let index = start
  let line = lines[index]
  while (line !== undefined && !other.has(line)) {
    index++
    line = lines[index]
  }
  return index
}

// When the shared lines occur in the same order on both sides, matching
// every occurrence is optimal. Only a reordering or different repetition
// count requires a search for which occurrences to keep.
function orderedChanges(server: readonly string[], draft: readonly string[]): readonly LineDiffChunk[] | null {
  const savedLines = new Set(server)
  const draftLines = new Set(draft)
  const chunks: LineDiffChunk[] = []
  let saved = 0
  let edited = 0
  while (saved < server.length || edited < draft.length) {
    const left = nextShared(server, saved, draftLines)
    const right = nextShared(draft, edited, savedLines)
    if (server[left] !== draft[right]) return null
    if (left > saved) chunks.push({ kind: 'removed', text: server.slice(saved, left).join('') })
    if (right > edited) chunks.push({ kind: 'added', text: draft.slice(edited, right).join('') })
    if (left === server.length) break
    saved = left
    edited = right
    while (saved < server.length && server[saved] === draft[edited]) {
      saved++
      edited++
    }
    chunks.push({ kind: 'equal', text: server.slice(left, saved).join('') })
  }
  return chunks
}

export function computeMarkdownLineDiff(serverText: string, localText: string): readonly LineDiffChunk[] {
  const server = lineDiff.tokenize(serverText, {})
  const draft = lineDiff.tokenize(localText, {})
  const ordered = orderedChanges(server, draft)
  if (ordered !== null) return ordered
  return diffArrays(server, draft).map((part) => ({
    kind: part.added ? 'added' : part.removed ? 'removed' : 'equal',
    text: part.value.join(''),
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
