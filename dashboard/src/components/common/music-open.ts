import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { bindMusicCommands, musicBytesToBase64, useMusicInstallation } from '../../api/music'
import { currentSessionEpoch } from '../../core/auth'
import { navigate } from '../../routes/router'
import { ROUTE } from '../../routes/paths'

interface Props {
  name: string
  bytes: (signal: AbortSignal) => Uint8Array | Promise<Uint8Array>
  epoch: number
  fallbackExtension?: '.gp' | '.mid'
  label?: string
}

export function MusicOpenButton({ name, bytes, epoch, fallbackExtension, label = 'Music에서 열기' }: Props) {
  const available = useMusicInstallation()
  const [opening, setOpening] = useState(false)
  const [error, setError] = useState('')
  const flight = useRef<AbortController | null>(null)
  useEffect(
    () => () => {
      flight.current?.abort()
    },
    [epoch, name],
  )
  if (available !== 'active' || epoch !== currentSessionEpoch()) return null
  const open = async () => {
    if (flight.current) return
    const owner = new AbortController()
    flight.current = owner
    setOpening(true)
    setError('')
    try {
      const command = await bindMusicCommands(owner.signal)
      const source = await bytes(owner.signal)
      const clean = name.replace(/[\\/\u0000-\u001f]/g, '_').trim() || 'Score'
      const file =
        fallbackExtension &&
        !clean.toLowerCase().endsWith(fallbackExtension) &&
        !(fallbackExtension === '.mid' && /\.(midi|rmi|rmid)$/i.test(clean))
          ? clean + fallbackExtension
          : clean
      const result = await command<{ id: string }>({
        op: 'import',
        name: file,
        data: musicBytesToBase64(source),
      })
      if (!owner.signal.aborted && currentSessionEpoch() === epoch)
        navigate(`${ROUTE.workMusic}?project=` + encodeURIComponent(result.id))
    } catch (e) {
      if (!owner.signal.aborted) setError(e instanceof Error ? e.message : String(e))
    } finally {
      if (flight.current === owner) {
        flight.current = null
        setOpening(false)
      }
    }
  }
  return html`<button type="button" class="btn-ghost btn-compact" disabled=${opening} onClick=${open}>
      ${label}
    </button>
    ${error && html`<span role="alert">${error}</span>`}`
}
