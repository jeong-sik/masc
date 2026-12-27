(** Keeper configuration — defaults and the shared readers. *)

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

(* A Patchbay question for a person needs a finite deadline to wait in
   chat. The unbounded setting leaves it in the Gate queue. *)
let keeper_tool_approval_timeout_sec_opt () : float option =
  let secs = File_setting.(read approval_wait_sec) in
  if Float.is_finite secs && secs > 0.0 then Some secs else None

let keeper_batch_limit = Env_config_keeper.KeeperTurn.batch_limit

let keeper_unified_temperature = Env_config_keeper.KeeperTurn.temperature

let keeper_enable_thinking = Env_config_keeper.KeeperTurn.enable_thinking
