(** What an attempt says about the requests it composes. A turn makes dozens
    of them, so what stays true for the rest of the attempt is said once. *)

type t

val create :
  Keeper_attempt_context.try_provider_ctx ->
  reserved_bytes:int ->
  measure_message_bytes:(Agent_core.Types.message -> int) ->
  reader_available:bool ->
  arguments_by_reference:bool ->
  finished_turn_results:Keeper_carried_range.finished_turn_results ->
  t
(** Says how this attempt sends earlier turns. *)

val bodies_not_stored : t -> count:int -> unit
(** This many tool results went whole because the blob store refused them. *)

val composed :
  t ->
  messages:Agent_core.Types.message list ->
  current_turn_results:Keeper_carried_range.current_turn_results ->
  range:Keeper_request_range.reader ->
  Keeper_request_view.request_view ->
  unit
(** What was chosen for one request, before it is sent. *)
