module Dispatch = Masc_exec.Exec_dispatch

type t = {
  completion : Dispatch.completion;
  timeout_budget : Keeper_tool_execute_input.timeout_budget;
  ok : bool;
  status : Yojson.Safe.t;
  timeout_fields : (string * Yojson.Safe.t) list;
}

let of_completion ~completion ~timeout_budget =
  let ok, status, timeout_fields =
    match Dispatch.command_status completion with
    | Ok status -> status = Unix.WEXITED 0, Exec_core.process_status_to_json status, []
    | Error _ when Dispatch.timed_out completion ->
      let seconds, source =
        match timeout_budget with
        | Keeper_tool_execute_input.Default seconds -> seconds, "default"
        | Keeper_tool_execute_input.Named_by_caller seconds -> seconds, "timeout_sec"
      in
      ( false
      , Exec_core.process_status_to_json (Dispatch.process_status completion)
      , [ "timeout", `Assoc [ "limit_sec", `Float seconds; "source", `String source ] ] )
    | Error _ -> false, `Assoc [ "outcome", `String "unknown" ], []
  in
  { completion; timeout_budget; ok; status; timeout_fields }
;;
