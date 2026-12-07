import { html } from '../../lib/html'
import { useEffect, useRef, useState } from 'react'
import { activeMusicCapability, bindMusicCommands, musicBytesToBase64, useMusicInstallation } from '../../api/music'
import { currentSessionEpoch } from '../../core/auth'
import { navigate } from '../../routes/router'
import { musicStudioLink } from '../../routes/paths'
import type { Observed } from '../../core/resource-cache'
import { installationAddressOf, readLaneAddons } from '../../workspaces/runtime/addon-address'
import type { LaneAddonsPayload } from '../../workspaces/runtime/types'

interface Props {
  name: string
  bytes: (signal: AbortSignal) => Uint8Array | Promise<Uint8Array>
  epoch: number
  fallbackExtension?: '.gp' | '.mid'
  label?: string
}

type StudioAddress = { readonly ok: true; readonly address: string } | { readonly ok: false; readonly reason: string }

/** The Add-on address of the studio for one Music lane, or why there is none. */
function studioAddressOf(addons: Observed<LaneAddonsPayload>, instanceId: string): StudioAddress {
  switch (addons.kind) {
    case 'value': {
      const address = installationAddressOf(addons.data, instanceId)
      return address === undefined
        ? { ok: false, reason: 'Music Studio Lane 을 가진 Add-on 설치를 찾지 못해 가져오지 않았습니다. Runtime → Add-ons 에서 확인하세요.' }
        : { ok: true, address }
    }
    case 'failed':
      return { ok: false, reason: `Add-on 목록을 읽지 못해 가져오지 않았습니다: ${addons.error.message}` }
    case 'loading':
      return { ok: false, reason: 'Add-on 목록을 아직 읽지 못해 가져오지 않았습니다. 다시 눌러 주세요.' }
    case 'absent':
    case 'unreported':
      return {
        ok: false,
        reason: `서버가 Add-on 목록을 알려 주지 않아 가져오지 않았습니다${addons.reason === undefined ? '.' : `: ${addons.reason}`}`,
      }
  }
}

/**
 * The Add-on list as it is when the button is pressed. Another manual read of
 * the list, from a second opener or the Add-ons refresh, supersedes this one,
 * which then answers with what it left behind: loading, or the list from
 * before the press marked stale. An answer that lands after an invalidation is
 * stale too. Either way the press joins the read that is current, or starts
 * one.
 */
async function readLaneAddonsAtPress(): Promise<Observed<LaneAddonsPayload>> {
  const read = await readLaneAddons('manual')
  const unsettled = read.kind === 'loading' || (read.kind === 'value' && read.stale)
  return unsettled ? readLaneAddons('mount') : read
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
      // studio imports nothing: every import creates a new project. The click
      // reads the Add-on list as it is now: a lane that restarted under a new
      // worker is not in a list read before it, and not every restart sends
      // the event that marks that read stale.
      const lane = activeMusicCapability()?.lane
      const studio: StudioAddress = lane === undefined
        ? { ok: false, reason: '실행 중인 Music Studio Lane 이 없어 가져오지 않았습니다.' }
        : studioAddressOf(await readLaneAddonsAtPress(), lane.instance_id)
      if (owner.signal.aborted || currentSessionEpoch() !== epoch) return
      if (!studio.ok) {
        setError(studio.reason)
        return
      }
      const address = studio.address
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
      navigate(musicStudioLink(address, result.id))
    } catch (e) {
      if (!owner.signal.aborted) setError(e instanceof Error ? e.message : String(e))
    } finally {
      if (flight.current === owner) {
        flight.current = null
        setOpening(false)
      }
    }
  }
  return html`<button type="button" className="btn-ghost btn-compact" disabled=${opening} onClick=${open}>
      ${label}
    </button>
    ${error && html`<span role="alert">${error}</span>`}`
}
