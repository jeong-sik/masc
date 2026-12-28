// GPIF stores IDs in separate tables. A beat, note or rhythm may be shared
// by several occurrences. Detach only the path the musician is changing.
export const one = (parent, tag) => parent && Array.from(parent.children).find(node => node.localName === tag)
export const children = (parent, tag) => parent ? Array.from(parent.children).filter(node => node.localName === tag) : []
export const textOf = (parent, tag) => one(parent, tag)?.textContent ?? ''
export const words = text => text.trim() ? text.trim().split(/\s+/u) : []
export const refs = (node, tag) => words(textOf(node, tag))
export const attr = (node, name) => node?.getAttribute(name) ?? ''

export function scoreText(value) {
  if (typeof value !== 'string' || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ud800-\udfff\ufffe\uffff]/u.test(value))
    throw new Error('악보에 기록할 수 없는 문자가 있습니다.')
  return value.replace(/\r\n?/gu, '\n')
}

// Some DOM implementations compare the shape of CDATA nodes without
// their values. Compare each section separately, since adjacent fields
// can change while the concatenated text of the document stays the same.
export function sameGpXml(a, b) {
  if (!a.isEqualNode(b)) return false
  const sections = root => (root.ownerDocument ?? root).createTreeWalker(root, NodeFilter.SHOW_CDATA_SECTION)
  const left = sections(a), right = sections(b)
  for (let node = left.nextNode(); node; node = left.nextNode()) {
    if (node.data !== right.nextNode()?.data) return false
  }
  return !right.nextNode()
}

export function append(parent, tag, value) {
  const node = parent.ownerDocument.createElement(tag)
  if (value !== undefined) node.textContent = String(value)
  parent.appendChild(node)
  return node
}
export function child(parent, tag) {
  return one(parent, tag) ?? append(parent, tag)
}
export function field(parent, tag, value) {
  if (value === null) {
    one(parent, tag)?.remove()
    return
  }
  const node = child(parent, tag)
  node.textContent = String(value)
  return node
}
export function property(node, name) {
  return children(one(node, 'Properties'), 'Property').find(p => attr(p, 'name') === name)
}
export function setProperty(node, name, tag, value) {
  let prop = property(node, name)
  if (value === null) {
    prop?.remove()
    return
  }
  if (!prop) {
    prop = append(child(node, 'Properties'), 'Property')
    prop.setAttribute('name', name)
  }
  return field(prop, tag, value)
}
export function integer(value, lo, hi, name) {
  if (!Number.isInteger(value) || value < lo || value > hi)
    throw new Error(name + ' 값은 ' + lo + '부터 ' + hi + ' 사이의 정수여야 합니다.')
  return value
}

const names = { Tracks: 'Track', Bars: 'Bar', Voices: 'Voice', Beats: 'Beat', Notes: 'Note', Rhythms: 'Rhythm' }
const owners = { Bars: 'MasterBar', Voices: 'Bar', Beats: 'Voice', Notes: 'Beat', Rhythms: 'Beat' }

export function gpTree(doc, previousParts) {
  const root = doc.documentElement
  if (root?.localName !== 'GPIF' || doc.doctype || doc.getElementsByTagName('parsererror').length)
    throw new Error('GP 악보의 XML 구조를 읽을 수 없습니다.')
  const tables = new Map(), next = new Map()
  const diagrams = new Map(), noteSound = new Map(), drumMix = new Map()
  const masters = children(one(root, 'MasterBars'), 'MasterBar')
  const order = refs(one(root, 'MasterTrack'), 'Tracks')
  if (!masters.length || !order.length) throw new Error('악보에 마디와 트랙이 필요합니다.')
  // A GP file can reuse the ID of a deleted track. Preserve editor-only
  // identity across moves and revisions, but never transfer it to a new
  // instrument with the same number. Only undo restores a deleted part.
  const parts = new Map(order.map(id => [id, previousParts?.get(id) ?? Object.freeze({})]))
  function table(key) {
    if (!tables.has(key)) {
      const byId = new Map()
      let high = -1
      for (const node of children(one(root, key), names[key])) {
        const id = attr(node, 'id')
        if (!id || byId.has(id)) throw new Error(key + ' 표에서 항목을 구별할 수 없습니다.')
        byId.set(id, node)
        if (Number.isSafeInteger(Number(id))) high = Math.max(high, Number(id))
      }
      tables.set(key, byId)
      next.set(key, high + 1)
    }
    return tables.get(key)
  }
  function row(key, id) {
    if (!id || id === '-1') return null
    const node = table(key).get(id)
    if (!node) throw new Error(key + ' 표에서 ' + id + ' 항목을 찾을 수 없습니다.')
    return node
  }
  function create(key, original, source) {
    const entries = table(key), index = next.get(key), id = String(index)
    if (!Number.isSafeInteger(index) || entries.has(id)) throw new Error('새 기호의 번호를 만들 수 없습니다.')
    const node = original ? original.cloneNode(true) : doc.createElement(names[key])
    if ((key === 'Beats' || key === 'Notes') && original) {
      const target = key === 'Beats' ? diagrams : noteSound
      const from = source ? (key === 'Beats' ? source.diagrams : source.noteSound)
        : original.ownerDocument === doc ? target : null
      const setting = from?.get(attr(original, 'id'))
      if (setting) target.set(id, setting)
    }
    node.setAttribute('id', id)
    child(root, key).appendChild(node)
    entries.set(id, node)
    next.set(key, index + 1)
    return node
  }
  function links(node, key) {
    return key === 'Rhythms' ? [attr(one(node, 'Rhythm'), 'ref')] : refs(node, key)
  }
  function setLinks(node, key, ids) {
    if (key === 'Rhythms') child(node, 'Rhythm').setAttribute('ref', ids[0])
    else field(node, key, ids.length ? ids.join(' ') : null)
  }
  function countLinks(owner, key, counts) {
    for (const id of links(owner, key)) {
      if (id && id !== '-1') counts.set(id, (counts.get(id) ?? 0) + 1)
    }
  }
  function shared(key, id, batch) {
    if (batch) {
      if (!batch.has(key)) {
        const counts = new Map()
        for (const owner of doc.getElementsByTagName(owners[key])) countLinks(owner, key, counts)
        batch.set(key, counts)
      }
      return batch.get(key).get(id) > 1
    }
    let count = 0
    for (const owner of doc.getElementsByTagName(owners[key]))
      for (const link of links(owner, key)) if (link === id && ++count > 1) return true
    return false
  }
  function at(parent, key, index, edit = false, batch) {
    if (!parent) return null
    const ids = links(parent, key), id = ids[index], node = row(key, id)
    if (!node || !edit || !shared(key, id, batch)) return node
    const copy = create(key, node)
    ids[index] = attr(copy, 'id')
    setLinks(parent, key, ids)
    if (batch) {
      // Redirecting one link removes a use of this row. The copied row
      // itself adds a use of each child, including any already indexed.
      const counts = batch.get(key)
      counts.set(id, counts.get(id) - 1)
      counts.set(ids[index], 1)
      for (const [table, children] of batch) {
        if (owners[table] === copy.localName) countLinks(copy, table, children)
      }
    }
    return copy
  }
  return { doc, root, order, parts, masters, row, create, at, setLinks, diagrams, noteSound, drumMix, interpretation: new Map(),
    harmony: new WeakMap(), mix: new WeakMap() }
}

// Resolve all destinations before giving the editor any mutable nodes.
// Only at() can change links inside this pass. A range edit can later
// replace master bars directly, so never keep counts on the document.
export function editBatch(tree) {
  const batch = new Map()
  return { ...tree, at: (parent, key, i, edit) => tree.at(parent, key, i, edit, batch) }
}

export function editableHeads(tree, score, positions) {
  const indexed = editBatch(tree)
  return positions.map(pos => gpPlace(indexed, score, pos, 'note').head)
}

// alphaTab creates an empty voice for each -1 slot. Beat and note lists
// skip -1 instead. Keep the voice index stable when another voice is removed.
export function gpPlace(tree, score, pos, depth = 'read') {
  const { track, staff, bar, voice, beat, note } = pos
  const t = score.tracks[track]
  if (!t?.staves[staff] || !tree.masters[bar]) throw new Error('트랙과 보표, 마디를 다시 선택하세요.')
  const staffSlot = score.tracks.slice(0, track).reduce((sum, item) => sum + item.staves.length, staff)
  const master = tree.masters[bar], id = tree.order[track]
  const part = tree.row('Tracks', id)
  const measure = tree.at(master, 'Bars', staffSlot, ['bar','voice','beat','note','rhythm'].includes(depth))
  if (depth !== 'read' && depth !== 'bar') {
    const sign = textOf(measure, 'SimileMark')
    if (sign && sign !== 'None')
      throw new Error('앞 마디 반복 기호를 먼저 펼치거나 해제한 뒤 음표와 성부를 편집하세요.')
  }
  const occupied = (node, tag) => refs(node, tag).flatMap((id, index) => id === '-1' ? [] : [index])
  const voices = occupied(measure, 'Voices')
  const line = tree.at(measure, 'Voices', voice, ['voice','beat','note','rhythm'].includes(depth))
  const beats = occupied(line, 'Beats')
  const pulse = tree.at(line, 'Beats', beats[beat], ['beat','note','rhythm'].includes(depth))
  const notes = occupied(pulse, 'Notes')
  const head = tree.at(pulse, 'Notes', notes[note], depth === 'note')
  const rhythm = tree.at(pulse, 'Rhythms', 0, depth === 'rhythm')
  return { master, part, measure, line, pulse, head, rhythm, voices, beats, notes, staffSlot,
    staff: t.staves[staff], bar: t.staves[staff].bars[bar] }
}
