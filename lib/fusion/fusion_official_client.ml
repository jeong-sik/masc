(* Execution path for fusion panelists on official-client runtimes. See the
   .mli for why this exists. *)

let runtime_execution ~runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> None
  | Some runtime -> Some runtime.Runtime_instance.execution
;;

let is_official_client ~runtime_id =
  match runtime_execution ~runtime_id with
  | None -> false
  | Some execution ->
    (match Runtime_execution.checkpoint_owner execution with
     | Runtime_execution.Official_client -> true
     | Runtime_execution.Masc_agent_core -> false)
;;

(* Attribution matters here: a panel outcome carries the failure back to the
   operator, and "provider error" without a runtime sends them to the wrong
   place. Every message names the runtime it came from. *)
let provider_error ~runtime_id detail : Fusion_types.panel_failure =
  Fusion_types.Provider_error (Printf.sprintf "%s: %s" runtime_id detail)
;;

(* Naming the absent handle is the point: the server publishes both together but
   other entry points publish them separately, so "the Eio runtime is not
   initialized" sends the reader to look at the wrong one. Split out as a pure
   function because Eio_context has no reset, so a test that drove the real
   globals could only reach these arms in one fragile order.

   Its raw detail is carried as [Setup_failure]; runtime attribution happens
   once when the panel result or diagnostic line is rendered. *)
(* TEL-OK: pure string selection, no effect; the failure it names is already
   observable through the panel outcome. *)
let missing_handle_detail ~env_present ~clock_present =
  match env_present, clock_present with
  | true, true -> None
  | false, false ->
    Some
      "official-client panelist requires Eio_context env and clock; neither is \
       published"
  | false, true ->
    Some
      "official-client panelist requires Eio_context env (process manager and \
       fs); it is not published"
  | true, false ->
    Some "official-client panelist requires Eio_context clock; it is not published"
;;

let eio_context () =
  let env = Eio_context.get_env_opt () in
  let clock = Eio_context.get_clock_opt () in
  match env, clock with
  | Some env, Some clock -> Ok (env, clock)
  | _ ->
    let detail =
      match
        missing_handle_detail
          ~env_present:(Option.is_some env)
          ~clock_present:(Option.is_some clock)
      with
      | Some detail -> detail
      (* Unreachable: the Some/Some pair is matched above. Kept as a total
         function rather than an assert so a future edit to either match cannot
         raise on a live panel. *)
      | None -> "official-client panelist could not resolve the Eio context"
    in
    Error detail
;;

(* [Runtime_execution.*] carries admission-time config; each adapter has its own
   config record. The conversions below mirror the keeper path
   (keeper_claude_code_runtime.ml) so a panelist runs the same client the
   keeper would, minus the parts a panelist has no business using. The
   working folder differs: a panelist runs in [base_dir] with no built-in tool
   ([Runtime_native_tools.claude_code_default]), a keeper turn in its own
   folder ([Keeper_native_cwd]). *)

let claude_config ~base_dir ~system_prompt ~output_schema
  ~autocompact_window (execution : Runtime_execution.claude_code)
  : Runtime_claude_command.config
  =
  { cli_path = execution.cli_path
  ; cwd = base_dir
  ; model = execution.model
  ; native = Runtime_native_tools.claude_code_default
  ; system_prompt = Option.map (fun text -> Runtime_claude_command.Replace_for_session text) system_prompt
  ; admission_timeout_s = execution.timeout_s
  ; output_schema
  ; autocompact_window
  ; git_author_environment = []
  ; mcp_servers = []
  }
;;

let codex_config ~codex_tools ~runtime ~system_prompt ~output_schema
  (execution : Runtime_execution.codex_app_server)
  : Runtime_codex_config.config
  =
  { cli_path = execution.cli_path
  ; isolated_home = None
  ; model = execution.model
  ; speed = execution.speed
  ; context_window = Some (Runtime_instance.max_context_of_runtime runtime)
  ; native =
      (match codex_tools with
       | `Default -> Runtime_native_tools.codex_default
       | `None -> Runtime_native_tools.Native_none)
  ; developer_instructions = system_prompt
  ; admission_timeout_s = execution.timeout_s
  ; output_schema
  ; git_author_environment = []
  ; user_home = None
  ; full_shell_boundary = None
  }
;;

(* An ACP host without a system-prompt channel for one-shot turns gets the
   instructions at the head of the input in the frame a keeper turn uses
   ({!Antigravity_input_frame}). Without this frame
   the panel or judge system prompt — for a judge-of-judges first judge, its
   whole lens — can be lost. *)
let framed_prompt ~system_prompt ~prompt =
  match system_prompt with
  | None -> Ok prompt
  | Some instructions ->
    Result.bind (Antigravity_input_frame.system_instructions_label ()) (fun system_label ->
         Result.map
           (fun goal_label ->
              String.concat Antigravity_input_frame.section_separator
                [ system_label ^ instructions; goal_label ^ prompt ])
           (Antigravity_input_frame.current_goal_label ()))
;;

let claude_usage (usage : Runtime_claude_turn.turn_usage) =
  let input = usage.input_tokens + usage.cache_creation_input_tokens + usage.cache_read_input_tokens in
  Fusion_types.reported_usage ~input ~output:usage.output_tokens

let codex_usage = function
  | Runtime_codex_turn.Thread_count {thread_total; _} ->
    Fusion_types.reported_usage ~input:thread_total.input_tokens ~output:thread_total.output_tokens
  | Thread_count_replaced -> Fusion_types.unreported_usage

let acp_usage ~driver (usage : Runtime_acp_usage.usage) =
  let normalized = Runtime_acp_usage.normalize_usage driver usage in
  let input = normalized.input_tokens and output = normalized.output_tokens in
  if usage.input_reported && usage.output_reported then Fusion_types.reported_usage ~input ~output
  else Fusion_types.partial_usage
      ~input:(if usage.input_reported then Some input else None)
      ~output:(if usage.output_reported then Some output else None)

let optional_usage convert = function
  | Some usage -> convert usage
  | None -> Fusion_types.unreported_usage

type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }
type media_output =
  { mime_type : string
  ; data_bytes : string
  }

type response =
  { text : string
  ; model : string
  ; usage : Fusion_types.usage
  ; media_outputs : media_output list
  }

type host_tool_grant =
  | No_host_tool
  | Host_image_generation

type acp_host =
  { grok_host_use : Runtime_grok_home.host_use
  ; permission_policy : Runtime_acp_permission.permission_policy
  }

(* Grok Build names every tool in [_meta]; a host without that structured
   name could have a model-shaped title read as the image tool's name, so
   only Grok Build gets the grant. The tool list comes from the same arm as
   the policy, so an image run's host is offered the image tool its policy
   admits. *)
let acp_host ~driver grant =
  match grant, driver with
  | Host_image_generation, Runtime_acp_driver.Grok_build ->
    { grok_host_use = Runtime_grok_home.Image_generation
    ; permission_policy = Runtime_acp_permission.Allow_host_image_generation
    }
  | ( No_host_tool
    , ( Runtime_acp_driver.Antigravity
      | Runtime_acp_driver.Kimi_code
      | Runtime_acp_driver.Mistral_vibe
      | Runtime_acp_driver.Muse_code
      | Runtime_acp_driver.Grok_build ) )
  | ( Host_image_generation
    , ( Runtime_acp_driver.Antigravity
      | Runtime_acp_driver.Kimi_code
      | Runtime_acp_driver.Mistral_vibe
      | Runtime_acp_driver.Muse_code ) ) ->
    { grok_host_use = Runtime_grok_home.Answer_only
    ; permission_policy = Runtime_acp_permission.Deny_all
    }
;;

type failure =
  | Missing_reply
  | Setup_failure of string
  | Codex_failure of Runtime_codex_error.error
  | Claude_failure of Runtime_claude_error.error
  | Claude_admission_failure of Runtime_claude_error.error
  | Acp_failure of Runtime_acp_error.error

let failure_detail ~runtime_id = function
  | Missing_reply -> Printf.sprintf "%s: completed turn has no assistant reply" runtime_id
  | Setup_failure detail -> Printf.sprintf "%s: %s" runtime_id detail
  | Codex_failure error ->
    Printf.sprintf "%s: %s" runtime_id (Runtime_codex_error.error_to_string error)
  | Claude_failure error | Claude_admission_failure error ->
    Printf.sprintf "%s: %s" runtime_id (Runtime_claude_error.error_to_string error)
  | Acp_failure error ->
    Printf.sprintf "%s: %s" runtime_id (Runtime_acp_error.error_to_string error)
;;

(* 어댑터마다 자기 [Timeout] 갈래를 갖는다. 그것을 문자열로 접으면 Fusion
   증거에서 "CLI 가 시간 안에 답을 못 냈다" 가 provider 실패와 구분되지 않는다 —
   HTTP 쪽 [Fusion_panel.attempt_of_result] 가 두 timeout 갈래를 [Timeout] 으로
   올리는 것과 같은 규칙을 여기에도 적용한다. *)
let panel_failure ~runtime_id = function
  | Missing_reply -> provider_error ~runtime_id "completed turn has no assistant reply"
  | Setup_failure detail -> provider_error ~runtime_id detail
  | Codex_failure (Runtime_codex_error.Timeout _) -> Fusion_types.Timeout
  | Codex_failure
      (( Runtime_codex_error.Invalid_config _
       | Runtime_codex_error.Spawn_refused _
       | Runtime_codex_error.Reasoning_effort_admission_failed _
       | Runtime_codex_error.Thread_not_isolated
       | Runtime_codex_error.Account_read_failed _
       | Runtime_codex_error.Turn_input_write_failed _
       | Runtime_codex_error.Protocol_error _
       | Runtime_codex_error.Rpc_error _
       | Runtime_codex_error.Subscription_required _
       | Runtime_codex_error.Unsupported_server_request _
       | Runtime_codex_error.Context_window_exceeded _
       | Runtime_codex_error.Turn_failed _
       | Runtime_codex_error.Stopped_by_host _
       | Runtime_codex_error.Turn_interrupted
       | Runtime_codex_error.Runtime_shutting_down
       | Runtime_codex_error.Process_exited _ ) as error) ->
    provider_error ~runtime_id (Runtime_codex_error.error_to_string error)
  | Claude_failure (Runtime_claude_error.Timeout _)
  | Claude_admission_failure (Runtime_claude_error.Timeout _) -> Fusion_types.Timeout
  | Claude_failure
      (( Runtime_claude_error.Invalid_config _
       | Runtime_claude_error.Spawn_refused _
       | Runtime_claude_error.Protocol_error _
       | Runtime_claude_error.Subscription_required _
       | Runtime_claude_error.Unsupported_control_request _
       | Runtime_claude_error.Turn_transport_interrupted _
       | Runtime_claude_error.Context_window_exceeded _
       | Runtime_claude_error.Turn_failed _
       | Runtime_claude_error.Turn_failed_with_observation _
       | Runtime_claude_error.Startup_refused _
       | Runtime_claude_error.Stopped_by_host _
       | Runtime_claude_error.Quota_blocked _
       | Runtime_claude_error.Process_exited _
       | Runtime_claude_error.Unhandled_exception _ ) as error)
  | Claude_admission_failure
      (( Runtime_claude_error.Invalid_config _
       | Runtime_claude_error.Spawn_refused _
       | Runtime_claude_error.Protocol_error _
       | Runtime_claude_error.Subscription_required _
       | Runtime_claude_error.Unsupported_control_request _
       | Runtime_claude_error.Turn_transport_interrupted _
       | Runtime_claude_error.Context_window_exceeded _
       | Runtime_claude_error.Turn_failed _
       | Runtime_claude_error.Turn_failed_with_observation _
       | Runtime_claude_error.Startup_refused _
       | Runtime_claude_error.Stopped_by_host _
       | Runtime_claude_error.Quota_blocked _
       | Runtime_claude_error.Process_exited _
       | Runtime_claude_error.Unhandled_exception _ ) as error) ->
    provider_error ~runtime_id (Runtime_claude_error.error_to_string error)
  | Acp_failure (Runtime_acp_error.Timeout _) -> Fusion_types.Timeout
  | Acp_failure
      (( Runtime_acp_error.Invalid_config _
       | Runtime_acp_error.Login_missing
       | Runtime_acp_error.Spawn_refused _
       | Runtime_acp_error.Protocol_error _
       | Runtime_acp_error.Rpc_error _
       | Runtime_acp_error.Host_turn_failed _
       | Runtime_acp_error.Process_exited _
       | Runtime_acp_error.Client_closed
       | Runtime_acp_error.Message_over_client_limit _ ) as error) ->
    provider_error ~runtime_id (Runtime_acp_error.error_to_string error)
;;

let failure_effect : failure -> Tool_result.failure_effect_disposition = function
  | Setup_failure _
  | Claude_admission_failure _
  | Codex_failure
      ( Invalid_config _
      | Subscription_required _
      | Spawn_refused _
      | Reasoning_effort_admission_failed _
      | Thread_not_isolated
      | Account_read_failed _
      | Process_exited { turn_accepted = false; _ }
      | Timeout { turn_accepted = Some false; _ }
      | Context_window_exceeded { tool_effect_attempted = false; _ }
      | Turn_failed
          { codex_error_info =
              Some
                ( Usage_limit_exceeded
                | Session_budget_exceeded
                | Rate_limit_exceeded
                | Unauthorized )
          ; tool_effect_attempted = false
          ; response_emitted = false
          ; _
          } )
  | Claude_failure
      ( Invalid_config _
      | Subscription_required _
      | Spawn_refused _
      | Startup_refused _
      | Process_exited { turn_admitted = false; _ }
      | Quota_blocked { tool_effect_attempted = false; response_emitted = false; _ }
      | Context_window_exceeded { tool_effect_attempted = false; response_emitted = false; _ }
      | Turn_failed_with_observation
          { tool_effect_attempted = false; response_emitted = false; _ } )
  | Acp_failure
      ( Invalid_config _
      | Login_missing
      | Spawn_refused _
      | Message_over_client_limit _
      | Rpc_error
          { refusal =
              Some
                ( Signal_hard_quota _
                | Signal_rate_limited _
                | Signal_auth_error _
                | Signal_authorization_error _
                | Signal_context_overflow _
                | Signal_request_body_too_large _ )
          ; answer_or_tool_began = false
          ; _
          }
      | Host_turn_failed
          { refusal =
              Some
                ( Signal_hard_quota _
                | Signal_rate_limited _
                | Signal_auth_error _
                | Signal_authorization_error _
                | Signal_context_overflow _
                | Signal_request_body_too_large _ )
          ; answer_or_tool_began = false
          ; _
          } ) -> Proven_pre_effect
  | Missing_reply
  | Codex_failure
      ( Turn_input_write_failed _
      | Protocol_error _
      | Rpc_error _
      | Unsupported_server_request _
      | Stopped_by_host _
      | Turn_interrupted
      | Runtime_shutting_down
      | Process_exited { turn_accepted = true; _ }
      | Timeout { turn_accepted = Some true | None; _ }
      | Context_window_exceeded { tool_effect_attempted = true; _ }
      | Turn_failed
          { codex_error_info =
              ( None
              | Some
                  ( Server_overloaded
                  | Cyber_policy
                  | Misalignment_policy_violation
                  | Internal_server_error
                  | Bad_request
                  | Thread_rollback_failed
                  | Sandbox_error
                  | Other
                  | Http_connection_failed _
                  | Response_stream_connection_failed _
                  | Response_stream_disconnected _
                  | Response_too_many_failed_attempts _
                  | Active_turn_not_steerable _
                  | Unrecognized _ ) )
          ; _
          }
      | Turn_failed { tool_effect_attempted = true; _ }
      | Turn_failed { response_emitted = true; _ } )
  | Claude_failure
      ( Protocol_error _
      | Unsupported_control_request _
      | Turn_transport_interrupted _
      | Turn_failed _
      | Stopped_by_host _
      | Unhandled_exception _
      | Timeout _
      | Process_exited { turn_admitted = true; _ }
      | Quota_blocked { tool_effect_attempted = true; _ }
      | Quota_blocked { response_emitted = true; _ }
      | Context_window_exceeded { tool_effect_attempted = true; _ }
      | Context_window_exceeded { response_emitted = true; _ }
      | Turn_failed_with_observation { tool_effect_attempted = true; _ }
      | Turn_failed_with_observation { response_emitted = true; _ } )
  | Acp_failure
      ( Protocol_error _
      | Timeout _
      | Process_exited _
      | Client_closed
      | Rpc_error { refusal = None | Some (Signal_provider_unavailable _); _ }
      | Host_turn_failed { refusal = None | Some (Signal_provider_unavailable _); _ }
      | Rpc_error { answer_or_tool_began = true; _ }
      | Host_turn_failed { answer_or_tool_began = true; _ } ) -> Effect_outcome_unknown
;;

type caller =
  | Unnamed
  | Operator

(* A host client starts on an account of the host. A Fusion seat does not
   carry the operator whose patch opened it, so it names no request: only a
   single-user process shares the host with it (plan D3b). A one-shot answer
   of an exact-output lane is a call of the operator for whichever Keeper it
   serves, a person's too, the request its HTTP, Claude Code and Codex slots
   make. *)
let host_account ~caller client =
  match caller with
  | Unnamed -> Runtime_account_access.authorize_host_without_request client
  | Operator ->
    Runtime_account_access.authorize_host_for Runtime_account_access.Operator_call client
;;

let authorize_host ~caller client =
  host_account ~caller client
  |> Result.map_error (fun refusal ->
    Setup_failure (Runtime_account_access.refusal_to_string refusal))
;;

(* A spent window is the account's, until the reset it states. A throttle
   belongs to the dispatched candidate only, and states no wait, the same
   observation a Codex rate refusal makes. *)
let claude_quota_standing : Runtime_claude_turn.quota_block -> Runtime_candidate_standing.observation
  = function
  | Runtime_claude_turn.Quota_spent { resets_at; windows = _ } ->
    Runtime_candidate_standing.Hard_quota
      { source = Runtime_quota_window.Provider_quota_refused
      ; resets_at = Option.map float_of_int resets_at
      }
  | Runtime_claude_turn.Rate_throttled ->
    Runtime_candidate_standing.Rate_limited { retry_after = None }
;;

let standing_of_signal_refusal ~now = function
  | Some (Llm_provider.Retry.Signal_hard_quota { refusal; retry_after; resets_at; _ }) ->
    (* The rule a Keeper turn's refusal is dated by, too. *)
    Some
      (Runtime_candidate_standing.Hard_quota
         { source = Keeper_runtime_failure_route.quota_source refusal
         ; resets_at =
             Runtime_standing_laws.Publication.quota_deadline
               (fun a b -> Float.compare a b < 0)
               now
               resets_at
               (Option.map (fun s -> now +. s) retry_after)
         })
  | Some (Llm_provider.Retry.Signal_rate_limited { retry_after; _ }) ->
    Some (Runtime_candidate_standing.Rate_limited { retry_after })
  | Some (Llm_provider.Retry.Signal_auth_error _) ->
    Some (Runtime_candidate_standing.Credential_refused { noted_at = now })
  | Some
      ( Llm_provider.Retry.Signal_context_overflow _
      | Llm_provider.Retry.Signal_request_body_too_large _
      | Llm_provider.Retry.Signal_authorization_error _
      | Llm_provider.Retry.Signal_provider_unavailable _ )
  | None -> None
;;

let acp_standing_of_error ~now :
  Runtime_acp_error.error -> Runtime_candidate_standing.observation option
  = function
  | Runtime_acp_error.Rpc_error { refusal; _ }
  | Runtime_acp_error.Host_turn_failed { refusal; _ } -> standing_of_signal_refusal ~now refusal
  | Runtime_acp_error.Login_missing ->
    Some (Runtime_candidate_standing.Credential_refused { noted_at = now })
  | Runtime_acp_error.Invalid_config _
  | Runtime_acp_error.Spawn_refused _
  | Runtime_acp_error.Protocol_error _
  | Runtime_acp_error.Timeout _
  | Runtime_acp_error.Process_exited _
  | Runtime_acp_error.Client_closed
  | Runtime_acp_error.Message_over_client_limit _ -> None
;;

let run_observed ~submitted ?(on_usage = fun _ -> ()) ?(host_tools = No_host_tool)
    ?(codex_tools = `Default)
    ~caller ~images ~base_dir ~(runtime : Runtime_instance.t) ~system_prompt ?timeout_s ?output_schema ~prompt () =
  let open Result.Syntax in
  (* The Codex and Claude adapters take the system prompt as an option and
     treat [None] as "client default"; the ACP hosts get it
     framed into the input. An empty group prompt is not an instruction, so it becomes [None]
     rather than an empty instruction the client must obey. *)
  let system_prompt =
    match String.trim system_prompt with "" -> None | text -> Some text
  in
  (* Capture ownership with the execution before any subprocess yields. A
     runtime catalog reload may change the credential alias under this id. *)
  let execution = runtime.Runtime_instance.execution in
  let quota_scope = Runtime_instance.quota_scope_of_runtime runtime in
  let observe_at ~now observation =
    Runtime_candidate_standing.observe_at ~now
      ~candidate:(Some runtime.candidate_backpressure)
      ~quota_scope:(Some quota_scope) observation
  in
  let observe observation = observe_at ~now:(Time_compat.now ()) observation in
  let started_at = Runtime_candidate_backpressure.mark_attempt_started () in
  let answered () =
    observe (Runtime_candidate_standing.Answered { started_at = Some started_at })
  in
  (* Publish the provider result while its process is still owned.
     Cleanup can wait or be interrupted. A later timeout carries no
     new standing evidence. *)
  (* Claude reports its total on the result frame, even on a provider
     error. Buffer that observation until the typed result has updated
     standing. A failed usage sink must not replace a provider refusal. *)
  let claude_spend = ref None in
  let report_failed_usage usage =
    try on_usage usage with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Log.Runtime_agent.warn "Claude usage observer failed: %s" (Printexc.to_string exn)
  in
  let claude_result = function
    | Ok (turn : Runtime_claude_turn.turn_result) ->
      answered ();
      on_usage (optional_usage claude_usage turn.usage.turn_total)
    | Error error ->
      (match error with
       | Runtime_claude_error.Quota_blocked { block; _ } ->
         observe (claude_quota_standing block)
       | Runtime_claude_error.Turn_failed_with_observation
           { api_error_status
           ; api_error_cause
           ; tool_effect_attempted
           ; response_emitted
           ; detail = _
           } ->
         if (not tool_effect_attempted) && (not response_emitted)
         then
           if Option.equal Int.equal api_error_status (Some 401)
           then
             observe
               (Runtime_candidate_standing.Credential_refused { noted_at = Time_compat.now () })
           else (
             match api_error_cause, api_error_status with
             | ( Some
                   ( Runtime_claude_turn.Billing_error
                   | Runtime_claude_turn.Oauth_org_not_allowed )
               , (None | Some _) ) ->
               observe
                 (Runtime_candidate_standing.Hard_quota
                    { source = Runtime_quota_window.Payment_refused; resets_at = None })
             | ( ( Some
                     ( Runtime_claude_turn.Authentication_failed
                     | Runtime_claude_turn.Rate_limit
                     | Runtime_claude_turn.Other_api_error_cause )
                 | None )
               , Some 402 ) ->
               observe
                 (Runtime_candidate_standing.Hard_quota
                    { source = Runtime_quota_window.Payment_refused; resets_at = None })
             | ( ( Some
                     ( Runtime_claude_turn.Authentication_failed
                     | Runtime_claude_turn.Rate_limit
                     | Runtime_claude_turn.Other_api_error_cause )
                 | None )
               , Some 429 ) ->
               observe (Runtime_candidate_standing.Rate_limited { retry_after = None })
             | Some Runtime_claude_turn.Rate_limit, None ->
               observe (Runtime_candidate_standing.Rate_limited { retry_after = None })
             | Some Runtime_claude_turn.Authentication_failed, None ->
               observe
                 (Runtime_candidate_standing.Credential_refused { noted_at = Time_compat.now () })
             | (Some Runtime_claude_turn.Other_api_error_cause | None), None -> ()
             | ( ( Some
                     ( Runtime_claude_turn.Authentication_failed
                     | Runtime_claude_turn.Rate_limit
                     | Runtime_claude_turn.Other_api_error_cause )
                 | None )
               , Some _ ) -> ())
       | Runtime_claude_error.Subscription_required _ ->
         observe (Runtime_candidate_standing.Credential_refused { noted_at = Time_compat.now () })
       | Runtime_claude_error.Startup_refused { reason; api_error_status; detail = _ } ->
         (match reason with
          | Runtime_claude_error.Org_config_refused ->
            observe (Runtime_candidate_standing.Credential_refused { noted_at = Time_compat.now () })
          | Runtime_claude_error.Org_config_required_unavailable
          | Runtime_claude_error.Other_startup_failure _ ->
            (match api_error_status with
             | Some 401 ->
               observe (Runtime_candidate_standing.Credential_refused { noted_at = Time_compat.now () })
             | None | Some _ -> ()))
       | Runtime_claude_error.Invalid_config _ | Runtime_claude_error.Spawn_refused _
       | Runtime_claude_error.Protocol_error _
       | Runtime_claude_error.Unsupported_control_request _
       | Runtime_claude_error.Turn_transport_interrupted _
       | Runtime_claude_error.Context_window_exceeded _ | Runtime_claude_error.Turn_failed _
       | Runtime_claude_error.Stopped_by_host _
       | Runtime_claude_error.Process_exited _ | Runtime_claude_error.Unhandled_exception _
       | Runtime_claude_error.Timeout _ -> ());
      Option.iter report_failed_usage !claude_spend
  in
  let claude_failed ~admission error =
    Error (if admission then Claude_admission_failure error else Claude_failure error)
  in
  (* Spent usage belongs to the account scope. A typed rate refusal belongs
     only to the dispatched candidate; overload and transport failures do not
     create or replace a Fleet-owned failed-attempt observation. *)
  let observe_codex_failure error =
    if Runtime_codex_error.refused_for_spent_usage error
    then observe (Runtime_candidate_standing.Hard_quota
      {source=Runtime_quota_window.Provider_quota_refused; resets_at=None})
    else (
      match error with
      | Runtime_codex_error.Turn_failed
          {codex_error_info=Some Runtime_codex_error.Codex_error_info.Rate_limit_exceeded; _} ->
        observe (Runtime_candidate_standing.Rate_limited {retry_after=None})
      | Runtime_codex_error.Subscription_required _
      | Runtime_codex_error.Turn_failed
          {codex_error_info=Some Runtime_codex_error.Codex_error_info.Unauthorized; _} ->
        observe (Runtime_candidate_standing.Credential_refused {noted_at=Time_compat.now ()})
      (* [Usage_limit_exceeded] and [Session_budget_exceeded] are handled by
         [refused_for_spent_usage] above, which records [Hard_quota]. *)
      | Runtime_codex_error.Turn_failed
          {codex_error_info=Some
            (Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
            | Runtime_codex_error.Codex_error_info.Session_budget_exceeded
            | Runtime_codex_error.Codex_error_info.Cyber_policy
            | Runtime_codex_error.Codex_error_info.Misalignment_policy_violation
            | Runtime_codex_error.Codex_error_info.Internal_server_error
            | Runtime_codex_error.Codex_error_info.Bad_request
            | Runtime_codex_error.Codex_error_info.Thread_rollback_failed
            | Runtime_codex_error.Codex_error_info.Sandbox_error
            | Runtime_codex_error.Codex_error_info.Server_overloaded
            | Runtime_codex_error.Codex_error_info.Other
            | Runtime_codex_error.Codex_error_info.Http_connection_failed _
            | Runtime_codex_error.Codex_error_info.Response_stream_connection_failed _
            | Runtime_codex_error.Codex_error_info.Response_stream_disconnected _
            | Runtime_codex_error.Codex_error_info.Response_too_many_failed_attempts _
            | Runtime_codex_error.Codex_error_info.Active_turn_not_steerable _
            | Runtime_codex_error.Codex_error_info.Unrecognized _); _}
      | Runtime_codex_error.Account_read_failed _
      | Runtime_codex_error.Turn_failed {codex_error_info=None; _}
      | Runtime_codex_error.Invalid_config _ | Spawn_refused _
      | Reasoning_effort_admission_failed _
      | Thread_not_isolated
      | Turn_input_write_failed _
      | Protocol_error _ | Rpc_error _
      | Unsupported_server_request _ | Context_window_exceeded _ | Stopped_by_host _
      | Turn_interrupted | Runtime_shutting_down | Process_exited _ | Timeout _ -> ())
  in
  let* env, clock = eio_context ()
    |> Result.map_error (fun detail -> Setup_failure detail) in
  let mgr = (Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds) in
  let cwd = Eio.Path.(Eio.Stdenv.fs env / base_dir) in
  (* The preset group's declared [timeout_s] bounds the whole call, spawn to
     answer, as the caller that cancels it; [Fusion_policy.valid_timeout_s]
     checked it at config load. Cancelling an ACP run sends session/cancel
     and closes the client. Without a declaration the call ends on the
     client's answer, its exit, a cancel of the caller or a protocol error. *)
  let within_declared_deadline ~expired run =
    match timeout_s with
    | None -> run ()
    | Some secs ->
      (match Eio.Time.with_timeout clock secs (fun () -> Ok (run ())) with
       | Ok result -> result
       | Error `Timeout -> expired secs)
  in
  match execution with
  | Runtime_execution.Agent_core _ ->
    (* Callers route Agent_core panelists through Fusion_agent_core. Reaching
       here means the split in Fusion_panel disagreed with [is_official_client],
       which is a bug in this module's callers rather than a provider failure. *)
    Error (Setup_failure
      "runtime is Agent_core-owned; it belongs on the Async_agent path")
  | Runtime_execution.Claude_code execution ->
    (* A panelist is a call of the operator, not a
       Keeper turn, so its CLI starts only where the access allows one (plan
       D2-5). A refusal starts no process and observes nothing of the
       candidate. *)
    (match
       Runtime_account_access.authorize Runtime_account_access.Operator_call
         execution.account_home
     with
     | Error refusal -> Error (Setup_failure (Runtime_account_access.refusal_to_string refusal))
     | Ok account ->
    match
      Runtime_claude_command.autocompact_window
        (Runtime_instance.max_context_of_runtime runtime)
    with
    | Error detail -> Error (Setup_failure detail)
    | Ok autocompact_window ->
    let config =
      claude_config ~base_dir ~system_prompt
        ~output_schema ~autocompact_window:(Some autocompact_window) execution
    in
    (* A deadline that fires before the subscription probe answered is an
       admission failure, as the probe's own errors are: no turn started. *)
    let subscription_admitted = ref false in
    within_declared_deadline
      ~expired:(fun secs ->
        claude_failed ~admission:(not !subscription_admitted)
          (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds secs)))
    @@ fun () ->
    (match
       Runtime_claude_auth_status.probe_subscription
         ~mgr
         ~clock
         ~cwd
         ~account
         config
     with
     | Error error ->
       (* The probe ends before a turn that could report a protocol result, so
          a missing sign-in enters the account's standing here. *)
       claude_result (Error error);
       claude_failed ~admission:true error
     | Ok admitted_subscription ->
       subscription_admitted := true;
       (match
          Runtime_claude_code.run_turn
            ~on_protocol_result:claude_result
            ~on_prompt_sent:submitted ~on_prompt_delivery_unknown:submitted
            ?reasoning_effort:runtime.model.reasoning_effort
            ~on_stream_event:(function
              | Runtime_claude_stream_event.Usage_reported {usage; _} ->
                claude_spend := Some (claude_usage usage)
              | Runtime_claude_stream_event.Conversation_compacted | Runtime_claude_stream_event.Turn_started _
              | Runtime_claude_stream_event.Text_delta _ | Runtime_claude_stream_event.Thinking_delta _
              | Runtime_claude_stream_event.Content_block_stopped _
              | Runtime_claude_stream_event.Dynamic_tool_started _
              | Runtime_claude_stream_event.Dynamic_tool_finished _
              | Runtime_claude_stream_event.Native_tool_started _
              | Runtime_claude_stream_event.Native_tool_finished _
              | Runtime_claude_stream_event.Native_tool_progress _
              | Runtime_claude_stream_event.Usage_windows_reported _
              | Runtime_claude_stream_event.Provider_retry_observed _ | Runtime_claude_stream_event.Turn_finished _ -> ())
            ~admitted_subscription
            ~mgr
            ~clock
            ~cwd
            ~account
            config
            ~prompt
            ~images
        with
        | Ok (result : Runtime_claude_turn.turn_result) ->
          Ok { text = result.text; model = result.model; usage = optional_usage claude_usage result.usage.turn_total; media_outputs = [] }
        | Error error -> claude_failed ~admission:false error)))
  | Runtime_execution.Codex_app_server execution ->
    (* A panelist is a call of the operator, so its
       app-server starts only where the access allows one (plan D2-6). A
       refusal starts no process and observes nothing of the candidate. *)
    (match
       Runtime_account_access.authorize Runtime_account_access.Operator_call
         execution.account_home
     with
     | Error refusal -> Error (Setup_failure (Runtime_account_access.refusal_to_string refusal))
     | Ok account ->
    let config =
      codex_config ~codex_tools ~runtime ~system_prompt ~output_schema execution
    in
    (* Fresh-thread totals are snapshots. A window fill replaces the vendor
       counter, so retain the last observed spend and ignore later reset totals. *)
    let observed_usage = ref Fusion_types.unreported_usage in
    let counter_replaced = ref false in
    let final_usage (turn : Runtime_codex_turn.turn_result) =
      match turn.usage with
      | Some Runtime_codex_turn.Thread_count_replaced | None ->
        Fusion_types.partial_usage ~input:(!observed_usage).input_tokens ~output:(!observed_usage).output_tokens
      | Some (Runtime_codex_turn.Thread_count _ as usage) -> codex_usage usage
    in
    let codex_result = function
      | Ok turn ->
        answered ();
        on_usage (final_usage turn)
      | Error error -> observe_codex_failure error
    in
    (* Whether the complete [turn/start] write happened before a declared
       deadline cancelled the call: the dispatch fence the client's own
       [Timeout] carries, set by the same submission notice. *)
    let turn_written = ref false in
    within_declared_deadline
      ~expired:(fun seconds ->
        Error (Codex_failure
          (Runtime_codex_error.Timeout
             (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:!turn_written))))
    @@ fun () ->
    (match Runtime_codex_app_server.run_turn
       ~on_protocol_result:codex_result
       ~thread:Runtime_codex_config.Ephemeral
       ~on_context_submission:(function
         | Runtime_codex_wire.Turn_start -> turn_written := true; submitted ()
         | Runtime_codex_wire.Thread_start | Runtime_codex_wire.Thread_resume
         | Runtime_codex_wire.Thread_inject_items
         | Runtime_codex_wire.Dynamic_tool_response -> ())
       ?reasoning_effort:runtime.model.reasoning_effort
       ~on_stream_event:(function
         | Runtime_codex_turn.Usage_reported {frame=Counted {thread_total; _}; _}
           when not !counter_replaced ->
           observed_usage := Fusion_types.reported_usage
               ~input:thread_total.input_tokens ~output:thread_total.output_tokens;
           on_usage (Fusion_types.partial_usage ~input:(!observed_usage).input_tokens
                       ~output:(!observed_usage).output_tokens)
         | Usage_reported {frame=Context_window_filled _; _} -> counter_replaced := true
         | Runtime_codex_turn.Compaction_observed | Runtime_codex_turn.Turn_started _
         | Runtime_codex_turn.Text_delta _ | Runtime_codex_turn.Thinking_delta _
         | Runtime_codex_turn.Text_completed _ | Runtime_codex_turn.Thinking_completed _
         | Runtime_codex_turn.Media_output _
         | Runtime_codex_turn.Dynamic_tool_started _
         | Runtime_codex_turn.Dynamic_tool_finished _
         | Runtime_codex_turn.Tool_delivery_closed _
         | Runtime_codex_turn.Native_tool_started _
         | Runtime_codex_turn.Native_tool_finished _
         | Runtime_codex_turn.Native_tool_progress _
         | Runtime_codex_turn.Elicitation_cancelled _
         | Runtime_codex_turn.Usage_windows_reported _
         | Runtime_codex_turn.Turn_finished _ | Usage_reported {frame=Counted _; _ } -> ())
       ~mgr ~clock ~cwd ~account config ~prompt ~images with
     | Ok (result : Runtime_codex_turn.turn_result) ->
       let media_outputs =
         List.map
           (fun (m : Runtime_codex_turn.media_output) ->
              { mime_type = m.mime_type; data_bytes = m.data_bytes })
           result.media_outputs
       in
       Ok { text = result.text; model = result.model; usage = final_usage result; media_outputs }
     | Error error -> Error (Codex_failure error)))
  | Runtime_execution.Acp execution ->
    let observe_acp_failure err =
      let now = Time_compat.now () in
      Option.iter (observe_at ~now) (acp_standing_of_error ~now err) in
    let acp_failed err =
      observe_acp_failure err;
      Error (Acp_failure err)
    in
    let* () =
      Runtime_official_client_tool.validate_image_inputs images
      |> Result.map_error (fun detail -> Acp_failure (Runtime_acp_error.Invalid_config detail))
    in
    let* (_host : Runtime_account_access.host_account) =
      authorize_host ~caller (Runtime_account_access.Acp_client execution.driver)
    in
    let profile = Runtime_acp_profile.profile_of_driver execution.driver in
    within_declared_deadline
      ~expired:(fun secs ->
        acp_failed
          (Runtime_acp_error.Timeout
             (Runtime_timeout_payload.of_acp ~stage:"fusion panelist" ~timeout_s:secs)))
    @@ fun () ->
    Eio.Switch.run
    @@ fun sw ->
    (match Runtime_acp_host_folders.create_isolated_workspace ~sw ~prefix:"fusion" () with
     | Error err -> acp_failed err
     | Ok isolated_cwd ->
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
       let host = acp_host ~driver:execution.driver host_tools in
       match
         Runtime_acp_client.start
           ~on_initialize_error:observe_acp_failure
           ~sw
           ~proc_mgr:mgr
           ~clock
           ~fs:(Eio.Stdenv.fs env)
           ~config:acp_config
           ~native_posture:Runtime_native_tools.Native_none
           ~grok_host_use:host.grok_host_use
           ()
       with
       (* A missing login file ends the start before the client is spawned,
          and the observer hears only a started client. *)
       | Error (Runtime_acp_error.Login_missing as err) -> acp_failed err
       | Error
           (( Runtime_acp_error.Invalid_config _
            | Runtime_acp_error.Spawn_refused _
            | Runtime_acp_error.Protocol_error _
            | Runtime_acp_error.Rpc_error _
            | Runtime_acp_error.Timeout _
            | Runtime_acp_error.Process_exited _
            | Runtime_acp_error.Host_turn_failed _
            | Runtime_acp_error.Client_closed
            | Runtime_acp_error.Message_over_client_limit _ ) as err) ->
         Error (Acp_failure err)
       | Ok client ->
         Fun.protect
           ~finally:(fun () -> Runtime_acp_connection.close client)
           (fun () ->
              let caps = Runtime_acp_connection.capabilities client in
              let use_meta_append =
                profile.system_prompt_channel = Runtime_acp_driver.Meta_antigravity_append
                && caps.antigravity_system_prompt_append
              in
              let* prompt_text, system_prompt_append =
                match use_meta_append, system_prompt with
                | true, Some sp -> Ok (prompt, Some sp)
                | true, None -> Ok (prompt, None)
                | false, sp ->
                  framed_prompt ~system_prompt:sp ~prompt
                  |> Result.map (fun framed -> framed, None)
                  |> Result.map_error (fun detail -> Setup_failure detail)
              in
              let blocks =
                Runtime_acp_protocol.Text_block prompt_text
                :: List.map
                     (fun (img : image_input) ->
                        Runtime_acp_protocol.Image_block
                          { mime_type = img.media_type; base64_data = img.base64_data })
                     images
              in
              match
                Runtime_acp_client.validate_prompt_blocks
                  ~driver:execution.driver
                  ~capabilities:caps
                  blocks
              with
              | Error err -> acp_failed err
              | Ok () ->
                let mode =
                  Runtime_acp_protocol.resolve_mode_for_posture
                    ~driver:execution.driver
                    ~posture:Runtime_native_tools.Native_none
                    ~configured_mode:execution.mode
                in
                (match
                   Runtime_acp_session.new_session
                     client
                     ~cwd:isolated_cwd
                     ?system_prompt_append
                     ~mode
                     ~model:execution.model
                     ?effort:execution.effort
                     ()
                 with
                 | Error err -> acp_failed err
                 | Ok session ->
                   (match
                      Runtime_acp_client.prompt
                        client
                        ~session_id:session.session_id
                        ~blocks
                        ~permission_policy:host.permission_policy
                        ~on_prompt_sent:submitted ~on_prompt_delivery_unknown:submitted ()
                    with
                    | Error err -> acp_failed err
                    | Ok res ->
                      (* Closing the session may wait for another RPC. The
                         account answered before that wait and final usage. *)
                      answered ();
                      let usage = match res.usage_source with
                        | Runtime_acp_client.Usage_unreadable _ -> Fusion_types.unreported_usage
                        | Usage_from_acp | Usage_from_muse_journal _ ->
                          acp_usage ~driver:execution.driver res.usage in
                      on_usage usage;
                      if caps.close_session && Runtime_acp_connection.is_alive client
                      then
                        ignore
                          (Runtime_acp_session.close_session
                             client
                             ~session_id:session.session_id
                           : (unit, Runtime_acp_error.error) result);
                      let observed_model =
                        match session.current_model_id with
                        | Some m when String.trim m <> "" -> m
                        | Some _ | None ->
                          Runtime_acp_driver.model_selection_to_string execution.model
                      in
                      (* The panel answer is the last message; what the host said
                         before a tool call is not part of it. *)
                      let media_outputs =
                        List.map
                          (fun (m : Runtime_acp_media.media_output) ->
                             { mime_type = m.mime_type; data_bytes = m.data_bytes })
                          res.media_outputs
                      in
                      Ok { text = res.final_message; model = observed_model; usage; media_outputs }))))
;;

let run_with_images = run_observed ~submitted:(fun () -> ())

let run_panelist ~base_dir ~runtime_id ~system_prompt ?timeout_s ?output_schema ~prompt () =
  let open Result.Syntax in
  let* runtime = match Runtime.get_runtime_by_id runtime_id with
    | Some runtime -> Ok runtime
    | None -> Error (provider_error ~runtime_id "runtime is not configured", Fusion_types.not_invoked) in
  let usage = ref Fusion_types.not_invoked in
  let submitted () = usage := Fusion_types.unreported_usage in
  run_observed ~submitted ~on_usage:(fun observed -> usage := observed) ~caller:Unnamed ~images:[] ~base_dir ~runtime ~system_prompt ?timeout_s
    ?output_schema ~prompt ()
  |> Result.map (fun (response : response) -> response.text, response.usage)
  |> Result.map_error (fun failure -> panel_failure ~runtime_id failure, !usage)
;;

module For_testing = struct
  (* Re-exported so a test can reach every arm without driving the
     process-global Eio context, which has no reset. *)
  (* TEL-OK: alias of a pure function; no behaviour of its own. *)
  let missing_handle_detail = missing_handle_detail
  let claude_usage = claude_usage
  let codex_usage = codex_usage
  let acp_usage = acp_usage
  let claude_quota_standing = claude_quota_standing
  let acp_standing_of_error = acp_standing_of_error

  (* Reads the access the process published; a test publishes it once. *)
  let host_account = host_account
end
