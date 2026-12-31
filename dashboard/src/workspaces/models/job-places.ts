/** Where an internal job is looked after besides the Models screen, which says what model does it. */

import type { BilingualCopy } from '../../lib/copy'
import { jobRunsPath, ROUTE } from '../../routes/paths'
import { settingsPagePath, settingsSectionTitle } from '../settings/settings-catalog'

export interface JobPlaces {
  /** What it did. `null` for a job no single screen shows it of. */
  readonly did: string | null
  /** When it works and how much it reads, with the name the settings give that part. `null` where nothing is set. */
  readonly settings: { readonly name: BilingualCopy; readonly path: string } | null
}

/** The part of the settings a job goes by. The approval of tools is a section of the page on access, and so on. */
const settingsOf = (...[page, section]: Parameters<typeof settingsSectionTitle>): JobPlaces['settings'] =>
  ({ name: settingsSectionTitle(page, section), path: settingsPagePath(page, section) })

/**
 * The server keeps a record of each run for the jobs listed under `jobRunsPath`, and for neither job of the memory
 * (`Lane_run_identity.keeps_run_records`): what those did is in the memory they wrote.
 */
export function jobPlaces(id: string): JobPlaces {
  switch (id) {
    case 'librarian_exact':
    case 'verifier_exact':
    case 'candle_appraiser':
      return { did: jobRunsPath(id), settings: null }
    case 'hitl_auto_judge':
      return { did: jobRunsPath(id), settings: settingsOf('access', 'approval') }
    case 'board_attention_exact':
      return { did: jobRunsPath(id), settings: settingsOf('system_one', 'questions') }
    // Each Keeper has a memory of its own.
    case 'librarian_memory':
      return { did: null, settings: settingsOf('memory', 'made') }
    case 'workspace_memory_curator':
      return { did: ROUTE.knowledgeMemory, settings: null }
    // What it picked is in the tool call of the Keeper that asked.
    case 'workspace_memory_reader':
      return { did: null, settings: null }
    // An Add-on shows on its own screen what its jobs did.
    default:
      return { did: null, settings: null }
  }
}
