import { openGpArchive } from './gp-archive.mjs'
import { attr, integer, refs } from './gp-tree.mjs'
import { createPart } from './gp-track-copy.mjs'
import { applyTrackPlan, trackPlan } from './gp-track-order.mjs'
import { notationFlags } from './gp-track-views.mjs'
import { trackName, trackRgb } from './gp-track.mjs'
import { drumChannel } from './harmony.mjs'

const fretted = ['score-tab', 'score', 'tab', 'numbered', 'slash']
const pitched = ['score', 'numbered', 'slash']

export const trackNotations = {
  'score-tab': '오선보 + TAB', score: '오선보', tab: 'TAB', numbered: '숫자보', slash: '리듬 슬래시',
}
export const trackKinds = {
  guitar: { title: '어쿠스틱 기타', program: 25, strings: [6, 7], clefs: ['G2'], notations: fretted },
  electric: { title: '일렉트릭 기타', program: 27, strings: [6, 7], clefs: ['G2'], notations: fretted },
  bass: { title: '일렉트릭 베이스', program: 33, strings: [4, 5], clefs: ['F4'], notations: fretted },
  drums: { title: '드럼', program: 0, clefs: ['Neutral'], notations: ['score', 'slash'], drums: true },
  piano: { title: '피아노', program: 0, clefs: ['G2', 'F4'], notations: pitched },
  keyboard: { title: '건반', program: 4, clefs: ['G2'], notations: pitched },
}

function settings(options) {
  if (!Object.hasOwn(trackKinds, options.kind)) throw new Error('추가할 악기를 선택하세요.')
  const preset = trackKinds[options.kind]
  const { name = preset.title, program = preset.program, notation = preset.notations[0],
    strings = preset.strings?.[0], color } = options
  if (!preset.notations.includes(notation)) throw new Error('이 악기에 맞는 표기 방식을 선택하세요.')
  if (preset.strings ? !preset.strings.includes(strings) : strings !== undefined)
    throw new Error('이 악기에 맞는 줄 수를 선택하세요.')
  if (preset.drums && program !== preset.program) throw new Error('드럼은 표준 키트를 사용합니다.')
  return {
    name: trackName(name), program: integer(program, 0, 127, 'MIDI 악기 번호'),
    color: color === undefined ? undefined : trackRgb(color),
    clefs: preset.clefs, drums: !!preset.drums, notation, strings,
  }
}

// Let the installed GP writer supply the instrument set, staff properties,
// percussion articulations and sound references. The destination supplies
// the meter, tempo and repeats for every new empty bar.
function instrument(config, engine, zip) {
  if (!engine || !zip) throw new Error('새 트랙을 만들 기보 엔진을 불러오지 못했습니다.')
  const { model } = engine, score = new model.Score(), source = new model.Track()
  score.addMasterBar(new model.MasterBar())
  score.addTrack(source)
  if (config.color) source.color = new model.Color(...config.color)
  source.playbackInfo.program = config.program
  source.playbackInfo.primaryChannel = config.drums ? drumChannel : 0
  source.playbackInfo.secondaryChannel = config.drums ? drumChannel : 1
  for (const clef of config.clefs) {
    const staff = new model.Staff()
    source.addStaff(staff)
    staff.isPercussion = config.drums
    if (config.strings) {
      staff.stringTuning = model.Tuning.getDefaultTuningFor(config.strings)
      staff.displayTranspositionPitch = -12
    }
    staff.showStandardNotation = config.notation === 'score' || config.notation === 'score-tab'
    staff.showTablature = config.notation === 'tab' || config.notation === 'score-tab'
    staff.showNumbered = config.notation === 'numbered'
    staff.showSlash = config.notation === 'slash'
    const bar = new model.Bar(), voice = new model.Voice(), beat = new model.Beat()
    bar.clef = model.Clef[clef]
    beat.duration = model.Duration.Whole
    staff.addBar(bar)
    bar.addVoice(voice)
    voice.addBeat(beat)
  }
  score.finish(new engine.Settings())
  const bytes = new engine.exporter.Gp7Exporter().export(score)
  const { tree } = openGpArchive(bytes, { engine, zip }).current
  const bars = refs(tree.masters[0], 'Bars').map(id => tree.row('Bars', id))
  if (bars.length !== source.staves.length || bars.some(bar => !bar))
    throw new Error('새 악기의 보표를 만들지 못했습니다.')
  return { source, part: tree.row('Tracks', tree.order[0]), bars }
}

export function addTrack(options, { engine, zip } = {}) {
  return (tree, score, views) => {
    const plan = trackPlan(tree, score)
    const config = settings(options)
    const { source, part, bars } = instrument(config, engine, zip)
    const added = createPart(tree, score, source, part, config.name, true)
    const view = { flags: notationFlags(source.staves[0]) }
    plan.push({
      ...added, view,
      bars: () => bars.map(pattern => {
        const bar = tree.create('Bars', pattern)
        tree.setLinks(bar, 'Voices', ['-1'])
        return attr(bar, 'id')
      }),
    })
    const check = applyTrackPlan(tree, score, views, plan)
    return reopened => {
      check(reopened)
      const actual = reopened.score.tracks.at(-1)
      if (config.drums && !actual.percussionArticulations.length)
        throw new Error('드럼 소리 목록을 읽지 못해 트랙 추가를 취소했습니다.')
      for (const [i, staff] of actual.staves.entries()) {
        if (staff.bars.some(bar => bar.clef !== source.staves[i].bars[0].clef))
          throw new Error('새 보표의 음자리표가 달라져 트랙 추가를 취소했습니다.')
      }
    }
  }
}
