import { styles } from './harmony.mjs'
import { pitchName } from './piano-roll.mjs'
import { continuation } from './composition-conversation.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { makeOption } from './gp-option.mjs'

// Keep keyboard focus on the same musical choice. A kind can keep its
// position even as its pitch, fingering and destination measure change.
function choices(host, key, create) {
  const views = new Map()
  return (items, update) => {
    const keys = new Set(items.map(key))
    for (const [id, view] of views) {
      if (keys.has(id)) continue
      view.node.remove()
      views.delete(id)
    }
    let cursor = host.firstChild
    for (const item of items) {
      const id = key(item)
      if (!views.has(id)) views.set(id, create(id))
      const view = views.get(id)
      update(view, item)
      if (view.node !== cursor) host.insertBefore(view.node, cursor)
      cursor = view.node.nextSibling
    }
  }
}

function button() {
  const node = document.createElement('button')
  node.type = 'button'
  return node
}

function ideaRow(kind) {
  const node = document.createElement('div'), label = document.createElement('span')
  const hear = button(), insert = button()
  hear.dataset.idea = insert.dataset.insertIdea = kind
  insert.textContent = '＋'
  node.append(hear, label, insert)
  return { node, hear, label, insert }
}

export function ideaChoices(ui, { describe, play, transition, changeStyle }) {
  const ideas = choices(ui.ideas, idea => idea.kind, ideaRow)
  const genres = choices(ui.styles, choice => choice.id, id => {
    const node = button()
    node.dataset.styleChoice = id
    node.onclick = () => changeStyle(id)
    return { node }
  })
  return (analysis, { busy, writable, fretting, evidence }) => {
    const { destination, current } = analysis
    ideas(analysis.ideas, ({ hear, insert, label }, idea) => {
      const { pitch } = idea
      const name = pitchName(pitch)
      const finger = fretting ? idea.string + '번 줄 ' + idea.fret + '프렛' : ''
      writeLabel(hear, '▷ ' + name)
      if (hear.dataset.pitch !== String(pitch)) hear.dataset.pitch = pitch
      const tone = describe[idea.tone.kind]
      if (hear.title !== tone) hear.title = tone
      updateControl(hear, { disabled: busy })
      hear.onclick = () => {
        if (writable && ui.leadIn.checked) transition({ pitch, tick: destination,
          ...(fretting ? { string: idea.string } : {}) })
        else play(pitch, destination, false)
      }
      const title = name + '을 다음 마디 첫 박에 입력' + (finger && ' · ' + finger)
      if (insert.title !== title) {
        insert.title = title
        insert.setAttribute('aria-label', title)
      }
      updateControl(insert, { disabled: busy || !writable })
      insert.onclick = () => play(pitch, destination, true, fretting ? idea.string : undefined)
      writeLabel(label, idea.title + (finger && ' · ' + finger))
      const move = continuation(pitch, evidence)
      const prior = label.firstElementChild
      if (move) {
        const counts = prior ?? document.createElement('small')
        if (counts.dataset.continuation !== String(move.step)) counts.dataset.continuation = String(move.step)
        writeLabel(counts, move.label)
        if (!prior) label.append(counts)
      } else prior?.remove()
    })
    genres(analysis.styles.filter(choice => choice.id !== ui.genre.value), ({ node }, choice) => {
      const hint = !current.classes.size ? '시도' : choice.fresh ? '새 음' : '앞에 나온 음'
      writeLabel(node, hint + ' ' + choice.tone.name + ' · ' + styles.get(choice.id).name)
      updateControl(node, { disabled: busy })
    })
  }
}

export function scaleChoices(select) {
  let previous = []
  return (candidates, staged) => {
    updateControl(select, { hidden: candidates.length < 2 })
    if (select.hidden) return
    const same = previous.length === candidates.length && candidates.every((item, index) =>
      previous[index].tonic === item.tonic && previous[index].scale === item.scale)
    if (!same) {
      select.replaceChildren(makeOption('음계 후보 ' + candidates.length + '개', ''),
        ...candidates.map((item, index) => makeOption(item.tonic + ' ' + item.scale, String(index))))
      previous = candidates
    } else if (!staged && select.value) select.value = ''
  }
}
