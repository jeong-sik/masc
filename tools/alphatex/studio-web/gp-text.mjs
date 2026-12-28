import { defaultGpEncoding, gpTextEncodings, scoreSource } from './score-formats.mjs'
import { makeOption } from './gp-option.mjs'

export function gpTextOptions(select, encoding = defaultGpEncoding) {
  for (const [value, label] of gpTextEncodings) select.append(makeOption(label, value))
  select.value = encoding
}

// Credits can be ASCII even when the lyrics use a local code page.
// Follow score order, so a cue on track 2 in bar 1 precedes bar 2 on track 1.
function previewCues(list, score) {
  const fields = document.createDocumentFragment()
  function add(key, name, where, text) {
    const label = document.createElement('dt')
    const item = document.createElement('dd')
    const sample = document.createElement('bdi')
    label.textContent = name
    sample.dataset.gpText = key
    sample.textContent = text
    item.append(where + ' · ', sample)
    fields.append(label, item)
  }
  const start = score.masterBars.find(bar => bar.section?.text.trim())
  if (start) add('section', '구간', (start.index + 1) + '마디', start.section.text)
  let lyric = false, instruction = false
  measures: for (const { index } of score.masterBars) {
    for (const track of score.tracks) for (const staff of track.staves) {
      const bar = staff.bars[index]
      if (!bar) continue
      for (const voice of bar.voices) for (const beat of voice.beats) {
        const line = !lyric && beat.lyrics?.find(value => value?.trim())
        const cue = !instruction && beat.text?.trim()
        if (!line && !cue) continue
        const where = (index + 1) + '마디 · 트랙 ' + (track.index + 1)
        if (line) {
          add('lyric', '가사', where, line)
          lyric = true
        }
        if (cue) {
          add('instruction', '박에 적은 글', where, beat.text)
          instruction = true
        }
        if (lyric && instruction) break measures
      }
    }
  }
  list.append(fields)
  list.hidden = !list.firstChild
}

// A valid byte sequence can mean different things in two code pages.
// Preview the actual reader's output before publishing a project.
export function openGpText(host, { engine, signal, name, bytes, previous, accept }) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-gp-text'
  dialog.setAttribute('aria-label', 'GP3·4·5 문자셋 선택')
  dialog.innerHTML = `
    <h2>GP3·4·5 문자셋 선택</h2>
    <bdi data-gp-text="name"></bdi>
    <label>문자셋<select data-gp-text="encoding" autofocus></select></label>
    <p>글자가 깨져 보이면 다른 문자셋을 고르세요.</p>
    <dl aria-live="polite">
      <dt>제목</dt><dd data-gp-text="title" dir="auto"></dd>
      <dt>아티스트</dt><dd data-gp-text="artist" dir="auto"></dd>
      <dt>트랙</dt><dd><ol data-gp-text="tracks"></ol></dd>
    </dl>
    <dl data-gp-text="cues" aria-live="polite" hidden></dl>
    <p data-gp-text="copy" hidden>원본에서 새 프로젝트를 만듭니다. 현재 편집 내용은 기존 프로젝트에 남습니다.</p>
    <output role="alert" data-gp-text="problem"></output>
    <footer>
      <button type="button" data-gp-text="cancel">취소</button>
      <button type="button" class="ms-primary" data-gp-text="accept" disabled>가져오기</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-gp-text]')].map(node => [node.dataset.gpText, node]))
  ui.name.textContent = name
  ui.copy.hidden = !previous
  gpTextOptions(ui.encoding, previous?.gpEncoding)
  let disposed = false, pending = false, ready, finish
  const closed = new Promise(resolve => { finish = resolve })

  function preview() {
    if (pending || disposed) return
    ready = undefined
    ui.accept.disabled = true
    ui.title.textContent = ui.artist.textContent = ui.problem.textContent = ''
    ui.tracks.replaceChildren()
    ui.cues.hidden = true
    ui.cues.replaceChildren()
    try {
      const input = scoreSource(name, bytes, { gpEncoding: ui.encoding.value })
      const { score } = input.read(engine)
      previewCues(ui.cues, score)
      ui.title.textContent = score.title || '—'
      ui.artist.textContent = score.artist || '—'
      for (const track of score.tracks) {
        const item = document.createElement('li')
        item.dir = 'auto'
        item.textContent = track.name || '—'
        ui.tracks.append(item)
      }
      ready = input.encoding
      ui.accept.disabled = false
    } catch (error) { ui.problem.textContent = error.message }
  }

  function destroy() {
    if (disposed) return
    disposed = true
    signal.removeEventListener('abort', destroy)
    dialog.onclose = null
    if (dialog.open) dialog.close()
    dialog.remove()
    finish()
  }
  ui.encoding.onchange = preview
  ui.accept.onclick = async () => {
    if (!ready || ready !== ui.encoding.value || pending || disposed) return
    pending = ui.accept.disabled = ui.cancel.disabled = ui.encoding.disabled = true
    ui.problem.textContent = ''
    try {
      await accept(ready)
      destroy()
    } catch (error) {
      if (disposed) return
      ui.problem.textContent = error.message
      pending = ui.accept.disabled = ui.cancel.disabled = ui.encoding.disabled = false
      ui.encoding.focus()
    }
  }
  ui.cancel.onclick = destroy
  dialog.onkeydown = event => event.stopPropagation()
  dialog.oncancel = event => { event.preventDefault(); if (!pending) destroy() }
  dialog.onclose = destroy
  host.append(dialog)
  try { dialog.showModal() } catch (error) { dialog.remove(); throw error }
  signal.addEventListener('abort', destroy, { once: true })
  if (signal.aborted) destroy()
  else preview()
  return { closed, destroy }
}
