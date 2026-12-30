import { act, fireEvent, within } from '@testing-library/react'
import { rereadMountedViews } from '../core/observer'
import { navigate } from '../routes/router'

// The Curator answers independently of the World and its GraphQL change log.
export const CURATOR_PATH = '/api/v1/dashboard/workspace-memory-curator'

export function isCuratorStatus(input: RequestInfo | URL) {
  const url = input instanceof Request ? input.url : String(input)
  return new URL(url, window.location.origin).pathname === CURATOR_PATH
}

/** Include the reads triggered by the interaction in React's update.
 * Tests that hold back a response release it in a separate interaction. */
export async function openMemoryDetails(container: HTMLElement) {
  const details = await within(container).findByRole('button', { name: '관계와 상세' })
  await act(async () => { fireEvent.click(details) })
}

export async function reconnectMemoryTab() {
  await act(async () => { rereadMountedViews() })
}

export async function navigateMemory(path: string) {
  await act(async () => { navigate(path) })
}
