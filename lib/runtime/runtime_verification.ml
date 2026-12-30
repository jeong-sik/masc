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
  { model : string option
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

module Contract = Runtime_verification_contract
module Laws = Runtime_verification_laws

let failure_tag = function
  | Unavailable (Missing_credential _) -> Contract.Missing_credential
  | Unavailable (Invalid_credential _) -> Contract.Invalid_credential
  | Unavailable Unsupported_runtime -> Contract.Unsupported_runtime
  | Unavailable Tools_not_declared -> Contract.Tools_not_declared
  | Unavailable (Invalid_configuration _) -> Contract.Invalid_configuration
  | Unavailable (Client_not_authenticated _) -> Contract.Client_not_authenticated
  | Unavailable (Client_not_started _) -> Contract.Client_not_started
  | Unavailable (Account_not_authorized _) -> Contract.Account_not_authorized
  | Rate_limited _ -> Contract.Rate_limited
  | Quota_exhausted _ -> Contract.Quota_exhausted
  | Provider_overloaded _ -> Contract.Provider_overloaded
  | Provider_auth_refused _ -> Contract.Provider_auth_refused
  | Key_refused _ -> Contract.Key_refused
  | Provider_unreachable _ -> Contract.Provider_unreachable
  | Model_not_found _ -> Contract.Model_not_found
  | Provider_rejected _ -> Contract.Provider_rejected
  | Timed_out -> Contract.Timed_out
  | Tool_not_called -> Contract.Tool_not_called
  | Tool_result_not_consumed -> Contract.Tool_result_not_consumed
  | Empty_response -> Contract.Empty_response
  | Model_unreported -> Contract.Model_unreported
;;

let failure_code failure = Contract.code_name (failure_tag failure)

let failure_message = function
  | Unavailable (Missing_credential _) ->
    "The credential configured for this model is unavailable."
  | Unavailable (Invalid_credential _) ->
    "The credential declared for this model could not be used."
  | Unavailable Unsupported_runtime ->
    "This transport has no readiness tool roundtrip yet."
  | Unavailable Tools_not_declared -> "This model binding does not declare tool calling."
  | Unavailable (Invalid_configuration _) ->
    "The settings of this model are invalid."
  | Unavailable (Client_not_authenticated _) ->
    "The configured client reports no sign-in. Sign in with the client itself, or \
     export its credential variables."
  | Unavailable (Client_not_started _) -> "The configured client could not be started."
  | Unavailable (Account_not_authorized _) ->
    "This process may not start the client on this account for the check."
  | Rate_limited _ ->
    "The service is rate limiting this account (a request limit or usage window). \
     The configuration is fine; wait and retry, or continue with another connection."
  | Quota_exhausted _ ->
    "The account's quota, balance or plan usage window is used up. A usage window can \
     take hours or days to reopen and a balance needs a billing change; choose another \
     connection or configure later."
  | Provider_overloaded _ ->
    "The service is overloaded or returned a server error. The problem is on the \
     service's side; retry shortly or choose another connection."
  | Provider_auth_refused _ ->
    "The service refused the credential or account access. Check the API key or \
     sign-in, and whether the account can use this model."
  | Key_refused _ ->
    "The service refused the API key of this account. Check at the service that the \
     key is still valid: a key that was revoked, disabled or mistyped is refused this way."
  | Provider_unreachable _ ->
    "The service could not be reached. Check the endpoint URL, proxy and network."
  | Model_not_found _ ->
    "The endpoint does not serve this model. Check the model name against the \
     endpoint's model list, or choose the model again."
  | Provider_rejected _ ->
    "The selected model request failed; check model access, endpoint and authentication."
  | Timed_out -> "The model did not finish the check before its deadline."
  | Tool_not_called -> "The model answered without calling the readiness tool."
  | Tool_result_not_consumed ->
    "The model did not return the challenge from the actual tool result."
  | Empty_response -> "The selected model returned no assistant response."
  | Model_unreported -> "The answer did not name the model that gave it."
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

let usage_limit = function
  | Rate_limited _ | Quota_exhausted _ -> true
  | Unavailable _ | Provider_overloaded _ | Provider_auth_refused _ | Key_refused _
  | Provider_unreachable _ | Model_not_found _ | Provider_rejected _ | Timed_out
  | Tool_not_called | Tool_result_not_consumed | Empty_response | Model_unreported -> false
;;

(* Why the run stopped short of completing. A verification run declares one
   tool and asks one question, so every yield here is a refusal to answer it,
   and the operator needs to know which. *)
let unfinished_run_reason (stop_reason : Runtime_agent.stop_reason) =
  match stop_reason with
  | Runtime_agent.Completed _ -> "the run completed"
  | Runtime_agent.Yielded_to_durable_stimulus { turns_used; _ } ->
    Printf.sprintf "the run yielded to a durable stimulus after %d turns" turns_used
  | Runtime_agent.Rolled_over { turns_used; peak_tokens; input_limit; _ } ->
    Printf.sprintf
      "the run rolled over after %d turns: the provider counted %d input tokens, past the limit %d"
      turns_used
      peak_tokens
      input_limit
  | Runtime_agent.InputRequired { turns_used; request } ->
    Printf.sprintf
      "the run asked for operator input after %d turns: %s"
      turns_used
      request.Agent_core.Error.question
;;

let status_of_failure failure = Contract.status (Option.map failure_tag failure)

module Wire = Runtime_verification_wire

let json ~with_detail result =
  let failure = Option.map (fun failure : Contract.code Wire.problem ->
    { code = failure_tag failure
    ; message = failure_message failure
    ; detail = if with_detail then failure_detail failure else None }) result.failure in
  Wire.to_json (Wire.Measured
    { runtime_id = result.runtime_id
    ; selected_model = result.selected_model
    ; observed_model = result.observed_model
    ; response = result.response
    ; tool_called = result.tool_called
    ; tool_roundtrip = result.tool_roundtrip
    ; failure })
;;

let to_json = json ~with_detail:true
let to_member_json = json ~with_detail:false

type unmeasured =
  { runtime_id : string
  ; code : string
  ; message : string
  ; detail : string option
  }

type report =
  | Measured of result
  | Unmeasured of unmeasured

let unavailable_exit_code = Contract.exit_code Contract.Unavailable

let unavailable_to_json { runtime_id; code; message; detail } =
  Wire.to_json (Wire.Unmeasured { runtime_id; failure = { code; message; detail } })
;;

let exit_code result = Contract.exit_code (status_of_failure result.failure)

let report_to_json = function
  | Measured result -> to_json result
  | Unmeasured row -> unavailable_to_json row
;;

let report_exit_code = function
  | Measured result -> exit_code result
  | Unmeasured _ -> unavailable_exit_code
;;

(* The inverse of [failure_code] and [failure_detail]: a code that carries an
   account must arrive with one, and a code that carries none must arrive
   without, so a document cannot claim a detail the producer never wrote. *)
let failure_of_code ~code ~detail =
  match (code : Contract.code), detail with
  | Contract.Missing_credential, Some detail -> Ok (Unavailable (Missing_credential detail))
  | Contract.Invalid_credential, Some detail -> Ok (Unavailable (Invalid_credential detail))
  | Contract.Unsupported_runtime, None -> Ok (Unavailable Unsupported_runtime)
  | Contract.Tools_not_declared, None -> Ok (Unavailable Tools_not_declared)
  | Contract.Invalid_configuration, Some detail -> Ok (Unavailable (Invalid_configuration detail))
  | Contract.Client_not_authenticated, Some detail ->
    Ok (Unavailable (Client_not_authenticated detail))
  | Contract.Client_not_started, Some detail -> Ok (Unavailable (Client_not_started detail))
  | Contract.Account_not_authorized, Some detail -> Ok (Unavailable (Account_not_authorized detail))
  | Contract.Rate_limited, Some detail -> Ok (Rate_limited detail)
  | Contract.Quota_exhausted, Some detail -> Ok (Quota_exhausted detail)
  | Contract.Provider_overloaded, Some detail -> Ok (Provider_overloaded detail)
  | Contract.Provider_auth_refused, Some detail -> Ok (Provider_auth_refused detail)
  | Contract.Key_refused, Some detail -> Ok (Key_refused detail)
  | Contract.Provider_unreachable, Some detail -> Ok (Provider_unreachable detail)
  | Contract.Model_not_found, Some detail -> Ok (Model_not_found detail)
  | Contract.Provider_rejected, Some detail -> Ok (Provider_rejected detail)
  | Contract.Timed_out, None -> Ok Timed_out
  | Contract.Tool_not_called, None -> Ok Tool_not_called
  | Contract.Tool_result_not_consumed, None -> Ok Tool_result_not_consumed
  | Contract.Empty_response, None -> Ok Empty_response
  | Contract.Model_unreported, None -> Ok Model_unreported
  | (Missing_credential | Invalid_credential | Invalid_configuration
         | Client_not_authenticated | Client_not_started | Account_not_authorized
         | Rate_limited | Quota_exhausted | Provider_overloaded | Provider_auth_refused
         | Key_refused | Provider_unreachable | Model_not_found | Provider_rejected), None ->
    Error (Printf.sprintf "failure code %S arrived without its detail" (Contract.code_name code))
  | (Unsupported_runtime | Tools_not_declared | Timed_out | Tool_not_called
         | Tool_result_not_consumed | Empty_response | Model_unreported), Some _ ->
    Error (Printf.sprintf "failure code %S carries no detail" (Contract.code_name code))
;;

open Result.Syntax

let of_json json =
  let* report = Wire.of_json json in
  match report with
  | Wire.Unmeasured { runtime_id; failure = { code; message; detail } } ->
    Ok (Unmeasured { runtime_id; code; message; detail })
  | Wire.Measured m ->
    let* failure =
      match m.failure with
      | None -> Ok None
      | Some { code; detail; message = _ } ->
        let* failure = failure_of_code ~code ~detail in
        Ok (Some failure)
    in
    Ok (Measured
      { runtime_id = m.runtime_id
      ; selected_model = m.selected_model
      ; observed_model = m.observed_model
      ; response = m.response
      ; tool_called = m.tool_called
      ; tool_roundtrip = m.tool_roundtrip
      ; failure })
;;

let input_schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc []
    ; "required", `List []
    ; "additionalProperties", `Bool false
    ]
;;

(* The question the model is asked is the managed prompt
   [runtime_verification.challenge]. It names the tool below and the reply
   object [measure] reads. *)
let prompt () =
  Prompt_registry.render_prompt_template Prompt_names.runtime_verification_challenge []
  |> Result.map String.trim
;;

type probe = { verification : result; challenge_returned : bool }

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
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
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
  (* A question the registry cannot render reaches no model: the run ends as
     an invalid configuration that carries the registry's reason. *)
  let run_with_prompt () =
    match prompt () with
    | Error detail -> Error (Unavailable (Invalid_configuration detail))
    | Ok prompt -> run tool ~prompt
  in
  let observed, response, consumed, failure =
    match run_with_prompt () with
    | Error failure -> None, false, false, Some failure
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
      let observed_model =
        Option.bind observation.model (fun id ->
          if String.trim id = "" then None else Some id) in
      let failure =
        match Laws.judge response (Option.is_some observed_model) !called consumed with
        | Laws.Passed -> None
        | Laws.Empty -> Some Empty_response
        | Laws.Unidentified -> Some Model_unreported
        | Laws.No_call -> Some Tool_not_called
        | Laws.Unconsumed -> Some Tool_result_not_consumed
      in
      observed_model, response, consumed, failure
  in
  let verification =
    { runtime_id
    ; selected_model
    ; observed_model = observed
    ; response
    ; tool_called = !called
    ; tool_roundtrip = failure = None
    ; failure
    }
  in
  (* [judge] checks model identity before the tool outcome. A missing name
     alone says nothing about whether the result was actually used. *)
  { verification; challenge_returned = !called && consumed }
;;

let selected_model ~(provider : Runtime_schema.provider) ~(model : Runtime_schema.model_spec) =
  match provider.api_format with
  | Acp_runtime ->
    Runtime_acp_driver.model_selection_of_string model.api_name
    |> Runtime_acp_driver.model_selection_to_string
  | Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api
  | Codex_app_server_runtime | Claude_code_runtime -> model.api_name
;;

let default_runtime_ids ~default_runtime_id ~lanes =
  match List.find_opt (fun (lane : Runtime_lane.t) -> lane.id = default_runtime_id) lanes with
  | None -> [ default_runtime_id ]
  | Some lane -> Runtime_lane.ordered_candidates lane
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
let claude_quota_failure (block : Runtime_claude_turn.quota_block) detail =
  match block with
  | Runtime_claude_turn.Rate_throttled -> Rate_limited detail
  | Runtime_claude_turn.Quota_spent { resets_at; windows } ->
    let window =
      match windows with
      | [] -> None
      | _ :: _ -> Some ("window " ^ Runtime_claude_turn.quota_windows_label windows)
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
      if Runtime_claude_account.runs_on_environment_credential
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
   ([Runtime_claude_account.key_refused]). *)
let claude_status_refusal ~account ~status detail =
  if Runtime_claude_account.key_refused account ~api_error_status:(Some status)
  then Key_refused (Printf.sprintf "%s: %s" (http_status_name status) detail)
  else claude_auth_refusal ~account ~named:(http_status_name status) detail
;;

let failure_of_agent_core_error ?(on_a_key = false) error =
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
    if on_a_key then Key_refused detail else Provider_auth_refused detail
  | Route.Rotate_now { rotate = Route.Authorization_refused } ->
    Provider_auth_refused detail
  | Route.Rotate_now { rotate = Route.Model_unavailable } -> Model_not_found detail
  (* Listed, not wildcarded: a new rotate class must be placed here on
     purpose rather than fall silently into the undifferentiated refusal. *)
  | Route.Rotate_now
      { rotate =
          ( Route.No_progress_empty
          | Route.No_progress_thinking_only | Route.No_progress_truncated
          | Route.Refusal_body_not_received
          | Route.Admission | Route.Provider_reported_failure
          | Route.Request_refused | Route.Provider_wire_defect
          | Route.Server_error_not_transient | Route.Context_window_exceeded )
      }
  | Route.Exhausted_visible_alive _ -> Provider_rejected detail
  | Route.Wait_for_stated_release _ -> Rate_limited detail
;;

let failure_of_codex_turn detail (info : Runtime_codex_error.Codex_error_info.t option) =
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

(* What an ACP server refused with, where it says so in a form to read. *)
let failure_of_acp_refusal detail : Llm_provider.Retry.signal_refusal option -> failure = function
  | Some (Signal_hard_quota { retry_after; refusal = _; resets_at = _; message = _ }) ->
    Quota_exhausted (with_retry_after retry_after detail)
  | Some (Signal_rate_limited { retry_after; message = _ }) ->
    Rate_limited (with_retry_after retry_after detail)
  | Some (Signal_auth_error _ | Signal_authorization_error _) -> Provider_auth_refused detail
  | Some (Signal_provider_unavailable _) -> Provider_overloaded detail
  | Some (Signal_context_overflow _ | Signal_request_body_too_large _) | None ->
    Provider_rejected detail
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

(* An Agent Core Runtime's tool calling is its capability record's, the
   catalog row's when the catalog knows the model, so the row's own
   [tools-support] does not refuse a model the turn would give tools. *)
let runtime_refusal (runtime : Runtime_instance.t) =
  if Runtime_tool_support.declares_tools runtime then None else Some Tools_not_declared
;;

let probe ~secure_random ~sw ~net ~mgr ~clock ?fs ~cwd ~cwd_path ~timeout_s ~account_request (runtime : Runtime_instance.t) =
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
               | Runtime_acp_error.Spawn_refused _ as
                 err ->
                 Error (Unavailable (Client_not_started (Runtime_acp_error.error_to_string err)))
               | Runtime_acp_error.Invalid_config _ as err ->
                 Error (Unavailable (Invalid_configuration (Runtime_acp_error.error_to_string err)))
               | Runtime_acp_error.Login_missing as err ->
                 Error
                   (Unavailable (Client_not_authenticated (Runtime_acp_error.error_to_string err)))
               | Runtime_acp_error.Timeout _ -> Error Timed_out
               | ( Runtime_acp_error.Rpc_error { refusal; _ }
                 | Runtime_acp_error.Host_turn_failed { refusal; _ } ) as err ->
                 Error (failure_of_acp_refusal (Runtime_acp_error.error_to_string err) refusal)
               | ( Runtime_acp_error.Protocol_error _
                 | Runtime_acp_error.Process_exited _
                 | Runtime_acp_error.Client_closed
                 | Runtime_acp_error.Message_over_client_limit _ ) as err ->
                 Error (Provider_rejected (Runtime_acp_error.error_to_string err))
             in
             match Runtime_acp_host_folders.create_isolated_workspace ~sw:acp_sw ~prefix:"verify" () with
             | Error err -> map_err err
             | Ok isolated_cwd ->
               let active_client : Runtime_acp_connection.t option Atomic.t = Atomic.make None in
               let mcp_server_name =
                 Runtime_acp_profile.bridge_server_name execution.driver ~owner:runtime.id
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
                         | Some client -> Runtime_acp_connection.with_external_activity client run_call
                         | None -> run_call ()
                       in
                       Some
                         { Runtime_official_client_mcp_http.outcome =
                             { Runtime_official_client_mcp.success = res.success
                             ; content = res.content
                             ; content_blocks = res.content_blocks
                             }
                         ; stop = res.abort_turn
                         ; delivery_observer = (fun () -> ignore)
                         })
                     else None)
                   ()
               in
               let mcp_server = Runtime_acp_protocol.mcp_http_server_of_bridge bridge in
               let acp_config : Runtime_acp_protocol.config =
                 { driver = execution.driver
                 ; cli_path = execution.cli_path
                 ; args = execution.args
                 ; strip_env = execution.strip_env
                 ; skills_dirs = []
                 ; contributor_mode = execution.contributor_mode
                 ; start_effort = execution.effort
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
                   Runtime_acp_protocol.resolve_mode_for_posture
                     ~driver:execution.driver
                     ~posture:Runtime_native_tools.Native_none
                     ~configured_mode:execution.mode
                 in
                 Fun.protect
                   ~finally:(fun () ->
                     Atomic.set active_client None;
                     Runtime_acp_connection.close client)
                   (fun () ->
                      match
                        Runtime_acp_session.new_session
                          client
                          ~cwd:isolated_cwd
                          ~mcp_server
                          ~mode
                          ~model:execution.model
                          ~require_model:true
                          ?effort:execution.effort
                          ()
                      with
                      | Error err -> map_err err
                      | Ok session ->
                        let observed = Atomic.make session in
                        let on_event event =
                          let before = Atomic.get observed in
                          let after = Runtime_acp_session.session_after_event
                            ~driver:execution.driver before event in
                          if before != after then Atomic.set observed after
                        in
                        (match
                           Runtime_acp_client.prompt
                             client
                             ~session_id:session.session_id
                             ~on_event
                             ~blocks:[ Runtime_acp_protocol.Text_block prompt ]
                             ~permission_policy:
                               (Runtime_acp_permission.Allow_masc_mcp_only
                                  { mcp_server_name
                                  ; allowed_tool_names = [ tool.name ]
                                  })
                             ()
                         with
                         | Error err -> map_err err
                         | Ok res ->
                           if (Runtime_acp_connection.capabilities client).close_session
                              && Runtime_acp_connection.is_alive client
                           then
                             ignore
                               (Runtime_acp_session.close_session
                                  client
                                  ~session_id:session.session_id
                                : (unit, Runtime_acp_error.error) Stdlib.result);
                           let observed_model = (Atomic.get observed).reported_model_id in
                           (* A host may narrate before it calls the tool; the
                              answer to check is the last message. *)
                           Ok { model = observed_model; text = res.final_message }))))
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
                      ~on_a_key:
                        (match Runtime_account_access.api_credential_kind sealed with
                         | Static_present | Static_absent | Person_scoped -> true
                         (* A login that renews itself has no key to change. *)
                         | External_refreshable -> false)
                      error)
               | Ok result ->
                 (match result.stop_reason with
                  | Runtime_agent.Completed _ ->
                    Ok
                      { model = Llm_provider.Types.reported_model_id result.response
                      ; text = Agent_core.Types.text_of_response result.response
                      }
                  | (Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.Rolled_over _ | Runtime_agent_context.InputRequired _) as stop_reason -> Error (Provider_rejected (unfinished_run_reason stop_reason)))))))
      | Runtime_execution.Claude_code execution ->
        (match authorize ~account_request execution.account_home with
         | Error failure -> Error failure
         | Ok account ->
        let config =
          { (Runtime_claude_command.default_config ~cwd:cwd_path) with
            cli_path = execution.cli_path
          ; model = execution.model
          ; admission_timeout_s = Float.min timeout_s execution.timeout_s
          }
        in
        (match
           Runtime_claude_code.run_turn
             ~dynamic_tools:[ tool ]
             ?reasoning_effort:runtime.model.reasoning_effort
             ~on_stream_event:(function
               | Runtime_claude_stream_event.Provider_retry_observed retry ->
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
               | Runtime_claude_stream_event.Conversation_compacted
               | Runtime_claude_stream_event.Turn_started _ | Runtime_claude_stream_event.Text_delta _
               | Runtime_claude_stream_event.Thinking_delta _
               | Runtime_claude_stream_event.Content_block_stopped _
               | Runtime_claude_stream_event.Dynamic_tool_started _
               | Runtime_claude_stream_event.Dynamic_tool_finished _
               | Runtime_claude_stream_event.Native_tool_started _
               | Runtime_claude_stream_event.Native_tool_finished _
               | Runtime_claude_stream_event.Native_tool_progress _
               | Runtime_claude_stream_event.Usage_windows_reported _
               | Runtime_claude_stream_event.Usage_reported _ | Runtime_claude_stream_event.Turn_finished _
                 -> refusal_before_deadline := None)
             ~mgr
             ~clock
             ~cwd
             ~account
             config
             ~prompt
             ~images:[]
         with
         | Ok result -> Ok { model = Some result.model; text = result.text }
         | Error (Runtime_claude_error.Subscription_required _ as error) ->
           Error
             (Unavailable
                (Client_not_authenticated (Runtime_claude_error.error_to_string error)))
         | Error (Runtime_claude_error.Spawn_refused _ as error) ->
           Error
             (Unavailable (Client_not_started (Runtime_claude_error.error_to_string error)))
         | Error (Runtime_claude_error.Invalid_config _ as error) ->
           Error
             (Unavailable
                (Invalid_configuration (Runtime_claude_error.error_to_string error)))
         | Error (Runtime_claude_error.Timeout _) -> Error (deadline_failure ())
         | Error
             (Runtime_claude_error.Turn_failed_with_observation
                { api_error_status; api_error_cause; detail; _ } as error) ->
           (* A 401 or 403 names the refusal by itself, whatever cause came
              with it. A turn refused for a login past its time limit has a
              typed cause and no HTTP status. Any other status keeps its own
              reading even when an authentication diagnostic preceded it. *)
           (match claude_auth_status api_error_status, api_error_status, api_error_cause with
            | Some status, (Some _ | None), (Some _ | None) ->
              Error (claude_status_refusal ~account ~status detail)
            | None, None, Some Runtime_claude_turn.Authentication_failed ->
              Error (claude_auth_refusal ~account ~named:"authentication_failed" detail)
            | None, Some _, Some Runtime_claude_turn.Authentication_failed
            | None
              , (Some _ | None)
              , ( Some
                    ( Runtime_claude_turn.Billing_error
                    | Runtime_claude_turn.Oauth_org_not_allowed
                    | Runtime_claude_turn.Rate_limit
                    | Runtime_claude_turn.Other_api_error_cause )
                | None ) ->
              Error (Provider_rejected (Runtime_claude_error.error_to_string error)))
         | Error (Runtime_claude_error.Startup_refused { reason; api_error_status; detail } as error) ->
           (match claude_auth_status api_error_status, api_error_status, reason with
            | ( Some status
              , (Some _ | None)
              , ( Runtime_claude_error.Org_config_required_unavailable
                | Runtime_claude_error.Org_config_refused
                | Runtime_claude_error.Other_startup_failure _ ) ) ->
              Error (claude_status_refusal ~account ~status detail)
            | None, None, Runtime_claude_error.Org_config_refused ->
              Error (claude_auth_refusal ~account ~named:"org_config_refused" detail)
            | ( None
              , Some _
              , ( Runtime_claude_error.Org_config_required_unavailable
                | Runtime_claude_error.Org_config_refused
                | Runtime_claude_error.Other_startup_failure _ ) )
            | ( None
              , None
              , ( Runtime_claude_error.Org_config_required_unavailable
                | Runtime_claude_error.Other_startup_failure _ ) ) ->
              Error (Provider_rejected (Runtime_claude_error.error_to_string error)))
         | Error (Runtime_claude_error.Quota_blocked { block; _ } as error) ->
           Error (claude_quota_failure block (Runtime_claude_error.error_to_string error))
         | Error
             (( Runtime_claude_error.Protocol_error _
              | Runtime_claude_error.Unsupported_control_request _
              | Runtime_claude_error.Turn_transport_interrupted _
              | Runtime_claude_error.Context_window_exceeded _
              | Runtime_claude_error.Turn_failed _
              | Runtime_claude_error.Stopped_by_host _
              | Runtime_claude_error.Process_exited _
              | Runtime_claude_error.Unhandled_exception _ ) as error) ->
           Error (Provider_rejected (Runtime_claude_error.error_to_string error))))
      | Runtime_execution.Codex_app_server execution ->
        (match authorize ~account_request execution.account_home with
         | Error failure -> Error failure
         | Ok account ->
        match Runtime_verification_codex_home.prepare
          ~source_home:(Runtime_official_account.home (Runtime_account_access.account account))
          ~directory:cwd_path () with
        | Error detail -> Error (Unavailable (Invalid_configuration detail))
        | Ok isolated_home ->
        (* The default posture's read profile refuses a write and has no
           shell. [Native_none] is not asked for: a Codex older than 0.179.0
           does not start such a thread and still runs ordinary turns, which
           are what this check answers for. The only host-declared tool is
           the private challenge above. *)
        let config =
          { (Runtime_codex_config.default_config ()) with
            cli_path = execution.cli_path
          ; isolated_home = Some isolated_home
          ; model = execution.model
          ; context_window = Some (Runtime_instance.max_context_of_runtime runtime)
          ; admission_timeout_s = Float.min timeout_s execution.timeout_s
          }
        in
        let reasoning_effort =
          runtime.model.reasoning_effort
        in
        (match
           Runtime_codex_app_server.run_turn
             ~dynamic_tools:[ tool ]
             ~thread:Runtime_codex_config.Ephemeral
             ?reasoning_effort
             ~mgr
             ~clock
             ~cwd
             ~account
             config
             ~prompt
             ~images:[]
         with
         | Ok result -> Ok { model = Some result.model; text = result.text }
         | Error (Runtime_codex_error.Subscription_required _ as error) ->
           Error
             (Unavailable
                (Client_not_authenticated
                   (Runtime_codex_error.error_to_string error)))
         | Error (Runtime_codex_error.Spawn_refused _ as error) ->
           Error
             (Unavailable
                (Client_not_started (Runtime_codex_error.error_to_string error)))
         | Error (Runtime_codex_error.Invalid_config _ as error) ->
           Error
             (Unavailable
                (Invalid_configuration
                   (Runtime_codex_error.error_to_string error)))
         | Error (Runtime_codex_error.Timeout _) -> Error Timed_out
         | Error (Runtime_codex_error.Turn_failed { codex_error_info; _ } as error) ->
           Error
             (failure_of_codex_turn
                (Runtime_codex_error.error_to_string error)
                codex_error_info)
         | Error
             (( Runtime_codex_error.Reasoning_effort_admission_failed _
              | Runtime_codex_error.Thread_not_isolated
              | Runtime_codex_error.Account_read_failed _
              | Runtime_codex_error.Turn_input_write_failed _
              | Runtime_codex_error.Protocol_error _
              | Runtime_codex_error.Rpc_error _
              | Runtime_codex_error.Unsupported_server_request _
              | Runtime_codex_error.Context_window_exceeded _
              | Runtime_codex_error.Stopped_by_host _
              | Runtime_codex_error.Turn_interrupted
              | Runtime_codex_error.Runtime_shutting_down
              | Runtime_codex_error.Process_exited _ ) as error) ->
           Error
             (Provider_rejected (Runtime_codex_error.error_to_string error)))))
  in
  measure
    ~runtime_id:runtime.id
    ~selected_model:(selected_model ~provider:runtime.provider ~model:runtime.model)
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

let verify ~secure_random ~sw ~net ~mgr ~clock ?fs ~cwd ~cwd_path ~timeout_s ~account_request runtime =
  let checked = probe ~secure_random ~sw ~net ~mgr ~clock ?fs ~cwd ~cwd_path ~timeout_s
      ~account_request runtime in
  checked.verification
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
let probe_as_command ~env ~sw ~private_dir ~timeout_s ~account_request runtime =
  let clock = Eio.Stdenv.clock env in
  Eio_context.set_env env;
  Eio_context.set_clock clock;
  Time_compat.set_clock clock;
  probe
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

let verify_as_command ~env ~sw ~private_dir ~timeout_s ~account_request runtime =
  (probe_as_command ~env ~sw ~private_dir ~timeout_s ~account_request runtime).verification
;;

module For_testing = struct
  let measure ~runtime_id ~selected_model ~challenge ~run =
    (measure ~runtime_id ~selected_model ~challenge ~run).verification
end
