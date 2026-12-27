import { diffLines } from 'diff'
import { describe, expect, it } from 'vitest'
import { computeMarkdownLineDiff } from './wiki-diff'

describe('Wiki conflict comparison', () => {
  it.each([
    ['replace every line', '첫 글\n둘째\n', '한 줄\n다음\n끝'],
    ['keep repeated headings', '# 일지\n월\n\n# 일지\n화', '# 일지\n수\n\n# 일지\n목'],
    ['move paragraphs', 'a\nb\nc\n', 'c\na\nb\n'],
    ['repeat a line', 'a\nb\na\n', 'a\na\nb\na\n'],
    ['keep spaces and line endings', '\r\n a\r\n문단\n', '\n a\n문단'],
    ['remove the last line', '기록\n', ''],
    ['add the first line', '', '기록'],
    ['no changes', '', ''],
  ])('can recover both versions after %s', (_case, server, draft) => {
    const changes = computeMarkdownLineDiff(server, draft)
    expect(changes.filter(c => c.kind !== 'added').map(c => c.text).join('')).toBe(server)
    expect(changes.filter(c => c.kind !== 'removed').map(c => c.text).join('')).toBe(draft)
    expect(changes).toEqual(diffLines(server, draft).map(part => ({
      kind: part.added ? 'added' : part.removed ? 'removed' : 'equal', text: part.value,
    })))
  })
})
