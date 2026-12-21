(** Provider-reported usage windows.  See the [.mli] for the contract. *)

include Runtime_provider_usage_types
module Observations = Runtime_provider_usage_observations

type decode_error =
  | Expected_object of { path : string }
  | Missing_field of { path : string }
  | Wrong_type of
      { path : string
      ; expected : string
      }
  | Unexpected_value of
      { path : string
      ; expected : string
      }
  | Not_successful of
      { path : string
      ; message : string option
      }
  | Not_stated of
      { path : string
      ; reason : string option
      }
  | Duplicate_window of
      { path : string
      ; limit_id : string option
      ; kind : window_kind
      }

let window_kind_to_string = function
  | Five_hour -> "5h"
  | Seven_day -> "7d"
  | Duration_minutes minutes -> Printf.sprintf "%d minutes" (Positive_minutes.to_int minutes)
  | Provider_label label -> Printf.sprintf "label %S" label
;;

let decode_error_to_string = function
  | Expected_object { path } -> Printf.sprintf "%s must be an object" path
  | Missing_field { path } -> Printf.sprintf "%s is missing" path
  | Wrong_type { path; expected } -> Printf.sprintf "%s must be %s" path expected
  | Unexpected_value { path; expected } -> Printf.sprintf "%s must be %s" path expected
  | Not_successful { path; message = Some message } ->
    Printf.sprintf "%s is not true: %s" path message
  | Not_successful { path; message = None } -> Printf.sprintf "%s is not true" path
  | Not_stated { path; reason = Some reason } ->
    Printf.sprintf "%s is not stated: %s" path reason
  | Not_stated { path; reason = None } -> Printf.sprintf "%s is not stated" path
  | Duplicate_window { path; limit_id = Some limit_id; kind } ->
    Printf.sprintf
      "%s states the window (limit %s, %s) twice"
      path
      limit_id
      (window_kind_to_string kind)
  | Duplicate_window { path; limit_id = None; kind } ->
    Printf.sprintf "%s states the window (%s) twice" path (window_kind_to_string kind)
;;

let window_role_to_string = function
  | Gates_model_calls -> "gates_model_calls"
  | Counts_other_use -> "counts_other_use"
  | Unclassified_limit -> "unclassified_limit"
;;

let source_to_string = function
  | Claude_code_rate_limit_event -> "claude_code.rate_limit_event"
  | Codex_account_rate_limits_updated -> "codex.account_rate_limits_updated"
  | Codex_account_rate_limits_read -> "codex.account_rate_limits_read"
  | Openrouter_key_read -> "openrouter.key"
  | Openrouter_credits_read -> "openrouter.credits"
  | Zai_quota_limit_read -> "zai.quota_limit"
  | Kimi_coding_usages_read -> "kimi_coding.usages"
  | Ollama_balance_read -> "ollama.balance"
  | Deepseek_balance_read -> "deepseek.balance"
  | Antigravity_usage_read -> "antigravity.usage"
  | Muse_usage_read -> "muse.usage"
  | Opencode_go_usage_read -> "opencode_go.usage"
;;

(* The inverses of the two word functions above, for a reader of rows those
   functions wrote. A word neither wrote is [None]. *)
let window_role_of_string = function
  | "gates_model_calls" -> Some Gates_model_calls
  | "counts_other_use" -> Some Counts_other_use
  | "unclassified_limit" -> Some Unclassified_limit
  | _ -> None
;;

let source_of_string = function
  | "claude_code.rate_limit_event" -> Some Claude_code_rate_limit_event
  | "codex.account_rate_limits_updated" -> Some Codex_account_rate_limits_updated
  | "codex.account_rate_limits_read" -> Some Codex_account_rate_limits_read
  | "openrouter.key" -> Some Openrouter_key_read
  | "openrouter.credits" -> Some Openrouter_credits_read
  | "zai.quota_limit" -> Some Zai_quota_limit_read
  | "kimi_coding.usages" -> Some Kimi_coding_usages_read
  | "ollama.balance" -> Some Ollama_balance_read
  | "deepseek.balance" -> Some Deepseek_balance_read
  | "antigravity.usage" -> Some Antigravity_usage_read
  | "muse.usage" -> Some Muse_usage_read
  | "opencode_go.usage" -> Some Opencode_go_usage_read
  | _ -> None
;;

(* The fields a utilization is written with, in the stored history rows and
   in the windows of [/api/v1/runtime/accounts] alike. *)
let utilization_fields : utilization -> (string * Yojson.Safe.t) list = function
  | Fraction value -> [ "unit", `String "fraction"; "value", `Float value ]
  | Percent value -> [ "unit", `String "percent"; "value", `Int value ]
  | Usd { used; limit } ->
    [ "unit", `String "usd"
    ; "value", `Float used
    ; "limit", Option.fold ~none:`Null ~some:(fun limit -> `Float limit) limit
    ]
  | Credit_balance { currency; total; remaining } ->
    [ "unit", `String "credit_balance"
    ; "currency", `String currency
    ; "total", Option.fold ~none:`Null ~some:(fun total -> `Float total) total
    ; "remaining", `Float remaining
    ]
  | Credit_unlimited -> [ "unit", `String "credit_unlimited" ]
  | Credit_overage { in_use } ->
    [ "unit", `String "credit_overage"; "in_use", `Bool in_use ]
  | Credit_retracted -> [ "unit", `String "credit_retracted" ]
;;

open Result.Syntax

let fields_at ~path = function
  | `Assoc fields -> Ok fields
  | _ -> Error (Expected_object { path })
;;

let member_path path name = path ^ "." ^ name

let required ~path name fields =
  match List.assoc_opt name fields with
  | Some json -> Ok json
  | None -> Error (Missing_field { path = member_path path name })
;;

(* Absent and null both mean the provider stated no value. *)
let optional_int ~path name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some _ -> Error (Wrong_type { path = member_path path name; expected = "an integer or null" })
;;

let optional_string ~path name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some _ -> Error (Wrong_type { path = member_path path name; expected = "a string or null" })
;;

let map_result f items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      let* value = f item in
      loop (value :: acc) rest
  in
  loop [] items
;;

(* Claude Code names the windows by key.  Only the two keys observed on the
   wire have names here; anything else keeps the provider's own label. *)
let claude_window_kind = function
  | "five_hour" -> Five_hour
  | "seven_day" -> Seven_day
  | label -> Provider_label label
;;

let claude_window ~path (key, json) =
  let path = member_path path key in
  let* fields = fields_at ~path json in
  let* utilization =
    let* value = required ~path "utilization" fields in
    match value with
    | `Float fraction -> Ok (Fraction fraction)
    | `Int whole -> Ok (Fraction (Float.of_int whole))
    | _ ->
      Error (Wrong_type { path = member_path path "utilization"; expected = "a number" })
  in
  let* resets_at = optional_int ~path "resetsAt" fields in
  Ok
    { limit_id = None
    ; model_group = None
    ; kind = claude_window_kind key
    ; role = Gates_model_calls
    ; utilization
    ; resets_at
    }
;;

let claude_overage_retraction =
  { limit_id = None
  ; model_group = None
  ; kind = Provider_label "overage credits"
  ; role = Counts_other_use
  ; utilization = Credit_retracted
  ; resets_at = None
  }
;;

let claude_overage_window ~path info_fields =
  match List.assoc_opt "overageStatus" info_fields with
  | None | Some `Null -> Ok None
  | Some (`String ("allowed" | "allowed_warning")) ->
    let* in_use =
      match List.assoc_opt "isUsingOverage" info_fields with
      | None | Some `Null -> Ok false
      | Some (`Bool value) -> Ok value
      | Some _ ->
        Error
          (Wrong_type
             { path = member_path path "isUsingOverage"; expected = "a boolean or null" })
    in
    let* resets_at = optional_int ~path "overageResetsAt" info_fields in
    Ok
      (Some
         { limit_id = None
         ; model_group = None
         ; kind = Provider_label "overage credits"
         ; role = Counts_other_use
         ; utilization = Credit_overage { in_use }
         ; resets_at
         })
  | Some (`String "rejected") -> Ok (Some claude_overage_retraction)
  | Some (`String _) ->
    Error
      (Unexpected_value
         { path = member_path path "overageStatus"
         ; expected = "\"allowed\", \"allowed_warning\", or \"rejected\""
         })
  | Some _ ->
    Error
      (Wrong_type
         { path = member_path path "overageStatus"; expected = "a string or null" })
;;

(* Overage status is a display/overflow row beside the plan windows of the same
   event, so a malformed overage field must not reject [unifiedWindows]. It
   revokes any held overage row and logs why, matching [codex_credit_row]. *)
let claude_overage_row ~path info_fields =
  match claude_overage_window ~path info_fields with
  | Ok overage -> overage
  | Error error ->
    Log.Runtime.warn
      "Claude Code overage status not read, held overage is revoked: %s"
      (decode_error_to_string error);
    Some claude_overage_retraction
;;

let decode_claude_rate_limit_event json =
  let path = "rate_limit_event" in
  let* fields = fields_at ~path json in
  let* info = required ~path "rate_limit_info" fields in
  let path = member_path path "rate_limit_info" in
  let* info_fields = fields_at ~path info in
  let* windows =
    match List.assoc_opt "unifiedWindows" info_fields with
    | None | Some `Null -> Ok []
    | Some unified ->
      let path = member_path path "unifiedWindows" in
      let* entries = fields_at ~path unified in
      map_result (claude_window ~path) entries
  in
  (* Always emit overage retractions here; [Observations.apply_report] decides
     whether to retire a held row or only retain its ordering, including
     when a standalone [rejected] frame arrives without [unifiedWindows]. *)
  let overage = claude_overage_row ~path info_fields in
  Ok { source = Claude_code_rate_limit_event; windows = windows @ Option.to_list overage }
;;

let greater_than_zero = "greater than 0"

let positive_minutes ~path value =
  match Positive_minutes.of_int value with
  | Some mins -> Ok mins
  | None -> Error (Unexpected_value { path; expected = greater_than_zero })
;;

(* Window lengths, in minutes, that have a name.  Codex states the length of
   each window; these are exact lengths, not ranges. *)
let five_hour_minutes = 5 * 60
let seven_day_minutes = 7 * 24 * 60

let kind_of_minutes minutes =
  let raw = Positive_minutes.to_int minutes in
  if Int.equal raw five_hour_minutes
  then Five_hour
  else if Int.equal raw seven_day_minutes
  then Seven_day
  else Duration_minutes minutes
;;

let codex_window_kind ~slot = function
  | Some minutes -> kind_of_minutes minutes
  | None -> Provider_label slot
;;

let codex_window ~path ~limit_id ~slot fields =
  match List.assoc_opt slot fields with
  | None | Some `Null -> Ok None
  | Some json ->
    let path = member_path path slot in
    let* window_fields = fields_at ~path json in
    let* used_percent =
      match List.assoc_opt "usedPercent" window_fields with
      | Some (`Int percent) -> Ok percent
      | Some _ ->
        Error (Wrong_type { path = member_path path "usedPercent"; expected = "an integer" })
      | None -> Error (Missing_field { path = member_path path "usedPercent" })
    in
    let* raw_duration = optional_int ~path "windowDurationMins" window_fields in
    let* duration =
      match raw_duration with
      | None -> Ok None
      | Some minutes ->
        Result.map
          Option.some
          (positive_minutes ~path:(member_path path "windowDurationMins") minutes)
    in
    let* resets_at = optional_int ~path "resetsAt" window_fields in
    Ok
      (Some
         { limit_id
         ; model_group = None
         ; kind = codex_window_kind ~slot duration
         ; role = Gates_model_calls
         ; utilization = Percent used_percent
         ; resets_at
         })
;;

let codex_boolean ~path = function
  | `Bool value -> Ok value
  | _ -> Error (Wrong_type { path; expected = "a boolean" })
;;

let codex_decimal_number raw =
  match Yojson.Safe.from_string (String.trim raw) with
  | `Int value -> Some (Float.of_int value)
  | `Intlit value -> float_of_string_opt value
  | `Float value -> Some value
  | _ -> None
  | exception Yojson.Json_error _ -> None
;;

(* The row that revokes a held balance: a read that states no balance, or
   cannot state one, no longer supports the balance it replaces. *)
let codex_credit_retraction ~limit_id =
  { limit_id
  ; model_group = None
  ; kind = Provider_label "credit balance"
  ; role = Counts_other_use
  ; utilization = Credit_retracted
  ; resets_at = None
  }
;;

let codex_credit_window ~path ~limit_id fields =
  match List.assoc_opt "credits" fields with
  | None | Some `Null -> Ok None
  | Some json ->
    let path = member_path path "credits" in
    let* credit_fields = fields_at ~path json in
    let* has_credits = required ~path "hasCredits" credit_fields in
    let* has_credits = codex_boolean ~path:(member_path path "hasCredits") has_credits in
    let* unlimited = required ~path "unlimited" credit_fields in
    let* unlimited = codex_boolean ~path:(member_path path "unlimited") unlimited in
    let* balance = optional_string ~path "balance" credit_fields in
    let retracted = Some (codex_credit_retraction ~limit_id) in
    if unlimited
    then
      Ok
        (Some
           { limit_id
           ; model_group = None
           ; kind = Provider_label "credit balance"
           ; role = Counts_other_use
           ; utilization = Credit_unlimited
           ; resets_at = None
           })
    else if not has_credits
    then Ok retracted
    else (
      match balance with
      | None -> Ok retracted
      | Some raw ->
        let balance_path = member_path path "balance" in
        (match codex_decimal_number raw with
         | None -> Error (Wrong_type { path = balance_path; expected = "a decimal number string" })
         | Some remaining when not (Float.is_finite remaining) || Float.compare remaining 0.0 < 0 ->
           Error (Unexpected_value { path = balance_path; expected = "0 or more" })
         | Some remaining ->
           Ok
             (Some
                { limit_id
                ; model_group = None
                ; kind = Provider_label "credit balance"
                ; role = Counts_other_use
                ; utilization = Credit_balance { currency = "credits"; total = None; remaining }
                ; resets_at = None
                })))
;;

(* The credits object is a display row beside the plan windows of the same
   snapshot, so one that is out of shape must not take them with it. It
   revokes the balance held for this limit, which a read that cannot state
   it no longer supports, and the log says why. *)
let codex_credit_row ~path ~limit_id fields =
  match codex_credit_window ~path ~limit_id fields with
  | Ok credit -> credit
  | Error error ->
    Log.Runtime.warn
      "Codex credits not read, the held balance is revoked: %s"
      (decode_error_to_string error);
    Some (codex_credit_retraction ~limit_id)
;;

(* One [RateLimitSnapshot]: the [rateLimits] of an update or a read, or one
   bucket of a read's [rateLimitsByLimitId]. *)
let codex_snapshot ?keyed_by ~path snapshot =
  let* snapshot_fields = fields_at ~path snapshot in
  let* stated = optional_string ~path "limitId" snapshot_fields in
  (* A bucket of [rateLimitsByLimitId] is keyed by its limit id, so the key
     names it when the snapshot itself does not. *)
  let limit_id = match stated with Some _ -> stated | None -> keyed_by in
  let* primary = codex_window ~path ~limit_id ~slot:"primary" snapshot_fields in
  let* secondary = codex_window ~path ~limit_id ~slot:"secondary" snapshot_fields in
  let credit = codex_credit_row ~path ~limit_id snapshot_fields in
  Ok (List.filter_map Fun.id [ primary; secondary; credit ])
;;

let decode_codex_rate_limits_updated params =
  let path = "account/rateLimits/updated" in
  let* fields = fields_at ~path params in
  let* snapshot = required ~path "rateLimits" fields in
  let* windows = codex_snapshot ~path:(member_path path "rateLimits") snapshot in
  Ok { source = Codex_account_rate_limits_updated; windows }
;;

(* The read answers with both views of the same account. The per-limit map
   carries every metered limit; the single [rateLimits] mirrors one of them
   for older clients, so it is read only when the map is absent or null. *)
let decode_codex_rate_limits_read response =
  let path = "account/rateLimits/read" in
  let* fields = fields_at ~path response in
  let* windows =
    match List.assoc_opt "rateLimitsByLimitId" fields with
    | Some (`Assoc buckets) ->
      let path = member_path path "rateLimitsByLimitId" in
      let* per_bucket =
        map_result
          (fun (key, snapshot) ->
             codex_snapshot ~keyed_by:key ~path:(member_path path key) snapshot)
          buckets
      in
      Ok (List.concat per_bucket)
    | None | Some `Null ->
      let* snapshot = required ~path "rateLimits" fields in
      codex_snapshot ~path:(member_path path "rateLimits") snapshot
    | Some _ ->
      Error
        (Wrong_type
           { path = member_path path "rateLimitsByLimitId"; expected = "an object or null" })
  in
  Ok { source = Codex_account_rate_limits_read; windows }
;;

(* --- HTTP usage endpoints ---------------------------------------------- *)

let index_path path index = Printf.sprintf "%s[%d]" path index

let list_at ~path = function
  | `List items -> Ok items
  | _ -> Error (Wrong_type { path; expected = "an array" })
;;

let map_indexed ~path f items =
  map_result
    (fun (index, item) -> f ~path:(index_path path index) item)
    (List.mapi (fun index item -> index, item) items)
;;

(* A JSON number either way: these endpoints write whole values as integers
   ([0], [1], [100]) and others as floats. *)
let number_at ~path = function
  | `Int value -> Ok (Float.of_int value)
  | `Float value -> Ok value
  | _ -> Error (Wrong_type { path; expected = "a number" })
;;

let int_at ~path = function
  | `Int value -> Ok value
  | _ -> Error (Wrong_type { path; expected = "an integer" })
;;

let string_at ~path = function
  | `String value -> Ok value
  | _ -> Error (Wrong_type { path; expected = "a string" })
;;

let bool_at ~path = function
  | `Bool value -> Ok value
  | _ -> Error (Wrong_type { path; expected = "a boolean" })
;;

let required_as read ~path name fields =
  let* json = required ~path name fields in
  read ~path:(member_path path name) json
;;

(* Absent and null both mean the provider stated no such value. *)
let optional_as read ~path name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some json -> Result.map Option.some (read ~path:(member_path path name) json)
;;

(* Absent and null both mean the provider stated no such object. *)
let optional_object ~path name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some json ->
    let path = member_path path name in
    let* object_fields = fields_at ~path json in
    Ok (Some (path, object_fields))
;;

let positive_int ~path value =
  if value > 0
  then Ok value
  else Error (Unexpected_value { path; expected = greater_than_zero })
;;

let positive_number ~path value =
  if Float.is_finite value && Float.compare value 0.0 > 0
  then Ok value
  else Error (Unexpected_value { path; expected = greater_than_zero })
;;

(* Reading back the projection must not turn the last available unit into
   a refusal. Conversion or subtraction can round a value strictly below
   the limit up to the limit. In that case use its closest lower float. *)
let project_usage ~has_room ~limit used =
  if has_room && Float.equal used limit then Float.pred limit else used
;;

let fraction_of_counts ~used ~limit =
  Fraction
    (project_usage ~has_room:(used < limit) ~limit:1.0 (Float.of_int used /. Float.of_int limit))
;;

let fraction_of_remaining ~total remaining =
  Fraction
    (project_usage ~has_room:(remaining > 0.0) ~limit:1.0 ((total -. remaining) /. total))
;;

let within ~path ~expected ~low ~high value =
  if Float.compare value low >= 0 && Float.compare value high <= 0
  then Ok value
  else Error (Unexpected_value { path; expected })
;;

(* A count of [limit]: [used] or [remaining] outside 0..limit would read as a
   fraction below 0 or above 1. *)
let count_within_limit ~path ~limit value =
  if value >= 0 && value <= limit
  then Ok value
  else Error (Unexpected_value { path; expected = Printf.sprintf "within 0..%d" limit })
;;

let equal_window_kind left right =
  match left, right with
  | Five_hour, Five_hour | Seven_day, Seven_day -> true
  | Duration_minutes a, Duration_minutes b -> Positive_minutes.equal a b
  | Provider_label a, Provider_label b -> String.equal a b
  | (Five_hour | Seven_day | Duration_minutes _ | Provider_label _), _ -> false
;;

(* {!record} keeps one row per (limit_id, kind), so a report that states the
   same key twice would retain only the first equal-time observation. Such a
   report is refused instead. *)
let distinct_windows ~path (report : report) =
  let same (a : window) (b : window) =
    Option.equal String.equal a.limit_id b.limit_id && equal_window_kind a.kind b.kind
  in
  let rec first_duplicate = function
    | [] -> None
    | (window : window) :: rest ->
      if List.exists (same window) rest then Some window else first_duplicate rest
  in
  match first_duplicate report.windows with
  | None -> Ok report
  | Some window ->
    Error (Duplicate_window { path; limit_id = window.limit_id; kind = window.kind })
;;

(* OpenRouter, GET /api/v1/key (openrouter.ai/docs/api_reference/limits).
   Credits are denominated in USD (openrouter.ai/support/). A null [limit]
   states no key cap; [usage] is the all-time spend, not an empty meter.
   [limit_remaining] can go slightly negative when an in-flight request settles
   past the cap; clamp remaining to 0.0 so spent keys decode cleanly instead of
   failing validation. When [effective_budget.resets_at] (or a key_limit entry
   in [budgets]) states an RFC 3339 reset time, preserve it so quota windows
   rest until the provider's exact reset. *)
let openrouter_budget_resets_at ~path fields =
  let resets_at_of_budget ~path budget_fields =
    match List.assoc_opt "resets_at" budget_fields with
    | None | Some `Null -> Ok None
    | Some json ->
      let p = member_path path "resets_at" in
      let* raw = string_at ~path:p json in
      (match Time_codec.parse_rfc3339_whole_seconds raw with
       | Ok seconds -> Ok (Some (Float.to_int seconds))
       | Error Time_codec.Invalid_rfc3339 ->
         Error (Wrong_type { path = p; expected = "an RFC 3339 timestamp" }))
  in
  let* from_effective =
    match List.assoc_opt "effective_budget" fields with
    | None | Some `Null -> Ok None
    | Some (`Assoc budget_fields) ->
      resets_at_of_budget ~path:(member_path path "effective_budget") budget_fields
    | Some _ -> Ok None
  in
  match from_effective with
  | Some _ as resets_at -> Ok resets_at
  | None ->
    (match List.assoc_opt "budgets" fields with
     | Some (`List budgets) ->
       let rec find_key_limit idx = function
         | [] -> Ok None
         | `Assoc bf :: rest ->
           (match List.assoc_opt "scope" bf with
            | Some (`String "key_limit") ->
              let bpath = Printf.sprintf "%s.budgets[%d]" path idx in
              resets_at_of_budget ~path:bpath bf
            | _ -> find_key_limit (idx + 1) rest)
         | _ :: rest -> find_key_limit (idx + 1) rest
       in
       find_key_limit 0 budgets
     | Some _ | None -> Ok None)
;;

let openrouter_credit_window ~path fields =
  match List.assoc_opt "limit" fields with
  | None | Some `Null ->
    let* usage = optional_as number_at ~path "usage" fields in
    (match usage with
     | None -> Ok None
     | Some used when Float.is_finite used && used >= 0.0 ->
       Ok (Some
         { limit_id = None
         ; model_group = None
         ; kind = Provider_label "API key usage (all time)"
         ; role = Counts_other_use
         ; utilization = Usd { used; limit = None }
         ; resets_at = None
         })
     | Some _ -> Error (Unexpected_value
         { path = member_path path "usage"; expected = "a finite nonnegative USD amount" }))
  | Some limit_json ->
    let limit_path = member_path path "limit" in
    let* limit = number_at ~path:limit_path limit_json in
    let* limit = positive_number ~path:limit_path limit in
    let remaining_path = member_path path "limit_remaining" in
    let* remaining = required_as number_at ~path "limit_remaining" fields in
    let* remaining =
      if Float.is_finite remaining && Float.compare remaining limit <= 0
      then Ok (Float.max 0.0 remaining)
      else
        Error
          (Unexpected_value
             { path = remaining_path
             ; expected = Printf.sprintf "a finite number <= %g" limit
             })
    in
    let* resets_at = openrouter_budget_resets_at ~path fields in
    Ok
      (Some
         { limit_id = None
         ; model_group = None
         ; kind = Provider_label "API key credit limit"
         ; role = Gates_model_calls
         ; utilization =
             Usd
               { used = project_usage ~has_room:(remaining > 0.0) ~limit (limit -. remaining)
               ; limit = Some limit
               }
         ; resets_at
         })
;;

let openrouter_free_requests_window ~path fields =
  let* free = optional_object ~path "free_model_daily_requests" fields in
  match free with
  | None -> Ok None
  | Some (path, free_fields) ->
    let* used = required_as int_at ~path "used" free_fields in
    let* limit = required_as int_at ~path "limit" free_fields in
    let* limit = positive_int ~path:(member_path path "limit") limit in
    let* used = count_within_limit ~path:(member_path path "used") ~limit used in
    Ok
      (Some
         { limit_id = None
         ; model_group = None
         ; kind = Provider_label "free model requests, daily"
         (* Counts requests to the free models only; paid calls go on. *)
         ; role = Counts_other_use
         ; utilization = fraction_of_counts ~used ~limit
         ; resets_at = None
         })
;;

let decode_openrouter_key json =
  let path = "openrouter-key" in
  let* fields = fields_at ~path json in
  let* data = required ~path "data" fields in
  let path = member_path path "data" in
  let* data_fields = fields_at ~path data in
  let* credit = openrouter_credit_window ~path data_fields in
  let* free = openrouter_free_requests_window ~path data_fields in
  distinct_windows
    ~path
    { source = Openrouter_key_read; windows = List.filter_map Fun.id [ credit; free ] }
;;

let nonnegative_number ~path value =
  if Float.is_finite value && Float.compare value 0.0 >= 0
  then Ok value
  else Error (Unexpected_value { path; expected = "0 or more" })
;;

let credit_balance ~path ~currency ~total ~remaining =
  let* remaining = nonnegative_number ~path remaining in
  match total with
  | None -> Ok (Credit_balance { currency; total = None; remaining })
  | Some total ->
    let* total = nonnegative_number ~path total in
    let* remaining =
      within
        ~path
        ~expected:(Printf.sprintf "within 0..%g" total)
        ~low:0.0
        ~high:total
        remaining
    in
    Ok (Credit_balance { currency; total = Some total; remaining })
;;

let decode_openrouter_credits json =
  let path = "openrouter-credits" in
  let* fields = fields_at ~path json in
  let* data = required ~path "data" fields in
  let path = member_path path "data" in
  let* data_fields = fields_at ~path data in
  let* total = required_as number_at ~path "total_credits" data_fields in
  let* total = nonnegative_number ~path:(member_path path "total_credits") total in
  let* used = required_as number_at ~path "total_usage" data_fields in
  let* used =
    within
      ~path:(member_path path "total_usage")
      ~expected:(Printf.sprintf "within 0..%g" total)
      ~low:0.0
      ~high:total
      used
  in
  let* utilization =
    credit_balance
      ~path:(member_path path "total_credits")
      ~currency:"USD"
      ~total:(Some total)
      ~remaining:(total -. used)
  in
  distinct_windows
    ~path
    { source = Openrouter_credits_read
    ; windows =
        [ { limit_id = None
          ; model_group = None
          ; kind = Provider_label "account credit balance"
          ; role = Counts_other_use
          ; utilization
          ; resets_at = None
          }
        ]
    }
;;

(* Z.AI [unit] codes.  Only [3] is known to be hours: the TOKENS_LIMIT row
   with [unit 3, number 5] is the plan's 5-hour window.  Any other code keeps
   the provider's own numbers instead of a guessed length.  The row's [type]
   is already its [limit_id], so the label does not repeat it. *)
let zai_unit_hours = 3
let minutes_per_hour = 60
let ms_per_second = 1000
let percent_whole = 100

let zai_window_kind ~path ~unit ~number =
  if Int.equal unit zai_unit_hours
  then
    if number > max_int / minutes_per_hour
    then
      Error
        (Unexpected_value
           { path = member_path path "number"
           ; expected = "a positive hour count"
           })
    else
      match Positive_minutes.of_int (number * minutes_per_hour) with
      | Some mins -> Ok (kind_of_minutes mins)
      | None ->
        Error
          (Unexpected_value
             { path = member_path path "number"
             ; expected = "a positive hour count"
             })
  else Ok (Provider_label (Printf.sprintf "%d x unit %d" number unit))
;;

(* Z.AI states what each row limits in [type]. TOKENS_LIMIT is the model
   token allowance; TIME_LIMIT counts MCP and tool calls, which a model
   call does not spend. Any other code is kept but not classified. *)
let zai_tokens_limit = "TOKENS_LIMIT"
let zai_time_limit = "TIME_LIMIT"

let zai_window_role limit_type =
  if String.equal limit_type zai_tokens_limit
  then Gates_model_calls
  else if String.equal limit_type zai_time_limit
  then Counts_other_use
  else Unclassified_limit
;;

let zai_limit ~path json =
  let* fields = fields_at ~path json in
  let* limit_type = required_as string_at ~path "type" fields in
  let* unit = required_as int_at ~path "unit" fields in
  let* number = required_as int_at ~path "number" fields in
  let* number = positive_int ~path:(member_path path "number") number in
  let* kind = zai_window_kind ~path ~unit ~number in
  let* percentage = required_as int_at ~path "percentage" fields in
  let* percentage =
    count_within_limit ~path:(member_path path "percentage") ~limit:percent_whole percentage
  in
  let* next_reset_ms = optional_int ~path "nextResetTime" fields in
  Ok
    { limit_id = Some limit_type
    ; model_group = None
    ; kind
    ; role = zai_window_role limit_type
    ; utilization = Percent percentage
    ; resets_at = Option.map (fun ms -> ms / ms_per_second) next_reset_ms
    }
;;

(* Z.AI, GET /api/monitor/usage/quota/limit (undocumented; the vendor's own
   coding plugin calls it). *)
let decode_zai_quota_limit json =
  let path = "zai-quota-limit" in
  let* fields = fields_at ~path json in
  let* success = required ~path "success" fields in
  let success_path = member_path path "success" in
  let* () =
    match success with
    | `Bool true -> Ok ()
    | `Bool false ->
      let* message = optional_string ~path "msg" fields in
      Error (Not_successful { path = success_path; message })
    | _ -> Error (Wrong_type { path = success_path; expected = "a boolean" })
  in
  let* data = required ~path "data" fields in
  let path = member_path path "data" in
  let* data_fields = fields_at ~path data in
  let* limits = required_as list_at ~path "limits" data_fields in
  let* windows = map_indexed ~path:(member_path path "limits") zai_limit limits in
  distinct_windows ~path { source = Zai_quota_limit_read; windows }
;;

(* Kimi writes counts as decimal strings ("100").  Only plain digits are a
   count: [int_of_string] alone would also take "0x10", "1_0" and "-5". *)
let is_decimal_digit c = Char.compare c '0' >= 0 && Char.compare c '9' <= 0

let decimal_string_at ~path json =
  let* raw = string_at ~path json in
  let parsed =
    if String.length raw > 0 && String.for_all is_decimal_digit raw
    then int_of_string_opt raw
    else None
  in
  match parsed with
  | Some value -> Ok value
  | None -> Error (Wrong_type { path; expected = "a decimal integer string" })
;;

let optional_rfc3339 ~path name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some json ->
    let path = member_path path name in
    let* raw = string_at ~path json in
    (match Time_codec.parse_rfc3339_whole_seconds raw with
     | Ok seconds -> Ok (Some (Float.to_int seconds))
     | Error Time_codec.Invalid_rfc3339 ->
       Error (Wrong_type { path; expected = "an RFC 3339 timestamp" }))
;;

(* What a Kimi count object has used of its [limit]. The counts are
   protobuf JSON (int64 as decimal strings, enums by name), which leaves out
   a field whose value is zero: on 2026-09-25 the answer, like the body in
   MoonshotAI/kimi-code#3951, carried [limits[].detail] as limit/remaining
   (nothing used) and the top-level [usage] as limit/used (nothing left).
   So either count gives the other; both present must add up to [limit],
   and neither present is refused. *)
let kimi_used ~path ~limit fields =
  let* used = optional_as decimal_string_at ~path "used" fields in
  let* remaining = optional_as decimal_string_at ~path "remaining" fields in
  let used_path = member_path path "used" in
  let remaining_path = member_path path "remaining" in
  match used, remaining with
  | Some used, None -> count_within_limit ~path:used_path ~limit used
  | None, Some remaining ->
    let* remaining = count_within_limit ~path:remaining_path ~limit remaining in
    Ok (limit - remaining)
  | Some used, Some remaining ->
    let* used = count_within_limit ~path:used_path ~limit used in
    if remaining = limit - used
    then Ok used
    else
      Error
        (Unexpected_value
           { path = remaining_path; expected = Printf.sprintf "%d (limit - used)" (limit - used) })
  | None, None -> Error (Missing_field { path = member_path path "used or remaining" })
;;

(* One Kimi [detail] object, or the top-level [usage]: what it used of
   [limit]. *)
let kimi_count_window ~path ~kind ~role fields =
  let* limit = required_as decimal_string_at ~path "limit" fields in
  let* limit = positive_int ~path:(member_path path "limit") limit in
  let* used = kimi_used ~path ~limit fields in
  let* resets_at = optional_rfc3339 ~path "resetTime" fields in
  Ok
    { limit_id = None; model_group = None; kind; role
    ; utilization = fraction_of_counts ~used ~limit; resets_at }
;;

let kimi_minute_unit = "TIME_UNIT_MINUTE"

let kimi_window_minutes ~path fields =
  let* window = required ~path "window" fields in
  let path = member_path path "window" in
  let* window_fields = fields_at ~path window in
  let* time_unit = required_as string_at ~path "timeUnit" window_fields in
  if String.equal time_unit kimi_minute_unit
  then (
    let* duration = required_as int_at ~path "duration" window_fields in
    positive_minutes ~path:(member_path path "duration") duration)
  else
    Error (Unexpected_value { path = member_path path "timeUnit"; expected = kimi_minute_unit })
;;

let kimi_limit ~path json =
  let* fields = fields_at ~path json in
  let* minutes = kimi_window_minutes ~path fields in
  let* detail = required ~path "detail" fields in
  let path = member_path path "detail" in
  let* detail_fields = fields_at ~path detail in
  kimi_count_window ~path ~kind:(kind_of_minutes minutes) ~role:Gates_model_calls detail_fields
;;

let kimi_fixed_point_units_per_major = 100000000.0

let kimi_wallet_currency ~path fields =
  let currency_at name =
    match List.assoc_opt name fields with
    | None | Some `Null -> Ok None
    | Some json ->
      let money_path = member_path path name in
      let* money_fields = fields_at ~path:money_path json in
      optional_string ~path:money_path "currency" money_fields
  in
  let* limit_currency = currency_at "monthlyChargeLimit" in
  let* used_currency = currency_at "monthlyUsed" in
  let meaningful = function Some value when String.length value > 0 -> Some value | Some _ | None -> None in
  Ok
    (match meaningful limit_currency, meaningful used_currency with
     | Some currency, _ | None, Some currency -> currency
     | None, None -> "USD")
;;

let kimi_booster_window ~path fields =
  match List.assoc_opt "balance" fields with
  | None | Some `Null | Some (`String "0") -> Ok None
  | Some balance ->
    let balance_path = member_path path "balance" in
    let* balance_fields = fields_at ~path:balance_path balance in
    let* balance_type = required_as string_at ~path:balance_path "type" balance_fields in
    if not (String.equal balance_type "BOOSTER")
    then Ok None
    else (
      (* Kimi's proto3 JSON omits zero-valued integer fields: [amountLeft] is
         absent when exhausted, and [amount] is absent when the wallet holds no
         booster credit. Reject an absent [amount] only when [amountLeft] is
         non-zero. *)
      let* amount_opt = optional_as decimal_string_at ~path:balance_path "amount" balance_fields in
      let* amount_left_opt =
        optional_as decimal_string_at ~path:balance_path "amountLeft" balance_fields
      in
      let amount_left = Option.value ~default:0 amount_left_opt in
      match amount_opt with
      | None ->
        if amount_left = 0
        then Ok None
        else Error (Missing_field { path = member_path balance_path "amount" })
      | Some amount when amount <= 0 ->
        let* (_ : int) =
          count_within_limit
            ~path:(member_path balance_path "amountLeft")
            ~limit:amount
            amount_left
        in
        Ok None
      | Some amount ->
        let* unit = required_as string_at ~path:balance_path "unit" balance_fields in
        if not (String.equal unit "UNIT_CURRENCY")
        then Error (Unexpected_value { path = member_path balance_path "unit"; expected = "UNIT_CURRENCY" })
        else
          let* amount_left =
            count_within_limit ~path:(member_path balance_path "amountLeft") ~limit:amount amount_left
          in
          let* currency = kimi_wallet_currency ~path fields in
          let total = Float.of_int amount /. kimi_fixed_point_units_per_major in
          let remaining = Float.of_int amount_left /. kimi_fixed_point_units_per_major in
          let* utilization =
            credit_balance
              ~path:(member_path balance_path "amount")
              ~currency
              ~total:(Some total)
              ~remaining
          in
          Ok
            (Some
               { limit_id = None
               ; model_group = None
               ; kind = Provider_label "booster credit balance"
               ; role = Counts_other_use
               ; utilization
               ; resets_at = None
               }))
;;

let kimi_wallet_window ~path fields =
  match List.assoc_opt "booster_wallet" fields with
  | None | Some `Null -> Ok None
  | Some wallet ->
    let wallet_path = member_path path "booster_wallet" in
    let* wallet_fields = fields_at ~path:wallet_path wallet in
    if wallet_fields = [] then Ok None else kimi_booster_window ~path:wallet_path wallet_fields
;;

(* The wallet is a display row beside the limits. The limits gate model calls
   and the wallet does not, so a wallet that is out of shape adds no row and
   takes no limit with it: a report the decode refused would leave the
   recorded limits stale. The log says why there is no row. *)
let kimi_wallet_row ~path fields =
  match kimi_wallet_window ~path fields with
  | Ok booster -> booster
  | Error error ->
    Log.Runtime.warn
      "Kimi booster wallet not read, no credit row: %s"
      (decode_error_to_string error);
    None
;;

(* Kimi, GET /coding/v1/usages (undocumented; the vendor's own CLI calls it).
   [usages.*.used_ratio] is not read: on the same response it contradicts
   the top-level [usage] (used 100 of 100 with [limit_7d] ratio 0, while the
   account was refused for its weekly limit), an open upstream issue,
   MoonshotAI/kimi-code#3951.  The top-level [usage] states no window
   length. Its [resetTime] is preserved without guessing the period. *)
let decode_kimi_coding_usages json =
  let path = "kimi-coding-usages" in
  let* fields = fields_at ~path json in
  let* limits = required_as list_at ~path "limits" fields in
  let* windows = map_indexed ~path:(member_path path "limits") kimi_limit limits in
  let* plan = optional_object ~path "usage" fields in
  let* plan_windows =
    match plan with
    | None -> Ok []
    | Some (path, plan_fields) ->
      let* window =
        (* The plan-period count: its resetTime is the weekly reset
           ([usages.limit_7d.reset_time] on the same response), and Kimi
           refuses model calls with a 403 when it is spent. *)
        kimi_count_window
          ~path
          ~kind:(Provider_label "usage (provider resetTime)")
          ~role:Gates_model_calls
          plan_fields
      in
      Ok [ window ]
  in
  let booster = kimi_wallet_row ~path fields in
  distinct_windows
    ~path
    { source = Kimi_coding_usages_read
    ; windows = windows @ plan_windows @ Option.to_list booster
    }
;;

(* Ollama, GET https://ollama.com/api/balance (docs.ollama.com/api/balance).
   A legacy plan states included.session and included.weekly as
   {remaining_percent, resets_at}. A credit plan states included.balance_usd,
   allowance_usd and period.until instead. Both shapes state
   purchased.balance_usd, the unexpired purchased credits. Ollama spends the
   included allowance first and then the purchased balance, so included
   windows gate model calls only while the purchased balance is zero. *)
let ollama_balance_window ~path ~kind ~role name fields =
  let* entry = optional_object ~path name fields in
  match entry with
  | None -> Ok None
  | Some (path, entry_fields) ->
    let* remaining = required_as number_at ~path "remaining_percent" entry_fields in
    let* remaining =
      within
        ~path:(member_path path "remaining_percent")
        ~expected:"within 0..100"
        ~low:0.0
        ~high:100.0
        remaining
    in
    let* resets_at = optional_rfc3339 ~path "resets_at" entry_fields in
    Ok
      (Some
         { limit_id = None
         ; model_group = None
         ; kind
         ; role
         ; utilization = fraction_of_remaining ~total:100.0 remaining
         ; resets_at
         })
;;

let required_rfc3339 ~path name fields =
  let* raw = required_as string_at ~path name fields in
  match Time_codec.parse_rfc3339_whole_seconds raw with
  | Ok seconds -> Ok (Float.to_int seconds)
  | Error Time_codec.Invalid_rfc3339 ->
    Error (Wrong_type { path = member_path path name; expected = "an RFC 3339 timestamp" })
;;

let ollama_included_credit ~path ~role fields =
  let balance_path = member_path path "balance_usd" in
  let allowance_path = member_path path "allowance_usd" in
  let* remaining = required_as number_at ~path "balance_usd" fields in
  let* total = required_as number_at ~path "allowance_usd" fields in
  let* total = nonnegative_number ~path:allowance_path total in
  let* utilization =
    credit_balance ~path:balance_path ~currency:"USD" ~total:(Some total) ~remaining
  in
  let* period = required ~path "period" fields in
  let period_path = member_path path "period" in
  let* period_fields = fields_at ~path:period_path period in
  let* resets_at = required_rfc3339 ~path:period_path "until" period_fields in
  Ok
    { limit_id = None
    ; model_group = None
    ; kind = Provider_label "included credit period"
    ; role
    ; utilization
    ; resets_at = Some resets_at
    }
;;

let ollama_purchased_credit ~path remaining =
  let* utilization =
    credit_balance ~path:(member_path path "balance_usd") ~currency:"USD" ~total:None ~remaining
  in
  Ok
    { limit_id = None
    ; model_group = None
    ; kind = Provider_label "purchased credit balance"
    ; role = Counts_other_use
    ; utilization
    ; resets_at = None
    }
;;

let decode_ollama_balance json =
  let root = "ollama-balance" in
  let* fields = fields_at ~path:root json in
  let* included = required ~path:root "included" fields in
  let included_path = member_path root "included" in
  let* included_fields = fields_at ~path:included_path included in
  let* purchased = required ~path:root "purchased" fields in
  let purchased_path = member_path root "purchased" in
  let* purchased_fields = fields_at ~path:purchased_path purchased in
  let* purchased_balance =
    required_as number_at ~path:purchased_path "balance_usd" purchased_fields
  in
  let* purchased_balance =
    nonnegative_number ~path:(member_path purchased_path "balance_usd") purchased_balance
  in
  let* purchased_credit = ollama_purchased_credit ~path:purchased_path purchased_balance in
  let role =
    if Float.compare purchased_balance 0.0 > 0 then Counts_other_use else Gates_model_calls
  in
  let* included_windows =
    match List.assoc_opt "balance_usd" included_fields with
    | Some _ ->
      let* included = ollama_included_credit ~path:included_path ~role included_fields in
      Ok [ included ]
    | None ->
      let* session =
        ollama_balance_window
          ~path:included_path
          ~kind:(Provider_label "session")
          ~role
          "session"
          included_fields
      in
      let* weekly =
        ollama_balance_window ~path:included_path ~kind:Seven_day ~role "weekly" included_fields
      in
      Ok (List.filter_map Fun.id [ session; weekly ])
  in
  distinct_windows
    ~path:root
    { source = Ollama_balance_read; windows = included_windows @ [ purchased_credit ] }
;;

let deepseek_decimal_number ~path json =
  let* raw = string_at ~path json in
  match codex_decimal_number raw with
  | Some value when Float.is_finite value ->
    Ok (if Float.equal value 0.0 then 0.0 else value)
  | Some _ | None ->
    Error (Wrong_type { path; expected = "a decimal number string" })
;;

let deepseek_balance_info ~is_available ~path json =
  let* fields = fields_at ~path json in
  let* currency = required_as string_at ~path "currency" fields in
  let currency = String.trim currency in
  let* () =
    if String.length currency > 0
    then Ok ()
    else Error (Unexpected_value { path = member_path path "currency"; expected = "a non-empty string" })
  in
  let* raw_total = required_as deepseek_decimal_number ~path "total_balance" fields in
  (* Sub-balances may be negative during in-flight settlement; validate format
     without failing the whole balance read. *)
  let* (_ : float option) = optional_as deepseek_decimal_number ~path "granted_balance" fields in
  let* (_ : float option) = optional_as deepseek_decimal_number ~path "topped_up_balance" fields in
  (* Clamp negative arrears and unavailable accounts to 0.0 so a spent or frozen
     account never leaves an earlier positive balance stale. *)
  let remaining =
    if (not is_available) || Float.compare raw_total 0.0 <= 0 then 0.0 else raw_total
  in
  let* utilization =
    credit_balance
      ~path:(member_path path "total_balance")
      ~currency
      ~total:None
      ~remaining
  in
  Ok
    { limit_id = Some currency
    ; model_group = None
    ; kind = Provider_label "account credit balance"
    ; role = Gates_model_calls
    ; utilization
    ; resets_at = None
    }
;;

(* DeepSeek, GET https://api.deepseek.com/user/balance
   (api-docs.deepseek.com/api/get-user-balance).
   Returns [is_available] and [balance_infos] with per-currency
   [total_balance], [granted_balance], and [topped_up_balance] decimal strings.
   Each currency is keyed by [limit_id = Some currency] so USD and CNY rows
   coexist cleanly; [gate_coverage] is [Every_window_must_be_spent] because any
   positive currency balance keeps the account callable. When [is_available] is
   [false], balances are clamped to 0.0 (and an empty [balance_infos] emits a
   spent account window with no fabricated currency) so [scope_room] rests the
   scope honestly. *)
let decode_deepseek_balance json =
  let root = "deepseek-balance" in
  let* fields = fields_at ~path:root json in
  let* is_available = required_as bool_at ~path:root "is_available" fields in
  let* infos = required_as list_at ~path:root "balance_infos" fields in
  let* windows =
    map_indexed
      ~path:(member_path root "balance_infos")
      (deepseek_balance_info ~is_available)
      infos
  in
  let windows =
    if (not is_available) && List.is_empty windows
    then
      [ { limit_id = None
        ; model_group = None
        ; kind = Provider_label "account balance"
        ; role = Gates_model_calls
        ; utilization = Percent 100
        ; resets_at = None
        }
      ]
    else windows
  in
  distinct_windows ~path:root { source = Deepseek_balance_read; windows }
;;

(* OpenCode Go, GET https://opencode.ai/inference/go/v1/usage
   (opencode.ai/docs/go/). [usage] holds one meter per limit: [rolling] is the
   5-hour limit, [weekly] resets Monday 00:00 UTC, and [monthly] resets with
   the billing cycle. A meter states [percent] (a whole number 0..100),
   [resetsAt] (ISO 8601) and [status] ("ok", or "rate-limited" once the limit
   is used up); [status] is not read, because [percent] is the utilization and
   says the same. With "Use balance" on, Go pays past its limits from the
   workspace balance instead of blocking requests, and this response does not
   state that setting, so whether a spent meter blocks calls is not known
   ([Unclassified_limit]) and no meter rests a path. *)
let opencode_go_meter ~path ~kind name fields =
  let meter_path = member_path path name in
  let* meter = required_as fields_at ~path name fields in
  let* percent = required_as int_at ~path:meter_path "percent" meter in
  let* percent =
    count_within_limit
      ~path:(member_path meter_path "percent")
      ~limit:percent_whole
      percent
  in
  let* resets_at = required_rfc3339 ~path:meter_path "resetsAt" meter in
  Ok
    { limit_id = None
    ; model_group = None
    ; kind
    ; role = Unclassified_limit
    ; utilization = Percent percent
    ; resets_at = Some resets_at
    }
;;

let opencode_go_monthly_label = "monthly"

let decode_opencode_go_usage json =
  let root = "opencode-go-usage" in
  let* fields = fields_at ~path:root json in
  let* usage = required_as fields_at ~path:root "usage" fields in
  let usage_path = member_path root "usage" in
  let* rolling = opencode_go_meter ~path:usage_path ~kind:Five_hour "rolling" usage in
  let* weekly = opencode_go_meter ~path:usage_path ~kind:Seven_day "weekly" usage in
  let* monthly =
    opencode_go_meter
      ~path:usage_path
      ~kind:(Provider_label opencode_go_monthly_label)
      "monthly"
      usage
  in
  distinct_windows
    ~path:root
    { source = Opencode_go_usage_read; windows = [ rolling; weekly; monthly ] }
;;

(* Antigravity, [agy -p "/usage" --output-format json]. agy 1.1.11 answers
   the read-only slash commands in print mode "without starting an agent
   turn, spending quota, or leaving a conversation behind" (its bundled
   changelog); the JSON shape is not documented and is decoded as agy 1.2.11
   answered it on 2026-09-26. An older agy sends "/usage" to the model as a
   prompt, and that answer is a turn: [num_turns] must be 0. Each
   [command.data.groups[].buckets[]] is one window keyed by its [id]. A bucket
   marked [disabled] does not currently apply ("the 5-hour limit does not
   currently apply" while the weekly one is spent), so it is no window. *)
let antigravity_window_kind ~path json =
  let* window = string_at ~path json in
  match window with
  | "5h" -> Ok Five_hour
  | "weekly" -> Ok Seven_day
  | _ -> Error (Unexpected_value { path; expected = "\"5h\" or \"weekly\"" })
;;

let antigravity_reset_time ~path json =
  let* value = string_at ~path json in
  match Time_codec.parse_rfc3339_whole_seconds value with
  | Ok seconds -> Ok (Float.to_int seconds)
  | Error (_ : Time_codec.parse_error) ->
    Error (Unexpected_value { path; expected = "an RFC 3339 time" })
;;

let antigravity_bucket ~group ~path json =
  let* fields = fields_at ~path json in
  let* disabled = optional_as bool_at ~path "disabled" fields in
  match disabled with
  | Some true -> Ok None
  | Some false | None ->
    let* limit_id = required_as string_at ~path "id" fields in
    let* kind = required_as antigravity_window_kind ~path "window" fields in
    let* remaining = required_as number_at ~path "remaining_fraction" fields in
    let* remaining =
      within
        ~path:(member_path path "remaining_fraction")
        ~expected:"within 0..1"
        ~low:0.0
        ~high:1.0
        remaining
    in
    let* resets_at = optional_as antigravity_reset_time ~path "reset_time" fields in
    Ok
      (Some
         { limit_id = Some limit_id
         ; model_group = Some group
         ; kind
         ; role = Gates_model_calls
         ; utilization = fraction_of_remaining ~total:1.0 remaining
         ; resets_at
         })
;;

let antigravity_group ~path (group, json) =
  let* fields = fields_at ~path json in
  let* buckets = required_as list_at ~path "buckets" fields in
  let* windows =
    map_indexed ~path:(member_path path "buckets") (antigravity_bucket ~group) buckets
  in
  Ok (List.filter_map Fun.id windows)
;;

let required_word ~path name expected fields =
  let* value = required_as string_at ~path name fields in
  if String.equal value expected
  then Ok ()
  else Error (Unexpected_value { path = member_path path name; expected })
;;

let decode_antigravity_usage json =
  let path = "antigravity-usage" in
  let* fields = fields_at ~path json in
  let* () = required_word ~path "status" "SUCCESS" fields in
  let* num_turns = required_as int_at ~path "num_turns" fields in
  let* () =
    if Int.equal num_turns 0
    then Ok ()
    else
      Error
        (Unexpected_value
           { path = member_path path "num_turns"
           ; expected = "0 (a usage answer runs no turn)"
           })
  in
  let* command = required ~path "command" fields in
  let path = member_path path "command" in
  let* command_fields = fields_at ~path command in
  let* () = required_word ~path "name" "usage" command_fields in
  let* data = required ~path "data" command_fields in
  let path = member_path path "data" in
  let* data_fields = fields_at ~path data in
  let* groups = required_as list_at ~path "groups" data_fields in
  let* windows =
    map_indexed ~path:(member_path path "groups") antigravity_group
      (Model_group.enumerate groups)
  in
  distinct_windows ~path { source = Antigravity_usage_read; windows = List.concat windows }
;;

(* Muse Code, [muse usage --json] (muse 1.4.25, 2026-11-30):
   [{"schemaVersion":1,"allowance":{"tier":..,"window":{"usedPercent":55,
   "resetsAtMs":..},"weekly":{"usedPercent":24,"resetsAtMs":..},"asOfMs":..,
   "source":"mint"},"reason":null,"hint":null}]. The host's MSP schema states
   [usedPercent] as an integer of at least 0 that may pass 100 over quota.
   The current window carries no length here, so it keeps the host's own key
   as its label; [weekly] is the seven-day window. Spending either refuses
   model calls: the host answers a turn on a spent account with HTTP 429
   "Subscription quota exhausted". *)
let muse_current_window_key = "window"

let muse_window ~kind ~path json =
  let* fields = fields_at ~path json in
  let* used_percent = required_as int_at ~path "usedPercent" fields in
  let* used_percent =
    if used_percent >= 0
    then Ok used_percent
    else
      Error
        (Unexpected_value
           { path = member_path path "usedPercent"; expected = "0 or more" })
  in
  let* resets_at_ms = required_as int_at ~path "resetsAtMs" fields in
  let* resets_at_ms = positive_int ~path:(member_path path "resetsAtMs") resets_at_ms in
  Ok
    { limit_id = None
    ; model_group = None
    ; kind
    ; role = Gates_model_calls
    ; utilization = Percent used_percent
    ; resets_at = Some (resets_at_ms / 1000)
    }
;;

let decode_muse_usage json =
  let path = "muse-usage" in
  let* fields = fields_at ~path json in
  let* schema_version = required_as int_at ~path "schemaVersion" fields in
  let* () =
    if Int.equal schema_version 1
    then Ok ()
    else
      Error (Unexpected_value { path = member_path path "schemaVersion"; expected = "1" })
  in
  let* allowance = optional_object ~path "allowance" fields in
  match allowance with
  | None ->
    let* reason = optional_string ~path "reason" fields in
    Error (Not_stated { path = member_path path "allowance"; reason })
  | Some (path, allowance_fields) ->
    let* as_of_ms = required_as int_at ~path "asOfMs" allowance_fields in
    let* as_of_ms = positive_int ~path:(member_path path "asOfMs") as_of_ms in
    let* current =
      required_as
        (muse_window ~kind:(Provider_label muse_current_window_key))
        ~path
        muse_current_window_key
        allowance_fields
    in
    let* weekly = required_as (muse_window ~kind:Seven_day) ~path "weekly" allowance_fields in
    let* report =
      distinct_windows ~path { source = Muse_usage_read; windows = [ current; weekly ] }
    in
    Ok (Float.of_int as_of_ms /. 1000.0, report)
;;

let recording_since = Time_compat.now ()

type scope_entry =
  { observations : Observations.t
  ; listed : bool
  }

(* The mutex owns publication of immutable per-scope observations. Like
   {!Runtime_quota_window}, nothing inside the lock suspends. *)
let table : (Runtime_quota_window.scope, scope_entry) Hashtbl.t =
  Hashtbl.create 4
;;

let scope_entry scope =
  match Hashtbl.find_opt table scope with
  | Some entry -> entry
  | None -> { observations = Observations.empty; listed = false }
;;

let mu = Stdlib.Mutex.create ()

let record_observer =
  Atomic.make (fun ~scope:_ ~observed_at:_ (_ : report) -> ())

let record_observer_failure = Atomic.make None

let set_record_observer observer =
  Atomic.set record_observer observer;
  Atomic.set record_observer_failure None

let record_observer_failure_at () = Atomic.get record_observer_failure

let rec mark_record_observer_failure at =
  let held = Atomic.get record_observer_failure in
  let later =
    match held with
    | Some previous when previous >= at -> held
    | Some _ | None -> Some at
  in
  if later != held
     && not (Atomic.compare_and_set record_observer_failure held later)
  then mark_record_observer_failure at

let report_shape = Observations.report_shape

(* Keep the provider's integer on the report for inspection. Only
   timestamps within the calendar MASC can read back can hold a scope.
   In particular, a millisecond epoch in a seconds field is no date. *)
let reset_for_routing = function
  | Some seconds as value ->
    if Option.is_some (Ptime.of_float_s (Float.of_int seconds)) then value else None
  | None -> None
;;

let window_is_spent (window : window) =
  match window.utilization with
  | Fraction used -> Float.compare used 1.0 >= 0
  | Percent used -> used >= 100
  | Usd { used; limit = Some limit } -> used >= limit
  | Usd { limit = None; _ } -> false
  | Credit_balance { remaining; _ } -> Float.compare remaining 0.0 <= 0
  | Credit_unlimited | Credit_overage _ | Credit_retracted -> false
;;

(* Only a window that gates model calls can explain a refused model call. *)
let gates_model_calls (window : window) =
  match window.role with
  | Gates_model_calls -> true
  | Counts_other_use | Unclassified_limit -> false
;;

type scope_room =
  | No_gating_window
  | Room_left
  | Spent_until of float
  | Spent_without_reset

type gate_coverage =
  | One_spent_window_refuses
  | Every_window_must_be_spent
  | Every_model_group_must_be_spent

(* Whether a complete report of this source lets a scope be called refused. A
   sparse source holds only the windows it has stated so far, so a window it
   never stated is no evidence of room, and a spent one cannot say it covers
   every model; those sources have typed refusals of their own. OpenRouter's
   auxiliary account Credit report is observation-only, and so is OpenCode
   Go's: whether a spent meter blocks calls depends on the account's "Use
   balance" setting, which the answer does not state. *)
let gate_coverage = function
  | Antigravity_usage_read -> Some Every_model_group_must_be_spent
  | Deepseek_balance_read -> Some Every_window_must_be_spent
  | Openrouter_key_read | Zai_quota_limit_read | Kimi_coding_usages_read
  | Ollama_balance_read | Muse_usage_read -> Some One_spent_window_refuses
  | Claude_code_rate_limit_event | Codex_account_rate_limits_updated
  | Codex_account_rate_limits_read | Openrouter_credits_read
  | Opencode_go_usage_read -> None

(* One gating window as the table holds it, read at [now]. *)
type gating_reading =
  | Window_has_room
  | Window_spent_until of float
  | Window_spent_open

let gating_reading ~now (held : recorded) =
  if not (window_is_spent held.window)
  then Window_has_room
  else (
    match reset_for_routing held.window.resets_at with
    | None -> Window_spent_open
    | Some resets_at ->
      let resets_at = Float.of_int resets_at in
      if Float.compare resets_at now > 0
      then Window_spent_until resets_at
      else if Float.compare held.observed_at resets_at < 0
      then Window_has_room (* spent when seen, and its stated reset has passed *)
      else Window_spent_open (* seen spent after its own reset: no end to trust *))
;;

(* A call must clear every limit on it. Another model group, or another
   independent balance, is available as soon as one alternative has room.
   Preserve an unstated reset whenever the scope is actually refused. *)
let same_calls left right =
  match left, right with
  | Window_spent_open, _ | _, Window_spent_open -> Window_spent_open
  | Window_has_room, other | other, Window_has_room -> other
  | Window_spent_until a, Window_spent_until b -> Window_spent_until (Float.max a b)
;;

let alternatives left right =
  match left, right with
  | Window_has_room, _ | _, Window_has_room -> Window_has_room
  | Window_spent_open, _ | _, Window_spent_open -> Window_spent_open
  | Window_spent_until a, Window_spent_until b -> Window_spent_until (Float.min a b)
;;

module Group_map = Map.Make (Int)

let per_window ~now combine first rest =
  List.fold_left
    (fun result row -> combine result (gating_reading ~now row))
    (gating_reading ~now first) rest
;;

let per_model_group ~now (first : recorded) rest =
  match first.window.model_group with
  | None ->
    (* Old journals carry no group positions. Never guess one from a name. *)
    if List.for_all (fun (r : recorded) -> Option.is_none r.window.model_group) rest
    then per_window ~now alternatives first rest
    else Window_has_room
  | Some initial ->
    (* Group positions are local to one complete report. A group with
       no applicable bucket, or a partial replay, cannot prove refusal. *)
    let rec collect groups = function
      | [] ->
        (match Group_map.bindings groups with
         | (_, first) :: others when Group_map.cardinal groups = initial.count ->
           List.fold_left (fun acc (_, reading) -> alternatives acc reading) first others
         | [] | _ :: _ -> Window_has_room)
      | (r : recorded) :: tail ->
        (match r.window.model_group with
         | Some group
           when group.count = initial.count && Float.equal r.observed_at first.observed_at ->
           let add prior =
             Some (same_calls (Option.value ~default:Window_has_room prior) (gating_reading ~now r))
           in
           collect (Group_map.update group.index add groups) tail
         | Some _ | None -> Window_has_room)
    in
    collect (Group_map.singleton initial.index (gating_reading ~now first)) rest
;;

let scope_room ~coverage ~now (held : recorded list) =
  match List.filter (fun (r : recorded) -> gates_model_calls r.window) held with
  | [] -> No_gating_window
  | first :: rest ->
    let reading =
      match coverage with
      | One_spent_window_refuses -> per_window ~now same_calls first rest
      | Every_window_must_be_spent -> per_window ~now alternatives first rest
      | Every_model_group_must_be_spent -> per_model_group ~now first rest
    in
    (match reading with
     | Window_has_room -> Room_left
     | Window_spent_open -> Spent_without_reset
     | Window_spent_until at -> Spent_until at)
;;

(* A report is not a refusal, so it can say a scope has no room but never that
   it has some: a stated window the table already holds stands until its own
   reset, and only a success clears an observation. *)
let rest_scope ~scope ~coverage ~now held =
  match scope_room ~coverage ~now held with
  | Spent_until resets_at -> Runtime_quota_window.note_read_spent_until ~scope ~resets_at
  | Spent_without_reset -> Runtime_quota_window.note_read_without_reset_at ~now ~scope
  | No_gating_window | Room_left -> ()
;;

let is_person_scope scope =
  match Runtime_quota_window.owner scope with
  | Person_api_key_of (_ : Authz_types.Provider_account_id.t) -> true
  | Credential_at (Source_file path | Source_official_client_home { client = _; home = path }) ->
    Runtime_account_access.is_person_home path
  | Credential_at (Source_provider_row (_ : string) | Source_env (_ : string)) -> false
;;

let record ~scope ~observed_at (report : report) =
  if is_person_scope scope then () else
  let shape = report_shape report.source in
  match shape, report.windows with
  | Sparse_update, [] -> ()
  | (Complete_snapshot | Sparse_update), _ ->
    let accepted = Stdlib.Mutex.protect mu (fun () ->
      let held = scope_entry scope in
      let observations, applied = Observations.apply_report ~observed_at report held.observations in
      match applied with
      | No_change -> None
      | Ordering_only ->
        Hashtbl.replace table scope { held with observations };
        None
      | Accepted accepted ->
        Hashtbl.replace table scope { observations; listed = true };
        Some (accepted, observations))
    in
    Option.iter (fun (accepted, observations) ->
      Option.iter
        (fun coverage ->
           rest_scope ~scope ~coverage ~now:observed_at
             (List.filter (fun (r : recorded) -> r.source = report.source)
                (Observations.recorded_windows observations)))
        (gate_coverage report.source);
      try (Atomic.get record_observer) ~scope ~observed_at accepted
       with Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
              mark_record_observer_failure observed_at;
              Log.Runtime.warn "provider usage history sink failed: %s"
                (Printexc.to_string exn)) accepted
;;

(* Reports read back from the durable history after a restart. They enter
   the table at the time each was first observed and are not handed to the
   sink, which already holds them. The rest they imply is read at [now], not
   at those earlier times: a reset that has passed since rests nothing. A
   spent window without a stated reset rests nothing either, because that
   rest runs from the moment of observation and the moment was before the
   restart. *)
let restore ~scope ~now (reports : (float * report) list) =
  if is_person_scope scope then () else match reports with
  | [] -> ()
  | _ :: _ ->
    let observations =
      Stdlib.Mutex.protect mu (fun () ->
        let held = (scope_entry scope).observations in
        let next =
          List.fold_left
            (fun held (observed_at, report) ->
               fst (Observations.apply_report ~observed_at report held))
            held
            reports
        in
        Hashtbl.replace table scope { observations = next; listed = true };
        next)
    in
    let recorded = Observations.recorded_windows observations in
    let sources =
      List.fold_left
        (fun sources (_, (report : report)) ->
           if List.mem report.source sources then sources else report.source :: sources)
        []
        reports
    in
    List.iter
      (fun source ->
         match gate_coverage source with
         | None -> ()
         | Some coverage ->
           (match
              scope_room
                ~coverage
                ~now
                (List.filter (fun (r : recorded) -> r.source = source) recorded)
            with
            | Spent_until resets_at -> Runtime_quota_window.note_read_spent_until ~scope ~resets_at
            | Spent_without_reset | No_gating_window | Room_left -> ()))
      sources
;;

let state ~scope =
  let observations =
    Stdlib.Mutex.protect mu (fun () -> (scope_entry scope).observations)
  in
  Observations.state observations
;;

let recorded_scopes () =
  Stdlib.Mutex.protect mu (fun () ->
    Hashtbl.fold (fun scope entry acc -> if entry.listed then scope :: acc else acc) table [])
;;
