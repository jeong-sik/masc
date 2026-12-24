(** Which lane candidate a turn with an image starts from. *)

val dedupe_runtimes_preserve_order : Runtime_instance.t list -> Runtime_instance.t list

val modality_reroute_candidates :
  now:float -> walk:Runtime_candidate_standing.walk_start -> deferred_runtime_lane:'a option ->
  first_candidate:Runtime_instance.t -> remaining_runtimes:Runtime_instance.t list ->
  Runtime_instance.t list

val attempt_runtimes_for_turn :
  media_walk:Runtime_instance.t list -> lane:Runtime_instance.t list -> Runtime_instance.t list

val lane_modality_reroute_decision :
  checkpoint_messages:Agent_core.Types.message list ->
  initial_messages:Agent_core.Types.message list ->
  goal_blocks:Agent_core.Types.content_block list -> first_candidate:Runtime_instance.t ->
  candidates:Runtime_instance.t list -> Runtime_instance.t Runtime_agent.reroute_decision

val log_modality_reroute :
  keeper_name:string -> assignment_id:string -> first_candidate_id:string ->
  Runtime_instance.t Runtime_agent.reroute_decision -> unit
