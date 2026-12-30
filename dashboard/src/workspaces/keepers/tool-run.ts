/** The tools whose calls the chat shows as the steps of a run. */

import { browserRun, mayBeBrowserRun } from './browser-run'
import { macRun, mayBeMacRun } from './mac-run'
import type { StepRun } from './step-run'

/** Whether a call was a run, or only its answer can tell. */
export function mayBeToolRun(name: string, input: unknown): boolean {
  return mayBeBrowserRun(name, input) || mayBeMacRun(name, input)
}

/** The run that a call and its answer record, each as JSON text or as the value it holds. */
export function toolRun(name: string, input: unknown, answer: unknown): StepRun | null {
  return browserRun(name, input, answer) ?? macRun(name, input, answer)
}
