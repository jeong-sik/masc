(** What a request carried, for the ledger to count its answer against. *)

val of_request :
  Keeper_attempt_context.try_provider_ctx ->
  prefix_digest:string ->
  measure_message_bytes:(Agent_core.Types.message -> int) ->
  range:Keeper_request_range.t ->
  view:Keeper_request_view.request_view ->
  opening:Keeper_turn_input_limit.opening ->
  sent:Agent_core.Types.message list ->
  Keeper_carried_range.sent_request
(** [sent] is the request's messages after every projection; its bytes are
    counted there and its atoms in [view.carried]. *)
