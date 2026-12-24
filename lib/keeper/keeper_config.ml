(** Keeper configuration — defaults and the shared readers. *)

let default_runtime_id () = Runtime.get_default_runtime_id ()

let validate_max_context_override_value value =
  if value > 0
  then Ok value
  else
    Error
      (Printf.sprintf
         "max_context_override must be positive (received %d)"
         value)
;;

include Keeper_config_text

(* How long a held tool call waits for an operator before the gate times it out
   (design D3, task-1665); [None] waits without an end. *)
let keeper_tool_approval_timeout_sec_opt () : float option =
  let secs = File_setting.(read approval_wait_sec) in
  if secs > 0.0 then Some secs else None

let keeper_batch_limit = Env_config_keeper.KeeperTurn.batch_limit

let keeper_unified_temperature = Env_config_keeper.KeeperTurn.temperature

let keeper_enable_thinking = Env_config_keeper.KeeperTurn.enable_thinking
