function authority(text: string) {
  const parts = /^(\[[0-9a-f:.]+\]|[a-z0-9._~!$&'()*+,;=%-]+)(?::(\d+))?$/i.exec(text)
  if (!parts || (parts[2] && Number(parts[2]) > 65535)) return false
  if (text.startsWith('[')) {
    // URL validates only the already isolated IP literal. Passing the full
    // input to URL would turn an empty authority into a different address.
    try { new URL('https://' + text) } catch { return false }
  }
  return true
}

export function validMcpUri(value: string) {
  const parts = /^([a-z][a-z0-9+.-]*):(?:(\/\/)([^/?#]*))?([^?#]*)(?:\?([^#]*))?(?:#([^#]*))?$/i.exec(value)
  if (!parts || /\s|%(?![0-9A-Fa-f]{2})/.test(value)) return false
  if (parts[3] ? !authority(parts[3]) : /^https?$/i.test(parts[1]!) || !parts[4]) return false
  return !/[^a-z0-9._~!$&'()*+,;=:@/?%-]/i.test(parts.slice(4).join(''))
}
