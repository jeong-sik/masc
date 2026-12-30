/** A locally completed disconnect. Revocation and receipt writes can fail afterwards. */
export function detachment(
  keeper: string, provider: string, account = 'default', revocation: unknown = { kind: 'not_asked' },
) {
  return {
    keeper, provider, account, provider_label: provider, at: 123,
    login_kept_here: true,
    deleted: { refresh_token: true, tool_catalog: true, use_of_shared_login: false },
    cleared_env: ['SERVICE_ACCESS', 'SERVICE_EXPIRY'],
    receipt_status: 'recorded', registration_reset: 'cleared', revocation,
  }
}
