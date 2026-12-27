import { printPapers } from './score-print-layout.mjs'

// GP print jobs also have matching named @page rules in gp-print.css.
export const gpPrintPapers = new Map([...printPapers,
  ['A5', [148, 210]], ['B5', [176, 250]], ['Legal', [215.9, 355.6]],
])
export const printFonts = new Map([
  ['default', { label: '악보 기본' }],
  ['serif', { label: '명조', family: 'Georgia, serif' }],
  ['sans', { label: '고딕', family: 'Arial, sans-serif' }],
  ['mono', { label: '고정폭', family: 'monospace' }],
])

export const printEdge = 6
const baseSize = 12
const credits = ['ScoreTitle', 'ScoreSubTitle', 'ScoreArtist', 'ScoreAlbum',
  'ScoreWords', 'ScoreMusic', 'ScoreWordsAndMusic']

function ratio(value) {
  if (!Number.isFinite(value) || value < 50 || value > 200)
    throw new Error('글자 크기는 50~200%로 선택하세요.')
  return value / 100
}

function typography(engine, settings, options) {
  const { textScale = 100, tabScale = 100, font = 'default' } = options
  const preset = printFonts.get(font)
  if (!preset) throw new Error('글꼴을 선택하세요.')
  const text = ratio(textScale), frets = ratio(tabScale)
  const { resources } = settings.display
  // The engine shares a few default Font objects across Settings. Replace
  // them on this renderer so changing print type never affects the editor.
  function resize(original, scale) {
    const size = original.size * scale
    return preset.family ? new engine.model.Font(preset.family, size, original.style, original.weight)
      : original.withSize(size)
  }
  for (const [key, original] of resources.elementFonts)
    resources.elementFonts.set(key, resize(original, text))
  for (const key of ['fingeringFont', 'inlineFingeringFont', 'effectFont',
    'numberedNotationFont', 'numberedNotationGraceFont'])
    resources[key] = resize(resources[key], text)
  resources.tablatureFont = resize(resources.tablatureFont, frets)
  resources.graceFont = resize(resources.graceFont, frets)
  const elements = settings.notation.elements
  if (options.credits === false)
    for (const key of credits) elements.set(engine.NotationElement[key], false)
  return { family: preset.family ?? 'system-ui, sans-serif', size: text * baseSize }
}

export function printTrackNames(engine, settings, copy, mode = 'source') {
  if (mode === 'source') return
  const { TrackNamePolicy, TrackNameMode } = engine.model
  const policies = { first: TrackNamePolicy.FirstSystem, all: TrackNamePolicy.AllSystems, hidden: TrackNamePolicy.Hidden }
  if (!Object.hasOwn(policies, mode)) throw new Error('트랙 이름을 표시할 위치를 선택하세요.')
  settings.notation.elements.set(engine.NotationElement.TrackNames, mode !== 'hidden')
  const style = copy.stylesheet
  style.singleTrackTrackNamePolicy = style.multiTrackTrackNamePolicy = policies[mode]
  style.firstSystemTrackNameMode = style.otherSystemsTrackNameMode = TrackNameMode.FullName
}

function pageFields(score, options) {
  const names = options.tracks.map((i, n) => options.names?.[n] || score.tracks[i].name || '트랙 ' + (i + 1))
  return {
    TITLE: options.title ?? score.title, SUBTITLE: score.subTitle, ARTIST: score.artist, ALBUM: score.album,
    WORDS: score.words, MUSIC: score.music, TABBER: score.tab, COPYRIGHT: score.copyright,
    TRACKS: names.join(' · '),
  }
}

// Expand only the template. A title can itself contain a token or markup.
function words(template, fields, page, count) {
  return template.replace(/%([A-Z]+)%/gu, (token, key) => {
    if (key === 'PAGE') return page
    if (key === 'PAGES') return count
    if (!Object.hasOwn(fields, key)) throw new Error('머리말이나 꼬리말에서 ' + token + ' 기호를 확인하세요.')
    return fields[key] ?? ''
  })
}

function runningText(score, options, font) {
  const { header = '', footer = '%TRACKS%', pageNumbers = true } = options
  const fields = pageFields(score, options)
  const numbering = pageNumbers && ![header, footer].some(value => value.includes('%PAGE%'))
  const line = Math.ceil(font.size * 1.5) + printEdge
  return {
    ...font,
    top: words(header, fields, 1, 1).trim() ? line : 0,
    bottom: words(footer, fields, 1, 1).trim() || numbering ? line : 0,
    labels(page, count) {
      return {
        header: words(header, fields, page, count),
        footer: words(footer, fields, page, count),
        number: numbering ? page + ' / ' + count : '',
      }
    },
  }
}

function spacing(display, options, units) {
  const { systemGap, staffGap, trackGap } = options
  for (const gap of [systemGap, staffGap, trackGap]) {
    if (gap !== undefined && (!Number.isFinite(gap) || gap < 0 || gap > 50))
      throw new Error('단, 보표와 트랙 간격은 0~50mm로 입력하세요.')
  }
  if (systemGap !== undefined) display.systemPaddingTop = display.systemPaddingBottom = units * systemGap / 2
  if (staffGap !== undefined) display.notationStaffPaddingTop = units * staffGap
  if (trackGap !== undefined) display.trackStaffPaddingBetween = units * trackGap
}

export function printStyle(engine, score, options, settings) {
  const { paper, orientation, staff, margin, margins } = options
  const size = gpPrintPapers.get(paper)
  if (!size || !['landscape', 'portrait'].includes(orientation)) throw new Error('용지와 방향을 선택하세요.')
  if (!Number.isFinite(staff) || staff <= 0) throw new Error('오선 높이를 선택하세요.')
  const fontSize = settings.display.resources.engravingSettings.musicFontSize
  const units = fontSize / staff
  const [widthMm, heightMm] = orientation === 'landscape' ? [size[1], size[0]] : size
  const width = units * widthMm, height = units * heightMm
  const inset = side => {
    const value = margins ? margins[side] : margin
    if (!Number.isFinite(value) || value < 0) throw new Error('각 여백을 0mm 이상으로 입력하세요.')
    return value * units
  }
  const left = inset('left'), right = inset('right'), top = inset('top'), bottom = inset('bottom')
  const text = runningText(score, options, typography(engine, settings, options))
  const lineWidth = Math.floor(width - left - right)
  const available = height - top - bottom - text.top - text.bottom
  if (!Number.isFinite(width) || !Number.isFinite(height) || lineWidth <= 2 * printEdge + fontSize || available < fontSize)
    throw new Error('여백을 줄이거나 더 큰 용지를 선택하세요.')
  spacing(settings.display, options, units)
  return { paper, orientation, width, height, widthMm, heightMm, left, right, top, bottom,
    lineWidth, available, fontSize, text }
}
