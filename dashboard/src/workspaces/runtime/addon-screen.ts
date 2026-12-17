// A Lane Add-on's own screen, drawn the way a machine's screen is: the
// Add-ons tab is the console, the package is the cartridge.
//
// The package declares one of its lanes as its screen, and the rows of that
// lane are its lines. The screen is read again while it is open, since the
// rows change with what the package observes. Nothing is drawn for the
// package: where a line goes is its own business.

import { useEffect, useRef, useState } from 'react'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import {
  CELL_HEIGHT, CELL_WIDTH, DEFAULT_INK, INKS, PAPER, SCREEN_FONT, SCREEN_POLL_MS,
  decodeScreenLines, screenSize, screenSlicePath, type ScreenLine,
} from './addon-screen-facts'

type Status = 'reading' | 'live' | 'failed'

function draw(canvas: HTMLCanvasElement, lines: readonly ScreenLine[]): void {
  const { width, height } = screenSize(lines)
  const ratio = window.devicePixelRatio || 1
  // Sizing the canvas again clears it and puts its drawing state back, so
  // every frame starts from an empty screen.
  canvas.width = Math.round(width * ratio)
  canvas.height = Math.round(height * ratio)
  const context = canvas.getContext('2d')
  if (!context) return
  context.scale(ratio, ratio)
  context.fillStyle = PAPER
  context.fillRect(0, 0, width, height)
  context.font = SCREEN_FONT
  context.textBaseline = 'top'
  context.strokeStyle = INKS.grey
  context.lineWidth = 1
  context.strokeRect(2.5, 2.5, width - 5, height - 5)
  context.fillStyle = INKS[DEFAULT_INK]
  for (const { line, text, ink } of lines) {
    context.fillStyle = INKS[ink ?? DEFAULT_INK]
    context.fillText(text, CELL_WIDTH / 2, (line - 1) * CELL_HEIGHT)
  }
}

export interface AddonScreenProps {
  readonly instanceId: string
  readonly runId: string
  readonly lane: string
}

export function AddonScreen({ instanceId, runId, lane }: AddonScreenProps) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [lines, setLines] = useState<readonly ScreenLine[]>([])
  const [status, setStatus] = useState<Status>('reading')

  useEffect(() => {
    const controller = new AbortController()
    let timer: number | undefined
    const path = screenSlicePath(instanceId, runId, lane)
    const read = async (): Promise<void> => {
      const result = await apiGet<unknown>(path, { signal: controller.signal })
      if (controller.signal.aborted) return
      if (!result.ok) {
        // The last lines drawn stay on screen. A retry that fails says so again.
        setStatus('failed')
        return
      }
      try {
        setLines(decodeScreenLines(result.value, instanceId))
        setStatus('live')
      } catch {
        setStatus('failed')
      }
    }
    const loop = async (): Promise<void> => {
      await read()
      if (!controller.signal.aborted) timer = window.setTimeout(() => void loop(), SCREEN_POLL_MS)
    }
    void loop()
    return () => {
      controller.abort()
      if (timer !== undefined) window.clearTimeout(timer)
    }
  }, [instanceId, runId, lane])

  useEffect(() => {
    if (canvas.current) draw(canvas.current, lines)
  }, [lines])

  return html`<div data-testid="addon-screen" data-state=${status} data-lines=${lines.length}>
    <canvas ref=${canvas} data-testid="addon-screen-canvas" role="img" aria-label="Add-on 화면"
      style=${{ display: 'block', width: '100%', height: 'auto', background: PAPER, imageRendering: 'pixelated' }} />
    <pre data-testid="addon-screen-text"
      style=${{ position: 'absolute', width: '1px', height: '1px', overflow: 'hidden', clipPath: 'inset(50%)' }}
    >${lines.map((line) => line.text).join('\n')}</pre>
    <p role="status" data-testid="addon-screen-status" style=${{ margin: 0, fontSize: 'var(--fs-xs)' }}>${
      status === 'reading' ? '화면을 읽는 중입니다.' : status === 'failed' ? '화면을 받아오지 못했습니다. 다시 읽습니다.' : ''
    }</p>
  </div>`
}
