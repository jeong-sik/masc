/** Group and patch ids both use Patchbay_first_class.validate_slug on the server. */
const PATCH_SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
export const PATCH_SLUG_MAX_LEN = 64

export function validatePatchSlug(raw: string): boolean {
  return raw.length > 0 && raw.length <= PATCH_SLUG_MAX_LEN && PATCH_SLUG_RE.test(raw)
}
