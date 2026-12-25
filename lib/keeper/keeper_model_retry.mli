(** Goes on with a running turn on another model of the same account.

    When a model fails after the turn saved its tool results, the rest of the
    turn can go to a sibling model without starting over. Only one sibling is
    offered in an attempt, and only one that takes the same request: the same
    endpoint, no content that belongs to the first model, and the same tools. *)

type t

val create :
  walk_owner:Keeper_walk_owner.walk_owner ->
  tool_requirement:Keeper_required_tools.t ->
  candidates:Keeper_lane_walk.runtime_attempt_candidate list ->
  attempted:string list ref ->
  temperature_of:(Runtime_instance.t -> float option) ->
  on_start:(Runtime_instance.t -> unit) ->
  Runtime_instance.t ->
  t
(** [attempted] holds the runtimes the walk has called. A sibling joins it when
    its request goes out, and [on_start] hears of it then. *)

val failover : t -> Agent_core.Agent.Advanced.model_retry_failover
val started : t -> unit
(** The request to the offered sibling is going out. *)

val answered_by : t -> Runtime_instance.t
(** The runtime that answered last. *)
