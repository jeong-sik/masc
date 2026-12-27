import type { Box } from '../look'
import { ACTIVITY_WORD, runningCount } from '../../lib/keeper-activity'
import { activityCount, turnSeconds, type FlowScene, type SceneAsk, type SceneFlow, type SceneKeeper } from '../scene'
import type { Paint, Region } from './canvas'
import { initialsOf } from './faces'
import { amount, fitLines, fitName, spanOf, type FontAt } from './words'

type Pen = CanvasRenderingContext2D

/** A font loaded by the active look, optionally followed by a second face for Korean. */
export const font = (family: string, weight: number): FontAt => size => `${weight} ${size}px ${family}`

/** The first question is already visible. Read-only access never hides how many more there are. */
export function askDetails(ask: SceneAsk): string {
  return [
    ask.questionCount > 1 ? `질문 ${amount(ask.questionCount)}개` : '',
    ask.canAnswer ? '' : '읽기 전용',
  ].filter(Boolean).join('   ·   ')
}

/** Fit actual glyph widths before painting. Pixel counts never decide what a word means. */
export function label(c: Pen, text: string, box: Box, face: FontAt, size: number, ink: string | { fill: string; outline: string },
  align: 'left' | 'right' | 'center' = 'left', mode: 'line' | 'two' | 'name' | 'figure' = 'line') {
  if (box.width <= 0 || box.height < 12 || text === '') return
  const measure = (part: string, family: string) => { c.font = family; return c.measureText(part).width }
  const canWrap = mode === 'two' && box.height >= 2 * 12 * 1.1
  const sizes = { from: Math.max(12, Math.min(size, box.height / 1.1)), to: 12 }
  const name = mode === 'name' ? fitName(text, box.width, sizes, face, measure) : null
  // A rounded font metric must not turn 3,145 into 3,1… . Keep the
  // entire value and let fillText's maximum width absorb any rounding.
  const fitted = mode === 'figure'
    ? { lines: [text], size: sizes.from * Math.min(1, box.width / Math.max(1, measure(text, face(sizes.from)))) }
    : name ? { lines: [name.head + name.tail], size: name.size }
    : fitLines(text, box.width, sizes, canWrap ? 2 : 1, face, measure)
  const height = Math.max(12, Math.min(fitted.size, box.height / fitted.lines.length / 1.1))
  const x = align === 'left' ? box.x : align === 'right' ? box.x + box.width : box.x + box.width / 2
  c.fillStyle = typeof ink === 'string' ? ink : ink.fill
  c.textAlign = align
  c.font = face(height)
  c.textBaseline = 'middle'
  fitted.lines.forEach((line, i) => {
    const y = box.y + box.height / 2 + (i - (fitted.lines.length - 1) / 2) * height * 1.1
    if (typeof ink !== 'string') {
      // Knock out the drawing immediately behind the fitted glyphs.
      c.save()
      c.strokeStyle = ink.outline
      c.lineWidth = Math.min(6, height / 3)
      c.lineJoin = 'round'
      c.strokeText(line, x, y, box.width)
      c.restore()
    }
    c.fillText(line, x, y, box.width)
  })
}

export function disk(c: Pen, x: number, y: number, radius: number, fill: string | CanvasGradient | CanvasPattern) {
  c.fillStyle = fill
  c.beginPath()
  c.arc(x, y, Math.max(0, radius), 0, 2 * Math.PI)
  c.fill()
}

export function portrait(p: Paint, name: string, x: number, y: number, radius: number, ground: string, ink: string) {
  const { c } = p
  const image = p.stage.portrait(name)
  c.save()
  disk(c, x, y, radius, ground)
  c.clip()
  if (image) c.drawImage(image, x - radius, y - radius, radius * 2, radius * 2)
  else label(c, initialsOf(name), { x: x - radius, y: y - radius, width: radius * 2, height: radius * 2 },
    font('system-ui', 700), Math.max(12, radius), ink, 'center')
  c.restore()
}

export function age(seconds: number) {
  const span = spanOf(seconds)
  return `${span.n}${span.unit}`
}

export const numberOf = (value: number | null) => value === null ? '?' : amount(value)
export function activity(k: SceneKeeper, unix: number) {
  const seconds = turnSeconds(k, unix)
  return seconds === null ? ACTIVITY_WORD[k.activity] : age(seconds)
}

export function census(scene: FlowScene) {
  const { keepers } = scene
  const { running, unread } = activityCount(keepers)
  return `실행 ${runningCount(running, unread, amount)} / ${amount(keepers.length)}명`
}

export function flowCount(f: SceneFlow) {
  return f.on ? numberOf(f.delivered) : '꺼짐'
}

export function flowTitle(f: SceneFlow) {
  const owner = f.owner === 'other' ? '다른 사람 · ' : f.canChange ? '' : '읽기 전용 · '
  const lost = f.lost !== null ? '전달 실패 · ' : ''
  return owner + lost + f.name
}

export function isLit(p: Paint, place: Region) {
  return place.kind === 'flow' ? p.light.flow(place.flow.id)
    : place.kind === 'keeper' ? p.light.keeper(place.keeper.name) : p.light.ask(place.ask)
}

export function dim(p: Paint, place: Region, faded: number) {
  p.c.globalAlpha = isLit(p, place) ? 1 : faded
}

export function inView(p: Paint, box: Box) {
  return box.y + box.height > p.top && box.y < p.top + p.height
}

export function rect(x: number, y: number, width: number, height: number): Box {
  return { x, y, width, height }
}
