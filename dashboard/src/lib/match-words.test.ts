import { describe, expect, it } from 'vitest'
import { matchesEveryWord, wordsFound, wordsOf } from './match-words'

describe('matching the words of a search', () => {
  const terms = ['u-member-2', 'GitHub:2042', null, undefined, '', '저장소를 찾는 간격']

  it('finds words that stand apart and in another order', () => {
    expect(matchesEveryWord('간격 저장소', terms)).toBe(true)
    expect(matchesEveryWord('  github   MEMBER ', terms)).toBe(true)
    expect(matchesEveryWord('간격, 저장소', terms)).toBe(true)
  })

  it('needs every word, and none for an empty search', () => {
    expect(matchesEveryWord('저장소 삭제', terms)).toBe(false)
    expect(matchesEveryWord('   ', terms)).toBe(true)
  })

  it('counts the words that are there', () => {
    expect(wordsFound(wordsOf('저장소 삭제 간격'), terms)).toBe(2)
    expect(wordsFound(wordsOf(''), terms)).toBe(0)
  })
})
