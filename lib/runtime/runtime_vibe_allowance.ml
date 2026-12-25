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
    (match List.assoc_opt "budget" account with
     | Some `Null | None -> Ok None
     | Some (`Assoc budget) -> Result.map Option.some (of_budget budget)
     | Some _ -> Error "budget is not an object")
  | _ -> Error "the account is not an object"
;;
