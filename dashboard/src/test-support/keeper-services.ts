import { fireEvent, within } from '@testing-library/react'

/** Picks a service in a Keeper's settings: from the list, or from the services that can be added. */
export async function openService(root: HTMLElement, label: string): Promise<void> {
  const named = (role: 'region' | 'list', name: string) => within(root).findByRole(role, { name })
  const rowOf = (place: HTMLElement) => within(place).queryAllByRole('button').find(button => button.textContent?.includes(label))
  const list = await named('region', '서비스 목록')
  const listed = rowOf(list)
  if (listed) {
    fireEvent.click(listed)
    return
  }
  fireEvent.click(within(list).getByRole('button', { name: /서비스 추가/ }))
  const offered = rowOf(await named('list', '추가할 서비스'))
  if (!offered) throw new Error(`no service ${label} to add`)
  fireEvent.click(offered)
}
