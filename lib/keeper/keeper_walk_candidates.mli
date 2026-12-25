(** Which runtimes one dispatch may call, and in what order. *)

type t = private
  { in_order : Keeper_lane_walk.runtime_attempt_candidate list  (** Never empty. *)
  ; walk : Runtime_lane.walk option
        (** Tells the assignment's own candidates from spare ones. *)
  ; member_of : string -> Keeper_walk_order.resumed_member
        (** What a candidate is to the chain of turns a resumed walk belongs to.
            In any other walk every candidate is untried. *)
  ; image_reroute : string option
        (** Why a turn with an image does not start on the lane's head. *)
  }

val choose :
  keeper_name:string ->
  walk_owner:Keeper_walk_owner.walk_owner ->
  output_contract:Keeper_attempt_admission.output_contract ->
  native_runtime:string option ->
  continuation_runtime_id:string option ->
  resumed:Keeper_walk_order.deferred_runtime_lane option ->
  consume_resumed:(unit -> unit) ->
  model_choice:Keeper_model_choice.t option ->
  checkpoint_messages:Agent_core.Types.message list ->
  initial_messages:Agent_core.Types.message list ->
  goal_blocks:Agent_core.Types.content_block list ->
  string ->
  (t, Agent_core.Error.t) result
(** For a lane or a runtime by this id. A lane shadows a runtime of its name.

    [native_runtime] ran the native execution this turn goes on with, and comes
    first. A verifier calls its one runtime. A [resumed] walk keeps the order it
    had when the turn before left it. Any other walk takes the declared order,
    with a candidate whose account rests put behind the rest.

    [continuation_runtime_id] holds the official client session this turn goes
    on in. No other runtime can take it, so it is the only candidate.

    [consume_resumed] is called when the walk does not start on its head: the
    runtime is gone, or it is not the one that holds the session. *)

val spare_entry : t -> attempted:string list -> string -> Keeper_lane_walk.spare_entry option
(** Why the walk comes to this candidate, when it is a spare one. *)
