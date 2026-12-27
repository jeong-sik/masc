/** The groups the rack draws: the workspace's own, with the ones a preset or a walkthrough needs beside them. */

import { useMemo } from 'react'
import type { PatchbayGroup, PatchbayPatch } from '../../patchbay/patchbay-model'
import { buildPresetPreviewGroups } from './patchbay-presets'
import type { RackSandbox } from './patchbay-rack-sandbox'
import { buildWalkthroughSandboxGroups, missingWalkthroughGroupIds } from './patchbay-walkthrough'

const NO_IDS: readonly string[] = []

export function useRackGroups(sandbox: RackSandbox, liveGroups: readonly PatchbayGroup[], draft: PatchbayPatch | null) {
  const { preset, walkthrough } = sandbox
  // A template update changes the practice example immediately. The ordinary
  // editor keeps its own draft, including the groups that draft still needs.
  const inPreset = useMemo(
    () => (preset !== null ? buildPresetPreviewGroups(preset, liveGroups, draft?.cables) : null),
    [preset, liveGroups, draft?.cables],
  )
  const inWalkthrough = useMemo(
    () => (walkthrough !== null ? buildWalkthroughSandboxGroups(walkthrough, liveGroups) : null),
    [walkthrough, liveGroups],
  )
  // 「연습 패치 남기기」 is off while a group is missing: a patch kept without its groups is saved
  // but reaches no one, and the rack stops drawing cables to a group it does not have.
  const missingGroupIds = useMemo(
    () => (walkthrough !== null ? missingWalkthroughGroupIds(draft, liveGroups) : NO_IDS),
    [walkthrough, draft, liveGroups],
  )
  const drawn = inPreset ?? inWalkthrough
  return {
    groups: drawn?.groups ?? liveGroups,
    /** The part each group plays in the preset or the walkthrough. */
    roleByGroupId: drawn?.roleByGroupId ?? null,
    /** The groups the workspace does not have. */
    previewOnlyGroupIds: drawn?.previewOnlyGroupIds,
    missingGroupIds,
  }
}
