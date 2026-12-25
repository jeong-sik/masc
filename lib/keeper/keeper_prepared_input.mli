(** What a turn prepared for its model, for the [context_injected] row of its
    runtime manifest. The digests name the prepared source. What a request
    carried, after the projection that knows its tools, is on the request's
    own record. *)

type t =
  { prompt_metrics : Keeper_agent_prompt_metrics.prompt_metrics
  ; decision : Yojson.Safe.t  (** The row's decision, without its payload role. *)
  }

val measure :
  base_system_prompt:string ->
  prompt:Keeper_run_prompt.turn_prompt_context ->
  input:Keeper_turn_input.t ->
  context_window:int ->
  skills:Skill_catalog_snapshot.t ->
  skill_diagnostics:Keeper_skill_catalog.projection_diagnostic list ->
  t
(** Computed as one job on the shared CPU executor. *)
