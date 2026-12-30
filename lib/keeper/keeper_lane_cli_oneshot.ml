module Exact_output = Agent_core.Exact_output

type failure =
  | Unknown_runtime of { runtime_id : string }
  | Not_an_official_client of { runtime_id : string }
  | Execution_failed of
      { runtime_id : string
      ; cause : Official_client_oneshot.failure
      }
  | Invalid_json_output of
      { runtime_id : string
      ; detail : string
      }
  | Invalid_domain_output of
      { runtime_id : string
      ; detail : string
      }
  | Held of
      { runtime_id : string
      ; until : float
      }

let failure_to_string = function
  | Held { runtime_id; until } ->
    Printf.sprintf "cli lane slot %s not called: its provider stated it waits until %s"
      runtime_id (Runtime_candidate_standing.provider_hold_until_text until)
  | Invalid_domain_output { runtime_id; detail } ->
    Printf.sprintf "cli lane slot %s answered invalid domain output: %s" runtime_id detail
  | Unknown_runtime { runtime_id } ->
    Printf.sprintf "cli lane slot %s names no configured runtime" runtime_id
  | Not_an_official_client { runtime_id } ->
    Printf.sprintf "cli lane slot %s is not an official-client runtime" runtime_id
  | Execution_failed { runtime_id; cause } ->
    let detail = Official_client_oneshot.failure_detail ~runtime_id cause in
    Printf.sprintf "cli lane slot failed to answer: %s" detail
  | Invalid_json_output { runtime_id; detail } ->
    Printf.sprintf "cli lane slot %s answered non-JSON: %s" runtime_id detail

(* A client refusal that names the account's standing: Claude reports its
   quota blocked; Codex tags a failed turn with spent usage, session budget,
   rate limit, or server overload; an ACP Rpc_error surfaces classified
   quota / rate-limit refusals. *)
let claude_error_is_binding_rest : Runtime_claude_error.error -> bool = function
  | Runtime_claude_error.Quota_blocked _ -> true
  | Runtime_claude_error.Turn_failed_with_observation
      { api_error_cause
      ; api_error_status
      ; tool_effect_attempted
      ; response_emitted
      ; detail = _
      } ->
    if tool_effect_attempted || response_emitted
       || Option.equal Int.equal api_error_status (Some 401)
    then false
    else (
      match api_error_cause with
      | Some
          ( Runtime_claude_turn.Billing_error
          | Runtime_claude_turn.Oauth_org_not_allowed
          | Runtime_claude_turn.Rate_limit ) -> true
      | Some
          ( Runtime_claude_turn.Authentication_failed
          | Runtime_claude_turn.Other_api_error_cause )
      | None ->
        (match api_error_status with
         | Some (402 | 429) -> true
         | Some _ | None -> false))
  | Runtime_claude_error.Invalid_config _
  | Runtime_claude_error.Spawn_refused _
  | Runtime_claude_error.Protocol_error _
  | Runtime_claude_error.Subscription_required _
  | Runtime_claude_error.Unsupported_control_request _
  | Runtime_claude_error.Turn_transport_interrupted _
  | Runtime_claude_error.Context_window_exceeded _
  | Runtime_claude_error.Turn_failed _
  | Runtime_claude_error.Startup_refused _
  | Runtime_claude_error.Stopped_by_host _
  | Runtime_claude_error.Process_exited _
  | Runtime_claude_error.Unhandled_exception _
  | Runtime_claude_error.Timeout _ -> false
;;

let codex_info_is_binding_rest :
  Runtime_codex_error.Codex_error_info.t -> bool
  = function
  | Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
  | Runtime_codex_error.Codex_error_info.Session_budget_exceeded
  | Runtime_codex_error.Codex_error_info.Rate_limit_exceeded
  | Runtime_codex_error.Codex_error_info.Server_overloaded -> true
  | Runtime_codex_error.Codex_error_info.Cyber_policy
  | Runtime_codex_error.Codex_error_info.Misalignment_policy_violation
  | Runtime_codex_error.Codex_error_info.Internal_server_error
  | Runtime_codex_error.Codex_error_info.Unauthorized
  | Runtime_codex_error.Codex_error_info.Bad_request
  | Runtime_codex_error.Codex_error_info.Thread_rollback_failed
  | Runtime_codex_error.Codex_error_info.Sandbox_error
  | Runtime_codex_error.Codex_error_info.Other
  | Runtime_codex_error.Codex_error_info.Http_connection_failed _
  | Runtime_codex_error.Codex_error_info.Response_stream_connection_failed _
  | Runtime_codex_error.Codex_error_info.Response_stream_disconnected _
  | Runtime_codex_error.Codex_error_info.Response_too_many_failed_attempts _
  | Runtime_codex_error.Codex_error_info.Active_turn_not_steerable _
  | Runtime_codex_error.Codex_error_info.Unrecognized _ -> false
;;

let codex_error_is_binding_rest (error : Runtime_codex_error.error) : bool =
  Runtime_codex_error.refused_for_spent_usage error
  ||
  match error with
  | Runtime_codex_error.Turn_failed { codex_error_info = Some info; _ } ->
    codex_info_is_binding_rest info
  | Runtime_codex_error.Turn_failed { codex_error_info = None; _ }
  | Runtime_codex_error.Invalid_config _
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
  | Runtime_codex_error.Stopped_by_host _
  | Runtime_codex_error.Turn_interrupted
  | Runtime_codex_error.Runtime_shutting_down
  | Runtime_codex_error.Process_exited _
  | Runtime_codex_error.Timeout _ -> false
;;

let signal_refusal_is_binding_rest = function
  | Some (Llm_provider.Retry.Signal_hard_quota _ | Llm_provider.Retry.Signal_rate_limited _) ->
    true
  | Some
      ( Llm_provider.Retry.Signal_context_overflow _
      | Llm_provider.Retry.Signal_request_body_too_large _
      | Llm_provider.Retry.Signal_auth_error _
      | Llm_provider.Retry.Signal_authorization_error _
      | Llm_provider.Retry.Signal_provider_unavailable _ )
  | None -> false
;;

let acp_error_is_binding_rest : Runtime_acp_error.error -> bool = function
  | Runtime_acp_error.Rpc_error { refusal; _ }
  | Runtime_acp_error.Host_turn_failed { refusal; _ } ->
    signal_refusal_is_binding_rest refusal
  | Runtime_acp_error.Invalid_config _
  | Runtime_acp_error.Login_missing
  | Runtime_acp_error.Spawn_refused _
  | Runtime_acp_error.Protocol_error _
  | Runtime_acp_error.Timeout _
  | Runtime_acp_error.Process_exited _
  | Runtime_acp_error.Client_closed
  | Runtime_acp_error.Message_over_client_limit _ -> false
;;

let refused_for_binding_rest = function
  (* A held slot is the refusal its account would answer, without the call. *)
  | Held _ -> true
  | Execution_failed { cause = Official_client_oneshot.Claude_failure error; runtime_id = _ }
  | Execution_failed
      { cause = Official_client_oneshot.Claude_admission_failure error; runtime_id = _ } ->
    claude_error_is_binding_rest error
  | Execution_failed { cause = Official_client_oneshot.Codex_failure error; runtime_id = _ } ->
    codex_error_is_binding_rest error
  | Execution_failed { cause = Official_client_oneshot.Acp_failure error; runtime_id = _ } ->
    acp_error_is_binding_rest error
  | Execution_failed { cause = Official_client_oneshot.Missing_reply; runtime_id = _ }
  | Execution_failed { cause = Official_client_oneshot.Setup_failure _; runtime_id = _ }
  | Unknown_runtime _
  | Not_an_official_client _
  | Invalid_json_output _
  | Invalid_domain_output _ -> false
;;

let output_schema_for_api_format
    (api_format : Runtime_schema.api_format)
    (output_schema : Yojson.Safe.t)
  : Yojson.Safe.t option
  =
  match Runtime_schema.api_format_output_schema_channel api_format with
  | Runtime_schema.Holds_output_schema -> Some output_schema
  | Runtime_schema.No_output_schema_channel -> None
;;

let output_schema_for_runtime
    (runtime : Runtime_instance.t)
    (output_schema : Yojson.Safe.t)
  : Yojson.Safe.t option
  =
  output_schema_for_api_format
    runtime.Runtime_instance.provider.Runtime_schema.api_format
    output_schema
;;

type attempt_observation =
  | Dispatching of { runtime_id : string }
  | Raw_response of { runtime_id : string; text : string }

type runner =
  runtime:Runtime_instance.t
  -> system_prompt:string
  -> output_schema:Yojson.Safe.t
  -> prompt:string
  -> (string, Official_client_oneshot.failure) result

let reporting_runner ~on_usage ~codex_tools ~base_dir ~images : runner =
  fun ~runtime ~system_prompt ~output_schema ~prompt ->
  let output_schema = output_schema_for_runtime runtime output_schema in
  Official_client_oneshot.run_with_images ~on_usage ~codex_tools ~caller:Official_client_oneshot.Operator ~images
    ~base_dir ~runtime ~system_prompt ?output_schema ~prompt ()
  |> Result.map (fun (response : Official_client_oneshot.response) -> response.text)
;;

let official_runner = reporting_runner ~on_usage:ignore
let default_runner = official_runner ~codex_tools:`Default

let prompt_with_schema ~requirement ~prompt =
  prompt ^ "\n\n" ^ Exact_output.schema_instruction_text requirement
;;

(* The sentence has to say what this client accepts. Claude Code, Codex and
   the ACP hosts return what the model writes, so they get the Agent Core
   sentence the HTTP path uses. *)
let prompt_for_execution ~(execution : Runtime_execution.t) ~requirement ~prompt =
  match execution with
  | Runtime_execution.Claude_code _
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Acp _
  | Runtime_execution.Agent_core _ -> prompt_with_schema ~requirement ~prompt
;;

(* Only visit positive subschemas. A key in a properties or definitions
   map, a default value or an example is data, even when it looks like a
   schema keyword. Shared definitions are visited once at their declaration. *)
let map_channel_schema keyword initial schema =
  let rec walk state (node : Yojson.Safe.t) =
    match node with
    | `Assoc fields ->
      let field (state, kept) (name, value) =
        let state, value = match name, value with
          | ("properties" | "$defs" | "definitions"), `Assoc entries ->
            let entry state (key, shape) =
              let state, shape = walk state shape in
              state, (key, shape)
            in
            let state, entries = List.fold_left_map entry state entries in
            state, `Assoc entries
          | "items", `Assoc _ -> walk state value
          | ("anyOf" | "allOf"), `List branches ->
            let state, branches = List.fold_left_map walk state branches in
            state, `List branches
          | _ -> state, value
        in
        match keyword state name value with
        | state, None -> state, kept
        | state, Some item -> state, (name, item) :: kept
      in
      let state, kept = List.fold_left field (state, []) fields in
      state, `Assoc (List.rev kept)
    | _ -> state, node
  in
  walk initial schema
;;

(* OpenAI counts names and string constants together with all string
   choices. Reserve those fixed costs first, including after the last enum.
   https://developers.openai.com/api/docs/guides/structured-outputs *)
let codex_enum_budget schema =
  let reserve left name value =
    let left = match name, value with
      | ("properties" | "$defs" | "definitions"), `Assoc entries ->
        List.fold_left (fun n (key, _) -> n - String_util.utf8_length key) left entries
      | "const", `String word -> left - String_util.utf8_length word
      | _ -> left
    in
    left, Some value
  in
  `Codex (1_000, fst (map_channel_schema reserve 120_000 schema))
;;

(* For Json_syntax the prompt carries the full domain contract and the
   caller validates the answer. Never present part of an enum as the
   entire list. Claude supports only 0 and 1 as lower array bounds.
   https://platform.claude.com/docs/en/build-with-claude/structured-outputs/schema-rules *)
let syntax_channel_schema (client : [ `Codex | `Claude ]) schema =
  let chars total = function
    | `String word -> total + String_util.utf8_length word
    | _ -> total
  in
  let project budget name value =
    match budget, name, value with
    | _, ("uniqueItems" | "contains" | "minContains" | "maxContains"), _ -> budget, None
    | `Claude, ("minimum" | "maximum" | "exclusiveMinimum" | "exclusiveMaximum"
                | "multipleOf" | "maxItems"), _ -> budget, None
    | `Claude, "minItems", `Int minimum when minimum > 1 -> budget, Some (`Int 1)
    | `Codex (count, space), "enum", `List values ->
      let size = List.length values in
      let length = List.fold_left chars 0 values in
      if size > count || length > space || (size > 250 && length > 15_000)
      then budget, None
      else `Codex (count - size, space - length), Some value
    | _ -> budget, Some value
  in
  let budget = match client with `Codex -> codex_enum_budget schema | `Claude -> `Claude in
  snd (map_channel_schema project budget schema)
;;

let runner_schema ~(execution : Runtime_execution.t) requirement =
  let schema = Exact_output.domain_schema requirement in
  match Exact_output.minimum_guarantee requirement, execution with
  | Exact_output.Json_syntax, Codex_app_server _ -> syntax_channel_schema `Codex schema
  | Json_syntax, Claude_code _ -> syntax_channel_schema `Claude schema
  | Json_syntax, (Acp _ | Agent_core _) | Provider_schema, _ -> schema
;;

(* [Unknown_runtime] and [Not_an_official_client] used to be one case
   ([Official_client_oneshot.is_official_client] answers [false] for both: no
   such runtime, and a runtime that is not an official client), so every
   cli-slot refusal read "is not an official-client runtime" even when the id
   was a plain typo. Load-time validation ([runtime.ml]
   [exact_lane_slot_references]) refuses a slot id that names no runtime,
   and the registry makes a slot a CLI slot only when its runtime is an
   official client, so through a loaded config both arms mean the table
   changed since; it stays a distinct, correctly-labeled case rather than folding
   back into [Not_an_official_client] for a caller that dispatches a
   [runtime_id] the loader never validated (e.g. a test-injected value). *)
let run_once ?runner ?observe ~base_dir ~runtime_id ~selected ~system_prompt ~requirement ~prompt () =
  match selected with
  | None -> Error (Unknown_runtime { runtime_id })
  | Some runtime ->
    (match Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution with
     | Runtime_execution.Masc_agent_core -> Error (Not_an_official_client { runtime_id })
     | Runtime_execution.Official_client ->
       let runner =
         match runner with
         | Some runner -> runner
         | None -> default_runner ~base_dir ~images:[]
       in
       (* The instruction stays even though the transport now carries the schema
          too: the Claude CLI enforces by validating its own
          answer and re-prompting, so a model that was told the shape needs fewer
          rounds to produce it, and llama.cpp's own documentation notes that a
          schema handed to a grammar is never shown to the model at all. The two
          channels answer different halves -- one says what to deliver and how,
          the other refuses what does not match. *)
       let prompt =
         prompt_for_execution ~execution:runtime.Runtime_instance.execution ~requirement ~prompt
       in
       Option.iter (fun f -> f (Dispatching {runtime_id})) observe;
       (match
          runner
            ~runtime
            ~system_prompt
            ~output_schema:(runner_schema ~execution:runtime.execution requirement)
            ~prompt
        with
        | Error cause -> Error (Execution_failed { runtime_id; cause })
        | Ok answer ->
          Option.iter (fun f -> f (Raw_response {runtime_id; text=answer})) observe;
          (* Strict on purpose: Agent Core parses a [Json_syntax_only] HTTP body
             with exactly [Yojson.Safe.from_string] and no repair, and a lane
             slot changes transport, not contract. *)
          (try Ok (Yojson.Safe.from_string answer) with
           | Yojson.Json_error detail -> Error (Invalid_json_output { runtime_id; detail }))))
;;

let run ?runner ?observe ~base_dir ~runtime_id ~system_prompt ~requirement ~prompt () =
  run_once ?runner ?observe ~base_dir ~runtime_id ~selected:(Runtime.get_runtime_by_id runtime_id)
    ~system_prompt ~requirement ~prompt ()
;;

let run_selected ?runner ?observe ~base_dir ~(runtime : Runtime_instance.t) ~system_prompt
      ~requirement ~prompt () =
  run_once ?runner ?observe ~base_dir ~runtime_id:runtime.id ~selected:(Some runtime)
    ~system_prompt ~requirement ~prompt ()
;;

type input_capacity =
  { runtime_id : string
  ; capacity : Runtime_codex_error.input_capacity
  }

let input_capacity = function
  | Execution_failed { runtime_id; cause = Official_client_oneshot.Codex_failure error } ->
    Runtime_codex_error.input_capacity_refusal error
    |> Option.map (fun capacity -> {runtime_id; capacity})
  | Execution_failed
      { cause =
          ( Official_client_oneshot.Missing_reply
          | Official_client_oneshot.Setup_failure _
          | Official_client_oneshot.Claude_failure _
          | Official_client_oneshot.Claude_admission_failure _
          | Official_client_oneshot.Acp_failure _ )
      ; _
      }
  | Unknown_runtime _ | Not_an_official_client _ | Invalid_json_output _
  | Invalid_domain_output _ | Held _ -> None
;;
