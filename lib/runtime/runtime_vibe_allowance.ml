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

let reset_at fields =
  match List.assoc_opt "resetAt" fields with
  | Some `Null | None -> Ok None
  | Some (`String raw) ->
    (match Time_codec.parse_rfc3339_whole_seconds raw with
     | Ok at -> Ok (Some at)
     | Error Time_codec.Invalid_rfc3339 -> Error "resetAt is not an RFC 3339 timestamp")
  | Some _ -> Error "resetAt is not a string"
;;

type named_cause =
  | Allowance_spent of { resets_at : float option }
  | Not_named
  | Another_cause

(* The [reason] in the data of Vibe's [UsageLimitError]
   ([vibe/acp/exceptions.py], from 3.2.0). Its number is also the one of a rate
   limit, which has no reason. *)
let spent_allowance_reason = "usage_limit"

let says_the_allowance_is_spent fields =
  match List.assoc_opt "reason" fields with
  | Some (`String reason) -> String.equal reason spent_allowance_reason
  | Some _ | None -> false
;;

(* Vibe's number for a compaction that failed. A compaction calls the model,
   and the number does not say why that call failed. *)
let compaction_failed_code = -31006

let named_cause ~code ~data =
  match data with
  | Some (`Assoc fields) when says_the_allowance_is_spent fields ->
    (* A date in another form is no date: the account has it too. *)
    Allowance_spent { resets_at = Result.value (reset_at fields) ~default:None }
  | Some _ | None ->
    (match Runtime_acp_error.jsonrpc_code_of_int code with
     | Runtime_acp_error.Jsonrpc_internal_error -> Not_named
     | Runtime_acp_error.Jsonrpc_other_code code when Int.equal code compaction_failed_code ->
       Not_named
     | Runtime_acp_error.Jsonrpc_other_code _
     | Runtime_acp_error.Jsonrpc_parse_error
     | Runtime_acp_error.Jsonrpc_invalid_request
     | Runtime_acp_error.Jsonrpc_method_not_found
     | Runtime_acp_error.Jsonrpc_invalid_params
     | Runtime_acp_error.Jsonrpc_server_error _
     | Runtime_acp_error.Jsonrpc_http_status _ -> Another_cause)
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
  let* resets_at = Result.map_error (fun detail -> "budget." ^ detail) (reset_at fields) in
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
