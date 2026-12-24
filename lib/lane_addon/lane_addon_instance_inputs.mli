(** What one instance reads from another: which entry depends on which, the output it may read, and the wakes a new output causes. *)

val status_coverage : Lane_addon_instance.entry -> Lane_addon_types.coverage

val tells_a_failure : Lane_addon_instance.entry -> bool

val depends_on :
  consumer:Lane_addon_instance.entry -> producer:Lane_addon_instance.entry -> bool

val resolve_machine_output :
  Lane_addon_instance.manager -> consumer_id:Set.Make(String).elt -> Machine_lane.t ->
  (Lane_addon_sources.machine_output, string) result

val resolve_lane_output :
  Lane_addon_instance.manager -> access:Lane_addon_sources.access ->
  visibility:Lane_addon_visibility.visibility -> shared_storage:bool -> run_id:string ->
  installation_id:string -> (Lane_addon_sources.lane_output, string) result

val wake_dependents : Lane_addon_instance.manager -> Lane_addon_instance.entry -> unit

val resume_captures : Lane_addon_instance.manager -> Lane_addon_instance.entry -> unit

val finish_tool_call : Lane_addon_instance.manager -> Lane_addon_instance.entry -> int -> unit
