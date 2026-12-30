/** The per-response style nonce from the dashboard head. The dev server
 * and tests can serve a page without this policy or its meta element. */
export function readDashboardStyleNonce(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
): string | undefined {
  const meta = doc?.querySelector<HTMLMetaElement>('meta[property="csp-nonce"]')
  if (!meta) return undefined
  // Browsers hide the attribute under CSP but retain the property.
  return meta.nonce || meta.getAttribute('nonce') || undefined
}
