let schema = "masc.runtime_verification.v1"

let default_timeout_s = 120.

type code =
  | Missing_credential
  | Invalid_credential
  | Unsupported_runtime
  | Tools_not_declared
  | Invalid_configuration
  | Client_not_authenticated
  | Client_not_started
  | Account_not_authorized
  | Rate_limited
  | Quota_exhausted
  | Provider_overloaded
  | Provider_auth_refused
  | Key_refused
  | Provider_unreachable
  | Model_not_found
  | Provider_rejected
  | Timed_out
  | Tool_not_called
  | Tool_result_not_consumed
  | Empty_response
  | Model_unreported
[@@deriving enumerate]

let code_name = function
  | Missing_credential -> "missing_credential"
  | Invalid_credential -> "invalid_credential"
  | Unsupported_runtime -> "unsupported_runtime"
  | Tools_not_declared -> "tools_not_declared"
  | Invalid_configuration -> "invalid_configuration"
  | Client_not_authenticated -> "client_not_authenticated"
  | Client_not_started -> "client_not_started"
  | Account_not_authorized -> "account_not_authorized"
  | Rate_limited -> "rate_limited"
  | Quota_exhausted -> "quota_exhausted"
  | Provider_overloaded -> "provider_overloaded"
  | Provider_auth_refused -> "provider_auth_refused"
  | Key_refused -> "key_refused"
  | Provider_unreachable -> "provider_unreachable"
  | Model_not_found -> "model_not_found"
  | Provider_rejected -> "provider_rejected"
  | Timed_out -> "timed_out"
  | Tool_not_called -> "tool_not_called"
  | Tool_result_not_consumed -> "tool_result_not_consumed"
  | Empty_response -> "empty_response"
  | Model_unreported -> "model_unreported"
;;

let by_name = List.map (fun code -> code_name code, code) all_of_code
let find_code name = List.assoc_opt name by_name

type status = Verified | Failed | Unavailable

module Laws = Runtime_verification_laws

(* A refusal reports no observation. Only the four failures below describe
   a reply from a model. *)
let classification = function
  | None -> Verified, Laws.Answered Passed
  | Some Empty_response -> Failed, Laws.Answered Empty
  | Some Model_unreported -> Failed, Laws.Answered Unidentified
  | Some Tool_not_called -> Failed, Laws.Answered No_call
  | Some Tool_result_not_consumed -> Failed, Laws.Answered Unconsumed
  | Some (Missing_credential | Invalid_credential | Unsupported_runtime | Tools_not_declared
         | Client_not_started | Account_not_authorized) -> Unavailable, Laws.Before_call
  | Some (Invalid_configuration | Client_not_authenticated) -> Unavailable, Laws.Interrupted
  | Some (Rate_limited | Quota_exhausted | Provider_overloaded | Provider_auth_refused
         | Key_refused | Provider_unreachable | Model_not_found | Provider_rejected | Timed_out) ->
    Failed, Laws.Interrupted
;;

let status code = fst (classification code)

let status_name = function
  | Verified -> "verified"
  | Failed -> "failed"
  | Unavailable -> "unavailable"
;;

let exit_code = function
  | Verified -> 0
  | Failed -> 1
  | Unavailable -> 2
;;

let agrees code ~response ~observed_model ~tool_called ~tool_roundtrip =
  let _, claim = classification code in
  match observed_model with
  | Some model when String.trim model = "" -> false
  | None | Some _ ->
    Laws.agrees claim response (Option.is_some observed_model) tool_called tool_roundtrip
;;
