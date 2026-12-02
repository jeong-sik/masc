type unavailable =
  | Missing_credential of string
  | Invalid_credential of string
  | Unsupported_runtime
  | Tools_not_declared
  | Invalid_configuration of string
  | Client_not_authenticated of string
  | Client_not_started of string
  | Account_not_authorized of string

type failure =
  | Unavailable of unavailable
  | Rate_limited of string
  | Quota_exhausted of string
  | Provider_overloaded of string
  | Provider_auth_refused of string
  | Key_refused of string
  | Provider_unreachable of string
  | Model_not_found of string
  | Provider_rejected of string
  | Timed_out
  | Tool_not_called
  | Tool_result_not_consumed
  | Empty_response
  | Model_unreported

type observation =
  { model : string
  ; text : string
  }

type result =
  { runtime_id : string
  ; selected_model : string
  ; observed_model : string option
  ; response : bool
  ; tool_called : bool
  ; tool_roundtrip : bool
  ; failure : failure option
  }

let failure_code = function
  | Unavailable (Missing_credential _) -> "missing_credential"
  | Unavailable (Invalid_credential _) -> "invalid_credential"
  | Unavailable Unsupported_runtime -> "unsupported_runtime"
  | Unavailable Tools_not_declared -> "tools_not_declared"
  | Unavailable (Invalid_configuration _) -> "invalid_configuration"
  | Unavailable (Client_not_authenticated _) -> "client_not_authenticated"
  | Unavailable (Client_not_started _) -> "client_not_started"
  | Unavailable (Account_not_authorized _) -> "account_not_authorized"
  | Rate_limited _ -> "rate_limited"
  | Quota_exhausted _ -> "quota_exhausted"
  | Provider_overloaded _ -> "provider_overloaded"
  | Provider_auth_refused _ -> "provider_auth_refused"
  | Key_refused _ -> "key_refused"
  | Provider_unreachable _ -> "provider_unreachable"
  | Model_not_found _ -> "model_not_found"
  | Provider_rejected _ -> "provider_rejected"
  | Timed_out -> "timed_out"
  | Tool_not_called -> "tool_not_called"
  | Tool_result_not_consumed -> "tool_result_not_consumed"
  | Empty_response -> "empty_response"
  | Model_unreported -> "model_unreported"
;;

let failure_message = function
  | Unavailable (Missing_credential _) ->
    "The selected runtime's configured credential is unavailable."
  | Unavailable (Invalid_credential _) ->
    "The selected runtime's declared credential could not be used."
  | Unavailable Unsupported_runtime ->
    "This transport has no readiness tool roundtrip yet."
  | Unavailable Tools_not_declared -> "This model binding does not declare tool calling."
  | Unavailable (Invalid_configuration _) ->
    "The selected runtime configuration is invalid."
  | Unavailable (Client_not_authenticated _) ->
    "The configured client reports no sign-in. Sign in with the client itself, or \
     export its credential variables."
  | Unavailable (Client_not_started _) -> "The configured client could not be started."
  | Unavailable (Account_not_authorized _) ->
    "This process may not start the client on this account for the check."
  | Rate_limited _ ->
    "The provider is rate limiting this account (a request limit or usage window). \
     The configuration is fine; wait and retry, or continue with another connection."
  | Quota_exhausted _ ->
    "The account's quota, balance or plan usage window is used up. A usage window can \
     take hours or days to reopen and a balance needs a billing change; choose another \
     connection or configure later."
  | Provider_overloaded _ ->
    "The provider is overloaded or returned a server error. The problem is on the \
     provider's side; retry shortly or choose another connection."
  | Provider_auth_refused _ ->
    "The provider refused the credential or account access. Check the API key or \
     sign-in, and whether the account can use this model."
  | Key_refused _ ->
    "The provider refused the API key of this account. Check at the provider that the \
     key is still valid: a key that was revoked, disabled or mistyped is refused this way."
  | Provider_unreachable _ ->
    "The provider could not be reached. Check the endpoint URL, proxy and network."
  | Model_not_found _ ->
    "The endpoint does not serve this model. Check the model name against the \
     endpoint's model list, or choose the model again."
  | Provider_rejected _ ->
    "The selected model request failed; check model access, endpoint and authentication."
  | Timed_out -> "The selected runtime did not finish verification before its deadline."
  | Tool_not_called -> "The model answered without calling the readiness tool."
  | Tool_result_not_consumed ->
    "The model did not return the challenge from the actual tool result."
  | Empty_response -> "The selected model returned no assistant response."
  | Model_unreported -> "The runtime returned no observed model identity."
;;

(* The client already wrote an account of what it looked for and did not find;
   without this it is discarded and every unavailable client reads the same. *)
let failure_detail = function
  | Unavailable (Missing_credential detail)
  | Unavailable (Invalid_credential detail)
  | Unavailable (Invalid_configuration detail)
  | Unavailable (Client_not_authenticated detail)
  | Unavailable (Client_not_started detail)
  | Unavailable (Account_not_authorized detail)
  | Rate_limited detail
  | Quota_exhausted detail
  | Provider_overloaded detail
  | Provider_auth_refused detail
  | Key_refused detail
  | Provider_unreachable detail
  | Model_not_found detail
  | Provider_rejected detail -> Some detail
  | Unavailable (Unsupported_runtime | Tools_not_declared)
  | Timed_out
  | Tool_not_called
  | Tool_result_not_consumed
  | Empty_response
  | Model_unreported -> None
;;

(* Why the run stopped short of completing. A verification run declares one
   tool and asks one question, so every yield here is a refusal to answer it,
   and the operator needs to know which. *)
let unfinished_run_reason (stop_reason : Runtime_agent.stop_reason) =
  match stop_reason with
  | Runtime_agent.Completed _ -> "the run completed"
  | Runtime_agent.Yielded_to_durable_stimulus { turns_used; _ } ->
    Printf.sprintf "the run yielded to a durable stimulus after %d turns" turns_used
  | Runtime_agent.InputRequired { turns_used; request } ->
    Printf.sprintf
      "the run asked for operator input after %d turns: %s"
      turns_used
      request.Agent_core.Error.question
;;

let schema = "masc.runtime_verification.v1"
let unavailable_status = "unavailable"

let status_of_failure = function
  | None -> "verified"
  | Some (Unavailable _) -> unavailable_status
  | Some
      ( Rate_limited _ | Quota_exhausted _ | Provider_overloaded _ | Provider_auth_refused _
      | Key_refused _
      | Provider_unreachable _ | Model_not_found _ | Provider_rejected _ | Timed_out | Tool_not_called | Tool_result_not_consumed
      | Empty_response | Model_unreported ) -> "failed"
;;

let json ~with_detail result =
  `Assoc
    [ "schema", `String schema
    ; "runtime_id", `String result.runtime_id
    ; "model", `String result.selected_model
    ; ( "observed_model"
      , match result.observed_model with
        | None -> `Null
        | Some model -> `String model )
    ; "status", `String (status_of_failure result.failure)
    ; ( "checks"
      , `Assoc
          [ "response", `Bool result.response
          ; "tool_called", `Bool result.tool_called
          ; "tool_roundtrip", `Bool result.tool_roundtrip
          ] )
    ; ( "failure"
      , match result.failure with
        | None -> `Null
        | Some failure ->
          `Assoc
            [ "code", `String (failure_code failure)
            ; "message", `String (failure_message failure)
            ; ( "detail"
              , match with_detail, failure_detail failure with
                | false, (None | Some _) | true, None -> `Null
                | true, Some detail -> `String detail )
            ] )
    ]
;;

let to_json = json ~with_detail:true
let to_member_json = json ~with_detail:false

let unavailable_to_json ?detail ~runtime_id ~code ~message () =
  `Assoc
    [ "schema", `String schema
    ; "runtime_id", `String runtime_id
    ; "model", `Null
    ; "observed_model", `Null
    ; "status", `String unavailable_status
    ; ( "checks"
      , `Assoc
          [ "response", `Bool false
          ; "tool_called", `Bool false
          ; "tool_roundtrip", `Bool false
          ] )
    ; ( "failure"
      , `Assoc
          [ "code", `String code
          ; "message", `String message
          ; ( "detail"
            , match detail with
              | None -> `Null
              | Some d -> `String d )
          ] )
    ]
;;

let exit_code result =
  match result.failure with
  | None -> 0
  | Some (Unavailable _) -> 2
  | Some (Rate_limited _) | Some (Quota_exhausted _) | Some (Provider_overloaded _)
  | Some (Provider_auth_refused _) | Some (Key_refused _) | Some (Provider_unreachable _)
  | Some (Model_not_found _)
  | Some (Provider_rejected _) | Some (Timed_out) | Some (Tool_not_called)
  | Some (Tool_result_not_consumed) | Some (Empty_response) | Some (Model_unreported) -> 1
;;

type unmeasured =
  { runtime_id : string
  ; code : string
  ; message : string
  ; detail : string option
  }

type report =
  | Measured of result
  | Unmeasured of unmeasured

(* The inverse of [failure_code] and [failure_detail]: a code that carries an
   account must arrive with one, and a code that carries none must arrive
   without, so a document cannot claim a detail the producer never wrote. *)
let failure_of_code ~code ~detail =
  match code, detail with
  | "missing_credential", Some detail -> Ok (Unavailable (Missing_credential detail))
  | "invalid_credential", Some detail -> Ok (Unavailable (Invalid_credential detail))
  | "unsupported_runtime", None -> Ok (Unavailable Unsupported_runtime)
  | "tools_not_declared", None -> Ok (Unavailable Tools_not_declared)
  | "invalid_configuration", Some detail -> Ok (Unavailable (Invalid_configuration detail))
  | "client_not_authenticated", Some detail ->
    Ok (Unavailable (Client_not_authenticated detail))
  | "client_not_started", Some detail -> Ok (Unavailable (Client_not_started detail))
  | "account_not_authorized", Some detail -> Ok (Unavailable (Account_not_authorized detail))
  | "rate_limited", Some detail -> Ok (Rate_limited detail)
  | "quota_exhausted", Some detail -> Ok (Quota_exhausted detail)
  | "provider_overloaded", Some detail -> Ok (Provider_overloaded detail)
  | "provider_auth_refused", Some detail -> Ok (Provider_auth_refused detail)
  | "key_refused", Some detail -> Ok (Key_refused detail)
  | "provider_unreachable", Some detail -> Ok (Provider_unreachable detail)
  | "model_not_found", Some detail -> Ok (Model_not_found detail)
  | "provider_rejected", Some detail -> Ok (Provider_rejected detail)
  | "timed_out", None -> Ok Timed_out
  | "tool_not_called", None -> Ok Tool_not_called
  | "tool_result_not_consumed", None -> Ok Tool_result_not_consumed
  | "empty_response", None -> Ok Empty_response
  | "model_unreported", None -> Ok Model_unreported
  | ( ( "missing_credential" | "invalid_credential" | "invalid_configuration"
      | "client_not_authenticated" | "client_not_started" | "rate_limited"
      | "quota_exhausted" | "provider_overloaded" | "provider_auth_refused" | "key_refused"
      | "provider_unreachable" | "model_not_found" | "provider_rejected" )
    , None ) -> Error (Printf.sprintf "failure code %S arrived without its detail" code)
  | ( ( "unsupported_runtime" | "tools_not_declared" | "timed_out" | "tool_not_called"
      | "tool_result_not_consumed" | "empty_response" | "model_unreported" )
    , Some _ ) -> Error (Printf.sprintf "failure code %S carries no detail" code)
  | code, (None | Some _) -> Error (Printf.sprintf "unknown failure code %S" code)
;;

open Result.Syntax

let of_json json =
  let object_fields ~name = function
    | `Assoc fields ->
      let rec unique = function
        | [] -> true
        | (key, _) :: rest -> (not (List.mem_assoc key rest)) && unique rest
      in
      if unique fields then Ok fields else Error (name ^ " repeats a key")
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Tuple _
    | `Variant _ -> Error (name ^ " is not an object")
  in
  let exact_keys ~name expected fields =
    let actual = List.sort String.compare (List.map fst fields) in
    if actual = List.sort String.compare expected
    then Ok ()
    else
      Error
        (Printf.sprintf
           "%s has keys %s, expected %s"
           name
           (String.concat "," actual)
           (String.concat "," expected))
  in
  let string ~name = function
    | `String value -> Ok value
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Tuple _ | `Variant _
    | `Assoc _ -> Error (name ^ " is not a string")
  in
  let string_or_null ~name = function
    | `Null -> Ok None
    | `String value -> Ok (Some value)
    | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Tuple _ | `Variant _ | `Assoc _ ->
      Error (name ^ " is neither a string nor null")
  in
  let bool ~name = function
    | `Bool value -> Ok value
    | `Null | `String _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Tuple _ | `Variant _
    | `Assoc _ -> Error (name ^ " is not a boolean")
  in
  let* fields = object_fields ~name:"report" json in
  let* () =
    exact_keys
      ~name:"report"
      [ "schema"; "runtime_id"; "model"; "observed_model"; "status"; "checks"; "failure" ]
      fields
  in
  let field key = List.assoc key fields in
  let* found_schema = string ~name:"schema" (field "schema") in
  let* () =
    if String.equal found_schema schema
    then Ok ()
    else Error (Printf.sprintf "schema %S is not %S" found_schema schema)
  in
  let* runtime_id = string ~name:"runtime_id" (field "runtime_id") in
  let* selected_model = string_or_null ~name:"model" (field "model") in
  let* observed_model = string_or_null ~name:"observed_model" (field "observed_model") in
  let* status = string ~name:"status" (field "status") in
  let* checks = object_fields ~name:"checks" (field "checks") in
  let* () = exact_keys ~name:"checks" [ "response"; "tool_called"; "tool_roundtrip" ] checks in
  let* response = bool ~name:"checks.response" (List.assoc "response" checks) in
  let* tool_called = bool ~name:"checks.tool_called" (List.assoc "tool_called" checks) in
  let* tool_roundtrip =
    bool ~name:"checks.tool_roundtrip" (List.assoc "tool_roundtrip" checks)
  in
  let* failure =
    match field "failure" with
    | `Null -> Ok None
    | ( `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Tuple _
      | `Variant _ | `Assoc _ ) as other ->
      let* failure = object_fields ~name:"failure" other in
      let* () = exact_keys ~name:"failure" [ "code"; "message"; "detail" ] failure in
      let* code = string ~name:"failure.code" (List.assoc "code" failure) in
      let* message = string ~name:"failure.message" (List.assoc "message" failure) in
      let* detail = string_or_null ~name:"failure.detail" (List.assoc "detail" failure) in
      Ok (Some (code, message, detail))
  in
  match selected_model, failure with
  | Some selected_model, (None | Some _) ->
    let* failure =
      match failure with
      | None -> Ok None
      | Some (code, _, detail) ->
        let* failure = failure_of_code ~code ~detail in
        Ok (Some failure)
    in
    let derived = status_of_failure failure in
    let* () =
      if String.equal status derived
      then Ok ()
      else Error (Printf.sprintf "status %S disagrees with the failure (%s)" status derived)
    in
    let* () =
      if tool_roundtrip = (failure = None)
      then Ok ()
      else Error "checks.tool_roundtrip disagrees with the failure"
    in
    Ok
      (Measured
         { runtime_id
         ; selected_model
         ; observed_model
         ; response
         ; tool_called
         ; tool_roundtrip
         ; failure
         })
  | None, None -> Error "a report without a model must carry a failure"
  | None, Some (code, message, detail) ->
    let* () =
      if String.equal status unavailable_status
      then Ok ()
      else Error (Printf.sprintf "status %S on a report without a model" status)
    in
    let* () =
      match observed_model, response, tool_called, tool_roundtrip with
      | None, false, false, false -> Ok ()
      | (None | Some _), (true | false), (true | false), (true | false) ->
        Error "a report without a model claims an observation or a check"
    in
    Ok (Unmeasured { runtime_id; code; message; detail })
;;

let input_schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc []
    ; "required", `List []
    ; "additionalProperties", `Bool false
    ]
;;

let prompt =
  "Verify this exact model connection. Call runtime_readiness_challenge with no \
   arguments. Read its result, then reply with only the JSON object {\"challenge\":\"the \
   exact challenge returned by the tool\"}. Do not invent a challenge or use other \
   tools."
;;

let measure ~runtime_id ~selected_model ~challenge ~run =
  let called = ref false in
  let tool : Runtime_official_client_tool.dynamic_tool =
    { name = "runtime_readiness_challenge"
    ; description =
        "Return a fresh readiness challenge. This tool has no external effects."
    ; input_schema
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = (fun _ -> Agent_core.Tool.Effect_possible)
    ; call =
        (fun ~call_id:_ input ->
          match input with
          | `Assoc [] ->
            called := true;
            { success = true
            ; content = Yojson.Safe.to_string (`Assoc [ "challenge", `String challenge ])
            ; content_blocks = None; abort_turn = None; on_response_sent = None
            }
          | _ ->
            { success = false
            ; content = "This tool accepts an empty object only."
            ; content_blocks = None; abort_turn = None; on_response_sent = None
            })
    }
  in
  let observed, response, failure =
    match run tool ~prompt with
    | Error failure -> None, false, Some failure
    | Ok observation ->
      let response = String.trim observation.text <> "" in
      let consumed =
        try
          match Yojson.Safe.from_string observation.text with
          | `Assoc [ ("challenge", `String value) ] -> String.equal value challenge
          | _ -> false
        with
        | Yojson.Json_error _ -> false
      in
      let failure =
        if not response
        then Some Empty_response
        else if String.trim observation.model = ""
        then Some Model_unreported
        else if not !called
        then Some Tool_not_called
        else if not consumed
        then Some Tool_result_not_consumed
        else None
      in
      ( (if String.trim observation.model = "" then None else Some observation.model)
      , response
      , failure )
  in
  { runtime_id
  ; selected_model
  ; observed_model = observed
  ; response
  ; tool_called = !called
  ; tool_roundtrip = failure = None
  ; failure
  }
;;

let initial_runtime_id ~default_runtime_id ~assignments ~lanes ~keeper_name =
  let assigned_id =
    (* DET-OK: absence of an explicit Keeper assignment inherits the already
       validated workspace default by routing contract; no parse error is hidden. *)
    match List.assoc_opt keeper_name assignments with
    | Some id -> id
    | None -> default_runtime_id
  in
  match List.find_opt (fun (lane : Runtime_lane.t) -> lane.id = assigned_id) lanes with
  | None -> Some assigned_id
  | Some lane ->
    (match Runtime_lane.ordered_candidates lane with
     | [] -> None
     | candidate :: _ -> Some candidate)
;;

(* A refused verification names its cause: a 429 the operator only waits out,
   a spent quota and a refused key need different answers. The cause is read
   from the typed error each transport already produces, never from its
   wording. *)
let with_retry_after retry_after detail =
  match Keeper_runtime_failure_route.usable_retry_after retry_after with
  | None -> detail
  | Some seconds ->
    Printf.sprintf "%s (provider asks to retry after %.0fs)" detail (Float.ceil seconds)
;;

(* Claude Code reports which usage windows refused and when they reopen; the
   operator is told the time instead of "hours or days". A spent window can
   be hours or days, so it reads as a used-up quota; a throttle is a short
   rate limit. *)
let claude_quota_failure (block : Runtime_claude_code.quota_block) detail =
  match block with
  | Runtime_claude_code.Rate_throttled -> Rate_limited detail
  | Runtime_claude_code.Quota_spent { resets_at; windows } ->
    let window =
      match windows with
      | [] -> None
      | _ :: _ -> Some ("window " ^ Runtime_claude_code.quota_windows_label windows)
    in
    let reopens =
      Option.bind resets_at (fun seconds ->
        Option.map
          (fun time -> "reopens " ^ Ptime.to_rfc3339 ~tz_offset_s:0 time)
          (Ptime.of_float_s (float_of_int seconds)))
    in
    Quota_exhausted
      (match List.filter_map Fun.id [ window; reopens ] with
       | [] -> detail
       | parts -> Printf.sprintf "%s (%s)" detail (String.concat ", " parts))
;;

(* HTTP 401 and 403 from the provider are a refused credential or account.
   Claude Code retries a refused provider request on its own and reports each
   retry as a stream notice, so the deadline can pass while it is still
   retrying; the status on that notice gives the same verdict a terminal
   result with the status gives. *)
let claude_auth_status = function
  | Some ((401 | 403) as status) -> Some status
  | Some _ | None -> None
;;

let http_status_name status = Printf.sprintf "HTTP %d" status

(* A child that inherits an environment credential runs on it before the
   signed-in account, so a refusal on that child names the credential's source
   as a candidate rather than the account the operator looks at first. An
   account that runs on a key of a file inherits none: the key in the
   environment of its child is the key of the account. *)
let claude_auth_refusal ~account ~named detail =
  let official = Runtime_account_access.account account in
  let inherited =
    match Runtime_official_account.key_file official with
    | Some (_ : string) -> ""
    | None ->
      if Runtime_claude_code.runs_on_environment_credential
           (Runtime_official_account.Captured official)
      then
        " (this child inherited an environment credential, which Claude Code uses \
         before the signed-in account)"
      else ""
  in
  Provider_auth_refused (Printf.sprintf "%s: %s%s" named detail inherited)
;;

(* What a 401 or a 403 of the provider says of the account of the child: on
   an account that runs on a key of a file, a 401 is the refusal of that key
   ([Runtime_claude_code.key_refused]). *)
let claude_status_refusal ~account ~status detail =
  if Runtime_claude_code.key_refused account ~api_error_status:(Some status)
  then Key_refused (Printf.sprintf "%s: %s" (http_status_name status) detail)
  else claude_auth_refusal ~account ~named:(http_status_name status) detail
;;

let failure_of_agent_core_error ?(is_person_key = false) error =
  let module Route = Keeper_runtime_failure_route in
  let detail = Agent_core.Error.to_string error in
  match Route.route_of_error ~boundary:Route.Agent_core_execution error with
  | Route.Retry_after_observed { retry_class = Route.Rate_limited; retry_after } ->
    Rate_limited (with_retry_after retry_after detail)
  | Route.Retry_after_observed { retry_class = Route.Hard_quota (Route.Payment_refused | Route.Provider_quota_refused); retry_after } ->
    Quota_exhausted (with_retry_after retry_after detail)
  | Route.Retry_after_observed
      { retry_class = Route.Provider_capacity | Route.Server_error; retry_after } ->
    Provider_overloaded (with_retry_after retry_after detail)
  | Route.Retry_after_observed
      { retry_class = Route.Network_transient | Route.Connection_not_opened; _ } ->
    Provider_unreachable detail
  | Route.Retry_after_observed
      { retry_class = Route.Provider_timeout | Route.Local_admission_timeout; _ } -> Timed_out
  | Route.Retry_after_observed { retry_class = Route.Empty_completion _; _ } ->
    Provider_rejected detail
  | Route.Rotate_now { rotate = Route.Auth_failed } ->
    if is_person_key then Key_refused detail else Provider_auth_refused detail
  | Route.Rotate_now { rotate = Route.Authorization_refused } ->
    Provider_auth_refused detail
  | Route.Rotate_now { rotate = Route.Model_unavailable } -> Model_not_found detail
  (* Listed, not wildcarded: a new rotate class must be placed here on
     purpose rather than fall silently into the undifferentiated refusal. *)
  | Route.Rotate_now
      { rotate =
          ( Route.Resumable_cli_session | Route.Candidates_filtered
          | Route.Runtime_exhausted | Route.No_progress_empty
          | Route.No_progress_thinking_only | Route.No_progress_truncated
          | Route.Refusal_body_not_received
          | Route.Admission | Route.Provider_reported_failure
          | Route.Request_refused | Route.Provider_wire_defect
          | Route.Server_error_not_transient | Route.Context_window_exceeded )
      }
  | Route.Exhausted_visible_alive _ -> Provider_rejected detail
;;

let failure_of_codex_turn detail (info : Runtime_codex_app_server.Codex_error_info.t option) =
  match info with
  | Some Rate_limit_exceeded -> Rate_limited detail
  (* The plan's usage window: five hours or a week, not a short wait. *)
  | Some Usage_limit_exceeded -> Quota_exhausted detail
  | Some (Server_overloaded | Internal_server_error) -> Provider_overloaded detail
  | Some Unauthorized -> Provider_auth_refused detail
  | Some (Http_connection_failed _ | Response_stream_connection_failed _) ->
    Provider_unreachable detail
  (* A stream that disconnected had connected: the endpoint is reachable,
     so pointing the operator at the URL or proxy would send them to fix
     what works. *)
  | Some (Response_stream_disconnected _) -> Provider_overloaded detail
  | Some
      ( Session_budget_exceeded | Cyber_policy | Misalignment_policy_violation | Bad_request
      | Thread_rollback_failed | Sandbox_error | Other | Response_too_many_failed_attempts _
      | Active_turn_not_steerable _ | Unrecognized _ )
  | None -> Provider_rejected detail
;;

let not_authorized refusal =
  Unavailable (Account_not_authorized (Runtime_account_access.refusal_to_string refusal))
;;

let authorize ~account_request account =
  Runtime_account_access.authorize account_request account |> Result.map_error not_authorized
;;

(* Host clients are authorized per-request: Operator_call / registered
   Operator_keeper_turn succeed, while Person Keeper_turn / Own_account are
   always refused with Host_account. *)
let authorize_host ~account_request client =
  Runtime_account_access.authorize_host_for account_request client
  |> Result.map_error not_authorized
;;

(* An API provider sends with the host operator's credential
   ([Host_tool] / [Operator_call]) or a person's API key account on an
   authorized request ([authorize_api_for]). *)
let authorize_api ~account_request sealed =
  Runtime_account_access.authorize_api_for account_request sealed |> Result.map_error not_authorized
;;

(* The verification asks the model to call a tool, so a model that declares
   no tool calling ends it before any client starts. *)
let model_refusal (model : Runtime_schema.model_spec) =
  if model.tools_support then None else Some Tools_not_declared
;;

(* An Agent Core Runtime's tool calling is its capability record's, the
   catalog row's when the catalog knows the model, so the row's own
   [tools-support] does not refuse a model the turn would give tools. *)
let runtime_refusal (runtime : Runtime_instance.t) =
  if Runtime_tool_support.declares_tools runtime then None else Some Tools_not_declared
;;

let verify ~secure_random ~sw ~net ~mgr ~clock ?fs ~cwd ~cwd_path ~timeout_s ~account_request (runtime : Runtime_instance.t) =
  (* The refusal the client's latest report amounts to. Whichever ends the
     run first -- this window or the client's own timeout -- reads it. *)
  let refusal_before_deadline = ref None in
  let deadline_failure () = Option.value !refusal_before_deadline ~default:Timed_out in
  let run (tool : Runtime_official_client_tool.dynamic_tool) ~prompt =
    match runtime_refusal runtime with
    | Some unavailable -> Error (Unavailable unavailable)
    | None -> (
      match runtime.execution with
      | Runtime_execution.Acp execution ->
        (match authorize_host ~account_request (Runtime_account_access.Acp_client execution.driver) with
         | Error failure -> Error failure
         | Ok _host ->
           Eio.Switch.run (fun acp_sw ->
             let map_err = function
               | (Runtime_acp_client.Spawn_refused _ | Runtime_acp_client.Preparation_failed _) as
                 err ->
                 Error (Unavailable (Client_not_started (Runtime_acp_client.error_to_string err)))
               | Runtime_acp_client.Invalid_config _ as err ->
                 Error (Unavailable (Invalid_configuration (Runtime_acp_client.error_to_string err)))
               | Runtime_acp_client.Timeout _ -> Error Timed_out
               | ( Runtime_acp_client.Protocol_error _
                 | Runtime_acp_client.Rpc_error _
                 | Runtime_acp_client.Host_turn_failed _
                 | Runtime_acp_client.Process_exited _
                 | Runtime_acp_client.Client_closed
                 | Runtime_acp_client.Message_over_client_limit _ ) as err ->
                 Error (Provider_rejected (Runtime_acp_client.error_to_string err))
             in
             match Runtime_acp_client.create_isolated_workspace ~sw:acp_sw ~prefix:"verify" () with
             | Error err -> map_err err
             | Ok isolated_cwd ->
               let active_client : Runtime_acp_client.t option Atomic.t = Atomic.make None in
               let mcp_server_name =
                 Runtime_acp_client.bridge_server_name execution.driver ~owner:runtime.id
               in
               let bridge =
                 Runtime_official_client_mcp_http.start
                   ~sw:acp_sw
                   ~net
                   ~secure_random
                   ~server_name:mcp_server_name
                   ~tool_specs:(fun () ->
                     [ `Assoc
                         [ "name", `String tool.name
                         ; "description", `String tool.description
                         ; "inputSchema", tool.input_schema
                         ]
                     ])
                   ~tool_execution_mode:(fun ~name ~arguments ->
                     if String.equal name tool.name
                     then Some (tool.execution_mode arguments)
                     else None)
                   ~call_tool:(fun ~name ~call_id ~arguments ->
                     if String.equal name tool.name
                     then (
                       let run_call () = tool.call ~call_id arguments in
                       let res =
                         match Atomic.get active_client with
                         | Some client -> Runtime_acp_client.with_external_activity client run_call
                         | None -> run_call ()
                       in
                       Some
                         { Runtime_official_client_mcp_http.outcome =
                             { Runtime_official_client_mcp.success = res.success
                             ; content = res.content
                             ; content_blocks = res.content_blocks
                             }
                         ; stop = res.abort_turn
                         ; after_response_sent = ignore
                         })
                     else None)
                   ()
               in
               let mcp_server = Runtime_acp_client.mcp_http_server_of_bridge bridge in
               let acp_config : Runtime_acp_client.config =
                 { driver = execution.driver
                 ; cli_path = execution.cli_path
                 ; args = execution.args
                 ; strip_env = execution.strip_env
                 ; skills_dirs = []
                 ; contributor_mode = execution.contributor_mode
                 ; cwd = isolated_cwd
                 ; oauth_source = execution.oauth_source
                 ; dangerously_skip_permissions = false
                 ; agent_compaction = None
                 ; git_author_environment = []
                 }
               in
               match
                 Runtime_acp_client.start
                   ~sw:acp_sw
                   ~proc_mgr:mgr
                   ~clock
                   ?fs
                   ~config:acp_config
                   ~mcp_server
                   ~native_posture:Runtime_native_tools.Native_none
                   ()
               with
               | Error err -> map_err err
               | Ok client ->
                 Atomic.set active_client (Some client);
                 let mode =
                   Runtime_acp_client.resolve_mode_for_posture
                     ~driver:execution.driver
                     ~posture:Runtime_native_tools.Native_none
                     ~configured_mode:execution.mode
                 in
                 let effort =
                   Runtime_acp_client.resolve_effective_effort
                     ?model_effort:runtime.model.reasoning_effort
                     ?provider_effort:execution.effort
                     ()
                 in
                 Fun.protect
                   ~finally:(fun () ->
                     Atomic.set active_client None;
                     Runtime_acp_client.close client)
                   (fun () ->
                      match
                        Runtime_acp_client.new_session
                          client
                          ~cwd:isolated_cwd
                          ~mcp_server
                          ~mode
                          ~model:execution.model
                          ?effort
                          ()
                      with
                      | Error err -> map_err err
                      | Ok session ->
                        (match
                           Runtime_acp_client.prompt
                             client
                             ~session_id:session.session_id
                             ~blocks:[ Runtime_acp_client.Text_block prompt ]
                             ~permission_policy:
                               (Runtime_acp_client.Allow_masc_mcp_only
                                  { mcp_server_name
                                  ; allowed_tool_names = [ tool.name ]
                                  })
                             ()
                         with
                         | Error err -> map_err err
                         | Ok res ->
                           if (Runtime_acp_client.capabilities client).close_session
                              && Runtime_acp_client.is_alive client
                           then
                             ignore
                               (Runtime_acp_client.close_session
                                  ~timeout_s:1.5
                                  client
                                  ~session_id:session.session_id
                                : (unit, Runtime_acp_client.error) Stdlib.result);
                           let observed_model =
                             match session.current_model_id with
                             | Some m when String.trim m <> "" -> m
                             | Some _ | None ->
                               Runtime_acp_client.model_selection_to_string execution.model
                           in
                           (* A host may narrate before it calls the tool; the
                              answer to check is the last message. *)
                           Ok { model = observed_model; text = res.final_message }))))
      | Runtime_execution.Antigravity_cli execution ->
        (match authorize_host ~account_request Runtime_account_access.Antigravity with
         | Error failure -> Error failure
         | Ok host ->
        let config = { (Runtime_antigravity.default_config ~cwd:cwd_path ~model:execution.model) with
          cli_path = execution.cli_path;
          effort = execution.effort;
          admission_timeout_s = Float.min timeout_s execution.timeout_s;
          timeout_s = Some timeout_s } in
        (match Runtime_verification_antigravity.run ~secure_random ~net ~mgr ~clock ~cwd
           ~directory:cwd_path ~host ~oauth_source:execution.oauth_source ~config ~tool ~prompt with
         | Ok result -> Ok {model=result.model; text=result.text}
         | Error Runtime_verification_antigravity.Private_home_unavailable ->
           Error (Unavailable (Client_not_authenticated "Antigravity private authentication could not be prepared"))
         | Error (Client_error (Runtime_antigravity.Spawn_refused _)) ->
           Error (Unavailable (Client_not_started "The Antigravity executable could not be started"))
         | Error (Client_error (Runtime_antigravity.Spawn_capacity_busy _ as err)) ->
           Error (Unavailable (Client_not_started (Runtime_antigravity.error_to_string err)))
         | Error (Client_error (Runtime_antigravity.Invalid_config _)) ->
           Error (Unavailable (Invalid_configuration "Antigravity readiness configuration is invalid"))
         | Error (Client_error (Runtime_antigravity.Timeout _)) -> Error Timed_out
         | Error (Client_error
             (( Runtime_antigravity.Protocol_error _
              | Runtime_antigravity.State_callback_failed _
              | Runtime_antigravity.Context_window_exceeded _
              | Runtime_antigravity.Turn_failed _
              | Runtime_antigravity.Result_not_completed _
              | Runtime_antigravity.Actions_denied _
              | Runtime_antigravity.Process_exited _
              | Runtime_antigravity.Child_fd_ceiling_exceeded _
              | Runtime_antigravity.Unhandled_exception _
              | Runtime_antigravity.Message_over_client_limit _ ) as err)) ->
           Error (Provider_rejected (Runtime_antigravity.error_to_string err))))
      | Runtime_execution.Agent_core sealed ->
        (match authorize_api ~account_request sealed with
         | Error failure -> Error failure
         | Ok provider_cfg ->
        (match
           Runtime_instance.validate_dispatch_credential ~provider_config:provider_cfg runtime
         with
         | Error (Runtime_instance.Required_env_credential_missing _ as error) ->
           Error
             (Unavailable
                (Missing_credential (Runtime_instance.dispatch_credential_error_to_string error)))
         | Error (Runtime_instance.Declared_credential_unavailable _ as error) ->
           Error
             (Unavailable
                (Invalid_credential (Runtime_instance.dispatch_credential_error_to_string error)))
         | Error (Runtime_instance.Undeclared_credential _ as error) ->
           Error
             (Unavailable
                (Missing_credential (Runtime_instance.dispatch_credential_error_to_string error)))
         | Error (Runtime_instance.Missing_credential_selection _ as error) ->
           Error
             (Unavailable
                (Invalid_configuration (Runtime_instance.dispatch_credential_error_to_string error)))
         | Ok () ->
           let provider_cfg =
             Runtime_thinking_seed.apply
               (Runtime_thinking_seed.of_model runtime.model)
               provider_cfg
           in
           (match
              Agent_core.Types.tool_schema_of_input_schema
                ~name:tool.name
                ~description:tool.description
                ~input_schema:tool.input_schema
                ()
            with
            | Error _ ->
              Error
                (Unavailable
                   (Invalid_configuration
                      "the readiness tool schema could not be built from this model \
                       binding"))
            | Ok schema ->
              let handler input =
                let result = tool.call ~call_id:"readiness" input in
                if result.success
                then Ok { Agent_core.Types.content = result.content; content_blocks = result.content_blocks; _meta = None }
                else
                  Error
                    { Agent_core.Types.message = result.content
                    ; recoverable = false
                    ; error_class = Some Agent_core.Types.Deterministic
                    }
              in
              let tools =
                [ Agent_core.Tool.of_schema
                    schema
                    (Agent_core.Tool.ignoring_execution_env handler)
                ]
              in
              (* No per-request deadline on the config: [measure] below runs
                 every arm, this one included, under the command's
                 [timeout_s] as one window on the command's [clock], over
                 the wait for the binding's admission permit, both provider
                 round trips and the tool call between them. A per-request
                 deadline would restart at each request, so two round trips
                 and a permit wait could take several of them. The two steps
                 no window ends mid-way, the name lookup and the process's
                 first trust-store load, are noted at
                 [Llm_provider.Http_client.pre_header_deadline]. *)
              let config =
                Runtime_agent.default_config
                  (* The readiness run keeps no checkpoint, so its history
                     media live as long as the run. *)
                  ~media_store:(Agent_core.History.Memory_store.create ())
                  ~name:"runtime-verification"
                  ~provider_cfg
                  ~system_prompt:prompt
                  ~tools
              in
              (match
                 Runtime_agent.run ~sw ~net ~config
                   ~execution_capture:(Runtime_agent.execution_capture config)
                   prompt
                 |> Result.map_error Runtime_agent.run_failure_error
               with
               | Error
                   ( Agent_core.Error.Provider (Llm_provider.Error.Timeout _)
                   | Agent_core.Error.Api (Agent_core.Retry.Timeout _) ) ->
                 (* Nothing on this path declares a deadline of its own, so
                    this arm is the mapping's completeness, not a producer
                    seen here. *)
                 Error Timed_out
               | Error
                   (( Agent_core.Error.Api
                        ( Agent_core.Retry.RateLimited _
                        | Agent_core.Retry.Overloaded _
                        | Agent_core.Retry.ServerError _
                        | Agent_core.Retry.AuthError _
                        | Agent_core.Retry.AuthorizationError _
                        | Agent_core.Retry.PaymentRequired _
                        | Agent_core.Retry.InvalidRequest _
                        | Agent_core.Retry.NotFound _
                        | Agent_core.Retry.ContextOverflow _
                        | Agent_core.Retry.InputCapacity _
                        | Agent_core.Retry.NetworkError _ | Agent_core.Retry.Connect_failed _ )
                    | Agent_core.Error.Provider
                        ( Llm_provider.Error.InvalidConfig _
                        | Llm_provider.Error.ParseError _
                        | Llm_provider.Error.ProviderWireError _
                        | Llm_provider.Error.ProviderReportedError _
                        | Llm_provider.Error.UnknownVariant _
                        | Llm_provider.Error.ProviderUnavailable _
                        | Llm_provider.Error.EmptyCompletion _
                        | Llm_provider.Error.RateLimit _
                        | Llm_provider.Error.HardQuota _
                        | Llm_provider.Error.CapacityExhausted _
                        | Llm_provider.Error.AuthError _
                        | Llm_provider.Error.AuthorizationError _
                        | Llm_provider.Error.ServerError _
                        | Llm_provider.Error.NetworkError _ | Llm_provider.Error.Connect_failed _
                        | Llm_provider.Error.InvalidRequest _
                        | Llm_provider.Error.NotFound _
                        | Llm_provider.Error.ProviderTerminal _ )
                    | Agent_core.Error.Agent _
                    | Agent_core.Error.Mcp _
                    | Agent_core.Error.Config _
                    | Agent_core.Error.Serialization _
                    | Agent_core.Error.Io _
                    | Agent_core.Error.Orchestration _
                    | Agent_core.Error.Media _
                    | Agent_core.Error.Internal _
                    | Agent_core.Error.Internal_carried _ ) as error) ->
                 Error
                   (failure_of_agent_core_error
                      ~is_person_key:(Runtime_account_access.is_person_api sealed)
                      error)
               | Ok result ->
                 (match result.stop_reason with
                  | Runtime_agent.Completed _ ->
                    Ok
                      { model = result.response.model
                      ; text = Agent_core.Types.text_of_response result.response
                      }
                  | (Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.InputRequired _) as stop_reason -> Error (Provider_rejected (unfinished_run_reason stop_reason)))))))
      | Runtime_execution.Claude_code execution ->
        (match authorize ~account_request execution.account_home with
         | Error failure -> Error failure
         | Ok account ->
        let config =
          { (Runtime_claude_code.default_config ~cwd:cwd_path) with
            cli_path = execution.cli_path
          ; model = execution.model
          ; admission_timeout_s = Float.min timeout_s execution.timeout_s
          ; timeout_s = Some timeout_s
          }
        in
        let reasoning_effort =
          Option.map Runtime_claude_code.cli_admitted_reasoning_effort
            runtime.model.reasoning_effort
        in
        (match
           Runtime_claude_code.run_turn
             ~dynamic_tools:[ tool ]
             ?reasoning_effort
             ~on_stream_event:(function
               | Runtime_claude_code.Provider_retry_observed retry ->
                 refusal_before_deadline :=
                   Option.map
                     (fun status ->
                        claude_status_refusal
                          ~account
                          ~status
                          (Printf.sprintf
                             "Claude Code was retrying the provider request (retry %d of %d)"
                             retry.Runtime_claude_api_retry.attempt
                             retry.Runtime_claude_api_retry.max_retries))
                     (claude_auth_status retry.Runtime_claude_api_retry.error_status)
               (* Anything else the client reports came from a provider answer or
                  from work after one, so the credential was accepted after the
                  retry that named a refusal. *)
               | Runtime_claude_code.Conversation_compacted
               | Runtime_claude_code.Turn_started _ | Runtime_claude_code.Text_delta _
               | Runtime_claude_code.Thinking_delta _
               | Runtime_claude_code.Child_content_observed _
               | Runtime_claude_code.Content_block_stopped _
               | Runtime_claude_code.Dynamic_tool_started _
               | Runtime_claude_code.Dynamic_tool_finished _
               | Runtime_claude_code.Native_tool_started _
               | Runtime_claude_code.Native_tool_finished _
               | Runtime_claude_code.Native_tool_progress _
               | Runtime_claude_code.Native_task_observed _
               | Runtime_claude_code.Usage_windows_reported _
               | Runtime_claude_code.Usage_reported _ | Runtime_claude_code.Turn_finished _
                 -> refusal_before_deadline := None)
             ~mgr
             ~clock
             ~cwd
             ~account
             config
             ~prompt
             ~images:[]
         with
         | Ok result -> Ok { model = result.model; text = result.text }
         | Error (Runtime_claude_code.Subscription_required _ as error) ->
           Error
             (Unavailable
                (Client_not_authenticated (Runtime_claude_code.error_to_string error)))
         | Error (Runtime_claude_code.Spawn_refused _ as error) ->
           Error
             (Unavailable (Client_not_started (Runtime_claude_code.error_to_string error)))
         | Error (Runtime_claude_code.Invalid_config _ as error) ->
           Error
             (Unavailable
                (Invalid_configuration (Runtime_claude_code.error_to_string error)))
         | Error (Runtime_claude_code.Timeout _) -> Error (deadline_failure ())
         | Error
             (Runtime_claude_code.Turn_failed_with_observation
                { api_error_status; api_error_cause; detail; _ } as error) ->
           (* A 401 or 403 names the refusal by itself, whatever cause came
              with it. A turn refused for a login past its time limit has a
              typed cause and no HTTP status. Any other status keeps its own
              reading even when an authentication diagnostic preceded it. *)
           (match claude_auth_status api_error_status, api_error_status, api_error_cause with
            | Some status, (Some _ | None), (Some _ | None) ->
              Error (claude_status_refusal ~account ~status detail)
            | None, None, Some Runtime_claude_code.Authentication_failed ->
              Error (claude_auth_refusal ~account ~named:"authentication_failed" detail)
            | None, Some _, Some Runtime_claude_code.Authentication_failed
            | None, (Some _ | None), (Some Runtime_claude_code.Other_api_error_cause | None) ->
              Error (Provider_rejected (Runtime_claude_code.error_to_string error)))
         | Error (Runtime_claude_code.Startup_refused { reason; api_error_status; detail } as error) ->
           (match claude_auth_status api_error_status, api_error_status, reason with
            | ( Some status
              , (Some _ | None)
              , ( Runtime_claude_code.Org_config_required_unavailable
                | Runtime_claude_code.Org_config_refused
                | Runtime_claude_code.Other_startup_failure _ ) ) ->
              Error (claude_status_refusal ~account ~status detail)
            | None, None, Runtime_claude_code.Org_config_refused ->
              Error (claude_auth_refusal ~account ~named:"org_config_refused" detail)
            | ( None
              , Some _
              , ( Runtime_claude_code.Org_config_required_unavailable
                | Runtime_claude_code.Org_config_refused
                | Runtime_claude_code.Other_startup_failure _ ) )
            | ( None
              , None
              , ( Runtime_claude_code.Org_config_required_unavailable
                | Runtime_claude_code.Other_startup_failure _ ) ) ->
              Error (Provider_rejected (Runtime_claude_code.error_to_string error)))
         | Error (Runtime_claude_code.Quota_blocked { block; _ } as error) ->
           Error (claude_quota_failure block (Runtime_claude_code.error_to_string error))
         | Error
             (( Runtime_claude_code.Protocol_error _
              | Runtime_claude_code.Unsupported_control_request _
              | Runtime_claude_code.Turn_transport_interrupted _
              | Runtime_claude_code.Context_window_exceeded _
              | Runtime_claude_code.Turn_failed _
              | Runtime_claude_code.Stopped_by_host _
              | Runtime_claude_code.Process_exited _
              | Runtime_claude_code.Unhandled_exception _ ) as error) ->
           Error (Provider_rejected (Runtime_claude_code.error_to_string error))))
      | Runtime_execution.Codex_app_server execution ->
        (match authorize ~account_request execution.account_home with
         | Error failure -> Error failure
         | Ok account ->
        match Runtime_verification_codex_home.prepare
          ~source_home:(Runtime_official_account.home (Runtime_account_access.account account))
          ~directory:cwd_path () with
        | Error detail -> Error (Unavailable (Invalid_configuration detail))
        | Ok isolated_home ->
        (* Codex rejects Native_none. Native_read is its least supported
           posture and disables shell/unified_exec in the existing adapter;
           the only host-declared tool is the private challenge above. *)
        let config =
          { (Runtime_codex_app_server.default_config ()) with
            cli_path = execution.cli_path
          ; isolated_home = Some isolated_home
          ; model = execution.model
          ; context_window = Some (Runtime_instance.max_context_of_runtime runtime)
          ; admission_timeout_s = Float.min timeout_s execution.timeout_s
          ; timeout_s = Some timeout_s
          }
        in
        let reasoning_effort =
          runtime.model.reasoning_effort
        in
        (match
           Runtime_codex_app_server.run_turn
             ~dynamic_tools:[ tool ]
             ~thread:Runtime_codex_app_server.Ephemeral
             ?reasoning_effort
             ~mgr
             ~clock
             ~cwd
             ~account
             config
             ~prompt
             ~images:[]
         with
         | Ok result -> Ok { model = result.model; text = result.text }
         | Error (Runtime_codex_app_server.Subscription_required _ as error) ->
           Error
             (Unavailable
                (Client_not_authenticated
                   (Runtime_codex_app_server.error_to_string error)))
         | Error (Runtime_codex_app_server.Spawn_refused _ as error) ->
           Error
             (Unavailable
                (Client_not_started (Runtime_codex_app_server.error_to_string error)))
         | Error (Runtime_codex_app_server.Invalid_config _ as error) ->
           Error
             (Unavailable
                (Invalid_configuration
                   (Runtime_codex_app_server.error_to_string error)))
         | Error (Runtime_codex_app_server.Timeout _) -> Error Timed_out
         | Error (Runtime_codex_app_server.Turn_failed { codex_error_info; _ } as error) ->
           Error
             (failure_of_codex_turn
                (Runtime_codex_app_server.error_to_string error)
                codex_error_info)
         | Error
             (( Runtime_codex_app_server.Reasoning_effort_admission_failed _
              | Runtime_codex_app_server.Account_read_failed _
              | Runtime_codex_app_server.Turn_input_write_failed _
              | Runtime_codex_app_server.Protocol_error _
              | Runtime_codex_app_server.Rpc_error _
              | Runtime_codex_app_server.Unsupported_server_request _
              | Runtime_codex_app_server.Context_window_exceeded _
              | Runtime_codex_app_server.Stopped_by_host _
              | Runtime_codex_app_server.Turn_interrupted
              | Runtime_codex_app_server.Runtime_shutting_down
              | Runtime_codex_app_server.Process_exited _ ) as error) ->
           Error
             (Provider_rejected (Runtime_codex_app_server.error_to_string error)))))
  in
  measure
    ~runtime_id:runtime.id
    ~selected_model:runtime.model.api_name
    ~challenge:(Random_id.hex ~bytes:16)
    ~run:(fun tool ~prompt ->
      (* A run that finished as the window closed is the run's verdict, not
         [Timed_out]. *)
      try
        Watched_work.run
          ~watcher:(fun () ->
            Eio.Time.sleep clock timeout_s;
            Error (deadline_failure ()))
          (fun () -> run tool ~prompt)
      with
      | Eio.Time.Timeout -> Error (deadline_failure ())
      | (Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn ->
        Error (Provider_rejected (Printexc.to_string exn)))
;;

(* The process globals a provider request reads -- the env, and the clock
   the runtime agent derives every declared deadline from (Agent Core refuses
   a declared deadline it cannot enforce rather than dropping it) -- and the
   verification, in one place. The CLI arm and the suite that stands in for
   it used to install these by hand, each its own copy, and four pull
   requests on 2026-09-14 went to keeping the two copies alike; a suite
   that calls this proves the command's shape by running it. Children start
   through the posix_spawn manager the server itself uses, so a runtime that
   verifies here is started the way the server will start it. *)
let verify_as_command ~env ~sw ~private_dir ~timeout_s ~account_request runtime =
  let clock = Eio.Stdenv.clock env in
  Eio_context.set_env env;
  Eio_context.set_clock clock;
  Time_compat.set_clock clock;
  verify
    ~secure_random:(Eio.Stdenv.secure_random env)
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds)
    ~clock
    ~fs:(Eio.Stdenv.fs env)
    ~cwd:Eio.Path.(Eio.Stdenv.fs env / private_dir)
    ~cwd_path:private_dir
    ~timeout_s
    ~account_request
    runtime
;;

module For_testing = struct
  let measure = measure
end
