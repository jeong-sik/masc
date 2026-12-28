export function makeOption(text, value) {
  const node = document.createElement('option')
  node.textContent = text
  node.value = String(value)
  return node
}
