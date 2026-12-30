export function bindingReply(
  connector: string,
  action: 'bind' | 'unbind',
  target: { target_id: string; keeper_name: string; target_kind?: 'channel' | 'server';
            trigger?: string | null; unmentioned?: string },
) {
  const { target_id, keeper_name, target_kind = 'channel' } = target
  const identity = { target_kind, target_id, keeper_name }
  const stance = { trigger: target.trigger ?? null, unmentioned: target.unmentioned ?? 'passive' }
  return {
    channel: connector,
    binding_change: {
      state: 'committed', action, connector, ...identity,
      ...(connector === 'discord' && action === 'bind' ? stance : {}),
    },
    binding_source: 'persisted',
    binding_store_read_ok: true,
    binding_store_error: '',
    configured_bindings: action === 'bind' && target_kind === 'channel' ? [{ channel_id: target_id, keeper_name }] : [],
    ...(connector === 'discord' ? { configured_targets: action === 'bind' ? [{ ...identity, ...stance }] : [] } : {}),
    status: 'connected',
    error: '',
  }
}
