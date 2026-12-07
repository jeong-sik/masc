import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { activeMusicCapability, bindMusicCommands, musicBytesToBase64, useMusicInstallation } from '../../api/music'
import { currentSessionEpoch } from '../../core/auth'
import { navigate } from '../../routes/router'
import { musicStudioPath } from '../../routes/paths'
import { installationAddressOf, readLaneAddons } from '../../workspaces/runtime/addon-address'

interface Props {
  name: string
  bytes: (signal: AbortSignal) => Uint8Array | Promise<Uint8Array>
  epoch: number
  fallbackExtension?: '.gp' | '.mid'
  label?: string
}

export function MusicOpenButton({ name, bytes, epoch, fallbackExtension, label = 'Music에서 열기' }: Props) {
  const available = useMusicInstallation(true)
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
      // The studio opens under the Add-on installation that holds the active
      // Music lane. The address comes first, so a click that cannot open the
      // studio imports nothing: every import creates a new project.
      const lane = activeMusicCapability()?.lane
      const addons = await readLaneAddons('mount')
      const address = lane !== undefined && addons.kind === 'value'
        ? installationAddressOf(addons.data, lane.instance_id)
        : undefined
      if (owner.signal.aborted || currentSessionEpoch() !== epoch) return
      if (address === undefined) {
        setError('Music Studio Add-on 주소를 찾지 못해 가져오지 않았습니다. Runtime → Add-ons 에서 Music Studio 를 확인하세요.')
        return
      }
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
      if (owner.signal.aborted || currentSessionEpoch() !== epoch) return
      navigate(`${musicStudioPath(address)}?project=` + encodeURIComponent(result.id))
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
