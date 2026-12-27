import { previewLyrics, readVerse, sameVerse, verseCount } from './gp-lyrics-plan.mjs'
import { setLyrics } from './gp-lyrics.mjs'
import { makeOption } from './gp-option.mjs'

const sessions = new WeakMap()
const pageSize = 12

export function pendingLyrics(host, tree) {
  const parts = sessions.get(host)
  return !!parts && tree.order.some(id => parts.get(tree.parts.get(id))?.drafts.size)
}

export function lyricTools({ host, tree, score, pos, apply }) {
  const area = document.createElement('fieldset')
  area.innerHTML = `<legend>트랙 가사 · 첫 보표 1성부</legend>
    <label>가사 줄<select data-gp-field="lyricVerse"></select></label>
    <label>시작 마디<input data-gp-field="lyricStart" type="number" min="1" step="1"></label>
    <button type="button" data-gp-action="lyricCursor">현재 마디부터</button>
    <textarea data-gp-field="lyricText" rows="4" aria-label="한 절의 가사" spellcheck="false"></textarea>
    <small>공백이나 -로 음절을 나누고 +로 붙입니다. 두 칸 띄우거나 --를 쓰면 한 박을 비웁니다.
      [메모]는 악보에 표시하지 않습니다.</small>
    <button type="button" data-gp-action="printedLyrics">악보에 보이는 음절로 편집</button>
    <button type="button" data-gp-action="resetLyrics">원문 불러오기</button>
    <button type="button" data-gp-action="recoverLyrics" hidden>가사가 바뀌기 전의 초안 열기</button>
    <div data-gp-lyrics="preview">
      <p role="status" aria-live="polite"></p>
      <ol aria-label="마디와 박별 가사 미리보기"></ol>
      <button type="button" data-gp-action="lyricsPrev">이전 음절</button>
      <button type="button" data-gp-action="lyricsNext">다음 음절</button>
    </div>
    <small>쉼표·꾸밈음·붙임줄로 이어지는 음은 건너뜁니다. 배치하면 선택한 절 전체를 바꿉니다.</small>
    <button type="button" class="ms-primary" data-gp-action="applyLyrics">이 절 배치</button>
    <button type="button" data-gp-action="clearLyrics">이 절 지우기</button>`
  host.append(area)
  const field = key => area.querySelector('[data-gp-field="' + key + '"]')
  const action = key => area.querySelector('[data-gp-action="' + key + '"]')
  const verse = field('lyricVerse'), start = field('lyricStart'), text = field('lyricText')
  const preview = area.querySelector('ol'), status = area.querySelector('[role=status]')
  preview.parentElement.style.width = '100%'
  preview.style.overflowWrap = 'anywhere'
  const prev = action('lyricsPrev'), next = action('lyricsNext')
  const parts = sessions.get(host) ?? new WeakMap()
  const key = tree.parts.get(tree.order[pos.track])
  const session = parts.get(key) ?? { verse: 0, drafts: new Map() }
  parts.set(key, session)
  sessions.set(host, parts)
  for (let i = 0; i < verseCount; i++) verse.append(makeOption((i + 1) + '절', i))
  verse.value = String(session.verse)
  start.max = String(score.masterBars.length)
  let source, rows, offset
  const values = () => ({ verse: session.verse, start: start.valueAsNumber - 1, text: text.value })

  function page(index) {
    offset = index
    const items = rows.slice(index, index + pageSize).map(({ pos, before, after }) => {
      const item = document.createElement('li')
      item.textContent = (pos.bar + 1) + '마디 ' + (pos.beat + 1) + '번째 박 · ' +
        (before && before !== after ? before + ' → ' : '') + (after || (before ? '지움' : '비움'))
      return item
    })
    preview.start = index + 1
    preview.replaceChildren(...items)
    preview.hidden = !items.length
    prev.hidden = next.hidden = rows.length <= pageSize
    prev.disabled = !index
    next.disabled = index + pageSize >= rows.length
  }

  function update(edited) {
    const input = values()
    if (edited) {
      action('recoverLyrics').hidden = true
      if (input.start === source.start && input.text === source.text) session.drafts.delete(input.verse)
      else session.drafts.set(input.verse, { input, source })
    }
    action('clearLyrics').disabled = !source.occupied
    action('printedLyrics').hidden = !source.printed.text ||
      source.printed.text === source.text && source.printed.start === source.start
    try {
      rows = previewLyrics(score, pos, input)
      const changed = rows.filter(row => row.before !== row.after).length
      const removed = rows.filter(row => row.before && !row.after).length
      const sung = rows.filter(row => row.after).length
      status.textContent = sung + '음절 · 바뀌는 박 ' + changed + '개' + (removed ? ' · 지우는 박 ' + removed + '개' : '')
      status.className = ''
      action('applyLyrics').disabled = !changed && source.start === input.start && source.text === input.text
    } catch (error) {
      rows = []
      status.textContent = input.text ? error.message : '한 절의 가사를 입력하세요.'
      status.className = input.text ? 'is-error' : ''
      action('applyLyrics').disabled = true
    }
    page(0)
  }

  function load(line, edited) {
    start.value = String(line.start + 1)
    text.value = line.text
    update(edited)
  }
  function choose() {
    session.verse = Number(verse.value)
    source = readVerse(tree, score, pos, session.verse)
    const draft = session.drafts.get(session.verse)
    const current = draft && sameVerse(draft.source, source)
    action('recoverLyrics').hidden = !draft || current
    load(current ? draft.input : source, false)
  }
  verse.onchange = choose
  start.oninput = text.oninput = () => update(true)
  action('lyricCursor').onclick = () => load({ text: text.value, start: pos.bar }, true)
  action('printedLyrics').onclick = () => load(source.printed, true)
  action('recoverLyrics').onclick = () => load(session.drafts.get(session.verse).input, true)
  action('resetLyrics').onclick = () => {
    session.drafts.delete(session.verse)
    action('recoverLyrics').hidden = true
    load(source, false)
  }
  prev.onclick = () => page(offset - pageSize)
  next.onclick = () => page(offset + pageSize)
  function commit(input, move) {
    const prior = session.drafts.get(input.verse)
    session.drafts.delete(input.verse)
    let accepted = false
    try { accepted = apply(setLyrics(pos, input), move) !== false }
    finally { if (!accepted && prior) session.drafts.set(input.verse, prior) }
  }
  action('applyLyrics').onclick = () => {
    const first = rows.find(row => row.after)
    commit(values(), first ? { ...first.pos, note: 0 } : {})
  }
  action('clearLyrics').onclick = () => commit({ verse: session.verse, start: 0, text: null }, {})
  choose()
}
