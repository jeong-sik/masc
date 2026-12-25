(** Summarizes what a request leaves out before it goes, so the request that
    goes carries the summary and not a gap. *)

type t

val create : Keeper_attempt_context.try_provider_ctx -> state:Keeper_attempt_state.attempt_state -> t

val carry :
  t ->
  range:Keeper_request_range.t ->
  compose:(unit -> (Keeper_request_view.request_view, Agent_core.Error.t) result) ->
  Agent_core.Types.message list ->
  (Keeper_request_view.request_view, Agent_core.Error.t) result
(** Composes the request, and composes it again when a new summary has to ride
    on it. The two causes: the size signal moved the turn's front, and a
    request that no Librarian state stands in for starts at the turn. *)
