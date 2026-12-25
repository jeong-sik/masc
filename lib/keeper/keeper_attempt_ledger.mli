(** Writes the provider's token count of each answered request into the ledger
    of the request it counted (RFC keeper-context-window-in-tokens). *)

val hooks :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  Agent_core.Hooks.hooks
(** One line per answer. The rollover watch hears the count before the
    answer's tools run. The hooks always continue: they neither delay nor
    decide what the turn's own hooks do. *)
