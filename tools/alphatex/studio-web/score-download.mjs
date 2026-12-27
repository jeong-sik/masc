// Let the browser acquire the blob before releasing the temporary URL.
export function downloadBlob(file, name) {
  const anchor = document.createElement('a')
  const url = URL.createObjectURL(file)
  try {
    anchor.href = url
    anchor.download = name.replace(/[\u0000-\u001f/\\]/gu, '-')
    anchor.click()
  } finally {
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
}
