import { useEffect, useState } from 'react'

const palette = [
  'data-theme',
  'data-theme-preset',
  'data-dashboard-look',
  'data-dashboard-look-loading',
  'data-local-palette',
  'data-contrast',
  'data-accent',
]
const documentStyle = [...palette, 'style']

/** Canvas, exported SVG and sandboxed documents copy colours from CSS.
 * System contrast can hide and restore a picture without changing the preset. */
export function useThemeRevision(scope: 'palette' | 'document' = 'palette'): number {
  const [revision, setRevision] = useState(0)
  useEffect(() => {
    if (typeof MutationObserver === 'undefined' || typeof document === 'undefined') return
    const observer = new MutationObserver(() => setRevision(value => value + 1))
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: scope === 'document' ? documentStyle : palette,
    })
    return () => observer.disconnect()
  }, [scope])
  return revision
}
