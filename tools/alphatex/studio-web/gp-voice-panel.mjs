import { passageName } from './gp-beat-selection.mjs'
import { readPassage, writePassage } from './gp-voice-exchange.mjs'

// A paste belongs to the open editor. Keep its text if the player moves
// the cursor, but never carry a checked destination to a new selection.
export function voiceExchange({ archive, position, commit, engine, zip }) {
  let draft = ''
  return function draw(box) {
    const current = archive.current, pos = position()
    const live = () => box.isConnected && current === archive.current && pos === position() && pos.selected !== false
    box.innerHTML = `
      <legend>다른 창과 주고받기</legend>
      <p>선택한 성부의 음표와 쉼표, 운지, 붙임줄을 복사합니다. 가사와 지시문, 다른 트랙과 파일 정보는 보내지 않습니다.</p>
      <button data-gp-action="sendVoice"></button>
      <textarea data-gp-field="outgoingVoice" aria-label="직접 복사할 악보 조각" hidden readonly rows="3" spellcheck="false"></textarea>
      <label>받을 악보 조각<textarea data-gp-field="incomingVoice" rows="3" placeholder="다른 창에서 복사한 내용을 여기에 붙여넣으세요" spellcheck="false" autocomplete="off"></textarea></label>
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
    let revision = 0
    function message(text = '', error = false) {
      status.textContent = text
      status.classList.toggle('is-error', error)
    }
    function reset() {
      revision++
      input.parentElement.hidden = false
      review.hidden = false
      apply.disabled = true
      apply.onclick = null
      review.disabled = !draft
      cancel.disabled = !draft && outgoing.hidden
      message()
    }
    input.value = draft
    input.oninput = () => { draft = input.value; reset() }
    cancel.onclick = () => {
      draft = input.value = outgoing.value = ''
      outgoing.hidden = true
      reset()
    }
    reset()
    send.textContent = passageName(pos) + ' · ' + (pos.voice + 1) + '성부 다른 창으로 복사'
    send.onclick = async () => {
      if (!live() || send.disabled) return
      outgoing.hidden = true
      outgoing.value = ''
      reset()
      let text
      try { text = writePassage(current, pos, { engine }) }
      catch (error) { message(error.message, true); return }
      const request = revision
      send.disabled = true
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
      } finally { send.disabled = false }
    }
    review.onclick = () => {
      if (!live()) return
      reset()
      try {
        const raw = input.value
        const { change, move, description } = readPassage(raw, current, pos, { engine, zip })
        const accept = archive.prepare(change)
        input.parentElement.hidden = review.hidden = true
        message(description)
        apply.disabled = false
        apply.onclick = () => {
          if (!live() || input.value !== raw || draft !== raw) {
            reset()
            message('악보나 선택이 바뀌었습니다. 받을 범위를 다시 확인하세요.', true)
            return
          }
          commit(() => {
            accept()
            draft = input.value = ''
            reset()
          }, move)
        }
      } catch (error) { message(error.message, true) }
    }
  }
}
