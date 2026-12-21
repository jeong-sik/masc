(** In-process runtime handlers for descriptor-backed workspace tools.

    Each producer commits to a typed execution outcome before its opaque raw
    payload reaches dispatch. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

module String_set = Set.Make (String)

let unexpected_tools_list_arguments args =
  match args with
  | `Assoc [] -> None
  | other ->
    let data =
      `Assoc
         [ ( "error"
           , `Assoc
               [ "kind", `String "unexpected_arguments"
               ; "received", `String (Json_util.kind_name other)
               ] )
         ]
    in
    Some
      (Keeper_tool_execution.failure_data
         ~class_:Tool_result.Policy_rejection
         ~metadata:data
         ~message:"keeper_tools_list does not accept arguments."
         data)
;;

let handle_tools_list ~capability_surface ~args () =
  match unexpected_tools_list_arguments args with
  | Some failure -> failure
  | None ->
    Keeper_tool_execution.success
      (Keeper_tool_shared_runtime.keeper_tools_list_json_for_surface
         ~capability_surface)
;;

let capability_search_failure error =
  let data =
    `Assoc [ "error", Keeper_capability_search.error_to_yojson error ]
  in
  let class_ =
    match error with
    | Keeper_capability_search.Index_unavailable _ -> Tool_result.Runtime_failure
    | Keeper_capability_search.Empty_query
    | Keeper_capability_search.Invalid_query _ -> Tool_result.Policy_rejection
  in
  Keeper_tool_execution.failure_data
    ~class_
    ~metadata:data
    ~message:"Keeper capability search rejected the query."
    data
;;

let capability_search_query = function
  | `Assoc fields ->
    (match List.assoc_opt "query" fields with
     | Some (`String query) ->
       (match List.assoc_opt "syntax" fields with
        | None | Some (`String "literal") -> Ok (Keeper_capability_search.Literal query)
        | Some (`String "fts5") -> Ok (Keeper_capability_search.Fts5 query)
        | Some _ -> Error (`Assoc ["kind",`String "invalid_query_syntax";
            "expected",`List [`String "literal";`String "fts5"]]))
     | Some other ->
       Error
         (`Assoc
            [ "kind", `String "invalid_query_type"
            ; "received", `String (Json_util.kind_name other)
            ])
     | None -> Error (`Assoc [ "kind", `String "missing_query" ]))
  | other ->
    Error
      (`Assoc
         [ "kind", `String "invalid_arguments"
         ; "received", `String (Json_util.kind_name other)
         ])
;;

let invalid_capability_search_arguments error =
  let data = `Assoc [ "error", error ] in
  Keeper_tool_execution.failure_data
    ~class_:Tool_result.Policy_rejection
    ~metadata:data
    ~message:"keeper_capability_search requires a string query and literal or fts5 syntax."
    data
;;

let handle_capability_search ~capability_surface ~args () =
  match capability_search_query args with
  | Error error -> invalid_capability_search_arguments error
  | Ok query ->
    (match
       Keeper_tool_shared_runtime.keeper_capability_search_json_for_surface
         ~capability_surface
         ~query
     with
     | Ok data -> Keeper_tool_execution.success_data data
     | Error error -> capability_search_failure error)
;;

type external_gate_block =
  { payload : string
  ; failure_class : Tool_result.tool_failure_class
  }

type external_gate_non_allow =
  | Gate_deferred of Keeper_gate_deferred_payload.t
  | Gate_unavailable of external_gate_block

(* [intent] is required here, so no caller reaches the Gate by leaving it
   out: [Auto] lets the Gate sort an observation before it pays the judge,
   [Request_effect] sends the call to the judge (or the operator) as an
   effect. *)
let gate_decision
      ~intent
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      ()
  =
  match
    Keeper_gate.decide
      ~intent
      ?cycle_grant:gate_grant
      ~keeper_always_allow:(Option.value ~default:false meta.always_allow)
      { keeper_name = meta.name
      ; operation
      ; input
      ; call_summary
      ; sandbox_profile = None
      ; base_path = config.Workspace.base_path
      ; causal_context = Option.map (fun current -> current ()) gate_context
      ; task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
      ; continuation_channel
      }
  with
  | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
    Error
      (Gate_deferred
         (Keeper_gate_deferred_payload.create
            ~operation
            ~approval_id
            ~reason
            ~audit_receipts
            ()))
  | Keeper_gate.Unavailable reason ->
    Error
      (Gate_unavailable
         { payload =
             Yojson.Safe.to_string
               (`Assoc
                  [ "error", `String "gate_unavailable"
                  ; "message"
                  , `String
                      "External effect was not executed because the Gate could not durably record its decision state. This Keeper remains active and may continue other work."
                  ; "gate_reason"
                  , `String (Keeper_gate.unavailable_reason_to_string reason)
                  ])
         ; failure_class = Tool_result.Dependency_unavailable
         })
  | Keeper_gate.Allow authorization ->
    Log.Keeper.info
      ~keeper_name:meta.name
      "external effect authorized operation=%s source=%s"
      operation
      (Keeper_gate.authorization_source_to_string authorization.source);
    Ok authorization
;;

let external_gate_decision = gate_decision ~intent:Keeper_tool_execute_typed_input.Auto

(* Same split as [Keeper_tool_execution.with_gate_authorization]: a failed
   result's metadata becomes model-visible failure text, so the audit stays in
   the log. *)
let attach_gate_authorization_to_tool_result authorization result =
  match result with
  | Tool_result.Completed _ | Tool_result.Deferred _ ->
    Tool_result.with_metadata
      (Keeper_gate.authorization_metadata
         ?producer_metadata:(Tool_result.metadata result)
         authorization)
      result
  | Tool_result.Failed _ ->
    Keeper_gate.observe_authorization_of_failed_result authorization;
    result
;;

let with_external_gate_tool_result
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      continue
  =
  match
    external_gate_decision
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      ()
  with
  | Ok authorization ->
    continue () |> attach_gate_authorization_to_tool_result authorization
  | Error (Gate_deferred deferred) ->
    Keeper_gate_deferred_payload.to_tool_result
      ~tool_name:operation
      ~start_time:(Tool_timing.start ())
      deferred
  | Error (Gate_unavailable blocked) ->
    tool_result_error
      ~tool_name:operation
      ~class_:blocked.failure_class
      blocked.payload
;;

let with_external_gate_tool_result_option
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      continue
  =
  match
    external_gate_decision
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      ()
  with
  | Ok authorization ->
    Option.map
      (attach_gate_authorization_to_tool_result authorization)
      (continue ())
  | Error (Gate_deferred deferred) ->
    Some
      (Keeper_gate_deferred_payload.to_tool_result
         ~tool_name:operation
         ~start_time:(Tool_timing.start ())
         deferred)
  | Error (Gate_unavailable blocked) ->
    Some
      (tool_result_error
         ~tool_name:operation
         ~class_:blocked.failure_class
         blocked.payload)
;;

let with_gate_execution
      ~intent
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      continue
  =
  match
    gate_decision
      ~intent
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      ()
  with
  | Ok authorization ->
    continue () |> Keeper_tool_execution.with_gate_authorization authorization
  | Error (Gate_deferred deferred) ->
    Keeper_gate_deferred_payload.to_execution deferred
  | Error (Gate_unavailable blocked) ->
    Keeper_tool_execution.failure
      ~class_:blocked.failure_class
      ~effect_disposition:Tool_result.Proven_pre_effect
      blocked.payload
;;

let with_external_gate_execution = with_gate_execution ~intent:Keeper_tool_execute_typed_input.Auto

let network_read_gate_operation = Keeper_gate.network_read_gate_operation

type network_read_replay =
  | Replay_web_search of Yojson.Safe.t
  | Replay_web_fetch of Yojson.Safe.t

let unique_field key fields =
  match List.filter_map (fun (name, value) -> if String.equal name key then Some value else None) fields with
  | [ value ] -> Ok value
  | [] -> Error (Printf.sprintf "approved network_read input is missing %S" key)
  | _ -> Error (Printf.sprintf "approved network_read input repeats %S" key)
;;

let reject_unknown_network_read_fields fields =
  let unknown =
    fields
    |> List.filter_map (fun (name, _) ->
      if String.equal name "capability" || String.equal name "input"
      then None
      else Some name)
    |> List.sort_uniq String.compare
  in
  match unknown with
  | [] -> Ok ()
  | names ->
    Error
      (Printf.sprintf
         "approved network_read input has unknown field(s): %s"
         (String.concat ", " names))
;;

let network_read_replay_of_gate_input = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* () = reject_unknown_network_read_fields fields in
    let* capability = unique_field "capability" fields in
    let* input = unique_field "input" fields in
    (match capability with
     | `String "web_search" -> Ok (Replay_web_search input)
     | `String "web_fetch" -> Ok (Replay_web_fetch input)
     | `String capability ->
       Error
         (Printf.sprintf
            "approved network_read capability %S is not replayable"
            capability)
     | _ -> Error "approved network_read capability must be a string")
  | _ -> Error "approved network_read input must be an object"
;;

(* What a network_read approval is about, in one line. Each leaf names the
   one argument its call is for: WebSearch its [query], WebFetch its [url].
   Read as the leaf's own typed argument, not found by searching the
   arguments; an argument that is absent or not a string leaves the call
   with nothing to state, so the row carries no line rather than a guess. *)
let network_read_call_summary replay =
  let leaf_string_argument key = function
    | `Assoc fields ->
      (match List.assoc_opt key fields with
       | Some (`String value) -> String_util.first_nonblank_line value
       | Some _ | None -> None)
    | _ -> None
  in
  match replay with
  | Replay_web_search args -> leaf_string_argument "query" args
  | Replay_web_fetch args -> leaf_string_argument "url" args
;;

let network_read_gate_input = function
  | Replay_web_search args -> `Assoc [ "capability", `String "web_search"; "input", args ]
  | Replay_web_fetch args -> `Assoc [ "capability", `String "web_fetch"; "input", args ]
;;

let handle_web_search_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let replay = Replay_web_search args in
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:network_read_gate_operation
    ~input:(network_read_gate_input replay)
    ~call_summary:(network_read_call_summary replay)
  @@ fun () ->
  let tool_name = "masc_web_search" in
  let start_time = Tool_timing.start () in
  Tool_misc_web_enrichment.handle
    ~base_path:config.Workspace_utils.base_path
    ~host:
      (Lane_addon_sources.host_account_for
         (Lane_addon_sources.Keeper meta.name)
         Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args
  |> Keeper_tool_execution.of_tool_result
;;

let handle_web_fetch_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let replay = Replay_web_fetch args in
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:network_read_gate_operation
    ~input:(network_read_gate_input replay)
    ~call_summary:(network_read_call_summary replay)
  @@ fun () ->
  Tool_misc_web_fetch.handle
    ~base_path:config.Workspace_utils.base_path
    ~tool_name:"masc_web_fetch"
    ~start_time:(Tool_timing.start ())
    args
  |> Keeper_tool_execution.of_tool_result
;;

let handle_context_status_with_outcome ~config ~(meta : keeper_meta) ~ctx_work ~args:_ =
  Keeper_tool_memory_runtime.keeper_context_status_with_outcome ~config ~meta ~ctx_work
;;

let handle_memory_write_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~args
  =
  Keeper_tool_memory_runtime.keeper_memory_write_with_outcome
    ~config
    ~meta
    ~args
;;

let handle_constitution_write_with_outcome ~config ~(meta : keeper_meta) ~args =
  Keeper_tool_constitution_runtime.write_with_outcome ~config ~meta ~args
;;

let handle_constitution_remove_with_outcome ~config ~(meta : keeper_meta) ~args =
  Keeper_tool_constitution_runtime.remove_with_outcome ~config ~meta ~args
;;

let handle_memory_retract_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~args
  =
  Keeper_tool_memory_runtime.keeper_memory_retract_with_outcome
    ~config
    ~meta
    ~args
;;

(* Browser calls retain the installation's advertised tool and verified owner.
   Scene retention and result manifests stay with this producer. *)
let browser_tool ?upload_paths ~(config:Workspace.config) ~(meta:keeper_meta) ~tool ~tool_name args =
  let initial_goal_ids () =
    let ( let* ) = Result.bind in
    let* task_id=Keeper_current_task_reconcile.owned_active_task_id_result_for_meta ~config ~meta in
    match task_id with
    | None -> Ok []
    | Some task_id ->
      let* links=Workspace_goal_index.read_goal_task_links_authoritative_r config in
      Ok (List.filter_map (fun (goal_id,tasks) ->
        if List.mem (Keeper_id.Task_id.to_string task_id) tasks then Some goal_id else None) links) in
  Browser_addon_tools.handle ~initial_goal_ids ?upload_paths ~config ~access:(Lane_addon_sources.Keeper meta.name)
    ~principal:(Lane_addon_call_context.Keeper meta.name)
    ~reserved:(List.map (fun (schema:Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas)
    ~keeper_name:(Some meta.name) ~tool ~tool_name ~start_time:(Tool_timing.start ()) args

let browser_execution ?upload_paths ~config ~meta ~tool ~tool_name args =
  let result, made = browser_tool ?upload_paths ~config ~meta ~tool ~tool_name args in
  Keeper_tool_execution.of_tool_result result
  |> Keeper_tool_execution.with_made_attachments made

let handle_browser_tabs_with_outcome ~config ~meta ~args =
  browser_execution ~config ~meta ~tool:Browser_capabilities.Tabs ~tool_name:"masc_browser_tabs" args
;;

let handle_browser_read_with_outcome ~(config:Workspace.config) ~meta ~args =
  let start_time=Tool_timing.start () in
  let result, made = browser_tool ~config ~meta ~tool:Browser_capabilities.Read ~tool_name:"masc_browser_read" args in
  let result = Tool_misc_browser_lane.retain_read_result ~base_path:config.base_path
      ~tool_name:"masc_browser_read" ~start_time args result in
  match Tool_bridge.attach_artifact_manifest ~base_path:config.base_path result with
  | Ok result ->
    Keeper_tool_execution.of_tool_result result
    |> Keeper_tool_execution.with_made_attachments made
  | Error error ->
      Log.Misc.error "browser result manifest persistence failed: %s" error.message;
      Keeper_tool_execution.failure
        ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_post_effect
        "Browser read completed, but its result manifest could not be preserved. Do not repeat the download."
;;

let handle_browser_session_with_outcome ~config ~meta ~args =
  browser_execution ~config ~meta ~tool:Browser_capabilities.Session ~tool_name:"masc_browser_session" args
;;

let handle_browser_interact_with_outcome ~config ~meta ~args =
  browser_execution ~config ~meta ~tool:Browser_capabilities.Interact ~tool_name:"masc_browser_interact" args
;;

let handle_browser_goto_with_outcome ~config ~meta ~args =
  browser_execution ~config ~meta ~tool:Browser_capabilities.Goto ~tool_name:"masc_browser_goto" args
;;


let handle_browser_act_with_outcome ~turn_sandbox_factory ~(config : Workspace.config) ~meta ~args =
  let invoke ?upload_paths () =
    browser_execution ?upload_paths ~config ~meta ~tool:Browser_capabilities.Act
      ~tool_name:"masc_browser_act" args in
  match Browser_lane.Action.parse args with
  | Ok (Browser_lane.Action.On_tab {interaction=Upload {paths;_};_}) ->
    (match Keeper_browser_upload.with_staged_paths ?turn_sandbox_factory
       ~config ~meta ~paths (fun upload_paths -> invoke ~upload_paths ()) with
     | Ok outcome -> outcome
     | Error (Keeper_browser_upload.Path_refused refusal) ->
       Keeper_tool_execution.failure
         ~class_:refusal.Keeper_alerting_path.failure_class
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_tool_shared_runtime.error_json refusal.message)
     | Error (Keeper_browser_upload.File_too_large message) ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Policy_rejection
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_tool_shared_runtime.error_json message)
     | Error (Keeper_browser_upload.Staging_failed message) ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_tool_shared_runtime.error_json message))
  | Ok (Browser_lane.Action.On_tab { interaction = (Browser_lane.Action.Dismiss_dialog | Browser_lane.Action.Back | Browser_lane.Action.Forward | Browser_lane.Action.Reload | Browser_lane.Action.Stop_loading | Browser_lane.Action.Close_tab | Browser_lane.Action.Accept_dialog _
      | Browser_lane.Action.Set_cookie _ | Browser_lane.Action.Delete_cookie _
      | Browser_lane.Action.Set_emulation _ | Browser_lane.Action.Clear_emulation
      | Browser_lane.Action.Block_requests _ | Browser_lane.Action.Unblock_requests); _ })
  | Ok (Browser_lane.Action.Open_tab _ | Browser_lane.Action.Control _) | Error _ -> invoke ()
;;

let handle_wiki_search_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~args =
  Keeper_tool_execution.of_tool_result
    (Tool_wiki.handle_search
       ~tool_name:"keeper_wiki_search"
       ~start_time:(Tool_timing.start ())
       Tool_wiki.{ base_path = config.base_path; agent_name = meta.name }
       args)
;;

let handle_wiki_read_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~args =
  Keeper_tool_execution.of_tool_result
    (Tool_wiki.handle_read
       ~tool_name:"keeper_wiki_read"
       ~start_time:(Tool_timing.start ())
       Tool_wiki.{ base_path = config.base_path; agent_name = meta.name }
       args)
;;

type surface_read_mode =
  | Local_lane
  | Discord_channel
  | Messages  (* a Discord channel's or a Slack channel's, by [surface] *)
  | Discord_members
  | Discord_member
  | Emojis  (* a Discord server's or the Slack workspace's, by [surface] *)
  | Discord_roles
  | Discord_channels
  | Slack_thread

let surface_read_mode_of_args args =
  let raw_mode =
    match args with
    | `Assoc fields ->
      (match List.assoc_opt "mode" fields with
       | None -> Ok None
       | Some (`String value) -> Ok (Some value)
       | Some _ -> Error "mode must be a string")
    | _ -> Error "tool arguments must be a JSON object"
  in
  match raw_mode with
  | Error message -> Error message
  | Ok None -> Ok Local_lane
  | Ok (Some raw) ->
    (match raw with
     | "local" -> Ok Local_lane
     | "channel" -> Ok Discord_channel
     | "messages" -> Ok Messages
     | "members" -> Ok Discord_members
     | "member" -> Ok Discord_member
     | "emojis" -> Ok Emojis
     | "roles" -> Ok Discord_roles
     | "channels" -> Ok Discord_channels
     | "thread" -> Ok Slack_thread
     | other ->
       Error
         (Printf.sprintf
            "mode %S is invalid; expected local, channel, messages, members, member, \
             emojis, roles, channels, or thread"
            other))
;;

let strict_string_opt key args =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | None -> Ok None
     | Some (`String value) -> Ok (Some value)
     | Some _ -> Error (Printf.sprintf "%s must be a string" key))
  | _ -> Error "tool arguments must be a JSON object"
;;

let strict_int_opt key args =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | None -> Ok None
     | Some (`Int value) -> Ok (Some value)
     | Some _ -> Error (Printf.sprintf "%s must be an integer" key))
  | _ -> Error "tool arguments must be a JSON object"
;;

let discord_tool_error ~code message =
  Keeper_tool_execution.failure
    ~class_:(Tool_args.failure_class_of_error_code code)
    (Tool_args.error_response_typed ~code message)
;;

let discord_rest_error (error : Discord_rest_client.error) =
  let code =
    match error with
    | Network _ -> Tool_args.External_service_unavailable
    | Rate_limited _ -> Tool_args.Rate_limited
    | Http_status { code = status; _ }
    | Discord_api { http_status = status; _ } ->
      (match status with
       | 400 -> Tool_args.Validation_error
       | 401 -> Tool_args.Auth_required
       | 403 -> Tool_args.Permission_denied
       | 404 -> Tool_args.Not_found
       | 409 -> Tool_args.Conflict
       | 408 | 504 -> Tool_args.Timeout
       | 429 -> Tool_args.Rate_limited
       | status when status >= 500 && status <= 599 ->
         Tool_args.External_service_unavailable
       | _ -> Tool_args.Internal_error)
    | Other _ -> Tool_args.Internal_error
  in
  discord_tool_error
    ~code
    (Format.asprintf "Discord read failed: %a" Discord_rest_client.pp_error error)
;;

type channel_selection_error =
  | Invalid_channel_request of string
  | Binding_lookup_failed of string
  | No_channel_binding of string

let channel_selection_cause = function
  | Invalid_channel_request message -> Tool_args.Validation_error, message
  | Binding_lookup_failed message -> Tool_args.Internal_error, message
  | No_channel_binding message -> Tool_args.Precondition_failed, message
;;

let channel_selection_failure error =
  let code, message = channel_selection_cause error in
  discord_tool_error ~code message
;;

(* For a write: the same refusal, marked as made before any effect. *)
let channel_selection_refusal error =
  let code, message = channel_selection_cause error in
  Keeper_tool_execution.failure
    ~class_:(Tool_args.failure_class_of_error_code code)
    ~effect_disposition:Tool_result.Proven_pre_effect
    (Tool_args.error_response_typed ~code message)
;;

(* A thread is allowed when its parent is bound, whether the gateway has
   registered the thread or [conversation] says (thread, parent). A channel
   of a bound server is allowed once Discord has named its guild. *)
let discord_bound_channel_of ?conversation ~(meta : keeper_meta) requested =
  match
    Channel_gate_discord_state.bound_targets_result ~keeper_name:meta.name
  with
  | Error detail ->
    Error
      (Binding_lookup_failed
         (Channel_gate_discord_state.binding_lookup_error_to_string detail))
  | Ok { Channel_gate_discord_state.channels = bound_channels; servers } ->
    let in_server channel_id =
      Channel_gate_discord_state.server_covers ~servers ~channel_id
    in
    let bound parent = List.mem parent bound_channels || in_server parent in
    let allowed channel_id =
      bound channel_id
      || (match Channel_gate_discord_state.parent_channel_of_thread ~channel_id with
          | Some parent -> bound parent
          | None -> false)
      ||
      match conversation with
      | Some (thread_id, parent) -> String.equal thread_id channel_id && bound parent
      | None -> false
    in
    (match requested with
     | Some channel_id when channel_id <> "" ->
       if allowed channel_id then Ok channel_id
       else
         Error
           (Invalid_channel_request
              (Printf.sprintf
                 "channel_id %S is not bound to keeper %s"
                 channel_id meta.name))
     | Some _ -> Error (Invalid_channel_request "channel_id must not be empty")
     | None ->
       (match bound_channels, servers with
        | [ channel_id ], [] -> Ok channel_id
        | [], [] -> Error (No_channel_binding "this keeper has no bound Discord channel")
        | [], _ :: _ ->
          Error
            (Invalid_channel_request
               "this keeper is bound to a Discord server, which names no \
                default channel; channel_id is required")
        | channels, _ ->
          Error
            (Invalid_channel_request
               (Printf.sprintf
                  "channel_id is required; this keeper has %d bound Discord channels: %s"
                  (List.length channels)
                  (String.concat ", " channels)))))
;;

let discord_bound_channel ~meta ~args =
  match strict_string_opt "channel_id" args with
  | Error message -> Error (Invalid_channel_request message)
  | Ok requested -> discord_bound_channel_of ~meta requested
;;

let discord_token () =
  match Env_config_discord.bot_token_opt () with
  | Some token -> Ok token
  | None -> Error "DISCORD_BOT_TOKEN is unset or empty"
;;

let discord_snowflake ~field value =
  match Discord_rest_client.snowflake_of_string value with
  | Ok value -> Ok value
  | Error message -> Error (Printf.sprintf "%s: %s" field message)

let discord_optional_snowflake ~field = function
  | None -> Ok None
  | Some value ->
    (match discord_snowflake ~field value with
     | Ok value -> Ok (Some value)
     | Error message -> Error message)

let discord_validate_unique_fields ~context fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if String_set.mem key seen then
        Error (Printf.sprintf "%s contains duplicate field %S" context key)
      else loop (String_set.add key seen) rest
  in
  loop String_set.empty fields

let discord_validate_unique_object ~context = function
  | `Assoc fields -> discord_validate_unique_fields ~context fields
  | _ -> Error (Printf.sprintf "%s is not an object" context)
;;

let discord_object_field_string key = function
  | `Assoc fields ->
    (match
       discord_validate_unique_fields ~context:"Discord response object" fields
     with
     | Error message -> Error message
     | Ok () ->
       (match List.assoc_opt key fields with
        | Some (`String value) when value <> "" -> Ok value
        | Some `Null | None ->
          Error (Printf.sprintf "Discord response has no %s" key)
        | Some _ ->
          Error (Printf.sprintf "Discord response field %s is not a string" key)))
  | _ -> Error "Discord channel response is not an object"
;;

let discord_required_snowflake_field ~field key = function
  | `Assoc fields ->
    (match
       discord_validate_unique_fields ~context:"Discord response object" fields
     with
     | Error message -> Error message
     | Ok () ->
       (match List.assoc_opt key fields with
        | Some (`String value) -> discord_snowflake ~field value
        | Some _ ->
          Error (Printf.sprintf "Discord response field %s is not a string" key)
        | None -> Error (Printf.sprintf "Discord response has no %s" key)))
  | _ -> Error "Discord response item is not an object"

let discord_channel_guild_id json =
  match discord_required_snowflake_field ~field:"id" "id" json with
  | Error message -> Error ("Discord channel response: " ^ message)
  | Ok _ -> discord_object_field_string "guild_id" json

let discord_member_user_id json =
  match json with
  | `Assoc fields ->
    (match
       discord_validate_unique_fields ~context:"Discord member object" fields
     with
     | Error message -> Error message
     | Ok () ->
       (match List.assoc_opt "user" fields with
        | Some (`Assoc user_fields) ->
          (match
             discord_validate_unique_fields
               ~context:"Discord member user object" user_fields
           with
           | Error message -> Error message
           | Ok () ->
             (match List.assoc_opt "id" user_fields with
              | Some (`String value) -> discord_snowflake ~field:"user.id" value
              | Some _ -> Error "Discord member user.id is not a string"
              | None -> Error "Discord member user has no id"))
        | Some _ -> Error "Discord member user is not an object"
        | None -> Error "Discord member has no user"))
  | _ -> Error "Discord member response item is not an object"

let discord_require_items ~kind validate = function
  | `List items ->
    let rec loop index = function
      | [] -> Ok ()
      | item :: rest ->
        (match validate item with
         | Ok _ -> loop (index + 1) rest
         | Error message ->
           Error (Printf.sprintf "Discord %s item %d: %s" kind index message))
    in
    loop 0 items
  | _ -> Error (Printf.sprintf "Discord %s response is not an array" kind)

let discord_require_shape mode json =
  match mode with
  | Discord_channel ->
    (match json with
     | `Assoc _ ->
       (match discord_required_snowflake_field ~field:"id" "id" json with
        | Ok _ -> Ok ()
        | Error message -> Error ("Discord channel response: " ^ message))
     | _ -> Error "Discord channel response is not an object")
  | Discord_member ->
    (match json with
     | `Assoc _ ->
       (match discord_member_user_id json with
        | Ok _ -> Ok ()
        | Error message -> Error ("Discord member response: " ^ message))
     | _ -> Error "Discord member response is not an object")
  | Messages ->
    discord_require_items ~kind:"message"
      (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
      json
  | Discord_members ->
    discord_require_items ~kind:"member" discord_member_user_id json
  | Emojis ->
    discord_require_items ~kind:"emoji"
      (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
      json
  | Discord_roles ->
    discord_require_items ~kind:"role"
      (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
      json
  | Discord_channels ->
    discord_require_items ~kind:"channel"
      (fun item -> discord_required_snowflake_field ~field:"id" "id" item)
      json
  | Local_lane | Slack_thread -> Ok ()
;;

(* The server lists carry far more than a name for an id (a channel's
   permission overwrites, a role's permission bits). The Keeper reads these
   lists to join ids and names, so only those fields are returned. *)
let discord_catalog_view mode (json : Yojson.Safe.t) =
  let keep names = function
    | `Assoc fields ->
      `Assoc (List.filter (fun (name, _) -> List.mem name names) fields)
    | other -> other
  in
  let project names =
    match json with
    | `List items -> `List (List.map (keep names) items)
    | other -> other
  in
  match mode with
  | Emojis -> project [ "id"; "name"; "animated"; "available" ]
  | Discord_roles -> project [ "id"; "name"; "mentionable"; "managed" ]
  | Discord_channels -> project [ "id"; "name"; "type"; "parent_id" ]
  | Local_lane | Discord_channel | Messages | Discord_members | Discord_member
  | Slack_thread ->
    json
;;

let surface_read_mode_label = function
  | Local_lane -> "local"
  | Discord_channel -> "channel"
  | Messages -> "messages"
  | Discord_members -> "members"
  | Discord_member -> "member"
  | Emojis -> "emojis"
  | Discord_roles -> "roles"
  | Discord_channels -> "channels"
  | Slack_thread -> "thread"
;;

let discord_result_count (data : Yojson.Safe.t) =
  match data with
  | `List values -> Some (List.length values)
  | `Assoc _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ -> None
;;

let discord_success ~mode ~resource ~(channel_id : Discord_rest_client.snowflake)
    ?guild_id
    (data : Yojson.Safe.t) =
  let fields : (string * Yojson.Safe.t) list =
    [ "mode", `String (surface_read_mode_label mode)
    ; "resource", `String resource
    ; "scope", `String "bound_channel"
    ; "channel_id", `String (Discord_rest_client.snowflake_to_string channel_id)
    ; "data", data
    ]
    @ match guild_id with
      | Some id ->
        [ "guild_id", `String (Discord_rest_client.snowflake_to_string id) ]
      | None -> []
    @ match discord_result_count data with
      | Some count -> [ "data_count", `Int count ]
      | None -> []
  in
  Keeper_tool_execution.success (Yojson.Safe.to_string (Tool_args.ok_assoc fields))
;;

let handle_discord_surface_read ~meta ~args ~mode =
  match strict_string_opt "surface" args with
  | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (Some "discord") ->
    (match discord_bound_channel ~meta ~args, discord_token () with
     | Error message, _ ->
       channel_selection_failure message
     | _, Error message -> discord_tool_error ~code:Tool_args.Auth_required message
     | Ok raw_channel_id, Ok token ->
       (match discord_snowflake ~field:"channel_id" raw_channel_id with
        | Error message ->
          discord_tool_error ~code:Tool_args.Validation_error message
        | Ok channel_id ->
          let clock = Eio_context.get_clock_opt () in
          let rest ?guild_id call resource =
            match call () with
            | Error error ->
              Log.Keeper.warn
                ~keeper_name:meta.name
                "discord_surface_read failed mode=%s resource=%s channel=%s: %s"
                (surface_read_mode_label mode)
                resource
                (Discord_rest_client.snowflake_to_string channel_id)
                (Format.asprintf "%a" Discord_rest_client.pp_error error);
              discord_rest_error error
            | Ok data ->
              (match discord_require_shape mode data with
               | Error message ->
                 Log.Keeper.warn
                   ~keeper_name:meta.name
                   "discord_surface_read invalid response mode=%s resource=%s channel=%s: %s"
                   (surface_read_mode_label mode)
                   resource
                   (Discord_rest_client.snowflake_to_string channel_id)
                   message;
                 discord_tool_error ~code:Tool_args.Internal_error message
               | Ok () ->
                 Log.Keeper.info
                   ~keeper_name:meta.name
                   "discord_surface_read mode=%s resource=%s channel=%s guild=%s count=%s"
                   (surface_read_mode_label mode)
                   resource
                   (Discord_rest_client.snowflake_to_string channel_id)
                   (match guild_id with
                    | Some value -> Discord_rest_client.snowflake_to_string value
                    | None -> "-")
                   (match discord_result_count data with
                    | Some count -> string_of_int count
                    | None -> "-");
                 discord_success ~mode ~resource ~channel_id ?guild_id
                   (discord_catalog_view mode data))
          in
          match mode with
          | Local_lane | Slack_thread ->
            discord_tool_error ~code:Tool_args.Internal_error
              "invalid Discord read mode"
          | Discord_channel ->
            rest
              (fun () ->
                 Discord_rest_client.get_channel ?clock ~token ~channel_id ())
              "channel"
          | Messages ->
            (match
               strict_int_opt "limit" args,
               strict_string_opt "discord_before" args,
               strict_string_opt "discord_after" args
             with
             | Error message, _, _
             | _, Error message, _
             | _, _, Error message ->
               discord_tool_error ~code:Tool_args.Validation_error message
             | Ok limit, Ok before_raw, Ok after_raw ->
               if Option.is_some before_raw && Option.is_some after_raw then
                 discord_tool_error
                   ~code:Tool_args.Validation_error
                   "discord_before and discord_after are mutually exclusive"
               else
                 (match
                    discord_optional_snowflake ~field:"discord_before" before_raw,
                    discord_optional_snowflake ~field:"discord_after" after_raw
                  with
                  | Error message, _ | _, Error message ->
                    discord_tool_error ~code:Tool_args.Validation_error message
                  | Ok before, Ok after ->
                    let limit =
                      match limit with
                      | Some value -> value
                      | None -> Keeper_surface_read.default_limit
                    in
                    if limit < 1 || limit > 100 then
                      discord_tool_error
                        ~code:Tool_args.Validation_error
                        "limit for Discord messages must be between 1 and 100"
                    else
                      rest
                        (fun () ->
                           Discord_rest_client.get_channel_messages
                             ?clock ~token ~channel_id ~limit ?before ?after ())
                        "messages"))
          | Discord_members | Discord_member | Emojis | Discord_roles
          | Discord_channels ->
            (match
               Discord_rest_client.get_channel ?clock ~token ~channel_id ()
             with
             | Error error ->
               Log.Keeper.warn
                 ~keeper_name:meta.name
                 "discord_surface_read failed mode=%s resource=channel channel=%s: %s"
                 (surface_read_mode_label mode)
                 (Discord_rest_client.snowflake_to_string channel_id)
                 (Format.asprintf "%a" Discord_rest_client.pp_error error);
               discord_rest_error error
             | Ok channel ->
               (match discord_channel_guild_id channel with
                | Error message ->
                  discord_tool_error ~code:Tool_args.Not_found message
                | Ok raw_guild_id ->
                  (match discord_snowflake ~field:"guild_id" raw_guild_id with
                   | Error message ->
                     discord_tool_error ~code:Tool_args.Internal_error message
                   | Ok guild_id ->
                     match mode with
                     | Discord_members ->
                       (match
                          strict_string_opt "query" args,
                          strict_int_opt "limit" args,
                          strict_string_opt "discord_after" args
                        with
                        | Error message, _, _
                        | _, Error message, _
                        | _, _, Error message ->
                          discord_tool_error ~code:Tool_args.Validation_error message
                        | Ok query, Ok limit, Ok after_raw ->
                          let searching =
                            match query with
                            | Some value -> value <> ""
                            | None -> false
                          in
                          if searching && Option.is_some after_raw then
                            discord_tool_error
                              ~code:Tool_args.Validation_error
                              "discord_after cannot be combined with a member search query"
                          else
                            (match
                               discord_optional_snowflake
                                 ~field:"discord_after" after_raw
                             with
                             | Error message ->
                               discord_tool_error
                                 ~code:Tool_args.Validation_error message
                             | Ok after ->
                               let limit =
                                 match limit with
                                 | Some value -> value
                                 | None -> Keeper_surface_read.default_limit
                               in
                               if limit < 1 || limit > 1000 then
                                 discord_tool_error
                                   ~code:Tool_args.Validation_error
                                   "limit for Discord members must be between 1 and 1000"
                               else
                                 rest
                                   (fun () ->
                                      Discord_rest_client.get_guild_members
                                        ?clock ~token ~guild_id ?query ~limit
                                        ?after ())
                                   ~guild_id
                                   "members"))
                     | Discord_member ->
                       (match strict_string_opt "user_id" args with
                        | Error message ->
                          discord_tool_error
                            ~code:Tool_args.Validation_error message
                        | Ok None | Ok (Some "") ->
                          discord_tool_error
                            ~code:Tool_args.Validation_error
                            "user_id is required for mode='member'"
                        | Ok (Some user_id) ->
                          (match discord_snowflake ~field:"user_id" user_id with
                           | Error message ->
                             discord_tool_error
                               ~code:Tool_args.Validation_error message
                           | Ok user_id ->
                             rest
                               (fun () ->
                                  Discord_rest_client.get_guild_member
                                    ?clock ~token ~guild_id ~user_id ())
                               ~guild_id
                               "member"))
                     | Emojis ->
                       rest
                         (fun () ->
                            Discord_rest_client.get_guild_emojis
                              ?clock ~token ~guild_id ())
                         ~guild_id
                         "emojis"
                     | Discord_roles ->
                       rest
                         (fun () ->
                            Discord_rest_client.get_guild_roles
                              ?clock ~token ~guild_id ())
                         ~guild_id
                         "roles"
                     | Discord_channels ->
                       rest
                         (fun () ->
                            Discord_rest_client.get_guild_channels
                              ?clock ~token ~guild_id ())
                         ~guild_id
                         "channels"
                     | Local_lane | Discord_channel | Messages | Slack_thread ->
                       discord_tool_error ~code:Tool_args.Internal_error
                         "invalid Discord read mode")))))
  | Ok _ ->
    discord_tool_error
      ~code:Tool_args.Validation_error
      (match mode with
       | Emojis -> "mode='emojis' requires surface='slack' or surface='discord'"
       | Messages -> "mode='messages' requires surface='slack' or surface='discord'"
       | Local_lane | Discord_channel | Discord_members | Discord_member
       | Discord_roles | Discord_channels | Slack_thread ->
         "Discord live read modes require surface='discord'")
;;


type connector_post_replay = Keeper_connector_post_replay.connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.discord_files
      ; reply_to_message_id : string option
      }
  | Replay_discord_ask_post of
      { input : Yojson.Safe.t
      ; ask_id : string
      ; channel_id : string
      ; content : string
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      }

include
  (Keeper_connector_post_replay :
    module type of Keeper_connector_post_replay
      with type connector_post_replay := connector_post_replay)

let connector_post_gate_operation = Keeper_gate.connector_post_gate_operation

let with_connector_post_gate_execution
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~input
      ~call_summary
      continue
  =
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:connector_post_gate_operation
    ~input
    ~call_summary
    continue
;;

let normalize_discord_continuation_channel = function
  | Keeper_continuation_channel.Discord
      { channel_id; parent_channel_id = None; thread_id = None; _ } as channel ->
    (match Channel_gate_discord_state.parent_channel_of_thread ~channel_id with
     | Some parent_channel_id ->
       Keeper_continuation_channel.discord_thread_parent
         channel
         ~parent_channel_id
     | None -> channel)
  | ( Keeper_continuation_channel.Discord _
    | Keeper_continuation_channel.Dashboard _
    | Keeper_continuation_channel.Slack _
    | Keeper_continuation_channel.Telegram _
    | Keeper_continuation_channel.Imessage _
    | Keeper_continuation_channel.Gate _
    | Keeper_continuation_channel.Keeper _
    | Keeper_continuation_channel.Unrouted _ ) as channel ->
    channel
;;

let discord_conversation_id_for ~guild_id ~is_dm ~channel_id =
  match guild_id with
  | Some guild_id when String.trim guild_id <> "" ->
    Some (Keeper_discord_conversation.id ~guild_id:(Some guild_id) ~channel_id)
  | Some _ | None ->
    if is_dm then Some (Keeper_discord_conversation.id ~guild_id:None ~channel_id) else None
;;

let discord_post_chat_route
      ~base_dir
      ~keeper_name
      ?continuation_channel
      ~channel_id
      ()
  =
  let continuation_channel =
    Option.map normalize_discord_continuation_channel continuation_channel
  in
  let registered_parent =
    Channel_gate_discord_state.parent_channel_of_thread ~channel_id
  in
  let history =
    Keeper_chat_store.load ~base_dir ~keeper_name |> List.rev
  in
  let find_discord_row predicate =
    List.find_map
      (fun (row : Keeper_chat_store.chat_message) ->
         match row.surface with
         | Some
             (Surface_ref.Discord
                { guild_id
                ; channel_id = row_channel_id
                ; channel_name = _
                ; parent_channel_id
                ; thread_id
                })
           when predicate ~guild_id ~row_channel_id ~parent_channel_id ~thread_id ->
           Some (guild_id, parent_channel_id, thread_id, row.conversation_id)
         | Some
             ( Surface_ref.Discord _
             | Surface_ref.Dashboard _
             | Surface_ref.Slack _
             | Surface_ref.Webhook _
             | Surface_ref.Agent
             | Surface_ref.Broadcast
             | Surface_ref.Gate _ )
         | None ->
           None)
      history
  in
  let exact_row =
    find_discord_row
      (fun ~guild_id:_ ~row_channel_id ~parent_channel_id:_ ~thread_id:_ ->
         String.equal row_channel_id channel_id)
  in
  let parent_channel_id =
    match continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord
           { channel_id = cont_channel_id
           ; parent_channel_id = Some _ as cont_parent
           ; _
           })
      when String.equal cont_channel_id channel_id ->
      cont_parent
    | Some
        ( Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None ->
      (match registered_parent with
       | Some _ as parent -> parent
       | None ->
         (match exact_row with
          | Some (_, (Some _ as parent), _, _) -> parent
          | Some (_, None, _, _) | None -> None))
  in
  let thread_id =
    match continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord
           { channel_id = cont_channel_id; thread_id = Some _ as cont_thread; _ })
      when String.equal cont_channel_id channel_id ->
      cont_thread
    | Some
        ( Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None ->
      (match exact_row with
       | Some (_, _, (Some _ as row_thread), _) -> row_thread
       | Some (_, _, None, _) | None ->
         Option.map (fun _ -> channel_id) parent_channel_id)
  in
  let guild_id, conversation_id =
    match continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord
           { guild_id = cont_guild; channel_id = cont_channel_id; _ })
      when String.equal cont_channel_id channel_id ->
      ( cont_guild
      , discord_conversation_id_for
          ~guild_id:cont_guild
          ~is_dm:(Option.is_none cont_guild)
          ~channel_id )
    | Some
        (Keeper_continuation_channel.Discord
           { guild_id = Some guild as cont_guild
           ; channel_id = cont_channel_id
           ; parent_channel_id = cont_parent
           ; _
           })
      when Option.equal String.equal parent_channel_id (Some cont_channel_id)
           || Option.equal String.equal cont_parent (Some channel_id)
           || (Option.is_some parent_channel_id
               && Option.equal String.equal parent_channel_id cont_parent) ->
      ( cont_guild
      , Some (Printf.sprintf "discord:%s:channel:%s" guild channel_id) )
    | Some
        ( Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None ->
      (match exact_row with
       | Some (row_guild, _, _, row_conversation) ->
         let conversation_id =
           match row_conversation with
           | Some _ as cid -> cid
           | None ->
             discord_conversation_id_for
               ~guild_id:row_guild
               ~is_dm:false
               ~channel_id
         in
         row_guild, conversation_id
       | None ->
         let parent_guild =
           match parent_channel_id with
           | None -> None
           | Some parent_id ->
             (match
                find_discord_row
                  (fun ~guild_id ~row_channel_id ~parent_channel_id:row_parent ~thread_id:_ ->
                     Option.is_some guild_id
                     && (String.equal row_channel_id parent_id
                         || Option.equal String.equal row_parent (Some parent_id)))
              with
              | Some (Some guild, _, _, _) -> Some guild
              | Some (None, _, _, _) | None -> None)
         in
         let resolved_guild =
           match parent_guild with
           | Some _ as guild -> guild
           | None ->
             (match Channel_gate_discord_state.current_guild_ids () with
              | [ single_guild ] ->
                if String.trim single_guild <> "" then Some single_guild else None
              | [] | _ :: _ :: _ -> None)
         in
         ( resolved_guild
         , discord_conversation_id_for
             ~guild_id:resolved_guild
             ~is_dm:false
             ~channel_id ))
  in
  let surface =
    Surface_ref.Discord
      { guild_id
      ; channel_id
      (* Recalled, not fetched: the inbound path already asked and wrote the
         answer down. Without this the pane reads [#일반] on the message that
         arrived and an id on our own reply to it -- the same room, named
         twice over. *)
      ; channel_name =
          Keeper_connector_names.recall
            ~base_dir
            ~connector:Channel_gate_discord_state.channel
            ~scope:Keeper_connector_names.Channel
            ~id:channel_id
      ; parent_channel_id
      ; thread_id
      }
  in
  surface, conversation_id
;;

let slack_post_chat_route
      ~base_dir
      ~keeper_name
      ?continuation_channel
      ~channel_id
      ~thread_ts
      ()
  =
  let history =
    Keeper_chat_store.load ~base_dir ~keeper_name |> List.rev
  in
  let exact_row =
    List.find_map
      (fun (row : Keeper_chat_store.chat_message) ->
         match row.surface with
         | Some
             (Surface_ref.Slack
                { team_id
                ; channel_id = row_channel_id
                ; channel_name = _
                ; thread_ts = _
                })
           when String.equal row_channel_id channel_id ->
           Some (team_id, row.conversation_id)
         | Some
             ( Surface_ref.Slack _
             | Surface_ref.Dashboard _
             | Surface_ref.Discord _
             | Surface_ref.Webhook _
             | Surface_ref.Agent
             | Surface_ref.Broadcast
             | Surface_ref.Gate _ )
         | None ->
           None)
      history
  in
  let team_id =
    match continuation_channel with
    | Some
        (Keeper_continuation_channel.Slack
           { team_id = Some _ as cont_team; channel_id = cont_channel_id; _ })
      when String.equal cont_channel_id channel_id ->
      cont_team
    | Some
        ( Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None ->
      (match exact_row with
       | Some ((Some _ as row_team), _) -> row_team
       | Some (None, _) | None ->
         (match Slack_apps.workspace_id_for ~keeper_name with
          | Some _ as ws -> ws
          | None ->
            (match continuation_channel with
             | Some (Keeper_continuation_channel.Slack { team_id = Some _ as cont_team; _ }) ->
               cont_team
             | Some
                 ( Keeper_continuation_channel.Slack _
                 | Keeper_continuation_channel.Dashboard _
                 | Keeper_continuation_channel.Discord _
                 | Keeper_continuation_channel.Telegram _
                 | Keeper_continuation_channel.Imessage _
                 | Keeper_continuation_channel.Gate _
                 | Keeper_continuation_channel.Keeper _
                 | Keeper_continuation_channel.Unrouted _ )
             | None -> None)))
  in
  let conversation_id =
    match exact_row with
    | Some (_, (Some _ as row_cid)) -> row_cid
    | Some (_, None) | None -> Some (Printf.sprintf "slack:channel:%s" channel_id)
  in
  let surface =
    Surface_ref.Slack
      { team_id
      ; channel_id
      ; channel_name =
          Keeper_connector_names.recall
            ~base_dir
            ~connector:Channel_gate_slack_state.channel
            ~scope:Keeper_connector_names.Channel
            ~id:channel_id
      ; thread_ts
      }
  in
  surface, conversation_id
;;

let slack_files_held ~base_path ~keeper = function
  | Keeper_surface_post.Slack_text_only -> Ok ()
  | Keeper_surface_post.Slack_files (first, rest) ->
    Keeper_discord_post_files.held ~base_path ~keeper
      (Keeper_surface_post.Files (first, rest))

let slack_files_promoted ~base_path = function
  | Keeper_surface_post.Slack_text_only -> Ok ()
  | Keeper_surface_post.Slack_files (first, rest) ->
    Keeper_discord_post_files.promoted ~base_path
      (Keeper_surface_post.Files (first, rest))

(* The blocks a Slack post carries. A message that shares files has no text
   of its own, so beside custom blocks its mentions and content go first as
   blocks; without custom blocks it carries none and they go in its comment.
   chat.postMessage keeps content as the fallback text of custom blocks. *)
let slack_post_blocks ~mention_user_ids ~content slack_files blocks =
  match slack_files, blocks with
  | Keeper_surface_post.Slack_files _, None -> []
  | Keeper_surface_post.Slack_files _, Some blocks ->
    Keeper_chat_slack.message_blocks_of_text ~mention_user_ids content @ blocks
  | Keeper_surface_post.Slack_text_only, Some blocks -> blocks
  | Keeper_surface_post.Slack_text_only, None ->
    Keeper_chat_slack.message_blocks_of_text ~mention_user_ids content

(* Only a message that shares files is counted here: chat.postMessage keeps
   49 blocks and says how many it left out (Keeper_chat_slack). *)
let slack_post_blocks_fit ~mention_user_ids ~content slack_files blocks =
  match slack_files with
  | Keeper_surface_post.Slack_text_only -> Ok ()
  | Keeper_surface_post.Slack_files _ ->
    Keeper_surface_post.slack_file_message_blocks_fit
      (slack_post_blocks ~mention_user_ids ~content slack_files blocks)

let slack_upload_of_attachment store id =
  match
    Attachment_store.get_meta store ~id, Attachment_store.get_bytes store ~id
  with
  | Error error, (Ok _ | Error _) | Ok _, Error error ->
    Error
      (Printf.sprintf "attachment %s: %s" id
         (Attachment_store.get_error_to_string error))
  | Ok None, Ok (Some _ | None) | Ok (Some _), Ok None ->
    Error (Printf.sprintf "attachment %s is not in the attachment store" id)
  | Ok (Some (meta : Attachment_store.meta)), Ok (Some bytes) ->
    if String.length bytes = 0 then
      Error (Printf.sprintf "attachment %s is empty" id)
    else
      let filename =
        match meta.filename with
        | Some name when String.trim name <> "" -> name
        | Some _ | None ->
          let extension =
            match Attachment_store.sniff_mime bytes with
            | Some mime -> Attachment_store.extension_of_mime mime
            | None -> ".bin"
          in
          meta.sha256 ^ extension
      in
      Ok
        { Slack_rest_client.filename
        ; title = meta.filename
        ; content_type = meta.mime_type
        ; bytes
        }

let slack_files_prepare ~base_path = function
  | Keeper_surface_post.Slack_text_only -> Ok []
  | Keeper_surface_post.Slack_files (first, rest) ->
    let store = Attachment_store.create ~base_path in
    let rec collect acc = function
      | [] -> Ok (List.rev acc)
      | id :: more ->
        Result.bind (slack_upload_of_attachment store id) (fun spec ->
          collect (spec :: acc) more)
    in
    collect [] (first :: rest)

(* A file a post sent, as its conversation row keeps it: the name, type and
   size that went out, with no source, since no copy of the sent bytes is
   kept. The activity timeline lists these beside the post's text. *)
let sent_file_block ~name ~mime_type ~size_bytes =
  Keeper_chat_blocks.Attach
    { name; dims = None; src = None; svg = None; ph = None; via = None;
      size = None; data = None; mime_type = Some mime_type;
      size_bytes = Some size_bytes; kind = None }

(* Supplying blocks replaces the row's default text projection, so a post
   with files keeps its text blocks ahead of the files, as a reply does. *)
let sent_file_blocks content = function
  | [] -> None
  | files ->
    let text =
      if String.trim content = "" then [] else Keeper_chat_blocks.parse_text_to_blocks content
    in
    Some (text @ files)

(* Whether a question's approved post is still wanted. The question record is
   the authority: only an open question is posted, and a record that cannot be
   read, or that does not hold the question, posts nothing. *)
let question_still_open ~base_path ~keeper_name ~ask_id =
  match Keeper_ask_store.rows_result ~base_path ~keeper_name with
  | Error err ->
    Error ("the question record could not be read: " ^ Keeper_ask_store.read_error_to_string err)
  | Ok Keeper_ask_store.Missing_log ->
    Error (Printf.sprintf "question %s is not recorded; nothing was posted" ask_id)
  | Ok (Keeper_ask_store.Stored_rows rows) ->
    (match List.assoc_opt ask_id rows with
     | None -> Error (Printf.sprintf "question %s is not recorded; nothing was posted" ask_id)
     | Some (_, Keeper_ask.Open) -> Ok ()
     | Some (_, Keeper_ask.Answered_by _) ->
       Error (Printf.sprintf "question %s was answered before its post was approved; nothing was posted" ask_id)
     | Some (_, Keeper_ask.Withdrawn_because _) ->
       Error (Printf.sprintf "question %s was withdrawn before its post was approved; nothing was posted" ask_id))

let replay_connector_post_with_senders
      ~config
      ~(meta : keeper_meta)
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?discord_send
      ?slack_send
      ?slack_files_send
  =
  let continuation_channel =
    Option.map normalize_discord_continuation_channel continuation_channel
  in
  let succeed connector ?message_id () =
    Keeper_tool_execution.success
      (Keeper_surface_post.ok_json ~surface:connector ?message_id ())
  in
  (* [row] is the conversation row a send wrote: the timeline reads the post
     from there. *)
  let post channel =
    let observe = External_activity_capture.chat
        ~base_path:config.Workspace.base_path ~keeper:meta.name channel in
    fun ?row outcome ->
      observe
        ?source:(Option.map (fun message_id -> External_activity.Posted_message { message_id }) row)
        (External_activity.Post outcome)
  in
  (* A turn already stopped sends nothing. One stopped during the send may
     have sent the message, so [stopped] records what is known of it. *)
  let sending ~stopped send =
    Eio.Fiber.check ();
    try send () with
    | Eio.Cancel.Cancelled _ as exn ->
      Eio.Cancel.protect stopped;
      raise exn
  in
  (* The message is in the channel by now. A stop waits for the Keeper's
     conversation and the timeline to have it. *)
  let record_sent ~(observe : ?row:string -> External_activity.outcome -> unit) outcome append =
    Eio.Cancel.protect (fun () ->
      let row = append () in
      observe ?row:(Result.to_option row) outcome;
      Result.map ignore row)
  in
  (* A long message goes out in parts. Those in the channel when it fails or
     is stopped go into the conversation, or the Keeper posts them again.
     [parts] is newest first. *)
  let record_unfinished ~(observe : ?row:string -> External_activity.outcome -> unit)
      ~between ~append parts =
    match List.rev parts with
    | [] -> observe Unconfirmed; Ok ()
    | parts ->
      record_sent ~observe Unconfirmed (fun () -> append (String.concat between parts))
  in
  (* [effect_disposition] decides whether the keeper may correct and retry
     inside the same provider turn ({!Keeper_runtime_failure_route}: a proven
     pre-effect rejection must never reach the terminal effect boundary), so
     each connector supplies what its transport actually proves instead of
     defaulting every failure to "outcome unknown". *)
  let fail connector ~effect_disposition detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send failed: %s" connector detail))
  in
  let fail_after_effect connector detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_post_effect
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send applied: %s" connector detail))
  in
  (* Part of a post is in the channel and the rest is not, or may not be.
     "Applied" would tell the Keeper it all went through, and "not applied"
     would invite a repost of the posted part, so the outcome is unknown and
     the detail names what is there. *)
  let fail_partial connector detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send partly applied: %s" connector detail))
  in
  fun replay ->
  let discord_post ~still_wanted ~input ~channel_id ~content
      ~mention_user_ids ~files ~reply_to_message_id =
    with_connector_post_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun () ->
    let observe =
      post (External_activity_capture.post_channel `Discord ~channel_id continuation_channel) in
    match still_wanted () with
    | Error detail ->
      observe Not_sent;
      Keeper_tool_execution.failure
        ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json detail)
    | Ok () ->
    (* Read after approval: the bytes sent are the bytes stored now. A
       missing or unreadable file, or audio that does not transcode, stops
       the post before anything is sent. *)
    (match Keeper_discord_post_files.prepare ~base_path:config.Workspace.base_path files with
    | Error detail ->
      observe Not_sent;
      fail Keeper_surface_post.discord_label
        ~effect_disposition:Tool_result.Proven_pre_effect detail
    | Ok attachments ->
    (* The text in the channel goes into the Keeper's conversation, with the
       files when the whole message went out. *)
    let record_posted_text ?blocks content =
      let surface, conversation_id =
        discord_post_chat_route
          ~base_dir:config.Workspace.base_path
          ~keeper_name:meta.name
          ?continuation_channel
          ~channel_id
          ()
      in
      Keeper_chat_store.append_assistant_message_result
        ~base_dir:config.Workspace.base_path
        ~keeper_name:meta.name
        ~content
        ~surface
        ?conversation_id
        ?turn_ref
        ?blocks
        ()
    in
    let parts = ref [] in
    let on_posted text = parts := text :: !parts in
    let record_unfinished () =
      record_unfinished ~observe ~between:"\n" ~append:(fun text -> record_posted_text text)
        !parts
    in
    let send_result =
      sending ~stopped:(fun () -> ignore (record_unfinished () : (unit, string) result))
      @@ fun () ->
      match discord_send, attachments with
      | Some send, _ ->
        send ~channel_id ~content ~reply_to_message_id ~mention_user_ids ~attachments ~on_posted
      | None, None ->
        Channel_gate_discord_state.send_message
          ?clock:(Eio_context.get_clock_opt ()) ~channel_id ~content
          ?reply_to_message_id ~mention_user_ids ~on_posted ()
        |> Result.map_error (fun error -> Channel_gate_discord_state.Send_failed error)
      | None, Some (Channel_gate_discord_state.Uploads (first, rest)) ->
        Channel_gate_discord_state.send_files
          ?clock:(Eio_context.get_clock_opt ()) ~channel_id ~content
          ?reply_to_message_id ~mention_user_ids ~on_posted ~files:(first, rest) ()
        |> Result.map_error (fun error -> Channel_gate_discord_state.Send_failed error)
      | None, Some (Channel_gate_discord_state.Voice clip) ->
        Channel_gate_discord_state.send_voice_message
          ?clock:(Eio_context.get_clock_opt ()) ~channel_id ~content
          ?reply_to_message_id ~mention_user_ids ~on_posted ~clip ()
    in
    (match send_result with
     | Error (Channel_gate_discord_state.Send_failed send_error) ->
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
       in
       let failed disposition =
         observe (match disposition with
           | Tool_result.Proven_pre_effect -> Not_sent
           | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
         fail Keeper_surface_post.discord_label ~effect_disposition:disposition detail
       in
       (match send_error with
        | Channel_gate_discord_state.Missing_token -> failed Tool_result.Proven_pre_effect
        | Channel_gate_discord_state.Rest_error error ->
          (* A 4xx is Discord declining to create the message; anything else
             may have committed, so a repost could show it twice. *)
          failed
            (if Discord_rest_client.rejected_before_effect error
             then Tool_result.Proven_pre_effect
             else Tool_result.Effect_outcome_unknown)
        | Channel_gate_discord_state.Partially_posted _ ->
          (match record_unfinished () with
           | Error persist_detail ->
             fail_partial Keeper_surface_post.discord_label
               (detail ^ "; local chat persistence of the posted part also failed: "
                ^ persist_detail)
           | Ok () -> fail_partial Keeper_surface_post.discord_label detail))
     | Error (Channel_gate_discord_state.Voice_failed_after_text _ as post_error) ->
       (* Discord returned the text's id, so the text is in the channel: the
          Keeper is told so and the conversation records it, or posting the
          text again would show it twice. *)
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_post_error post_error
       in
       (match record_sent ~observe Unconfirmed (fun () -> record_posted_text content) with
        | Error persist_detail ->
          fail_partial Keeper_surface_post.discord_label
            (detail ^ "; local chat persistence of the text also failed: " ^ persist_detail)
        | Ok () -> fail_partial Keeper_surface_post.discord_label detail)
     | Ok message_id ->
       let sent =
         Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments
         |> List.map (fun upload ->
           sent_file_block
             ~name:(Discord_rest_client.upload_filename upload)
             ~mime_type:(Discord_rest_client.upload_media_type upload)
             ~size_bytes:(Discord_rest_client.upload_byte_size upload))
       in
       (match
          record_sent ~observe Confirmed (fun () ->
            record_posted_text ?blocks:(sent_file_blocks content sent) content)
        with
        | Error detail ->
          fail_after_effect
            Keeper_surface_post.discord_label
            ("message sent, but local chat persistence failed: " ^ detail)
        | Ok () -> succeed Keeper_surface_post.discord_label ~message_id ())))
  in
  match replay with
  | Replay_native_post {input;route;content} ->
    with_connector_post_gate_execution ~config ~meta ?continuation_channel
      ?gate_context ?gate_grant ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun () ->
    let observe =
      let observe = post (match Keeper_native_origin_reply.protocol route with
        | `Telegram -> Telegram | `Imessage -> Imessage) in
      (* The timeline reads no text for these two services. *)
      fun ?row:_ outcome -> observe outcome in
    let connector = Keeper_native_origin_reply.connector route in
    (match Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route with
     | Error detail -> observe Not_sent; fail connector
         ~effect_disposition:Tool_result.Proven_pre_effect detail
     | Ok () ->
       match Eio_context.get_clock_opt () with
       | None -> observe Not_sent; fail connector
           ~effect_disposition:Tool_result.Proven_pre_effect "native reply requires the runtime clock"
       | Some clock ->
         let append content =
           Keeper_chat_store.append_assistant_message_result
             ~base_dir:config.Workspace.base_path ~keeper_name:meta.name ~content
             ~conversation_id:(Keeper_native_origin_reply.conversation_id route)
             ~surface:(Keeper_native_origin_reply.surface route) ?turn_ref () in
         let parts = ref [] in
         let record_unfinished () = record_unfinished ~observe ~between:"" ~append !parts in
         match
           sending ~stopped:(fun () -> ignore (record_unfinished () : (unit, string) result))
             (fun () ->
               Keeper_native_origin_reply.send ~clock route ~content
                 ~on_posted:(fun text -> parts := text :: !parts))
         with
         | Error detail ->
           (match record_unfinished (), !parts with
            | Error persist_detail, _ ->
              fail_partial connector
                (detail ^ "; local chat persistence of the posted part also failed: "
                 ^ persist_detail)
            | Ok (), _ :: _ -> fail_partial connector detail
            | Ok (), [] ->
              fail connector ~effect_disposition:Tool_result.Effect_outcome_unknown detail)
         | Ok () ->
           match record_sent ~observe Confirmed (fun () -> append content) with
           | Error detail -> fail_after_effect connector
               ("message sent, but local chat persistence failed: " ^ detail)
           | Ok () -> succeed connector ())
  | Replay_discord_post
      { input; channel_id; content; mention_user_ids; files; reply_to_message_id } ->
    discord_post ~still_wanted:(fun () -> Ok ()) ~input ~channel_id ~content ~mention_user_ids
      ~files ~reply_to_message_id
  (* A question post goes out as a Keeper's Discord post does, with no one
     named and no file, and only while the question is still open: the
     approval can come after the question was answered or withdrawn on the
     dashboard, and the question record is the authority. *)
  | Replay_discord_ask_post
      { input; ask_id; channel_id; content; reply_to_message_id } ->
    discord_post
      ~still_wanted:(fun () ->
        question_still_open ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name ~ask_id)
      ~input ~channel_id ~content ~mention_user_ids:[]
      ~files:Keeper_surface_post.Text_only ~reply_to_message_id
  | Replay_slack_post
      { input; channel_id; thread_ts; content; blocks; mention_user_ids; files } ->
    with_connector_post_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun () ->
    let observe =
      post (External_activity_capture.post_channel `Slack ~channel_id continuation_channel) in
    (* Re-validate the Slack target after approval: a Keeper whose own app
       closed, or whose app file went away, while approval waited does not
       post, and the token is the Keeper's own app's. *)
    let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
    (match
       Keeper_surface_post.resolve_target
         ~surface:Keeper_surface_post.slack_label
         ~channel_id:(Some channel_id)
         ?continuation_channel
         ?requested_thread_ts:thread_ts
         ~slack_reach
         ()
     with
     | Error message ->
       observe Not_sent;
       Keeper_tool_execution.failure
         ~class_:Tool_result.Workflow_rejection
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_surface_post.error_json message)
     | Ok (_ : Keeper_surface_post.post_target) ->
          (match slack_files_prepare ~base_path:config.Workspace.base_path files with
           | Error detail ->
             observe Not_sent;
             fail Keeper_surface_post.slack_label
               ~effect_disposition:Tool_result.Proven_pre_effect detail
           | Ok prepared_files ->
             let validated_token () =
               Result.map_error Slack_app.token_error_to_string
                 (Slack_apps.bot_token_for ~keeper_name:meta.name)
             in
             let send_result =
               sending ~stopped:(fun () -> observe Unconfirmed) @@ fun () ->
               match prepared_files with
               | [] ->
                 (match slack_send with
                  | Some send ->
                    Ok
                      (Result.map (fun () -> None)
                         (send ~thread_ts ~channel:channel_id ~content ~blocks
                            ~mention_user_ids))
                  | None ->
                    Result.map
                      (fun token ->
                         Keeper_chat_slack.send_message_with_blocks
                           ?clock:(Eio_context.get_clock_opt ())
                           ?thread_ts
                           ~allow_subteam:true
                           ~token
                           ~channel:channel_id
                           ~content
                           ~blocks
                           ~mention_user_ids
                           ()
                         |> Result.map (fun () -> None))
                      (validated_token ()))
               | _ :: _ ->
                 (* The approved blocks are the whole message, mentions and
                    content included; without them the comment carries both. *)
                 let message =
                   match blocks with
                   | first :: rest -> Slack_rest_client.Blocks (first, rest)
                   | [] ->
                     Slack_rest_client.Comment
                       (Keeper_chat_slack.file_comment_text ~mention_user_ids
                          content)
                 in
                 (match slack_files_send with
                  | Some send ->
                    Ok
                      (send ~channel_id ~thread_ts ~message
                         ~files:prepared_files
                       |> Result.map (fun ids -> List.nth_opt ids 0))
                  | None ->
                    Result.map
                      (fun token ->
                         Slack_rest_client.upload_files
                           ?clock:(Eio_context.get_clock_opt ())
                           ~timeout_sec:(Env_config_slack.upload_timeout_sec ())
                           ~token
                           ~channel_id
                           ?thread_ts
                           ~message
                           ~files:prepared_files
                           ()
                         |> Result.map (fun ids -> List.nth_opt ids 0))
                      (validated_token ()))
             in
             (match send_result with
              | Error detail ->
                observe Not_sent;
                Keeper_tool_execution.failure
                  ~class_:Tool_result.Runtime_failure
                  ~effect_disposition:Tool_result.Proven_pre_effect
                  (Keeper_surface_post.error_json detail)
              | Ok (Error send_error) ->
                observe (match Keeper_chat_slack.effect_disposition send_error with
                  | Tool_result.Proven_pre_effect -> Not_sent
                  | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
                fail
                  Keeper_surface_post.slack_label
                  ~effect_disposition:(Keeper_chat_slack.effect_disposition send_error)
                  (Keeper_chat_slack.keeper_reason send_error)
              | Ok (Ok message_id) ->
                let sent =
                  List.map (fun (file : Slack_rest_client.upload_file_spec) ->
                    sent_file_block ~name:file.filename ~mime_type:file.content_type
                      ~size_bytes:(String.length file.bytes))
                    prepared_files
                in
                (match
                   record_sent ~observe Confirmed (fun () ->
                     let surface, conversation_id =
                       slack_post_chat_route
                         ~base_dir:config.Workspace.base_path
                         ~keeper_name:meta.name
                         ?continuation_channel
                         ~channel_id
                         ~thread_ts
                         ()
                     in
                     Keeper_chat_store.append_assistant_message_result
                       ~base_dir:config.Workspace.base_path
                       ~keeper_name:meta.name
                       ~content
                       ~surface
                       ?conversation_id
                       ?turn_ref
                       ?blocks:(sent_file_blocks content sent)
                       ())
                 with
                 | Error detail ->
                   fail_after_effect
                     Keeper_surface_post.slack_label
                     ("message sent, but local chat persistence failed: " ^ detail)
                 | Ok () -> succeed Keeper_surface_post.slack_label ?message_id ()))))
;;

let replay_connector_post_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      replay
  =
  replay_connector_post_with_senders
    ~config
    ~meta
    ?turn_ref
    ?continuation_channel
    ?gate_context
    ?gate_grant
    replay
;;

(* The channel a reaction goes to: the one asked for, else the Discord channel
   of the conversation in hand, else the only bound one. *)
let discord_reaction_channel ~meta ?continuation_channel requested =
  let conversation_channel, conversation =
    match Option.map normalize_discord_continuation_channel continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord { channel_id; parent_channel_id; _ }) ->
      ( Some channel_id
      , Option.map (fun parent -> channel_id, parent) parent_channel_id )
    | Some
        ( Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None -> None, None
  in
  let requested =
    match requested with
    | Some _ -> requested
    | None -> conversation_channel
  in
  discord_bound_channel_of ?conversation ~meta requested
;;

(* The Slack channel a reaction goes to: the one asked for, else the channel
   of the Slack conversation in hand. The Keeper reaches any channel or DM id
   its own app belongs to, and Slack enforces membership (RFC
   a-keeper-has-its-own-slack-app §3.6). *)
let slack_reaction_channel ~(meta : keeper_meta) ?continuation_channel requested =
  let conversation_channel =
    match continuation_channel with
    | Some (Keeper_continuation_channel.Slack { channel_id; _ }) -> Some channel_id
    | Some
        ( Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None -> None
  in
  match Channel_gate_slack_state.of_keeper ~keeper_name:meta.name with
  | Channel_gate_slack_state.Unreachable reason ->
    Error (No_channel_binding (Slack_app.unreachable_to_string reason))
  | Channel_gate_slack_state.Through_own_app _ ->
    let requested =
      match requested with
      | Some _ -> requested
      | None -> conversation_channel
    in
    (match requested with
     | None ->
       Error
         (Invalid_channel_request
            "channel_id is required; this keeper uses its own Slack app")
     | Some "" -> Error (Invalid_channel_request "channel_id must not be empty")
     | Some channel_id ->
       let channel_id = String.trim channel_id in
       if Keeper_surface_post.valid_slack_channel_id channel_id then Ok channel_id
       else
         Error
           (Invalid_channel_request
              (Printf.sprintf
                 "channel_id %S is not a Slack channel or DM id; pass an id \
                  (C…, G…, or D…) from this turn's context or keeper_surface_read"
                 channel_id)))
;;

(* [keeper_surface_read] with mode "thread": one Slack thread, read from Slack
   when the Keeper asks (RFC a-keeper-reads-a-slack-thread-from-slack). The
   channel is chosen as for a reaction: the Keeper names any channel or DM id
   its own app belongs to and Slack enforces membership. Slack's own error
   text reaches the Keeper unchanged, and no Slack error code decides anything
   here. *)
let slack_read_error ~what (error : Slack_rest_client.error) =
  discord_tool_error
    ~code:(Keeper_slack_thread_read.error_code_of_rest_error error)
    (Format.asprintf "Slack %s read failed: %a" what Slack_rest_client.pp_error error)
;;

let names_slack = function
  | Some word ->
    Keeper_continuation_channel.kind_of_channel_word word
    = Keeper_continuation_channel.Kind_slack
  | None -> false
;;

(* The writer's workspace of a thread message that names none, from
   [users.info]. All lookups of one read share one Slack call's time limit,
   so a thread of many writers adds at most that much to the read; a writer
   asked after it runs out, or whose lookup fails, keeps no workspace and no
   link can find them. [unfilled] lists those writers with the reason. *)
let slack_writer_team_lookup ~token =
  let clock = Eio_context.get_clock_opt () in
  let deadline =
    Option.map
      (fun clock -> clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
      clock
  in
  let missed = ref [] in
  let reported_miss : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let info_cache : (string, (Slack_rest_client.user_info_ok, string) result) Hashtbl.t =
    Hashtbl.create 8
  in
  let miss user_id reason =
    if not (Hashtbl.mem reported_miss user_id) then (
      Hashtbl.replace reported_miss user_id ();
      missed := (user_id, reason) :: !missed);
    None
  in
  let lookup_user_info ~user_id =
    match Hashtbl.find_opt info_cache user_id with
    | Some cached -> cached
    | None ->
      let time_left =
        Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
      in
      (match time_left with
       | Some left when left <= 0. -> Error "the lookup time ran out"
       | Some _ | None ->
         (match
            Slack_rest_client.users_info ?clock ?timeout_sec:time_left ~token ~user_id ()
          with
          | Error error ->
            let reason =
              "users.info: " ^ Format.asprintf "%a" Slack_rest_client.pp_error error
            in
            Hashtbl.replace info_cache user_id (Error reason);
            Error reason
          | Ok info ->
            Hashtbl.replace info_cache user_id (Ok info);
            Ok info))
  in
  let team_of ~user_id =
    match lookup_user_info ~user_id with
    | Error reason -> miss user_id reason
    | Ok info ->
      (match Slack_user_kind.of_user_info info with
       | Slack_user_kind.Person { team_id } -> Some team_id
       | Slack_user_kind.Bot -> None
       | Slack_user_kind.Unknown ->
         miss user_id "users.info left out is_bot or team_id")
  in
  let user_name_of ~user_id =
    let user_id = String.trim user_id in
    if not (Keeper_surface_post.valid_slack_user_id user_id) then None
    else
      match lookup_user_info ~user_id with
      | Error _ -> None
      | Ok info -> Slack_user_directory.label_of_user_info info
  in
  team_of, user_name_of, fun () -> List.rev !missed
;;

(* One page of Slack messages for a Keeper: the channel chosen as for a
   reaction, the bot token of the Keeper's own app, the writers' workspaces
   filled in,
   each writer's standing to the turn's [principal], and [fields] of the page.
   [what] names the read in the log and in the error; [scope] adds what the
   log line needs beyond the channel. *)
let slack_page_read ~(meta : keeper_meta) ~principal ~what ~scope ~requested_channel
    ~limit ~fetch ~fields =
  match slack_reaction_channel ~meta requested_channel with
  | Error selection_error -> channel_selection_failure selection_error
  | Ok channel_id ->
    (* The page is read with the Keeper's own app's token, so mentions read
       by that app's channel names. *)
    (match Slack_apps.bot_token_for ~keeper_name:meta.name with
     | Error token_error ->
       discord_tool_error
         ~code:Tool_args.Auth_required
         ("no Slack bot token: " ^ Slack_app.token_error_to_string token_error)
     | Ok token ->
       let limit =
         Keeper_surface_read.normalize_limit
           (Option.value limit ~default:Keeper_surface_read.default_limit)
       in
       (match fetch ~token ~channel_id ~limit with
        | Error error ->
          Log.Keeper.warn
            ~keeper_name:meta.name
            "slack_%s_read failed channel=%s%s: %s"
            what
            channel_id
            scope
            (Format.asprintf "%a" Slack_rest_client.pp_error error);
          slack_read_error ~what error
        | Ok page ->
          let team_of, user_name_of, unfilled = slack_writer_team_lookup ~token in
          let page = Keeper_slack_thread_read.with_writer_teams ~team_of page in
          let read_writers = Keeper_slack_thread_read.page_writers ~team_of page in
          Keeper_surface_post.record_observed_slack_channel_users
            ~keeper_name:meta.name ~channel_id
            (Keeper_slack_thread_read.observed_user_ids page);
          (match unfilled () with
           | [] -> ()
           | (user_id, reason) :: _ as missed ->
             Log.Keeper.warn
               ~keeper_name:meta.name
               "slack_%s_read channel=%s: %d writer(s) without a workspace, \
                first user=%s: %s"
               what
               channel_id
               (List.length missed)
               user_id
               reason);
          Log.Keeper.info
            ~keeper_name:meta.name
            "slack_%s_read channel=%s%s count=%d"
            what
            channel_id
            scope
            (List.length page.Slack_rest_client.messages);
          (* The zone is read once for the page. A channel grant names the
             channel in the workspace of the app the Keeper reads through. *)
          let facts =
            Outside_text_writer.read_facts
              (Runtime_account_access.keeper_access_environment ())
              ~keeper:meta.name
              ~place:
                (Slack_sender_access.Channel
                   { team_id = Slack_apps.workspace_id_for ~keeper_name:meta.name
                   ; channel_id
                   })
          in
          let writer message =
            Outside_text_writer.writer_label
              (Outside_text_writer.writer
                 facts
                 principal
                 (Keeper_slack_thread_read.message_writer message))
          in
          Keeper_tool_execution.success
            (Yojson.Safe.to_string
               (Tool_args.ok_assoc
                  (fields
                     ~channel_id
                     ~writer
                     ~user_name:user_name_of
                     ~channel:(fun ~channel_id ->
                       Keeper_slack_channel_names.recall ~keeper_name:meta.name ~channel_id)
                     page)))
          |> Keeper_tool_execution.with_read_writers read_writers))
;;

(* What a Slack read of a thread or a channel takes besides its own field:
   the channel, the page size and the cursor of the page before. *)
let slack_read_args ~mode args =
  match
    ( strict_string_opt "surface" args
    , strict_string_opt "channel_id" args
    , strict_int_opt "limit" args
    , strict_string_opt "cursor" args )
  with
  | Error message, _, _, _
  | _, Error message, _, _
  | _, _, Error message, _
  | _, _, _, Error message -> Error message
  | Ok surface, Ok channel_id, Ok limit, Ok cursor ->
    if not (names_slack surface)
    then Error (Printf.sprintf "mode='%s' reads Slack and requires surface='slack'" mode)
    else if cursor = Some ""
    then Error "cursor must not be empty; leave it out to read the first page"
    else Ok (channel_id, limit, cursor)
;;

let handle_slack_thread_read ~(meta : keeper_meta) ~principal ~args =
  match slack_read_args ~mode:"thread" args, strict_string_opt "thread_ts" args with
  | Error message, _ | _, Error message ->
    discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (requested_channel, limit, cursor), Ok thread_ts ->
    (match Option.map Slack_ts.of_string thread_ts with
     | None ->
       discord_tool_error
         ~code:Tool_args.Validation_error
         "thread_ts is required for mode='thread'"
     | Some (Error message) ->
       discord_tool_error ~code:Tool_args.Validation_error ("thread_ts: " ^ message)
     | Some (Ok thread_ts) ->
       let thread_ts_raw = Slack_ts.to_string thread_ts in
       slack_page_read
         ~meta
         ~principal
         ~what:"thread"
         ~scope:(" thread_ts=" ^ thread_ts_raw)
         ~requested_channel
         ~limit
         ~fetch:(fun ~token ~channel_id ~limit ->
           Slack_rest_client.conversations_replies
             ?clock:(Eio_context.get_clock_opt ())
             ~token
             ~channel_id
             ~thread_ts:thread_ts_raw
             ~limit
             ?cursor
             ())
         ~fields:(fun ~channel_id ~writer ~user_name ~channel page ->
           Keeper_slack_thread_read.result_fields ~channel_id ~thread_ts ~writer
             ~user_name ~channel page))
;;

(* [keeper_surface_read] with mode "messages" on Slack: a channel's recent
   messages, newest first, read from Slack when the Keeper asks, as a
   thread is. A thread's replies stay out of a channel's page; the Keeper
   reads them with mode "thread". *)
let handle_slack_channel_read ~(meta : keeper_meta) ~principal ~args =
  match slack_read_args ~mode:"messages" args with
  | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (requested_channel, limit, cursor) ->
    slack_page_read
      ~meta
      ~principal
      ~what:"channel"
      ~scope:""
      ~requested_channel
      ~limit
      ~fetch:(fun ~token ~channel_id ~limit ->
        Slack_rest_client.channel_messages
          ?clock:(Eio_context.get_clock_opt ())
          ~token
          ~channel_id
          ~limit
          ?cursor
          ())
      ~fields:(fun ~channel_id ~writer ~user_name ~channel page ->
        Keeper_slack_thread_read.channel_result_fields ~channel_id ~writer
          ~user_name ~channel page)
;;

(* The emoji are the workspace's, so no channel is chosen: a Keeper reads
   them when it reaches Slack at all. *)
let slack_reached ~(meta : keeper_meta) =
  match Channel_gate_slack_state.of_keeper ~keeper_name:meta.name with
  | Channel_gate_slack_state.Unreachable reason ->
    Error (No_channel_binding (Slack_app.unreachable_to_string reason))
  | Channel_gate_slack_state.Through_own_app { team_id = _ } -> Ok ()
;;

let handle_slack_emoji_read ~(meta : keeper_meta) ~args =
  match strict_string_opt "query" args with
  | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
  | Ok query ->
    (match slack_reached ~meta with
     | Error selection_error -> channel_selection_failure selection_error
     | Ok () ->
       (match Slack_apps.bot_token_for ~keeper_name:meta.name with
        | Error token_error ->
          discord_tool_error
            ~code:Tool_args.Auth_required
            ("no Slack bot token: " ^ Slack_app.token_error_to_string token_error)
        | Ok token ->
          (match
             Slack_rest_client.emoji_list ?clock:(Eio_context.get_clock_opt ()) ~token ()
           with
           | Error error ->
             Log.Keeper.warn
               ~keeper_name:meta.name
               "slack_emoji_read failed: %s"
               (Format.asprintf "%a" Slack_rest_client.pp_error error);
             slack_read_error ~what:"emoji" error
           | Ok emojis ->
             Log.Keeper.info
               ~keeper_name:meta.name
               "slack_emoji_read count=%d"
               (List.length emojis);
             Keeper_tool_execution.success
               (Yojson.Safe.to_string
                  (Tool_args.ok_assoc (Keeper_slack_emoji_read.result_fields ?query emojis))))))
;;

(* A [surface] that is no string is left to the Discord read, which refuses it. *)
let asks_slack args =
  match strict_string_opt "surface" args with
  | Ok surface -> names_slack surface
  | Error _ -> false
;;

let handle_surface_read_with_outcome ~config ~(meta : keeper_meta) ~principal ~args =
  match
    discord_validate_unique_object ~context:"keeper_surface_read arguments" args
  with
  | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
  | Ok () ->
    (match surface_read_mode_of_args args with
     | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
     | Ok Emojis when asks_slack args -> handle_slack_emoji_read ~meta ~args
     | Ok Messages when asks_slack args -> handle_slack_channel_read ~meta ~principal ~args
     | Ok
         (( Discord_channel | Messages | Discord_members | Discord_member
          | Emojis | Discord_roles | Discord_channels ) as mode) ->
       handle_discord_surface_read ~meta ~args ~mode
     | Ok Slack_thread -> handle_slack_thread_read ~meta ~principal ~args
     | Ok Local_lane ->
       let cursor =
         if Option.is_some (Json_util.assoc_member_opt "before" args) then
           Error "local history uses cursor from the previous response, not before"
         else
           match strict_string_opt "cursor" args with
           | Error _ as error -> error
           | Ok None -> Ok None
           | Ok (Some encoded) ->
             Keeper_chat_history_page.cursor_of_string encoded
             |> Result.map Option.some
             |> Result.map_error Keeper_chat_history_page.error_to_string
       in
       (match cursor with
       | Error message -> discord_tool_error ~code:Tool_args.Validation_error message
       | Ok cursor ->
         let surface = Safe_ops.json_string ~default:"" "surface" args in
         let limit =
           Safe_ops.json_int ~default:Keeper_surface_read.default_limit "limit" args
           |> Keeper_surface_read.normalize_limit
         in
         let replay =
           if String.equal (String.trim surface) "discord" then
             Keeper_discord_passive_inbox.replay
               ~base_path:config.Workspace.base_path ~keeper_name:meta.name ~scope:All
           else Ok ()
         in
         match
           Keeper_chat_store.load_history_page_result
             ~base_dir:config.Workspace.base_path
             ~keeper_name:meta.name
             ?cursor
             ~max_total:limit
             ()
         with
         | Error error ->
           let code = match error with
             | Keeper_chat_history_page.Invalid_cursor _ -> Tool_args.Validation_error
             | Stale_cursor -> Tool_args.Precondition_failed
             | Invalid_row _ | Row_exceeds_window | Io_error _ -> Tool_args.Internal_error
           in
           discord_tool_error ~code (Keeper_chat_history_page.error_to_string error)
         | Ok page ->
           (* Task-1596: hand the read the same binding knowledge post gets,
              so an unbound connector label or a label matching no lane is
              refused with an error instead of a silent zero-row page. A
              binding-store lookup failure degrades to the unverified
              projection — reads stay available, and only *provable* wrong
              labels are refused (writes still fail hard on lookup errors). *)
           let bindings =
             match
               Channel_gate_discord_state.bound_targets_result
                 ~keeper_name:meta.name
             with
             | Error _ -> None
             | Ok { Channel_gate_discord_state.channels = bound_discord_channels
                  ; servers = bound_discord_servers } ->
               Some
                 { Keeper_surface_read.slack =
                     Channel_gate_slack_state.of_keeper ~keeper_name:meta.name;
                   discord = bound_discord_channels;
                   discord_servers = bound_discord_servers }
           in
           (* The zone is read once for the page. Each Slack line is then
              asked in its own channel ([Keeper_surface_read.row_writer]);
              the place given here is one no channel grant names. *)
           let facts =
             Outside_text_writer.read_facts
               (Runtime_account_access.keeper_access_environment ())
               ~keeper:meta.name ~place:Slack_sender_access.Direct_message
           in
           (match
              Keeper_surface_read.respond ?bindings
                ?passive_replay_error:(match replay with Ok () -> None | Error detail -> Some detail)
                ~writer:(Keeper_surface_read.row_writer ~facts ~principal)
                ~surface ~cursor page
            with
            | Ok body ->
              (* A failed replay's text may quote the inbox row it could not
                 read. *)
              let replay_writers =
                match replay with
                | Ok () -> []
                | Error (_ : string) -> [ Outside_text_laws.Unknown_writer ]
              in
              Keeper_tool_execution.success body
              |> Keeper_tool_execution.with_read_writers
                   (Keeper_surface_read.lane_writers ~surface page @ replay_writers)
            | Error refusal ->
              Keeper_tool_execution.failure
                ~class_:Tool_result.Policy_rejection
                (Keeper_tool_shared_runtime.error_json refusal))))
;;

(* Whether Slack applied a reaction that answered with an error. Slack says
   only fatal_error and internal_error may leave a call partly applied; a
   failed transport proves nothing either way. *)
let slack_reaction_disposition = function
  | Slack_rest_client.Rate_limited _ | Slack_rest_client.Rejected _ ->
    Tool_result.Proven_pre_effect
  | Slack_rest_client.Server_error _ | Slack_rest_client.Transport _ ->
    Tool_result.Effect_outcome_unknown
;;

(* Whether Discord applied a request that answered with an error. A reaction
   and a thread start are one request each, so nothing is applied in parts. *)
let discord_single_request_disposition = function
  | Channel_gate_discord_state.Missing_token -> Tool_result.Proven_pre_effect
  | Channel_gate_discord_state.Rest_error error ->
    if Discord_rest_client.rejected_before_effect error
    then Tool_result.Proven_pre_effect
    else Tool_result.Effect_outcome_unknown
  | Channel_gate_discord_state.Partially_posted _ -> Tool_result.Effect_outcome_unknown
;;

let replay_connector_reaction_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      (reaction : Keeper_surface_reaction.reaction)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_reaction_gate_operation
    ~input:(Keeper_surface_reaction.gate_input reaction)
    ~call_summary:(Some (Keeper_surface_reaction.call_summary reaction))
  @@ fun () ->
  (* The binding is read again after approval: a channel unbound while the
     approval waited gets no reaction. *)
  match reaction with
  | Keeper_surface_reaction.Discord { channel_id; message_id; emoji } ->
    let requested = Discord_rest_client.snowflake_to_string channel_id in
    (match discord_reaction_channel ~meta ?continuation_channel (Some requested) with
     | Error selection_error -> channel_selection_refusal selection_error
     | Ok (_ : string) ->
       (match
          Channel_gate_discord_state.add_reaction
            ?clock:(Eio_context.get_clock_opt ())
            ~channel_id
            ~message_id
            ~emoji
            ()
        with
        | Ok () ->
          Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
        | Error send_error ->
          let detail =
            Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
          in
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:(discord_single_request_disposition send_error)
            ("discord reaction failed: " ^ detail)))
  | Keeper_surface_reaction.Slack { channel_id; message_ts; emoji } ->
    (match slack_reaction_channel ~meta ?continuation_channel (Some channel_id) with
     | Error selection_error -> channel_selection_refusal selection_error
     | Ok (_ : string) ->
       (match Slack_apps.bot_token_for ~keeper_name:meta.name with
        | Error token_error ->
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Proven_pre_effect
            ("slack reaction failed: no Slack bot token: "
             ^ Slack_app.token_error_to_string token_error)
        | Ok token ->
          (match
             Slack_rest_client.add_reaction
               ?clock:(Eio_context.get_clock_opt ())
               ~token
               ~channel_id
               ~timestamp:message_ts
               ~name:emoji
               ()
           with
           | Ok
               (Slack_rest_client.Reaction_added
               | Slack_rest_client.Reaction_already_present) ->
             Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
           | Error reaction_error ->
             let detail = Slack_rest_client.add_reaction_error_reason reaction_error in
             fail
               ~class_:Tool_result.Runtime_failure
               ~effect_disposition:(slack_reaction_disposition reaction_error)
               ("slack reaction failed: " ^ detail))))
;;

let handle_surface_react_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let refuse ~class_ message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  in
  match Keeper_surface_reaction.request_of_args args with
  | Error message -> refuse ~class_:Tool_result.Policy_rejection message
  | Ok (Keeper_surface_reaction.Discord_request { channel_id; message_id; emoji }) ->
    (match discord_reaction_channel ~meta ?continuation_channel channel_id with
     | Error selection_error -> channel_selection_refusal selection_error
     | Ok channel_id ->
       (match Discord_rest_client.snowflake_of_string channel_id with
        | Error message ->
          refuse ~class_:Tool_result.Policy_rejection ("channel_id: " ^ message)
        | Ok channel_id ->
          replay_connector_reaction_with_outcome
            ~config
            ~meta
            ?continuation_channel
            ?gate_context
            ?gate_grant
            (Keeper_surface_reaction.Discord { channel_id; message_id; emoji })))
  | Ok (Keeper_surface_reaction.Slack_request { channel_id; message_ts; emoji }) ->
    (match slack_reaction_channel ~meta ?continuation_channel channel_id with
     | Error selection_error -> channel_selection_refusal selection_error
     | Ok channel_id ->
       replay_connector_reaction_with_outcome
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ?gate_grant
         (Keeper_surface_reaction.Slack { channel_id; message_ts; emoji }))
;;

(* The channel a thread starts in: the one asked for, else the channel of the
   conversation in hand, else the only bound one. A thread starts from a message
   in a channel, never inside another thread. *)
let discord_thread_start_channel ~meta ?continuation_channel requested =
  let conversation_channel, conversation_thread =
    match Option.map normalize_discord_continuation_channel continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord { channel_id; parent_channel_id; _ }) ->
      Some channel_id, Option.map (fun _ -> channel_id) parent_channel_id
    | Some
        ( Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None -> None, None
  in
  let target =
    match requested with
    | Some _ -> requested
    | None -> conversation_channel
  in
  match target with
  | Some channel_id
    when Option.equal String.equal conversation_thread (Some channel_id)
         || Option.is_some
              (Channel_gate_discord_state.parent_channel_of_thread ~channel_id) ->
    Error
      (Invalid_channel_request
         (Printf.sprintf
            "channel_id %S is a thread; a thread cannot start inside a thread"
            channel_id))
  | Some _ | None -> discord_bound_channel_of ~meta target
;;

let replay_connector_thread_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      (thread : Keeper_surface_thread.thread)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_thread_gate_operation
    ~input:(Keeper_surface_thread.gate_input thread)
    ~call_summary:(Some (Keeper_surface_thread.call_summary thread))
  @@ fun () ->
  (* The binding is read again after approval: a channel unbound while the
     approval waited gets no thread. *)
  let channel_id = Discord_rest_client.snowflake_to_string thread.channel_id in
  match discord_thread_start_channel ~meta ?continuation_channel (Some channel_id) with
  | Error selection_error -> channel_selection_refusal selection_error
  | Ok (_ : string) ->
    (match
       Channel_gate_discord_state.start_thread
         ?clock:(Eio_context.get_clock_opt ())
         ~channel_id:thread.channel_id
         ~message_id:thread.message_id
         ~name:thread.name
         ()
     with
     | Ok thread_id ->
       Keeper_tool_execution.success (Keeper_surface_thread.result_json thread ~thread_id)
     | Error send_error ->
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
       in
       fail
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:(discord_single_request_disposition send_error)
         ("discord thread start failed: " ^ detail))
;;

let handle_surface_start_thread_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let refuse ~class_ message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  in
  (* The name reaches Discord and the approval record, so secrets are masked
     before the Gate input is built, as for post content. *)
  let redacted_name name =
    let redaction =
      Keeper_secret_redaction.snapshot
        ~base_path:config.Workspace.base_path
        ~keeper_name:meta.name
    in
    Discord_rest_client.thread_name_of_string
      (Keeper_secret_redaction.redact_text
         redaction
         (Discord_rest_client.thread_name_to_string name))
  in
  match Keeper_surface_thread.request_of_args args with
  | Error message -> refuse ~class_:Tool_result.Policy_rejection message
  | Ok { Keeper_surface_thread.channel_id; message_id; name } ->
    (match
       ( redacted_name name
       , discord_thread_start_channel ~meta ?continuation_channel channel_id )
     with
     | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
     | Ok _, Error selection_error -> channel_selection_refusal selection_error
     | Ok name, Ok channel_id ->
       (match Discord_rest_client.snowflake_of_string channel_id with
        | Error message ->
          refuse ~class_:Tool_result.Policy_rejection ("channel_id: " ^ message)
        | Ok channel_id ->
          replay_connector_thread_with_outcome
            ~config
            ~meta
            ?continuation_channel
            ?gate_context
            ?gate_grant
            { Keeper_surface_thread.channel_id; message_id; name }))
;;

let slack_stream_disposition = function
  | Slack_chat_stream.Not_in_streaming_state
  | Slack_chat_stream.Stopped_by_user
  | Slack_chat_stream.Streaming_mode_mismatch
  | Slack_chat_stream.Rate_limited _
  | Slack_chat_stream.Rejected _ ->
    Tool_result.Proven_pre_effect
  | Slack_chat_stream.Server_error _
  | Slack_chat_stream.Transport _ ->
    Tool_result.Effect_outcome_unknown
;;

let slack_session_thread_ts ?continuation_channel ~channel_id requested =
  match requested with
  | Some thread_ts ->
    let trimmed = String.trim thread_ts in
    if String.equal trimmed "" then Error "thread_ts must not be empty"
    else Ok trimmed
  | None ->
    (match continuation_channel with
     | Some
         (Keeper_continuation_channel.Slack
            { channel_id = cont_channel_id; thread_ts = Some cont_thread_ts; _ })
       when String.equal cont_channel_id channel_id
            && not (String.equal (String.trim cont_thread_ts) "") ->
       Ok cont_thread_ts
     | Some
         ( Keeper_continuation_channel.Slack _
         | Keeper_continuation_channel.Dashboard _
         | Keeper_continuation_channel.Discord _
         | Keeper_continuation_channel.Telegram _
         | Keeper_continuation_channel.Imessage _
         | Keeper_continuation_channel.Gate _
         | Keeper_continuation_channel.Keeper _
         | Keeper_continuation_channel.Unrouted _ )
     | None ->
       Error
         "thread_ts is required when not acting on the active Slack session thread")
;;

let default_slack_session_exec ~token (control : Keeper_surface_slack_session.session_control) =
  let clock = Eio_context.get_clock_opt () in
  match control.action with
  | Keeper_surface_slack_session.Rename { title } ->
    Slack_chat_stream.rename_session ?clock ~wait:Slack_chat_stream.Wait_once
      ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts ~title ()
  | Keeper_surface_slack_session.Close ->
    Slack_chat_stream.set_session_status ?clock ~wait:Slack_chat_stream.Wait_once
      ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts
      ~status:Slack_chat_stream.Session_closed ()
;;

let replay_connector_slack_session_impl
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?(exec = default_slack_session_exec)
      (control : Keeper_surface_slack_session.session_control)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_slack_session_gate_operation
    ~input:(Keeper_surface_slack_session.gate_input control)
    ~call_summary:(Some (Keeper_surface_slack_session.call_summary control))
  @@ fun () ->
  (* Re-check reachability after Gate approval so a Keeper whose own app
     closed while approval waited makes no Slack session change. *)
  match
    slack_reaction_channel ~meta ?continuation_channel (Some control.channel_id)
  with
  | Error selection_error -> channel_selection_refusal selection_error
  | Ok (_ : string) ->
    (match Slack_apps.bot_token_for ~keeper_name:meta.name with
     | Error token_error ->
       fail
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:Tool_result.Proven_pre_effect
         ("slack session control failed: no Slack bot token: "
          ^ Slack_app.token_error_to_string token_error)
     | Ok token ->
       (match exec ~token control with
        | Ok () ->
          (match control.action with
           | Keeper_surface_slack_session.Close ->
             Keeper_chat_slack.mark_session_closed ~keeper_name:meta.name
               ~channel_id:control.channel_id ~thread_ts:control.thread_ts
           | Keeper_surface_slack_session.Rename _ -> ());
          Keeper_tool_execution.success
            (Keeper_surface_slack_session.result_json control)
        | Error stream_error ->
          let detail = Slack_chat_stream.keeper_reason stream_error in
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:(slack_stream_disposition stream_error)
            ("slack session control failed: " ^ detail)))
;;

let replay_connector_slack_session_with_outcome
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      control
  =
  replay_connector_slack_session_impl
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    control
;;

let handle_surface_slack_session_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let refuse ~class_ message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  in
  let redact_action = function
    | Keeper_surface_slack_session.Close -> Ok Keeper_surface_slack_session.Close
    | Keeper_surface_slack_session.Rename { title } ->
      let redaction =
        Keeper_secret_redaction.snapshot
          ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name
      in
      Result.map
        (fun title -> Keeper_surface_slack_session.Rename { title })
        (Keeper_surface_slack_session.normalize_title
           (Keeper_secret_redaction.redact_text redaction title))
  in
  match Keeper_surface_slack_session.request_of_args args with
  | Error message -> refuse ~class_:Tool_result.Policy_rejection message
  | Ok { Keeper_surface_slack_session.channel_id; thread_ts; action } ->
    (match
       ( redact_action action
       , slack_reaction_channel ~meta ?continuation_channel channel_id )
     with
     | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
     | Ok _, Error selection_error -> channel_selection_refusal selection_error
     | Ok action, Ok channel_id ->
       (match slack_session_thread_ts ?continuation_channel ~channel_id thread_ts with
        | Error message -> refuse ~class_:Tool_result.Policy_rejection message
        | Ok thread_ts ->
          replay_connector_slack_session_with_outcome
            ~config
            ~meta
            ?continuation_channel
            ?gate_context
            ?gate_grant
            { Keeper_surface_slack_session.channel_id; thread_ts; action }))
;;

(* [ask_id] is set only by masc's question post ([post_ask_to_discord]), whose
   arguments name no one and carry no file; the Discord post then goes for
   approval in the question-post form. A Keeper's own arguments never carry
   that field, and the exported [handle_surface_post_with_outcome] takes no
   [ask_id]. *)
let surface_post_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?ask_id
      ~args
      ()
  =
  let succeed target payload =
    Keeper_tool_execution.success payload
    |> Keeper_tool_execution.with_surface_post_receipt target
  in
  let fail ~class_ ~effect_disposition payload =
    Keeper_tool_execution.failure ~class_ ~effect_disposition payload
  in
  let surface = String.trim (Safe_ops.json_string ~default:"" "surface" args) in
  let content = Safe_ops.json_string ~default:"" "content" args in
  let continuation_channel =
    Option.map normalize_discord_continuation_channel continuation_channel
  in
  let redaction =
    Keeper_secret_redaction.snapshot
      ~base_path:config.Workspace.base_path
      ~keeper_name:meta.name
  in
  let safe_content = Keeper_secret_redaction.redact_text redaction content in
  let channel_id =
    match String.trim (Safe_ops.json_string ~default:"" "channel_id" args) with
    | "" -> None
    | id -> Some id
  in
  let carries_question_mark =
    match args with
    | `Assoc fields -> List.mem_assoc Keeper_connector_post_replay.ask_id_field fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  if carries_question_mark then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json
         (Printf.sprintf
            "%s is not an argument: only masc's own question post carries it."
            Keeper_connector_post_replay.ask_id_field))
  else if surface = "" then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json
         "surface is required. Good: surface='dashboard'.")
  else if String.trim content = "" then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json "content is required and must be non-empty.")
  else match Keeper_surface_post.user_mentions_of_args ~surface args with
  | Error message ->
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  | Ok mention_user_ids ->
    match Keeper_surface_post.thread_ts_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok requested_thread_ts ->
    match Keeper_surface_post.blocks_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok requested_blocks ->
    let requested_blocks =
      Option.map
        (List.map (Keeper_secret_redaction.redact_json redaction))
        requested_blocks
    in
    let files_result =
      if
        Keeper_continuation_channel.kind_of_channel_word surface
        = Keeper_continuation_channel.Kind_slack
      then
        Result.map
          (fun slack_files -> (Keeper_surface_post.Text_only, slack_files))
          (Keeper_surface_post.slack_files_of_args ~surface args)
      else
        Result.map
          (fun discord_files -> (discord_files, Keeper_surface_post.Slack_text_only))
          (Keeper_surface_post.discord_files_of_args ~surface args)
    in
    match files_result with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok (discord_files, slack_files) ->
    match
      slack_post_blocks_fit ~mention_user_ids ~content:safe_content slack_files
        requested_blocks
    with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok () ->
    match Keeper_surface_post.reply_to_message_id_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok reply_to_message_id ->
    (* Checked before approval so a post naming a file that is not there, or
       a voice message that is not audio, fails here, not after an operator
       approved it. *)
    match
      Result.bind
        (Keeper_discord_post_files.held ~base_path:config.Workspace.base_path
           ~keeper:meta.name discord_files)
        (fun () ->
           slack_files_held ~base_path:config.Workspace.base_path
             ~keeper:meta.name slack_files)
    with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok () ->
    match
      (if (Keeper_continuation_channel.kind_of_channel_word surface = Keeper_continuation_channel.Kind_discord) then
         Channel_gate_discord_state.bound_targets_result ~keeper_name:meta.name
       else Ok { Channel_gate_discord_state.channels = []; servers = [] })
    with
    | Error detail ->
      fail
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json
           (Channel_gate_discord_state.binding_lookup_error_to_string detail))
    | Ok { Channel_gate_discord_state.channels = bound_discord_channels
         ; servers = bound_discord_servers } ->
      (* Only a Keeper with a server row has a coverage question to ask. *)
      let discord_server_covers =
        match bound_discord_servers with
        | [] -> None
        | servers ->
          Some
            (fun channel_id ->
              Channel_gate_discord_state.server_covers ~servers ~channel_id)
      in
      let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
      (* A Discord channel reference may arrive as the bound channel's name
          instead of its id. Resolve it here, before target resolution and
          before the gate input is built, so the approved effect and its
          replay both pin the resolved id. Names come from the
          connector_names projection; a keeper's bound channel is in it once
          its first inbound event has arrived. A Keeper posts to Slack
          through its own app by channel id only (RFC
          a-keeper-has-its-own-slack-app §3.6), so a Slack name is not
          resolved. *)
       let channel_id =
         match channel_id with
         | Some requested
           when (match Keeper_continuation_channel.kind_of_channel_word surface with
                 | Keeper_continuation_channel.Kind_discord -> true
                 | Keeper_continuation_channel.Kind_slack
                 | Keeper_continuation_channel.Kind_dashboard
                 | Keeper_continuation_channel.Kind_telegram
                 | Keeper_continuation_channel.Kind_imessage
                 | Keeper_continuation_channel.Kind_keeper
                 | Keeper_continuation_channel.Kind_gate_label _
                 | Keeper_continuation_channel.Kind_blank -> false) ->
           let names =
             Keeper_connector_names.entries
               ~base_dir:config.Workspace.base_path
               ~connector:surface
               ~scope:Keeper_connector_names.Channel
           in
           (* A named channel of a bound server resolves too. *)
           let bound =
             match discord_server_covers with
             | None -> bound_discord_channels
             | Some covers ->
               bound_discord_channels
               @ List.filter_map
                   (fun (id, _name) ->
                      if List.mem id bound_discord_channels || not (covers id)
                      then None
                      else Some id)
                   names
           in
           (match
              Keeper_surface_post.resolve_bound_channel_reference
                ~names ~bound requested
            with
           | Some id -> Some id
           | None -> Some requested)
         | other -> other
       in
       let native_reply =
         match surface, continuation_channel with
         | "telegram", Some (Keeper_continuation_channel.Telegram _ as channel) ->
           Result.map Option.some (Keeper_native_origin_reply.of_continuation channel)
         | "imessage", Some (Keeper_continuation_channel.Imessage {chat_guid;_} as channel) ->
           Result.bind (Channel_gate_imessage_state.reply_target ~chat_guid) (fun destination ->
             Result.map Option.some (Keeper_native_origin_reply.of_continuation
               ~imessage_destination:destination channel))
         | _, Some (Keeper_continuation_channel.Dashboard _
             | Keeper_continuation_channel.Discord _ | Keeper_continuation_channel.Slack _
             | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
             | Keeper_continuation_channel.Gate _
             | Keeper_continuation_channel.Keeper _ | Keeper_continuation_channel.Unrouted _)
         | _, None -> Ok None in
       match native_reply with
       | Error detail -> fail ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
       | Ok native_reply ->
       let binding = match native_reply with None -> Ok () | Some route ->
         Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route in
       match binding with
       | Error detail -> fail ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
       | Ok () ->
       match
         Keeper_surface_post.resolve_target ~surface ~channel_id ?native_reply
           ?continuation_channel
           ?requested_thread_ts
           ~discord_thread_parent:(fun channel_id ->
             Channel_gate_discord_state.parent_channel_of_thread ~channel_id)
           ?discord_server_covers
           ~slack_reach
           ~bound_discord_channels ()
       with
      (* One string covers a surface this tool does not post to and two
         bound channels with no channel_id (the caller's to correct) as well
         as a surface with no binding (state). Workflow_rejection until
         resolve_target returns a typed reason. *)
      | Error message ->
        fail
          ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok target ->
        let target = Keeper_surface_post.set_blocks target requested_blocks in
        let messages =
          Keeper_chat_store.load
            ~base_dir:config.Workspace.base_path
            ~keeper_name:meta.name
        in
        let additional_user_ids, slack_channel_members =
          match target with
          | Keeper_surface_post.To_slack { channel_id; _ } ->
            (* Members are read with the Keeper's own app's token, the one
               the post goes out with. All pages share one Slack call's time
               limit, so a large channel adds at most that much to the post;
               a read that runs out rejects the ids it has not found. *)
            let members_among wanted =
              match Slack_apps.bot_token_for ~keeper_name:meta.name with
              | Error token_error ->
                Error ("no Slack bot token: " ^ Slack_app.token_error_to_string token_error)
              | Ok token ->
                let clock = Eio_context.get_clock_opt () in
                let deadline =
                  Option.map
                    (fun clock ->
                       clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
                    clock
                in
                Keeper_slack_channel_members.among wanted ~fetch_page:(fun ~cursor ->
                  let time_left =
                    Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
                  in
                  match time_left with
                  | Some left when left <= 0. ->
                    Error (Slack_rest_client.Other "the members read time ran out")
                  | Some _ | None ->
                    Slack_rest_client.conversations_members ?clock ?timeout_sec:time_left
                      ~token ~channel_id ~cursor ())
                |> Result.map_error (fun error ->
                  let reason = Format.asprintf "%a" Slack_rest_client.pp_error error in
                  Log.Keeper.warn ~keeper_name:meta.name
                    "keeper_surface_post: members of channel=%s not read: %s"
                    channel_id reason;
                  reason)
            in
            ( Keeper_external_attention.slack_attention_user_ids ~channel_id
                (Keeper_external_attention.load_recent_events
                   ~base_path:config.Workspace.base_path ~keeper_name:meta.name)
              @ Keeper_surface_post.observed_slack_channel_users
                  ~keeper_name:meta.name ~channel_id
            , Some members_among )
          | Keeper_surface_post.To_native _
          | Keeper_surface_post.To_dashboard
          | Keeper_surface_post.To_discord _ ->
            [], None
        in
        (match
           Keeper_surface_post.validate_user_mentions_against_roster
             ~additional_user_ids ?slack_channel_members ~target ~messages
             mention_user_ids
         with
         | Error message ->
           fail
             ~class_:Tool_result.Workflow_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json message)
         | Ok () ->
         match target with
         | Keeper_surface_post.To_native route ->
           let input = `Assoc [
             "connector", `String (Keeper_native_origin_reply.connector route);
             "channel_id", `String (Keeper_native_origin_reply.channel_id route);
             "content", `String safe_content; "mention_user_ids", `List [];
             "native_route", Keeper_native_origin_reply.to_yojson route] in
           replay_connector_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel
             ?gate_context ?gate_grant (Replay_native_post {input;route;content=safe_content})
           |> Keeper_tool_execution.with_surface_post_receipt target
         | Keeper_surface_post.To_dashboard ->
        (match
           Keeper_chat_store.append_assistant_message_result
             ~base_dir:config.Workspace.base_path
             ~keeper_name:meta.name
             ~content:safe_content
             ~surface:(Surface_ref.Dashboard { session_id = None })
             ?turn_ref
             ()
         with
         | Error detail ->
           fail
             ~class_:Tool_result.Runtime_failure
             ~effect_disposition:Tool_result.Effect_outcome_unknown
             (Keeper_surface_post.error_json detail)
         | Ok _ ->
           succeed
             Keeper_surface_post.To_dashboard
             (Keeper_surface_post.ok_json ~surface ()))
         | Keeper_surface_post.To_discord { channel_id } ->
      (match
        Keeper_discord_post_files.promoted ~base_path:config.Workspace.base_path discord_files
      with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok () ->
      let replay =
        match ask_id with
        | Some ask_id ->
          Replay_discord_ask_post
            { input =
                Keeper_connector_post_replay.discord_ask_post_gate_input ~ask_id
                  ~channel_id ~content:safe_content ?reply_to_message_id ()
            ; ask_id
            ; channel_id
            ; content = safe_content
            ; reply_to_message_id
            }
        | None ->
          Replay_discord_post
            { input =
                connector_post_gate_input
                  ~connector:surface
                  ~channel_id
                  ~content:safe_content
                  ~mention_user_ids
                  ?reply_to_message_id
                  ~discord_files
                  ()
            ; channel_id
            ; content = safe_content
            ; mention_user_ids
            ; files = discord_files
            ; reply_to_message_id
            }
      in
      replay_connector_post_with_outcome
        ~config
        ~meta
        ?turn_ref
        ?continuation_channel
        ?gate_context
        ?gate_grant
        replay
      |> Keeper_tool_execution.with_surface_post_receipt target)
         | Keeper_surface_post.To_slack { channel_id; thread_ts; blocks } ->
      (match
         slack_files_promoted ~base_path:config.Workspace.base_path slack_files
       with
       | Error message ->
         fail
           ~class_:Tool_result.Policy_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect
           (Keeper_surface_post.error_json message)
       | Ok () ->
         let slack_blocks =
           slack_post_blocks ~mention_user_ids ~content:safe_content slack_files
             blocks
         in
         let input =
           connector_post_gate_input
             ~connector:surface
             ~channel_id
             ~content:safe_content
             ~mention_user_ids
             ?thread_ts
             ~blocks:slack_blocks
             ~slack_files
             ()
         in
         replay_connector_post_with_outcome
           ~config
           ~meta
           ?turn_ref
           ?continuation_channel
           ?gate_context
           ?gate_grant
           (Replay_slack_post
              { input
              ; channel_id
              ; thread_ts
              ; content = safe_content
              ; blocks = slack_blocks
              ; mention_user_ids
              ; files = slack_files
              })
         |> Keeper_tool_execution.with_surface_post_receipt target))
;;

let handle_surface_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel
    ?gate_context ?gate_grant ~args () =
  surface_post_with_outcome ~config ~meta ?turn_ref ?continuation_channel ?gate_context
    ?gate_grant ~args ()
;;

let handle_voice_with_outcome
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~name
      ~args
      ()
  =
  let authorize_external_effect ~operation ~input ~call_summary ~continue =
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary
      continue
  in
  Keeper_tool_voice_runtime.handle_voice_tool_with_outcome
    ~config
    ~meta
    ~authorize_external_effect
    ~name
    ~args
    ()
;;

(* Shared helper. Converts the [Tool_result.result option]
   returned by [Tool_*.dispatch] to the producer-owned execution outcome.
   [None] means the dispatcher does not recognise the name (the descriptor →
   dispatcher mapping is misconfigured if this fires for a tool reachable via
   [descriptors_for_internal]). *)
let dispatch_option_to_execution ~name = function
  | Some result ->
    Keeper_tool_execution.of_tool_result result
  | None ->
    (* A descriptor the dispatcher does not know is this runtime's mapping,
       not the caller's name. *)
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      (Yojson.Safe.to_string
         (`Assoc
            [ "error"
            , `String
                (Printf.sprintf
                   "descriptor projection: cluster dispatcher did not recognise %S"
                   name)
            ]))
;;

let handle_masc_task_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  (* Task actor identity must match the claim path, which acts as
     [meta.agent_name] (keeper_tool_task_runtime.ml claim_next_r). Passing
     [meta.name] here made a keeper a stranger to its own claims:
     [same_task_actor] compares raw strings, so release/done on a task the
     same physical keeper claimed was refused with
     [task_release_requires_current_owner] — whose tool_suggestion then
     prescribed masc_board_post every wake (the 2026-07-18 40× duplicate
     board post loop, executor/task-2296). Root ratchet stays open: fold both
     spellings into one typed actor id so the mismatch is unrepresentable. *)
  let ctx : Task.Tool.context =
    { config; agent_name = Keeper_tool_shared_runtime.keeper_agent_sender ~meta; sw = None }
  in
  Task.Tool.dispatch_for_keeper ~created_by:meta.name ctx ~name ~args
  |> dispatch_option_to_execution ~name
;;

let handle_masc_plan_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  let ctx : Tool_plan.context =
    { config; agent_name = Keeper_tool_shared_runtime.keeper_agent_sender ~meta }
  in
  Tool_plan.dispatch ctx ~name ~args |> dispatch_option_to_execution ~name
;;

let handle_masc_run_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  let ctx : Tool_run.context = { config; agent_name = Some meta.name } in
  Tool_run.dispatch ctx ~name ~args |> dispatch_option_to_execution ~name
;;

let handle_masc_agent_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  let ctx : Tool_agent.context = { config; agent_name = meta.name } in
  Tool_agent.dispatch ctx ~name ~args |> dispatch_option_to_execution ~name
;;

(* masc_workspace_ cluster. Tool_workspace lies LATE in module
   order (depends on Keeper_runtime which depends on much of the keeper
   layer). Keeper_tool_in_process_runtime is EARLY (transitively imported
   by Keeper_tool_dispatch_runtime). A direct static import here closes a cycle.

   Resolution: dispatch through [Workspace_dispatch_ref.dispatch]. A late
   bootstrap module ([Mcp_server_eio_execute]) registers
   [Tool_workspace.dispatch_for_keeper] into the ref. Until registered the ref returns
   [None], surfacing a clear projection error rather than silently
   succeeding with stale state. *)
let handle_masc_workspace_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  let dispatched =
    !Workspace_dispatch_ref.dispatch ~config ~agent_name:meta.name ~name ~args
  in
  dispatch_option_to_execution ~name dispatched
;;

(* masc_misc cluster. Active after Turn_mode_codec
   extraction (2026-05-27) broke the Tool_agent_timeline → Keeper_*
   back edge that previously cycled Config → ... →
   Keeper_tool_in_process_runtime. *)
(* The question goes out as any post of this Keeper does: the same binding
   check, the same Gate and the same chat row. *)
let post_ask_to_slack ~config ~meta ?turn_ref ?gate_context ?gate_grant (ask : Keeper_ask.ask) =
  Keeper_ask_slack_message.post_args ask
  |> Option.map (fun args ->
    handle_surface_post_with_outcome
      ~config
      ~meta
      ?turn_ref
      ~continuation_channel:ask.continuation
      ?gate_context
      ?gate_grant
      ~args
      ()
    |> Keeper_ask_slack_message.outcome_json)
;;

(* masc posts the question, not the Keeper, through the same binding check,
   Gate and chat row as a Keeper's Discord post; the approval holds it in the
   question-post form. *)
let post_ask_to_discord ~config ~meta ?turn_ref ?gate_context ?gate_grant
    (ask : Keeper_ask.ask) =
  Keeper_ask_discord_message.post_args ask
  |> Option.map (fun args ->
    surface_post_with_outcome
      ~config
      ~meta
      ?turn_ref
      ~continuation_channel:ask.continuation
      ?gate_context
      ?gate_grant
      ~ask_id:ask.ask_id
      ~args
      ()
    |> Keeper_ask_discord_message.outcome_json)
;;

let handle_masc_misc_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta)
    ~(source_context : Keeper_tool_call_log_context.turn_context option)
    ~(continuation_channel : Keeper_continuation_channel.t option)
    ?turn_ref ?gate_context ?gate_grant ~name ~args () =
  let start_time = Tool_timing.start () in
  let turn_caller = Keeper_access.caller_of_keeper_turn meta.name in
  match
    Keeper_tool_access.judge_tool_call
      ~config ~caller:turn_caller ~tool_name:name ~start_time ~args
  with
  | Keeper_tool_access.Refused refusal ->
    Some refusal |> dispatch_option_to_execution ~name
  | (Keeper_tool_access.Judged_keeper _ | Keeper_tool_access.No_keeper_named | Keeper_tool_access.Judged_timeline _) as decision ->
  let judged_keeper =
    match decision with
    | Keeper_tool_access.Judged_keeper k -> Some k
    | Keeper_tool_access.No_keeper_named
    | Keeper_tool_access.Judged_timeline _
    | Keeper_tool_access.Refused _ -> None
  in
  let ask_source_turn_ref = Option.bind source_context Keeper_tool_call_log_context.source_turn_ref in
  (* Who may answer a question asked in Discord follows from how this turn was
     built: its kind, which the run set before its first request, and its
     conversation. Neither comes from the call's arguments. An unobserved turn
     kind names no one, and the ask refuses a Discord question without it. *)
  let ask_discord_origin =
    Option.bind
      (Option.bind source_context (fun (turn : Keeper_tool_call_log_context.turn_context) ->
         turn.turn_kind))
      (fun turn_kind -> Discord_ask_origin.of_turn ~turn_kind continuation_channel)
  in
  let candle operation =
    Some (Keeper_candle_tools.handle ~operation ~base_path:config.base_path
      ~keeper_name:meta.name ~keeper_names:(Play_seat.keeper_names config)
      ~tool_name:name ~start_time ~args) in
  let ctx : Tool_misc.context =
    { config
    ; agent_name = meta.name
    ; help_schemas = Keeper_tool_descriptor.model_visible_schemas ()
    }
  in
  let misc_operation = Tool_schemas_misc.misc_operation_of_tool_name name in
  (match misc_operation, Option.bind misc_operation Keeper_candle_tools.operation_of_misc with
   | _, Some operation -> candle operation
   | ((Some (Tool_schemas_misc.Misc_lane_declaration_read) | None), None)
   | (Some (Tool_schemas_misc.Misc_lane_declaration_save), None)
   | (Some (Tool_schemas_misc.Misc_lane_updates), None)
   | (Some (Tool_schemas_misc.Misc_lane_attach), None)
   | (Some (Tool_schemas_misc.Misc_lane_inspect), None)
   | (Some (Tool_schemas_misc.Misc_lane_observe), None)
   | (Some (Tool_schemas_misc.Misc_lane_slice), None)
   | (Some (Tool_schemas_misc.Misc_lane_detach), None)
   | (Some (Tool_schemas_misc.Misc_lane_evidence), None)
   | (Some (Tool_schemas_misc.Misc_lane_act), None)
   | (Some (Tool_schemas_misc.Misc_lane_action_status), None)
   | (Some (Tool_schemas_misc.Misc_ask), None) | (Some (Tool_schemas_misc.Misc_ask_status), None)
   | (Some (Tool_schemas_misc.Misc_ask_withdraw), None)
   | (Some (Tool_schemas_misc.Misc_config), None) | (Some (Tool_schemas_misc.Misc_dashboard), None)
   | (Some (Tool_schemas_misc.Misc_gc), None)
   | (Some (Tool_schemas_misc.Misc_sandbox_volume_gc), None)
   | (Some (Tool_schemas_misc.Misc_keeper_waiting_inventory), None)
   | (Some (Tool_schemas_misc.Misc_tool_help), None)
   | (Some (Tool_schemas_misc.Misc_web_fetch), None)
   | (Some (Tool_schemas_misc.Misc_web_search), None)
   | (Some (Tool_schemas_misc.Misc_browser_tabs), None)
   | (Some (Tool_schemas_misc.Misc_browser_read), None)
   | (Some (Tool_schemas_misc.Misc_browser_session), None)
   | (Some (Tool_schemas_misc.Misc_browser_goto), None)
   | (Some (Tool_schemas_misc.Misc_browser_act), None)
   | (Some (Tool_schemas_misc.Misc_browser_interact), None)
   | (Some (Tool_schemas_misc.Misc_msx _), None)
   | (Some (Tool_schemas_misc.Misc_candle_balance), None)
   | (Some (Tool_schemas_misc.Misc_candle_catalog), None)
   | (Some (Tool_schemas_misc.Misc_candle_purchase), None)
   | (Some (Tool_schemas_misc.Misc_candle_equip), None)
   | (Some (Tool_schemas_misc.Misc_candle_gift), None)
   | (Some (Tool_schemas_misc.Misc_dos_load), None) | (Some (Tool_schemas_misc.Misc_dos_meta), None)
   | (Some (Tool_schemas_misc.Misc_dos_inventory), None)
   | (Some (Tool_schemas_misc.Misc_dos_eject), None)
   | (Some (Tool_schemas_misc.Misc_dos_screen), None)
   | (Some (Tool_schemas_misc.Misc_dos_step), None)
   | (Some (Tool_schemas_misc.Misc_dos_press), None)
   | (Some (Tool_schemas_misc.Misc_dos_click), None)
   | (Some (Tool_schemas_misc.Misc_dos_type), None) | (Some (Tool_schemas_misc.Misc_dos_peek), None)
   | (Some (Tool_schemas_misc.Misc_play_room), None)
   | (Some (Tool_schemas_misc.Misc_dos_pass), None) | (Some (Tool_schemas_misc.Misc_dos_save | Tool_schemas_misc.Misc_dos_delete), None)
   | (Some (Tool_schemas_misc.Misc_dos_restore), None)
   | (Some (Tool_schemas_misc.Misc_pull_requests), None) ->
     Tool_misc.dispatch ?ask_source_turn_ref ?ask_continuation_channel:continuation_channel
       ?ask_discord_origin
       ~post_ask_to_slack:(post_ask_to_slack ~config ~meta ?turn_ref ?gate_context ?gate_grant)
       ~post_ask_to_discord:(post_ask_to_discord ~config ~meta ?turn_ref ?gate_context ?gate_grant)
       ~lane_access:(Lane_addon_sources.Keeper meta.name)
       ~browser_principal:(Lane_addon_call_context.Keeper meta.name)
       ~keeper_caller:turn_caller ?judged_keeper ctx ~name ~args)
  |> dispatch_option_to_execution ~name
;;

let handle_masc_agent_timeline_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta) ~name ~args =
  let turn_caller = Keeper_access.caller_of_keeper_turn meta.name in
  match
    Keeper_tool_access.judge_tool_call
      ~config ~caller:turn_caller ~tool_name:name ~start_time:(Tool_timing.start ()) ~args
  with
  | Keeper_tool_access.Refused refusal ->
    Some refusal |> dispatch_option_to_execution ~name
  | Keeper_tool_access.Judged_timeline tl ->
    let target =
      match tl with
      | Keeper_tool_access.Timeline_keeper keeper_name ->
        Tool_agent_timeline.Keeper
          { keeper_name
          ; load_chat =
              (fun k ->
                Keeper_chat_timeline_source.lines_for_self
                  ~base_dir:config.base_path
                  ~caller_keeper_name:meta.name
                  ~agent_name:(Keeper_id.Keeper_name.to_string k))
          }
      | Keeper_tool_access.Timeline_agent raw -> Tool_agent_timeline.Agent raw
    in
    let ctx : Tool_agent_timeline.context = { config; agent_name = meta.name } in
    Tool_agent_timeline.dispatch ~target ctx ~name ~args
    |> dispatch_option_to_execution ~name
  | Keeper_tool_access.No_keeper_named | Keeper_tool_access.Judged_keeper _ ->
    let ctx : Tool_agent_timeline.context = { config; agent_name = meta.name } in
    Tool_agent_timeline.dispatch ctx ~name ~args
    |> dispatch_option_to_execution ~name
;;

(* The server runs over code the Keeper may have written, in the box an
   Execute effect gets, so the Gate judges the question as an effect rather
   than sorting it as an observation first (RFC
   keeper-lsp-runs-inside-the-sandbox D7). *)
let code_query_authorize
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ()
  : Keeper_tool_code_query.authorize
  =
  fun ~input ~call_summary continue ->
  with_gate_execution
    ~intent:Keeper_tool_execute_typed_input.Request_effect
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.code_query_gate_operation
    ~input
    ~call_summary
    continue
;;

let handle_keeper_code_query_with_outcome
      ~turn_sandbox_factory
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~name
      ~args
      ()
  =
  let authorize =
    code_query_authorize ~config ~meta ?continuation_channel ?gate_context ?gate_grant ()
  in
  match
    Keeper_tool_code_query.handle ~turn_sandbox_factory ~config ~meta ~authorize ~name ~args
  with
  | Some execution -> execution
  | None -> dispatch_option_to_execution ~name None
;;

let handle_masc_schedule_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(result_projection : Tool_output.model_projection)
      ?continuation_channel
      ~name
      ~args
      ()
  =
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Named_caller meta.name
    ; stamp_keeper_wake_result_delivery =
        (fun ~payload ->
           Schedule_payload_projection.set_keeper_wake_result_delivery
             ~payload
             ~channel:continuation_channel)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Projected_for_model result_projection
    }
  in
  let turn_caller = Keeper_access.caller_of_keeper_turn meta.name in
  match
    Keeper_tool_access.judge_tool_call
      ~config ~caller:turn_caller ~tool_name:name ~start_time:(Tool_timing.start ()) ~args
  with
  | Keeper_tool_access.Refused refusal ->
    Some refusal |> dispatch_option_to_execution ~name
  | Keeper_tool_access.Judged_keeper k ->
    Tool_schedule.dispatch ~judged_keeper:k ~keeper_caller:turn_caller ctx ~name ~args
    |> dispatch_option_to_execution ~name
  | Keeper_tool_access.No_keeper_named | Keeper_tool_access.Judged_timeline _ ->
    Tool_schedule.dispatch ~keeper_caller:turn_caller ctx ~name ~args
    |> dispatch_option_to_execution ~name
;;

(* masc_fusion out-of-band panel+judge deliberation.  The
   gate -> fiber fork -> orchestrator logic lives in [Fusion_tool.handle];
   this handler only gathers the keeper context and loads the [fusion] policy
   from runtime.toml. The common async lifecycle owns the canonical run id.

   Switch: fusion forks a background fiber that MUST outlive this keeper turn
   (out-of-band, ~7x latency).  So it forks on the server ROOT switch
   ([Eio_context.get_root_switch_opt], documented for exactly this case —
   "work that must survive a single keeper turn"), NOT the turn-scoped
   [ctx.sw], which would cancel the deliberation when the turn ends.  Net is
   the server net capability (not turn-scoped) from the same context.  When
   either is unavailable we return an explicit error JSON rather than
   silently dropping the request (CLAUDE.md Silent-Failure avoidance). *)
let handle_masc_fusion_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta)
      ?gate_context ?continuation_channel ~args () =
  match Eio_context.get_root_switch_opt (), Eio_context.get_net_opt () with
  | Some sw, Some net ->
    (match Fusion_config_loader.load ~base_path:config.Workspace.base_path with
     | Error msg ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Runtime_failure
         (Yojson.Safe.to_string
            (`Assoc [ "ok", `Bool false; "error", `String msg ]))
     | Ok policy ->
       let now_unix = Time_compat.now () in
       let turn_ref = Option.bind gate_context (fun context ->
         Option.map (fun turn -> Ids.Turn_ref.make
           ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id) ~absolute_turn:turn)
           (context ()).Keeper_gate.turn_id) in
       let current_task () =
         Keeper_current_task_reconcile.owned_active_task_id_result_for_meta ~config ~meta in
       (match Fusion_request_context.capture ~current_task:(Some current_task) ~config ~keeper:meta.name ~turn_ref ~args with
        | Error error -> Keeper_tool_execution.failure ~class_:(Fusion_request_context.failure_class error)
            (Fusion_request_context.error_to_string error)
        | Ok source_context ->
       Fusion_tool.handle_result
         ~source_context
         ~sw
         ~net
         ~base_dir:config.Workspace.base_path
         ~keeper:meta.name
         ~now_unix
         ~policy
         ?continuation_channel
         ~args
         ()
       |> Keeper_tool_execution.of_tool_result))
  | _ ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      (Yojson.Safe.to_string
         (`Assoc
            [ "ok", `Bool false
            ; ( "error"
              , `String "fusion requires the server root switch + net (unavailable)" )
            ]))
;;

(* masc_file_* provider Files tools. Same root-switch+net
   gate as fusion (the upload posts over provider HTTP), and the API key comes
   from the same env the direct provider binding declares. Results are the
   client's typed decode rendered as JSON — a tool result, never a silent
   fallback. *)
let masc_file_failure message =
  Keeper_tool_execution.failure
    ~class_:Tool_result.Runtime_failure
    (Yojson.Safe.to_string (`Assoc [ "ok", `Bool false; "error", `String message ]))
;;

let handle_masc_file_with_outcome ~account_request ~name ~args () =
  let start_time = Tool_timing.start () in
  (* The Files API is called with DEEPSEEK_API_KEY, an
     account of the host, which a multi-account process shares with no person
     (plan D4b). The key is read only with the proof that the access allows
     it for the turn that calls the tool. *)
  let require_env (_ : Runtime_account_access.host_account) key =
    (* The key is the caller's, but the floor is the same: a value set in
       runtime.toml has to answer here too, or masc_file refuses a variable the
       deployment did declare. *)
    match Env_config_core.raw_value_opt key with
    | Some v when v <> "" -> Ok v
    | _ -> Error ("masc_file requires the " ^ key ^ " environment variable")
  in
  match
    ( Eio_context.get_root_switch_opt ()
    , Eio_context.get_net_opt ()
    , Runtime_account_access.authorize_host_for
        account_request
        Runtime_account_access.Files_api )
  with
  | _, _, Error refusal -> masc_file_failure (Runtime_account_access.refusal_to_string refusal)
  | Some sw, Some net, Ok host -> (
    let require_env = require_env host in
    let resolve_files_base_url () =
      match Env_config_core.raw_value_opt "DEEPSEEK_BASE_URL" with
      | Some url when String.trim url <> "" -> Ok (String.trim url)
      | Some _ | None ->
        (match Runtime.source_config () with
         | Some cfg ->
           (match
              List.find_opt
                (fun (p : Runtime_schema.provider) -> String.equal p.id "deepseek")
                cfg.providers
            with
            | Some { transport = Runtime_schema.Http url; _ }
              when String.trim url <> "" -> Ok (String.trim url)
            | Some { transport = Runtime_schema.Http _ | Runtime_schema.Cli _; _ } | None ->
              Error
                "masc_file requires an HTTP endpoint on [providers.deepseek] in runtime.toml (or DEEPSEEK_BASE_URL)")
         | None ->
           Error
             "masc_file requires runtime.toml [providers.deepseek] endpoint (or DEEPSEEK_BASE_URL)")
    in
    (* The name is parsed once into the closed file vocabulary, so a file
       operation added to [Tool_name.File_name] is a compile error here. *)
    match Tool_name.File_name.of_string name with
    | Some Tool_name.File_name.File_upload -> (
      match require_env "DEEPSEEK_API_KEY", resolve_files_base_url () with
      | Error msg, _ | _, Error msg -> masc_file_failure msg
      | Ok api_key, Ok base_url ->
        let filename = Tool_args.get_string args "filename" "" in
        let content_base64 = Tool_args.get_string args "content_base64" "" in
        let purpose = Tool_args.get_string args "purpose" "user_data" in
        if filename = "" || content_base64 = "" then
          masc_file_failure "filename and content_base64 are required"
        else (
          (* The boundary only needs to be unique within one request body. *)
          let boundary = "masc-file-" ^ string_of_int (int_of_float (Unix.time ())) in
          match
            Llm_provider.Provider_files.upload ~sw ~net ~base_url ~api_key ~boundary
              ~filename ~purpose ~content:content_base64 ()
          with
          | Error msg -> masc_file_failure msg
          | Ok file ->
            Keeper_tool_execution.of_tool_result
              (Tool_result.make_ok
                 ~tool_name:name
                 ~start_time
                 ~data:
                   (`Assoc
                      [ ("ok", `Bool true)
                      ; ("file_id", `String file.Llm_provider.Provider_files.id)
                      ; ("filename", `String file.Llm_provider.Provider_files.filename)
                      ; ("bytes", `Int file.Llm_provider.Provider_files.bytes)
                      ])
                 ()))
        )
    | Some Tool_name.File_name.File_delete -> (
      match require_env "DEEPSEEK_API_KEY", resolve_files_base_url () with
      | Error msg, _ | _, Error msg -> masc_file_failure msg
      | Ok api_key, Ok base_url ->
        let file_id = Tool_args.get_string args "file_id" "" in
        if file_id = "" then masc_file_failure "file_id is required"
        else
          match Llm_provider.Provider_files.delete ~sw ~net ~base_url ~api_key ~file_id () with
          | Error msg -> masc_file_failure msg
          | Ok true ->
            Keeper_tool_execution.of_tool_result
              (Tool_result.make_ok
                 ~tool_name:name
                 ~start_time
                 ~data:(`Assoc [ ("ok", `Bool true); ("file_id", `String file_id) ])
                 ())
          | Ok false -> masc_file_failure "deletion not confirmed"
      )
    | Some Tool_name.File_name.File_list -> (
      match require_env "DEEPSEEK_API_KEY", resolve_files_base_url () with
      | Error msg, _ | _, Error msg -> masc_file_failure msg
      | Ok api_key, Ok base_url ->
        (match Llm_provider.Provider_files.list_files ~sw ~net ~base_url ~api_key () with
         | Error msg -> masc_file_failure msg
         | Ok files ->
           let rows =
             List.map
               (fun (f : Llm_provider.Provider_files.file_object) ->
                  `Assoc
                    [ ("file_id", `String f.Llm_provider.Provider_files.id)
                    ; ("filename", `String f.Llm_provider.Provider_files.filename)
                    ; ("bytes", `Int f.Llm_provider.Provider_files.bytes)
                    ])
               files
           in
           Keeper_tool_execution.of_tool_result
             (Tool_result.make_ok
                ~tool_name:name
                ~start_time
                ~data:(`Assoc [ ("ok", `Bool true); ("count", `Int (List.length rows)); ("files", `List rows) ])
                ())))
    | None -> masc_file_failure ("unknown file tool " ^ name))
  | None, _, Ok (_ : Runtime_account_access.host_account)
  | _, None, Ok (_ : Runtime_account_access.host_account) ->
    masc_file_failure "masc_file requires the server root switch + net (unavailable)"
;;


(* masc_fusion_status: read-only view of the caller's
   fusion runs (in-progress + recently completed). [fusion_status_json] is the
   pure projection over any registry instance, so tests exercise it on an
   isolated [Fusion_run_registry.create ()]; [handle_masc_fusion_status] binds
   the process-wide [global] the fusion tool/sink write to and scopes by the
   calling keeper. *)
let fusion_status_json ~(registry : Fusion_run_registry.t) ~keeper ~run_id : string =
  (* Per-run serialization (field set + status vocabulary) is owned by
     Fusion_run_registry.run_to_yojson — the single serializer shared with the
     Phase 4 dashboard HTTP route and the fusion_run_status SSE event, so the
     shape never drifts between the tool and the dashboard. This function only
     adds the tool envelope + per-keeper scoping. *)
  let run_to_yojson = Fusion_run_registry.run_to_yojson in
  let belongs_to_keeper (r : Fusion_run_registry.run) =
    String.equal r.keeper keeper
  in
  let not_found () =
    Yojson.Safe.to_string
      (`Assoc
         [ "ok", `Bool true
         ; "found", `Bool false
         ; "run_id", `String run_id
         ; "status", `String "not_found"
         ])
  in
  if String.equal run_id ""
  then begin
    let runs =
      Fusion_run_registry.list_runs registry |> List.filter belongs_to_keeper
    in
    Yojson.Safe.to_string
      (`Assoc
         [ "ok", `Bool true
         ; "count", `Int (List.length runs)
         ; "runs", `List (List.map run_to_yojson runs)
         ])
  end
  else (
    match Fusion_run_registry.get registry ~run_id with
    | Some run when belongs_to_keeper run ->
      Yojson.Safe.to_string
        (`Assoc [ "ok", `Bool true; "found", `Bool true; "run", run_to_yojson run ])
    | Some _ | None -> not_found ())
;;

let handle_masc_fusion_status ~config ~(meta : keeper_meta) ~args () =
  let run_id = Safe_ops.json_string ~default:"" "run_id" args |> String.trim in
  let registry = Fusion_run_registry.global () in
  if run_id = "" then fusion_status_json ~registry ~keeper:meta.name ~run_id else
    let run =
      match Fusion_run_registry.get registry ~run_id with
      | Some run when String.equal run.keeper meta.name -> Some run
      | Some _ | None -> None
    in
    let source = Fusion_decision.source ~keeper:meta.name ~run_id in
    let evidence = match source with
      | Ok post ->
        `Assoc
          [ "state", `String "available"
          ; "run_id", `String run_id
          ; "evidence_sha256", `String (Fusion_decision.evidence_sha256 post)
          ; "post", Board.post_to_yojson post
          ]
      | Error error ->
        `Assoc
          [ "state", `String "unavailable"
          ; "detail", `String (Fusion_decision.error_to_string error)
          ]
    in
    Yojson.Safe.to_string
      (`Assoc
         [ "ok", `Bool true
         ; "found", `Bool (Option.is_some run || Result.is_ok source)
         ; "run_id", `String run_id
         ; "run", (match run with
             | Some run -> Fusion_run_registry.run_to_yojson run
             | None -> `Null)
         ; "evidence", evidence
         ; "keeper_decisions",
           (Fusion_decision.read_for_keeper ~config ~keeper:meta.name ~run_id
            |> Fusion_decision.read_to_yojson)
         ])
;;

(* Image files use the existing sandbox Read boundary before entering the
   same per-Keeper artifact/vision path as browser screenshots and uploads.
   The bytes come from the raw prefix read, not Read's line window: an image
   is a byte prefix, and the window is text that a remote lane rewrites. *)
let handle_analyze_image_with_outcome ?complete ?config ?turn_sandbox_factory
    ?tool_use_id ?trace_id
    ?sw ?clock ?net ~(meta : keeper_meta) ~args () =
  let invalid detail = Keeper_tool_execution.failure
      ~class_:Tool_result.Policy_rejection
      (Yojson.Safe.to_string (`Assoc ["ok", `Bool false;
        "error", `String "invalid_args"; "failure_class", `String "policy_rejection"; "detail", `String detail])) in
  match args with
  | (`Assoc fields as args) ->
  (* The call's writers read the same source ([Keeper_image_source]): a
     sandbox path, or a stored image without one. *)
  (match Json_util.assoc_member_opt "path" args, Keeper_image_source.sandbox_path args with
  | None, (_ : string option) ->
      Keeper_vision_tool.handle_with_outcome
        ?base_path:(Option.map (fun (config : Workspace.config) -> config.base_path) config)
        ?complete ?tool_use_id ?trace_id ?sw ?clock ?net ~meta ~args ()
  | Some (_ : Yojson.Safe.t), Some path ->
      (match Json_util.assoc_member_opt "query" args, config, sw, clock, net with
       | Some (`String query), Some config, Some _, Some _, Some _ when String.trim query <> "" ->
           let prepared =
             let ( let* ) = Result.bind in
             let* bytes = Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix
                 ?turn_sandbox_factory ~config ~meta ~path
                 ~max_bytes:(Keeper_vision_tool.max_image_bytes () + 1)
                 ()
                 |> Result.map_error (function
                      | Keeper_sandbox_read_backend.Missing_file detail ->
                        Tool_result.Workflow_rejection, "path_not_found", detail
                      | Keeper_sandbox_read_backend.Not_a_file detail ->
                        Tool_result.Workflow_rejection, "path_not_a_file", detail
                      | Keeper_sandbox_read_backend.Read_refused detail ->
                        Tool_result.Workflow_rejection, "path_read_refused", detail
                      | Keeper_sandbox_read_backend.Read_failed detail ->
                        Tool_result.Runtime_failure, "sandbox_image_read_failed", detail) in
             let* () = Keeper_vision_tool.validate_image_size bytes
                 |> Result.map_error (fun detail -> Tool_result.Policy_rejection, "image_too_large", detail) in
             let* _ = Keeper_vision_tool.sniff_image_media_type bytes
                 |> Result.map_error (fun detail -> Tool_result.Policy_rejection, "invalid_media_type", detail) in
             Keeper_vision_tool.store_kept ~base_path:config.base_path ~keeper_name:meta.name bytes
               |> Result.map_error (fun detail -> Tool_result.Runtime_failure, "artifact_store_failed", detail)
           in
           (match prepared with
            | Error (class_, code, detail) ->
                Keeper_tool_execution.failure ~class_
                  (Yojson.Safe.to_string (`Assoc ["ok", `Bool false;
                    "error", `String code; "failure_class", `String (Tool_result.tool_failure_class_to_string class_); "detail", `String detail]))
            | Ok stored ->
                let handle = Multimodal.Vision_artifact_store.to_string stored.Keeper_vision_tool.handle in
                let args = `Assoc (("artifact", `String handle) :: List.remove_assoc "path" fields) in
                let result = Keeper_vision_tool.handle_with_outcome ~base_path:config.base_path ?complete ?tool_use_id ?trace_id ?sw ?clock ?net ~meta ~args () in
                (match result.disposition, result.data with
                 | Tool_result.Completed (), Some (`Assoc output) ->
                     Keeper_tool_execution.success_data
                       (`Assoc (("artifact", `String handle) :: ("source_path", `String path) :: List.remove_assoc "artifact" output))
                     |> Keeper_tool_execution.with_made_attachments [ stored.attachment ]
                 | Tool_result.Completed (), (None | Some _) ->
                     Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
                       "Vision result omitted its structured success data."
                 | (Tool_result.Failed _ | Tool_result.Deferred _), _ -> result))
       | Some (`String query), _, _, _, _ when String.trim query <> "" ->
           Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
             (Yojson.Safe.to_string (`Assoc ["ok", `Bool false;
               "error", `String "eio_context_unavailable"; "failure_class", `String "runtime_failure"]))
       | _ -> invalid "query must be a non-empty string.")
  | Some (_ : Yojson.Safe.t), None ->
      invalid
        "Provide a non-empty sandbox image path alone, or an artifact or attachment_id \
         without path.")
  | _ -> invalid "Image analysis arguments must be an object."
;;

let handle_masc_local_runtime_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~name
      ~args
      ()
  =
  (* The local-runtime leaves behind this authorizer (runtime verify, the
     Ollama probe) are not host-replayed and declare no call summary, so their
     approval rows name the tool and nothing else. *)
  let authorize_external_effect ~operation ~input ~continue =
    with_external_gate_tool_result
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary:None
      continue
  in
  Tool_local_runtime.dispatch
    { Tool_local_runtime_core.config
    ; agent_name = meta.name
    ; caller = Lane_addon_sources.Keeper meta.name
    ; authorize_external_effect = Some authorize_external_effect
    }
    ~name
    ~args
  |> dispatch_option_to_execution ~name
;;

(* masc_keeper cluster.  [Keeper_tool_surface] lives in lib/
   (late) but exposes keeper workspace tools.  A direct import here
   closes a cycle, so we dispatch through [Keeper_dispatch_ref], forwarding
   the Eio resources supplied by the Keeper turn.

   TEL-OK: descriptor projection — telemetry lives in the underlying
   [Keeper_tool_surface] / [Keeper_tool_surface_ops] / [Keeper_status_detail] handlers
   that the registered ref delegates to. *)
let handle_masc_keeper_with_outcome
      ~(publication_recovery_provider :
          Keeper_publication_recovery_availability.provider)
      ?sw
      ?clock
      ?proc_mgr
      ?net
      ?mcp_session_id
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~name
      ~args
      ()
  =
  (* The keeper-management tools behind the dispatch reference are not
     host-replayed and declare no call summary, so their approval rows name
     the tool and nothing else. *)
  let authorize_external_effect ~operation ~input ~continue =
    with_external_gate_tool_result_option
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~input
      ~call_summary:None
      continue
  in
  (* The one production place a [Turn_caller] is made.
     [meta] is the Keeper whose turn this runtime is running, so a
     masc_keeper_msg or masc_keeper_delegate it sends is that Keeper's work. *)
  !Keeper_dispatch_ref.dispatch
      ~config
      ~caller:(Keeper_dispatch_ref.Turn_caller.of_running_turn meta)
      ~publication_recovery_provider
      ?sw
      ?clock
      ?proc_mgr
      ?net
      ?mcp_session_id
      ~authorize_external_effect
      ~name
      ~args
      ()
  |> dispatch_option_to_execution ~name
;;

module For_testing = struct
  let discord_live_read_view ~mode data =
    match surface_read_mode_of_args (`Assoc [ "mode", `String mode ]) with
    | Error message -> Error message
    | Ok mode ->
      Result.map
        (fun () -> discord_catalog_view mode data)
        (discord_require_shape mode data)

  let discord_files_held = Keeper_discord_post_files.held
  let discord_files_promoted = Keeper_discord_post_files.promoted
  let slack_files_held = slack_files_held
  let slack_files_promoted = slack_files_promoted
  let slack_post_blocks = slack_post_blocks

  let replay_connector_post_with_senders
        ~config
        ~meta
        ?turn_ref
        ?continuation_channel
        ?discord_send
        ?slack_send
        ?slack_files_send
        replay
    =
    replay_connector_post_with_senders
      ~config
      ~meta
      ?turn_ref
      ?continuation_channel
      ?discord_send
      ?slack_send
      ?slack_files_send
      replay
  ;;

  let replay_connector_slack_session_with_exec
        ~config
        ~meta
        ?continuation_channel
        ~exec
        control
    =
    replay_connector_slack_session_impl
      ~config
      ~meta
      ?continuation_channel
      ~exec
      control
  ;;
end
