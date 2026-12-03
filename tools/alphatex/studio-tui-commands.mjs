import { readFile } from 'node:fs/promises'
import { basename } from 'node:path'
import { CubaseProjectError, inspectCubaseProject } from './studio-web/cubase-project.mjs'
import { studioCommand } from './studio-command.mjs'
import { recordStudioDiagnostic } from './studio-diagnostics.mjs'

// Finish the optional write before the caller releases its project root.
async function record(projectRoot, event, outcome, reason) {
  if (projectRoot) await recordStudioDiagnostic(projectRoot, 'tui', event, outcome, reason).catch(() => {})
}

export async function readStudioCpr(projectRoot, path, signal) {
  let bytes
  try {
    bytes = await readFile(path, { signal })
  } catch (error) {
    if (!signal?.aborted) await record(projectRoot, 'cpr_open', 'error', 'read_failed')
    throw error
  }
  signal?.throwIfAborted()
  let info
  try {
    info = inspectCubaseProject(bytes, basename(path))
  } catch (error) {
    await record(projectRoot, 'cpr_open', 'error', error instanceof CubaseProjectError ? error.code : 'unreadable_layout')
    throw error
  }
  if (info.trackListComplete) await record(projectRoot, 'cpr_open', 'ok', 'inspected')
  else await record(projectRoot, 'cpr_open', 'partial', 'partial_tracks')
  return info
}

export async function saveStudioFromTui(projectRoot, request) {
  let saved
  try {
    saved = await studioCommand(projectRoot, request)
  } catch (error) {
    if (error.studioCode === 'conflict' && error.studioSaveDisposition !== 'unconfirmed') await record(projectRoot, 'project_save', 'error', 'conflict')
    else if (error.studioSaveDisposition === 'rejected') await record(projectRoot, 'project_save', 'error', 'save_rejected')
    else await record(projectRoot, 'project_save', 'outcome_unknown', 'receipt_unconfirmed')
    throw error
  }
  await record(projectRoot, 'project_save', 'ok', 'saved')
  return saved
}
