import { copyBeats, cutBeats, maxBeatCopies, pasteBeats } from './gp-beat-clip.mjs'
import { beatSpan, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { changeStrings, changeVoices } from './gp-voice-assist.mjs'
import { rebarVoice } from './gp-rebar.mjs'
import { selectedBars } from './gp-selection.mjs'
import { writtenCapacity } from './gp-capacity.mjs'
import { voiceExchange } from './gp-voice-panel.mjs'

function option(text, value) {
  const item = document.createElement('option')
  item.value = String(value)
  item.textContent = text
  return item
}

function scan(host, score, select) {
  const rows = []
  for (const track of score.tracks) for (const staff of track.staves) for (const bar of staff.bars) {
    for (const voice of bar.voices) {
      if (voice.isEmpty && voice.index > 0) continue
      const pos = { track: track.index, staff: staff.index, bar: bar.index, voice: voice.index, beat: 0, note: 0 }
      const info = writtenCapacity(score, pos)
      if (!['invalid', 'over', 'under'].includes(info.status)) continue
      const item = document.createElement('button')
      item.dataset.meter = info.status
      item.textContent = (pos.track + 1) + ' · ' + track.name + ' / 보표 ' + (pos.staff + 1) +
        ' / ' + (pos.bar + 1) + '마디 ' + (pos.voice + 1) + '성부 · ' +
        (info.reason || info.remainingText + '박 남음')
      item.onclick = () => select(pos)
      rows.push(item)
    }
  }
  if (!rows.length) host.textContent = '박자표에 맞지 않는 성부가 없습니다.'
  else host.replaceChildren(...rows)
}

export function passageTools({ archive, clipboard, position, apply, select, refresh, report, fail, mode, engine, zip, commit }) {
  const hasCopy = () => !!clipboard.beats
  const exchange = voiceExchange({ archive, position, engine, zip, commit })
  function command(name, options) {
    const pos = position()
    const { first, last } = selectedBars(pos)
    const { start, end } = beatSpan({ ...pos, anchor: isBeatRange(pos) ? pos.anchor : pos.bar, anchorBeat: pos.anchorBeat ?? pos.beat })
    try {
      switch (name) {
        case 'doubleBeats': {
          const clip = copyBeats(archive.current, start, end)
          apply(pasteBeats(clip, start), { bar: start.bar, beat: start.beat, note: 0 })
          break
        }
        case 'copyBeats':
        case 'cutBeats': {
          const clip = copyBeats(archive.current, start, end)
          const cut = name === 'cutBeats'
          if (cut && !apply(cutBeats(start, end), { note: 0 })) return
          clipboard.beats = clip
          refresh()
          report(clip.length + (cut ? '개 박을 잘라내고 쉼표로 바꿨습니다.' : '개 박을 복사했습니다.'))
          break
        }
        case 'pasteBeats':
          apply(pasteBeats(clipboard.beats, start, options), { bar: start.bar, beat: start.beat, note: 0 })
          break
        case 'rebar':
          apply(rebarVoice(pos, first, last), { bar: first, anchor: last, beat: 0, note: 0 })
          break
        case 'voices':
          apply(changeVoices(pos, first, last, options.target, options.action), { voice: options.target, note: 0 })
          break
        case 'strings':
          apply(changeStrings(pos, first, last, options))
          break
        default: throw new Error('편집 도구를 다시 선택하세요.')
      }
    } catch (error) { fail(error) }
  }

  function draw(host) {
    const { score } = archive.current, pos = position()
    const staff = score.tracks[pos.track].staves[pos.staff]
    const { first, last } = selectedBars(pos)
    const { start, end } = beatSpan(isBeatRange(pos) ? pos : { ...pos, anchor: pos.bar, anchorBeat: pos.beat })
    const scroll = host.scrollTop
    host.innerHTML = `
      <fieldset>
        <legend>박 선택 · 성부 ${pos.voice + 1}</legend>
        <label>시작 마디<input data-gp-field="beatFromBar" type="number" min="1" max="${staff.bars.length}" value="${start.bar + 1}"></label>
        <label>시작 박<input data-gp-field="beatFrom" type="number" min="1" value="${start.beat + 1}"></label>
        <label>마지막 마디<input data-gp-field="beatToBar" type="number" min="1" max="${staff.bars.length}" value="${end.bar + 1}"></label>
        <label>마지막 박<input data-gp-field="beatTo" type="number" min="1" value="${end.beat + 1}"></label>
        <button data-gp-action="chooseBeats">박 선택</button>
        <button data-gp-action="copyBeats">복사</button>
        <button data-gp-action="cutBeats">잘라내기</button>
        <button data-gp-action="doubleBeats">선택 앞에 복제</button>
        <p>위의 ‘박 선택’ 모드에서 한 성부를 드래그하거나 Shift와 ← →로 고릅니다. 오려 낸 자리에는 쉼표가 남습니다.</p>
      </fieldset>
      <fieldset data-passage="exchange"></fieldset>
      <fieldset>
        <legend>박 붙여넣기</legend>
        <label>방법<select data-gp-field="pasteMode">
          <option value="insert">선택 앞에 끼우기</option>
          <option value="replace">같은 개수의 박 교체</option>
          <option value="rhythm">쉼표로 리듬만 끼우기</option>
        </select></label>
        <label>횟수<input data-gp-field="beatCopies" type="number" min="1" max="${maxBeatCopies}" value="1"></label>
        <button data-gp-action="pasteBeats" class="ms-primary"></button>
        <p>같은 Studio에서 다른 곡을 열어도 복사한 박을 쓸 수 있습니다. 선율과 드럼 사이에는 쉼표로 리듬만 옮깁니다.</p>
      </fieldset>
      <fieldset>
        <legend>${passageName({ bar: last, anchor: first })} · 성부 ${pos.voice + 1} 전체</legend>
        <label>대상 성부<select data-gp-field="otherVoice"></select></label>
        <button data-gp-action="copyVoice">복사</button><button data-gp-action="moveVoice">이동</button>
        <button data-gp-action="swapVoice">교환</button>
        <p>이미 음표나 쉼표가 있는 성부와는 교환할 수 있습니다.</p>
        <button data-gp-action="rebar">마디에 맞춰 박 정리</button>
        <p>넘친 음은 붙임줄로 잇고 곡 끝에 필요한 마디를 더합니다. 못갖춘마디와 자유 박자는 그대로 두고 양옆을 따로 정리합니다.</p>
      </fieldset>
      <fieldset data-passage="strings">
        <legend>${passageName({ bar: last, anchor: first })} · 줄별 주법</legend>
        <div class="ms-gp-strings" data-passage="lines"></div>
        <label>대상<select data-gp-field="stringVoices"><option value="single">성부 ${pos.voice + 1}</option><option value="all">모든 성부</option></select></label>
        <label>주법<select data-gp-field="stringMark"><option value="palmMute">팜 뮤트</option><option value="letRing">울림 유지</option></select></label>
        <button data-gp-action="markStrings">적용</button><button data-gp-action="clearStrings">해제</button>
      </fieldset>
      <fieldset>
        <legend>악보 전체</legend>
        <button data-gp-action="scanBars">모든 트랙의 박자 검사</button>
        <div data-selection="meters" role="status"></div>
      </fieldset>`
    const field = id => host.querySelector('[data-gp-field=' + id + ']')
    const button = id => host.querySelector('[data-gp-action=' + id + ']')
    const value = id => field(id).valueAsNumber - 1
    exchange(host.querySelector('[data-passage=exchange]'))
    button('chooseBeats').onclick = () => {
      const anchor = value('beatFromBar'), anchorBeat = value('beatFrom')
      const bar = value('beatToBar'), beat = value('beatTo')
      const exists = (i, n) => staff.bars[i]?.voices[pos.voice]?.beats[n]
      if (!exists(anchor, anchorBeat) || !exists(bar, beat)) return fail(new Error('이 성부에 있는 마디와 박 번호를 입력하세요.'))
      mode('beats', { anchor, anchorBeat, bar, beat, note: 0 })
    }
    for (const name of ['copyBeats', 'cutBeats', 'doubleBeats']) button(name).onclick = () => command(name)
    const paste = button('pasteBeats')
    paste.disabled = !hasCopy()
    paste.textContent = hasCopy() ? clipboard.beats.length + '개 박 붙여넣기' : '먼저 박을 복사하세요'
    paste.onclick = () => command('pasteBeats', { mode: field('pasteMode').value, times: field('beatCopies').valueAsNumber })
    field('otherVoice').replaceChildren(...[0, 1, 2, 3].filter(i => i !== pos.voice).map(i => option(i + 1, i)))
    for (const action of ['copy', 'move', 'swap']) button(action + 'Voice').onclick = () =>
      command('voices', { target: Number(field('otherVoice').value), action })
    button('rebar').onclick = () => command('rebar')
    if (staff.isStringed && !staff.isPercussion) {
      const lines = host.querySelector('[data-passage=lines]')
      for (let i = 1; i <= staff.tuning.length; i++) {
        const label = document.createElement('label'), box = document.createElement('input')
        Object.assign(box, { type: 'checkbox', value: String(i), checked: true })
        label.append(box, i + '번')
        lines.append(label)
      }
      for (const enabled of [true, false]) button(enabled ? 'markStrings' : 'clearStrings').onclick = () =>
        command('strings', { enabled, strings: [...lines.querySelectorAll(':checked')].map(box => Number(box.value)),
          mark: field('stringMark').value, allVoices: field('stringVoices').value === 'all' })
    } else host.querySelector('[data-passage=strings]').remove()
    button('scanBars').onclick = () => scan(host.querySelector('[data-selection=meters]'), score, select)
    host.scrollTop = scroll
  }
  return { draw, command, hasCopy }
}
