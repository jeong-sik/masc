import { passageName } from './gp-beat-selection.mjs'
import { readPassage, writePassage, writeParts } from './gp-voice-exchange.mjs'
import { trackChoices, destinationChoices } from './gp-part-controls.mjs'

// A paste belongs to the open editor. Keep its text if the player moves
// the cursor, but never carry a checked destination to a new selection.
export function voiceExchange({ archive, position, commit, engine, zip }) {
  let draft = ''
  return function draw(box) {
    const current = archive.current, pos = position()
    const live = () => box.isConnected && current === archive.current && pos === position() && pos.selected !== false
    box.innerHTML = `
      <legend>다른 창과 주고받기</legend>
      <p>음표와 쉼표, 운지, 붙임줄과 주법을 복사합니다. 가사와 지시문, 곡명과 트랙 이름은 보내지 않습니다.</p>
      <button type="button" data-gp-action="sendVoice"></button>
      <details data-send-parts>
        <summary></summary>
        <p>체크한 트랙에서 마디 전체를 복사합니다. 기보한 쉼표는 옮기고 비어 있는 성부는 건너뜁니다.</p>
        <label><input type="checkbox" data-copy-all>모든 트랙</label>
        <div data-copy-master>
          <label><input type="checkbox" data-copy-sections>구간 기호와 이름도 보내기</label>
          <label><input type="checkbox" data-copy-tempo>빠르기와 변화도 보내기</label>
        </div>
        <button type="button" data-gp-action="partsVoice"></button>
      </details>
      <textarea data-gp-field="outgoingVoice" aria-label="직접 복사할 악보 조각" hidden readonly rows="3" spellcheck="false"></textarea>
      <label>받을 악보 조각<textarea data-gp-field="incomingVoice" rows="3" placeholder="다른 창에서 복사한 내용을 여기에 붙여넣으세요" spellcheck="false" autocomplete="off"></textarea></label>
      <div data-receive-parts hidden></div>
      <button data-gp-action="reviewVoice">받을 범위 확인</button>
      <button data-gp-action="cancelVoice">지우기</button>
      <output role="status" aria-live="polite"></output>
      <button data-gp-action="applyVoice" class="ms-primary" disabled>이 성부에 적용</button>`
    const button = id => box.querySelector('[data-gp-action=' + id + ']')
    const outgoing = box.querySelector('[data-gp-field=outgoingVoice]')
    const input = box.querySelector('[data-gp-field=incomingVoice]')
    const status = box.querySelector('output')
    const send = button('sendVoice'), apply = button('applyVoice'), review = button('reviewVoice')
    const cancel = button('cancelVoice')
    const parts = trackChoices(box, current.score.tracks, pos, () => {
      outgoing.hidden = true
      outgoing.value = ''
      reset()
    })
    const targets = destinationChoices(box.querySelector('[data-receive-parts]'), current.score.tracks, pos.track, reset)
    let revision = 0
    function message(text = '', error = false) {
      status.textContent = text
      status.classList.toggle('is-error', error)
    }
    function reset() {
      revision++
      input.parentElement.hidden = false
      review.hidden = false
      apply.textContent = '이 성부에 적용'
      apply.disabled = true
      apply.onclick = null
      review.disabled = !draft
      cancel.disabled = !draft && outgoing.hidden
      message()
    }
    input.value = draft
    input.oninput = () => { draft = input.value; targets.clear(); reset() }
    cancel.onclick = () => {
      draft = input.value = outgoing.value = ''
      outgoing.hidden = true
      targets.clear()
      reset()
    }
    reset()
    send.textContent = passageName(pos) + ' · ' + (pos.voice + 1) + '성부 다른 창으로 복사'
    send.onclick = () => copy(() => writePassage(current, pos, { engine }))
    parts.send.onclick = () => copy(() => writeParts(current, pos, parts.selected(), { engine, ...parts.master() }))
    async function copy(serialize) {
      if (!live() || send.disabled) return
      outgoing.hidden = true
      outgoing.value = ''
      reset()
      let text
      try { text = serialize() }
      catch (error) { message(error.message, true); return }
      const request = revision
      send.disabled = true
      parts.busy(true)
      try {
        await navigator.clipboard.writeText(text)
        if (live() && request === revision) message('복사했습니다. 다른 창의 ‘받을 악보 조각’에 붙여넣으세요.')
      } catch {
        if (!live() || request !== revision) return
        outgoing.hidden = cancel.disabled = false
        outgoing.value = text
        outgoing.focus()
        outgoing.select()
        message('자동 복사를 사용할 수 없습니다. 선택된 내용을 직접 복사하세요.')
      } finally { send.disabled = false; parts.busy(false) }
    }
    review.onclick = () => {
      if (!live()) return
      reset()
      try {
        const raw = input.value
        const { change, move, description, selection } =
          readPassage(raw, current, pos, { engine, zip }, (numbers, offered) => targets.show(raw, numbers, offered))
        const accept = archive.prepare(change)
        input.parentElement.hidden = review.hidden = true
        message(description)
        if (selection) apply.textContent = selection.targets.length + '개 트랙에 함께 적용'
        apply.disabled = false
        apply.onclick = () => {
          if (!live() || input.value !== raw || draft !== raw || !targets.matches(selection)) {
            reset()
            message('악보나 선택이 바뀌었습니다. 받을 범위를 다시 확인하세요.', true)
            return
          }
          commit(() => {
            accept()
            draft = input.value = ''
            targets.clear()
            reset()
          }, move)
        }
      } catch (error) { message(error.message, true) }
    }
  }
}
