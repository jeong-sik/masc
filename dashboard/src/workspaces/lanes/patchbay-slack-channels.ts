/**
 * The channels each Keeper's own Slack app is in, for owner mentions and guest mention lists.
 *
 * The server keeps the names each app learned and answers them to the operator only
 * (`Query.gateSlackAppChannels`). Anyone else sends no request and reads the channel ids.
 */

import { useEffect, useMemo, useState } from 'react'
import { fetchSlackAppChannelsGql, type GateConnectorNameMapping } from '../../api/gate-connectors-read'
import { authSession, canAccessAdmin, isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { ChannelNames } from '../../patchbay/patchbay-channel-filter'
import { writerDraft } from '../../patchbay/patchbay-writer-filter'
import { parseOutJack, type PatchbayCable } from '../../patchbay/patchbay-model'

export type SlackAppChannels =
  | { readonly kind: 'ready'; readonly channels: readonly GateConnectorNameMapping[] }
  | { readonly kind: 'failed' }

/** By Keeper name. A Keeper whose list was not asked for, or has not come yet, is absent. */
type SlackChannelsByKeeper = ReadonlyMap<string, SlackAppChannels>

const NOT_READ: SlackChannelsByKeeper = new Map()
const BETWEEN_NAMES = '\n'

type ChannelCable = Pick<PatchbayCable, 'fromJack'> & Partial<Pick<PatchbayCable, 'whenFilter'>>

/** Fetch only where the cable actually has a channel selection to edit or show. */
export function slackChannelKeeper(cable: ChannelCable): string | null {
  const from = parseOutJack(cable.fromJack)
  if (from?.owner.kind !== 'keeper') return null
  if (from.port.kind === 'owner_mention') return from.owner.name
  return from.port.kind === 'connector_message' && writerDraft(cable.whenFilter ?? '').mentions !== null
    ? from.owner.name : null
}

export function useSlackAppChannels(cables: readonly ChannelCable[]): SlackChannelsByKeeper {
  return useChannelLists(cables.map(slackChannelKeeper))
}

/** A drop asks for channels before there is a cable to read. */
export function useSlackChannelsForDrop(keeper: string | null): SlackAppChannels | undefined {
  const lists = useChannelLists([keeper])
  return keeper === null ? undefined : lists.get(keeper)
}

function useChannelLists(names: readonly (string | null)[]): SlackChannelsByKeeper {
  const epoch = sessionEpoch.value
  const keepers = canAccessAdmin(authSession.value)
    ? [...new Set(names)].filter((name) => name !== null).sort().join(BETWEEN_NAMES)
    : ''
  // Returning to the same set of Keepers after changing the selection is a
  // new read. A late page from the previous selection must not fill it in.
  const request = useMemo(() => ({ epoch, keepers }), [epoch, keepers])
  const [read, setRead] = useState<{ request: typeof request; byKeeper: SlackChannelsByKeeper } | null>(null)
  useEffect(() => {
    if (request.keepers === '') return undefined
    const controller = new AbortController()
    const lists = new Map<string, SlackAppChannels>()
    for (const name of request.keepers.split(BETWEEN_NAMES)) {
      const publish = (list: SlackAppChannels) => {
        if (controller.signal.aborted || !isEpochCurrent(request.epoch)) return
        lists.set(name, list)
        setRead({ request, byKeeper: new Map(lists) })
      }
      void fetchSlackAppChannelsGql(name, { signal: controller.signal }).then(
        (res) => publish(res.ok ? { kind: 'ready', channels: res.value } : { kind: 'failed' }),
        () => publish({ kind: 'failed' }),
      )
    }
    return () => controller.abort()
  }, [request])
  return read?.request === request ? read.byKeeper : NOT_READ
}

export type ChannelNamesForCable = (cable: ChannelCable) => ChannelNames

const NO_NAMES: ChannelNames = new Map()

/** A channel id identifies a conversation within one Slack team. The cable's
 *  Keeper determines the app whose channel list can name that conversation. */
export function slackChannelNames(byKeeper: SlackChannelsByKeeper): ChannelNamesForCable {
  const names = new Map<string, ChannelNames>()
  for (const [keeper, list] of byKeeper) {
    if (list.kind === 'ready') names.set(keeper, new Map(list.channels.map(({ id, name }) => [id, name] as const)))
  }
  return (cable) => {
    const keeper = slackChannelKeeper(cable)
    return keeper === null ? NO_NAMES : names.get(keeper) ?? NO_NAMES
  }
}
