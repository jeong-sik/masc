import { attr, children, integer, one, refs } from './gp-tree.mjs'
import { arrangeTrackViews, notationFlags } from './gp-track-views.mjs'
import { sameNote } from './gp-voice-assist-check.mjs'

// MasterTrack lists track IDs, but MasterBar lists one bar per staff. A
// two-staff instrument must take both columns to its new position.
export function trackPlan(tree, score) {
  const count = score.tracks.length
  if (tree.order.length !== count || new Set(tree.order).size !== count)
    throw new Error('트랙 번호를 구별할 수 없어 구성을 변경하지 않았습니다.')
  let offset = 0
  return score.tracks.map((source, index) => {
    const id = tree.order[index], start = offset
    if (!tree.row('Tracks', id) || !source.staves.length) throw new Error('트랙의 보표를 찾을 수 없습니다.')
    offset += source.staves.length
    return { id, source, view: index, bars: ids => ids.slice(start, start + source.staves.length) }
  })
}

const rhythmRef = beat => [attr(one(beat, 'Rhythm'), 'ref')]

// Only collect rows reachable from the removed part. Other tracks may still
// point to its beats, notes or rhythms after a previous duplication.
function releaseRows(tree, barIds) {
  function release(table, owners, ownerTag, ids, links = node => refs(node, table)) {
    const pending = new Set(ids)
    pending.delete('-1')
    for (const owner of children(one(tree.root, owners), ownerTag)) {
      for (const id of links(owner)) pending.delete(id)
    }
    const rows = Array.from(pending, id => tree.row(table, id)).filter(Boolean)
    for (const row of rows) row.remove()
    return rows
  }
  const bars = release('Bars', 'MasterBars', 'MasterBar', barIds)
  const voices = release('Voices', 'Bars', 'Bar', bars.flatMap(bar => refs(bar, 'Voices')))
  const beats = release('Beats', 'Voices', 'Voice', voices.flatMap(voice => refs(voice, 'Beats')))
  release('Notes', 'Beats', 'Beat', beats.flatMap(beat => refs(beat, 'Notes')))
  release('Rhythms', 'Beats', 'Beat', beats.flatMap(rhythmRef), rhythmRef)
}

const same = (a, b, keys) => keys.every(key => a[key] === b[key])
const sameList = (a, b, matches) => a.length === b.length && a.every((item, i) => matches(item, b[i]))
const sound = ['port', 'primaryChannel', 'secondaryChannel', 'program', 'bank', 'volume', 'balance', 'isMute', 'isSolo']
const pitch = ['realValue', 'string', 'fret', 'percussionArticulation', 'isTieOrigin', 'isTieDestination',
  'isHammerPullOrigin', 'slideInType', 'slideOutType', 'vibrato', 'harmonicType', 'isPalmMute', 'isLetRing',
  'isStaccato', 'isDead', 'accentuated']
const rhythm = ['duration', 'dots', 'tupletNumerator', 'tupletDenominator', 'playbackDuration', 'isEmpty',
  'graceType', 'dynamics', 'text', 'chordId', 'pickStroke', 'brushType', 'slap', 'pop', 'tap']

function sameBeat(beat, other) {
  return same(beat, other, rhythm)
    && sameList(beat.lyrics ?? [], other.lyrics ?? [], (a, b) => a === b)
    && sameList(beat.automations, other.automations, (a, b) => same(a, b, ['type', 'value', 'ratioPosition', 'isLinear']))
    && sameList(beat.notes, other.notes, (a, b) => sameNote(a, b, pitch))
}

function sameBar(source, actual) {
  return same(source, actual, ['clef', 'clefOttava', 'keySignature', 'keySignatureType', 'simileMark'])
    && sameList(source.sustainPedals, actual.sustainPedals, (a, b) => same(a, b, ['pedalType', 'ratioPosition']))
    && sameList(source.voices, actual.voices, (a, b) => sameList(a.beats, b.beats, sameBeat))
}

function checkTrack(entry, actual, count) {
  const { source, route, name = source.name, color = source.color, view, empty } = entry
  if (actual.name !== name || !same(color, actual.color, ['r', 'g', 'b'])
    || !same({ ...source.playbackInfo, ...route }, actual.playbackInfo, sound)
    || actual.isVisibleOnMultiTrack !== source.isVisibleOnMultiTrack
    || actual.staves.length !== source.staves.length)
    throw new Error('다시 연 파일의 트랙이나 MIDI 설정이 달라져 변경을 취소했습니다.')
  for (const [i, staff] of actual.staves.entries()) {
    const original = source.staves[i]
    const flags = typeof view === 'number' ? notationFlags(original) : view.flags
    if (notationFlags(staff) !== flags)
      throw new Error('다시 연 파일의 보표 표시 설정이 달라져 변경을 취소했습니다.')
    if (!same(original, staff, ['isPercussion', 'capo', 'transpositionPitch', 'displayTranspositionPitch'])
      || !sameList(original.tuning, staff.tuning, (a, b) => a === b)
      || staff.bars.length !== count || (empty ? staff.bars.some(bar => !bar.isEmpty)
        : !sameList(original.bars, staff.bars, sameBar)))
      throw new Error('다시 연 파일의 보표나 음표가 달라져 변경을 취소했습니다.')
  }
}

export function applyTrackPlan(tree, score, views, plan) {
  if (!plan.length) throw new Error('마지막 트랙은 삭제할 수 없습니다.')
  const ids = plan.map(item => item.id)
  const removed = new Set(tree.order)
  for (const id of ids) removed.delete(id)
  const slots = score.tracks.reduce((n, track) => n + track.staves.length, 0)
  const unused = []
  arrangeTrackViews(views, tree.order.length, plan.map(item => item.view))
  for (const master of tree.masters) {
    const current = refs(master, 'Bars')
    if (current.length !== slots || current.includes('-1'))
      throw new Error('마디마다 모든 보표가 있어야 트랙을 편집할 수 있습니다.')
    const next = plan.flatMap(item => item.bars(current))
    if (removed.size) {
      const present = new Set(next)
      for (const id of current) if (!present.has(id)) unused.push(id)
    }
    tree.setLinks(master, 'Bars', next)
  }
  tree.setLinks(one(tree.root, 'MasterTrack'), 'Tracks', ids)
  for (const id of removed) tree.row('Tracks', id).remove()
  if (unused.length) releaseRows(tree, unused)
  const parts = one(tree.root, 'Tracks')
  for (const id of ids) parts.appendChild(tree.row('Tracks', id))
  return reopened => {
    const actual = reopened.score
    if (!sameList(ids, reopened.tree.order, (a, b) => a === b)
      || actual.masterBars.length !== score.masterBars.length
      || actual.stylesheet.multiTrackMultiBarRest !== score.stylesheet.multiTrackMultiBarRest)
      throw new Error('다시 연 파일의 트랙 순서나 마디 구성이 달라졌습니다.')
    for (const [index, item] of plan.entries()) {
      const grouped = typeof item.view === 'number' && !!score.stylesheet.perTrackMultiBarRest?.has(item.view)
      if (grouped !== !!actual.stylesheet.perTrackMultiBarRest?.has(index))
        throw new Error('다시 연 파일의 파트보 쉼표 설정이 달라졌습니다.')
      checkTrack(item, actual.tracks[index], score.masterBars.length)
    }
  }
}

export function moveTrack(pos, destination) {
  return (tree, score, views) => {
    const plan = trackPlan(tree, score)
    integer(pos.track, 0, plan.length - 1, '트랙 번호')
    integer(destination, 0, plan.length - 1, '트랙 위치')
    if (pos.track === destination) throw new Error('선택한 트랙을 옮길 다른 위치를 고르세요.')
    const [item] = plan.splice(pos.track, 1)
    plan.splice(destination, 0, item)
    return applyTrackPlan(tree, score, views, plan)
  }
}

export function removeTrack(pos) {
  return (tree, score, views) => {
    const plan = trackPlan(tree, score)
    integer(pos.track, 0, plan.length - 1, '트랙 번호')
    plan.splice(pos.track, 1)
    return applyTrackPlan(tree, score, views, plan)
  }
}
