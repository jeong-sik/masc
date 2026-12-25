open Result.Syntax

type t =
  { used_percent : float
  ; resets_at : float option
  ; pay_as_you_go : bool
  }

let account_read_method = "_account/read"

(* Vibe 3.1.0 bounds its own billing request at three seconds. On a busy Mac
   the whole read took 5.5 seconds (2026-12-25). *)
let read_timeout_s = 20.0

(* Vibe's number for a compaction that failed ([vibe/acp/exceptions.py]). A
   compaction calls the model, and the number does not say why that call
   failed. *)
let compaction_failed_code = -31006

let leaves_the_cause_open code =
  match Runtime_acp_error.jsonrpc_code_of_int code with
  | Runtime_acp_error.Jsonrpc_internal_error -> true
  | Runtime_acp_error.Jsonrpc_other_code code -> Int.equal code compaction_failed_code
  | Runtime_acp_error.Jsonrpc_parse_error
  | Runtime_acp_error.Jsonrpc_invalid_request
  | Runtime_acp_error.Jsonrpc_method_not_found
  | Runtime_acp_error.Jsonrpc_invalid_params
  | Runtime_acp_error.Jsonrpc_server_error _
  | Runtime_acp_error.Jsonrpc_http_status _ -> false
;;

let whole_allowance_percent = 100.0

let spent { used_percent; resets_at = _; pay_as_you_go } =
  (not pay_as_you_go) && Float.compare used_percent whole_allowance_percent >= 0
;;

let of_budget fields =
  let* used_percent =
    match List.assoc_opt "usagePercentage" fields with
    | Some (`Float percent) -> Ok percent
    | Some (`Int percent) -> Ok (Float.of_int percent)
    | Some _ | None -> Error "budget.usagePercentage is not a number"
  in
  let* pay_as_you_go =
    match List.assoc_opt "paygEnabled" fields with
    | Some (`Bool enabled) -> Ok enabled
    | Some _ | None -> Error "budget.paygEnabled is not a boolean"
  in
  let* resets_at =
    match List.assoc_opt "resetAt" fields with
    | Some `Null | None -> Ok None
    | Some (`String raw) ->
      (match Time_codec.parse_rfc3339_whole_seconds raw with
       | Ok at -> Ok (Some at)
       | Error Time_codec.Invalid_rfc3339 ->
         Error "budget.resetAt is not an RFC 3339 timestamp")
    | Some _ -> Error "budget.resetAt is not a string"
  in
  Ok { used_percent; resets_at; pay_as_you_go }
;;

let of_account = function
  | `Assoc account ->
    (match List.assoc_opt "status" account, List.assoc_opt "budget" account with
     | Some (`String "ready"), (Some `Null | None) -> Ok None
     | Some (`String "ready"), Some (`Assoc budget) -> Result.map Option.some (of_budget budget)
     | Some (`String "ready"), Some _ -> Error "budget is not an object"
     | Some (`String status), _ -> Error ("Vibe could not read the account: " ^ status)
     | (Some _ | None), _ -> Error "status is not a string")
  | _ -> Error "the account is not an object"
;;
