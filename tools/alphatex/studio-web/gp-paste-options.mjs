import { gpTree, children, one, integer } from './gp-tree.mjs'

export const maxCopies = 99
export const pasteParts = {
  section: '구간 이름과 기호', text: '연주 지시', lyrics: '박에 적은 가사', timers: '시간 표시',
  chords: '코드 도표', diagrams: '음계도', harmony: 'Studio 코드와 음계',
  performance: '음표별 발음 길이·시작·세기',
  track: '트랙별 악기·페달·음량·좌우 변화', master: '곡 전체 빠르기와 변화',
}
const beatTags = { text: 'FreeText', lyrics: 'Lyrics', timers: 'Timer', chords: 'Chord' }

// An ordinary paste and a later special paste may use the same clipboard.
// Only change a private copy of its GPIF tables, never the captured source.
export function pasteCopies(clip, { times = 1, exclude = [] }, limit) {
  integer(times, 1, maxCopies, '마디를 붙이는 횟수')
  if (!Array.isArray(exclude) || exclude.some(key => typeof key !== 'string' || !Object.hasOwn(pasteParts, key)))
    throw new Error('붙여넣을 내용을 다시 선택하세요.')
  if (times > 1) {
    const source = new XMLSerializer().serializeToString(clip.tree.root)
    if (new TextEncoder().encode(source).length * times > limit)
      throw new Error('악보를 다시 읽을 수 있는 크기를 넘습니다. 붙이는 횟수를 줄이세요.')
  }
  if (!exclude.length) return Array(times).fill(clip)
  const omit = new Set(exclude)
  const tree = gpTree(clip.tree.doc.cloneNode(true))
  if (!omit.has('diagrams')) for (const [id, diagram] of clip.tree.diagrams) tree.diagrams.set(id, diagram)
  if (!omit.has('performance')) for (const [id, sound] of clip.tree.noteSound) tree.noteSound.set(id, sound)
  for (const [i, master] of tree.masters.entries()) {
    if (omit.has('section')) one(master, 'Section')?.remove()
    const harmony = clip.tree.harmony.get(clip.tree.masters[i])
    if (harmony && !omit.has('harmony')) tree.harmony.set(master, harmony)
  }
  const tags = Object.entries(beatTags).filter(([key]) => omit.has(key)).map(([, name]) => name)
  for (const beat of children(one(tree.root, 'Beats'), 'Beat'))
    for (const tag of tags) one(beat, tag)?.remove()
  return Array(times).fill({ ...clip, tree, omit })
}
