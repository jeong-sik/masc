// Use on text-only labels. Replacing the text node on every clock tick or
// cursor move can invalidate selectors in the entire surrounding dashboard.
export function writeLabel(element, text) {
  const node = element.firstChild
  if (!node) {
    if (text !== '') element.append(text)
  } else if (node.data !== text) node.data = text
}
