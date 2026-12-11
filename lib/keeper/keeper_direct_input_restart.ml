open Result.Syntax
module Owner = Keeper_owner_registry
module Semantic = Keeper_semantic_execution

let owner_result result = Result.map_error Owner.command_error_to_string result

let begin_ ~base_path ~keeper_name ~operation_id =
  Owner.begin_direct_input_restart ~base_path ~keeper_name ~operation_id
  |> owner_result
  |> Result.map (function
    | None -> 0
    | Some (restart : Semantic.input_restart) -> restart.Semantic.attempt)

let admits ~restarts_so_far =
  restarts_so_far < Env_config_keeper.KeeperKeepalive.stall_retry_max ()

let defer ~base_path ~keeper_name ~operation_id ~restarts_so_far ~now =
  let interval_sec = Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec () in
  let* restart = Semantic.input_restart ~attempt:(restarts_so_far + 1)
      ~earliest_start:(now +. interval_sec) in
  let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner_result in
  match operation with
  | None -> Error "direct operation disappeared before its input restart commit"
  | Some operation ->
    Owner.defer_direct_input_restart ~base_path ~keeper_name ~operation_id
      ~execution_digest:operation.execution_digest ~restart
    |> owner_result
    |> Result.map (fun (_ : Keeper_chat_operation.t) -> ())
