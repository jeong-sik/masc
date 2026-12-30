// Learning by doing. Each step waits until it has been done to the score, however
// that was done, and marks the button that does it.
import { fifthsOf } from './key-signature.mjs'
import { selectionBar } from './proposal-audition.mjs'
import { activeKeys } from './score-numbered.mjs'

const byId = notes => new Map(notes.map(note => [note.id, note]))
const added = (now, before) => { const known = byId(before.notes); return now.notes.filter(note => !known.has(note.id)) }
const relengthened = (now, before) => {
  const known = byId(before.notes)
  return now.notes.filter(({ id, duration }) => known.has(id) && duration > known.get(id).duration)
}
const meterNames = ({ song }) => song.meters.map(({ numerator, denominator }) => numerator + '/' + denominator)
const signatures = ({ song }) => activeKeys(song).map(({ key }) => key && fifthsOf(key))
// What a score says from its start to its end, wherever each begins. The practice
// score is used again, so it can already say anything that a step could ask for.
const says = (read, state) => read(state).filter((value, i, all) => value !== all[i - 1]).join(' ')
const changed = read => (now, before) => says(read, now) !== says(read, before)

const steps = [
  { title: '음 찍기', how: 'TAB의 빈 칸을 고르고 프렛 숫자와 Enter를 누르세요. 빈 칸을 두 번 눌러도 됩니다. 음을 두 개 만드세요.',
    done: (now, before) => added(now, before).length >= 2 },
  { title: '음 늘리기', how: '음을 눌러 고르고 「길게」를 누르세요. 음 오른쪽의 손잡이를 끌어도 됩니다.',
    target: '[data-edit=longer]', done: (now, before) => relengthened(now, before).length > 0 },
  { title: '되돌리기', how: '↶를 누르거나 ⌘Z(Ctrl+Z)를 누르세요. 무엇이든 되돌릴 수 있으니 마음껏 눌러 보세요.',
    target: '[data-el=undo]', done: (now, before, last) => now.undone > last.undone },
  { title: '다음 마디까지 잇기', how: '음을 고르고 「다음 박까지 잇기」를 마디선을 넘을 때까지 누르세요. 붙임줄은 저절로 그려집니다.',
    target: '[data-edit=hold]', done: (now, before) => relengthened(now, before).some(({ tick, duration }) =>
      tick + duration > (selectionBar(now.song, tick, now.end)?.endTick ?? Infinity)) },
  { title: '마디 넣기', how: '악보의 빈 곳을 눌러 마디를 고르고 「＋ 뒤에」를 누르세요.',
    target: '[data-edit=after], [data-edit=toBars]', done: now => now.did === 'insert' },
  { title: '복사해서 붙이기', how: '음이 있는 마디를 고르고 「복사」, 다른 마디를 고르고 「붙여넣기」를 누르세요. 다른 트랙을 고르고 붙여도 됩니다.',
    target: '[data-edit=copy], [data-edit=paste]', done: now => now.did === 'paste' },
  { title: '박자 바꾸기', how: '마디를 고르고 「박자」에서 3/4처럼 지금과 다른 박자를 골라 적용하세요. 음 길이는 그대로 두고 마디선만 다시 긋습니다.',
    target: '[data-edit=meterMenu] > summary', done: changed(meterNames) },
  { title: '조표 넣기', how: '첫 마디를 고르고 「조표」에서 G장조처럼 지금과 다른 조를 골라 「여기부터 끝까지」를 누르세요.',
    target: '[data-edit=signMenu] > summary', done: changed(signatures) },
  { title: '들어 보기', how: '「재생」이나 Space를 누르세요.', target: '[data-el=play]', done: now => now.playing },
  { title: '스케일 연습', how: '「스케일 연습」을 열고 「따라 치기」를 누르세요. 불이 켜지는 자리를 메트로놈에 맞춰 칩니다.',
    target: '[data-el=scales], [data-scale=run]', done: now => now.did === 'practise' },
]

export function scoreLesson(bar, root, { closed }) {
  bar.innerHTML = `<div role="status"><strong data-lesson="title"></strong> <span data-lesson="how"></span></div>
    <div class="ms-group"><button type="button" data-lesson="skip">건너뛰기</button><button type="button" data-lesson="close"></button></div>`
  const ui = Object.fromEntries([...bar.querySelectorAll('[data-lesson]')].map(el => [el.dataset.lesson, el]))
  let index = null, songId, before, last, marked = []
  function mark(target) {
    for (const el of marked) el.classList.remove('is-lesson-target')
    marked = target ? [...root.querySelectorAll(target)] : []
    for (const el of marked) el.classList.add('is-lesson-target')
  }
  function show(praise = '') {
    const step = steps[index], skipped = bar.ownerDocument.activeElement === ui.skip
    mark(step?.target)
    ui.title.textContent = praise + (step ? index + 1 + '/' + steps.length + ' ' + step.title : '다 해 봤습니다.')
    ui.how.textContent = step?.how ?? '연습한 악보는 프로젝트 목록에 남습니다. 이제 새 기타 악보에서 내 곡을 시작하세요.'
    ui.skip.hidden = !step
    ui.close.textContent = step ? '그만하기' : '닫기'
    if (!step && skipped) ui.close.focus()
  }
  function next(praise) {
    index++
    before = last
    show(praise)
  }
  function check(now) {
    const previous = last
    last = now
    // Another track is another set of notes to compare with.
    if (!before || now.track !== before.track) before = now
    else if (steps[index]?.done(now, before, previous)) next('됐어요! ')
  }
  ui.skip.onclick = () => next()
  ui.close.onclick = () => {
    index = null
    bar.hidden = true
    mark()
    closed()
  }
  return {
    start(id) {
      songId = id
      index = 0
      before = last
      bar.hidden = false
      show()
    },
    update({ song, track, songEnd, undone, playing }) {
      const now = { song, track: track.id, notes: track.notes, end: songEnd, undone, playing }
      if (index === null) { last = now; return }
      // The buttons are the same ones in another song.
      const elsewhere = song.id !== songId
      if (bar.hidden !== elsewhere) {
        bar.hidden = elsewhere
        mark(elsewhere ? undefined : steps[index]?.target)
      }
      if (!elsewhere) check(now)
    },
    // What was done just now, for what the score alone does not tell.
    did(what) {
      if (index !== null && !bar.hidden) check({ ...last, did: what })
    },
  }
}
