(** What a turn writes once its run is over, and the result it hands back. *)

val record_errored_official_turn :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  turn_ref:Ids.Turn_ref.t ->
  session:Keeper_types.session_context ->
  tool_observations:Keeper_agent_result.tool_call_detail list ->
  unit
(** A turn an official client failed. {!finalize} never sees it, yet its input
    is already part of the history and its tools may already have acted. *)

val finalize :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  turn_ref:Ids.Turn_ref.t ->
  turn_in_history:Ids.Turn_id.t option ->
  session:Keeper_types.session_context ->
  append_manifest:Keeper_agent_run_turn_helpers.append_manifest_fn ->
  acc:Keeper_run_tools_hook_accumulator.hook_accumulator ->
  checkpoints:Keeper_turn_checkpoint.t ->
  turn_log:Keeper_turn_log_turn.t ->
  history_messages:Agent_core.Types.message list ->
  history_assistant_source:Keeper_types_support.history_source ->
  prompt_metrics:Keeper_agent_prompt_metrics.prompt_metrics ->
  attribution:Keeper_agent_prompt_metrics.ctx_attribution ->
  completion:Keeper_execution_receipt.completion_contract_result ->
  user_message:string ->
  input_speaker:Keeper_input_speaker.t ->
  reply:Keeper_turn_reply.t ->
  Keeper_turn_driver.named_run_result ->
  (Keeper_agent_result.run_result, Agent_core.Error.t) result
(** In order: the assistant's line in the history, the closing checkpoint, the
    canonical turn, an official client's tool calls and its ledger line, and
    the post-turn memory pass. A checkpoint that cannot be saved is the turn's
    error, and nothing after it runs. *)
