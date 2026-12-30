// Room between a menu and the edge of the Studio.
const besideEdge = 8

// With an input focused, WebKit can focus the surrounding main on mouse
// down. Closing the menu then removes the button before mouse up and click.
export function closeOnFocusExit(host, close) {
  host.addEventListener('mousedown', event => {
    if (event.button !== 0 || event.defaultPrevented) return
    const button = event.target.closest('.ms-popover[open] button:not(:disabled)')
    if (!button) return
    event.preventDefault()
    button.focus({ preventScroll: true })
  })
  host.addEventListener('focusout', event => {
    if (event.relatedTarget && !host.contains(event.relatedTarget)) close()
  })
}

// A menu opens under its button. Where its button stands depends on the width of
// the page and of the letters, so one that would leave the Studio keeps to its edge.
function place(menu, root) {
  const panel = menu.querySelector(':scope > div')
  panel.style.left = panel.style.right = ''
  const page = root.getBoundingClientRect(), frame = panel.offsetParent?.getBoundingClientRect()
  // An open menu can be in a part of the page that is hidden.
  if (!page.width || !frame) return
  const box = panel.getBoundingClientRect(), left = page.left + besideEdge, right = page.right - besideEdge
  if (box.left >= left && box.right <= right) return
  const over = box.right > right
  panel.style.left = over ? 'auto' : left - frame.left + 'px'
  panel.style.right = over ? frame.right - right + 'px' : 'auto'
}

// Called once every menu has its own handler for opening, which fills it and so
// decides how wide it is. Turning a phone moves a menu that is open.
export function keepMenusInside(root) {
  const menus = [...root.querySelectorAll('.ms-popover')]
  for (const menu of menus) menu.addEventListener('toggle', () => { if (menu.open) place(menu, root) })
  const observer = new ResizeObserver(() => { for (const menu of menus) if (menu.open) place(menu, root) })
  observer.observe(root)
  return () => observer.disconnect()
}
