module Command = Keeper_command_result

type t = {
  command_result : Command.t;
  ok : bool;
  status : Yojson.Safe.t;
  timeout_fields : (string * Yojson.Safe.t) list;
}

let of_completion ~completion ~timeout_budget =
  let command_result = Command.of_completion ~completion ~timeout_budget in
  let ok, status, timeout_fields =
    match command_result with
    | Process status -> status = Unix.WEXITED 0, Exec_core.process_status_to_json status, []
    | Timed_out budget ->
      ( false
      , Exec_core.process_status_to_json (Masc_exec.Exec_dispatch.process_status completion)
      , [ "timeout", `Assoc (Command.timeout_fields budget) ] )
    | Unknown | Effect_unknown | Started _ ->
      false, `Assoc [ "outcome", `String "unknown" ], []
  in
  { command_result; ok; status; timeout_fields }
;;
