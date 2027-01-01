
(** Tool_task - Core task CRUD operations *)

type context = Tool_task_handlers.context = {
  config: Workspace_core.config;
  agent_name: string;
  sw: Eio.Switch.t option;
}

val handle_add_task :
  ?created_by:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  context ->
  Yojson.Safe.t ->
  Tool_result.result
val handle_batch_add_tasks :
  ?created_by:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  context ->
  Yojson.Safe.t ->
  Tool_result.result
val handle_claim : tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result
val handle_claim_next : tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result

(** On success with [expected_workspace], metadata includes [task_transition]
    with the checked workspace, task ID, action and the store's [noop] flag.
    Message text and submission evidence keep their original format. *)
val handle_transition :
  tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result

val dispatch :
  read_review:Task_verification_summary.reader ->
  context ->
  name:string ->
  args:Yojson.Safe.t ->
  Tool_result.result option

(** Keeper-model dispatch exposes verification evidence through the
    keeper-scoped task-list projection. *)
val dispatch_for_keeper :
  read_review:Task_verification_summary.reader ->
  created_by:string ->
  context ->
  name:string ->
  args:Yojson.Safe.t ->
  Tool_result.result option

(** [build_claim_observation_payload ~now ~agent_name ~task_id]
    builds the downstream collaboration-observation fragment for a successful
    [keeper_task_claim] write/readback result. MASC uses a central workspace
    store here, so CRDT-specific [logical_clock] and [convergence_delay_ms]
    are left null. *)
val build_claim_observation_payload :
  now:float ->
  agent_name:string ->
  task_id:string ->
  Yojson.Safe.t
