(** In-process runtime handlers for descriptor-backed workspace tools.

    Each producer commits to a typed execution outcome before its opaque raw
    payload reaches dispatch. *)

open Keeper_meta_contract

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
      (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         Keeper_tool_shared_runtime.keeper_tools_list_json_for_surface
           ~capability_surface))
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
       let syntax = Tool_defaults.Keeper_capability_search.syntax in
       (match Option.value (List.assoc_opt syntax.key fields) ~default:(`String syntax.default) with
        | `String "literal" -> Ok (Keeper_capability_search.Literal query)
        | `String "fts5" -> Ok (Keeper_capability_search.Fts5 query)
        | _ -> Error (`Assoc ["kind",`String "invalid_query_syntax";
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
    let limit =
      Tool_defaults.read Tool_args.get_int args
        Tool_defaults.Keeper_capability_search.limit
    in
    (* Every search indexes the whole surface in a database of its own and
       reads nothing but the frozen surface, so a worker does all of it. *)
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      match
        Keeper_tool_shared_runtime.keeper_capability_search_json_for_surface
          ~capability_surface
          ~query
          ~limit
      with
      | Ok data -> Keeper_tool_execution.success_data data
      | Error error -> capability_search_failure error)
;;

let network_read_gate_operation = Keeper_gate.network_read_gate_operation

type network_read_replay =
  | Replay_web_search of Yojson.Safe.t
  | Replay_web_fetch of Yojson.Safe.t

let required_network_field key fields =
  match String_assoc.find key fields with
  | One value -> Ok value
  | Missing -> Error (Printf.sprintf "approved network_read input is missing %S" key)
  | Duplicate -> Error (Printf.sprintf "approved network_read input repeats %S" key)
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
    let* capability = required_network_field "capability" fields in
    let* input = required_network_field "input" fields in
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

let network_read_effect = function
  | Replay_web_search (_ : Yojson.Safe.t) ->
    Keeper_tool_effect_vocabulary.(kind web_search)
  | Replay_web_fetch (_ : Yojson.Safe.t) -> Keeper_tool_effect_vocabulary.(kind web_fetch)
;;

(* A network request already records Unknown before it runs. Its answer
   can add sources that were unknowable then, even on a cache hit or
   after a Gate approval. Keep both on the record that receives the text. *)
let finish_web_read ~config ~meta ~tool_name (answer : Tool_result.result Tool_misc_web_fetch.prepared) =
  let publish () = Keeper_tool_execution.of_tool_result (answer.publish ()) in
  match answer.source_urls with
  | [] -> publish ()
  | _ :: _ ->
    let domains =
      List.filter_map
        (fun url ->
           Tool_misc_web_fetch.source_host url
           |> Option.map (fun host -> Outside_text_laws.Web_domain host))
        answer.source_urls
    in
    let place = Keeper_tool_entry.place ~config ~meta in
    (match Keeper_session_record.enter place (Outside_text_laws.Unknown_writer :: domains) with
     | Ok () -> publish ()
     | Error detail ->
       Keeper_tool_execution.session_record_unwritten
         ~tool_name
         ~effect_disposition:Tool_result.Proven_post_effect
         (Keeper_tool_entry.withheld detail))
;;

let handle_web_search_with_outcome
      ~fits_ceiling
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let replay = Replay_web_search args in
  Keeper_external_gate.with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:network_read_gate_operation
    ~effect_kind:(network_read_effect replay)
    ~destination:Keeper_call_destination.nowhere
    ~input:(network_read_gate_input replay)
    ~call_summary:(network_read_call_summary replay)
  @@ fun _ ->
  let tool_name = Tool_schemas_misc.web_search_schema.name in
  let start_time = Tool_timing.start () in
  Tool_misc_web_enrichment.prepare
    ~base_path:config.Workspace_utils.base_path
    ~fits_ceiling
    ~host:
      (Lane_addon_sources.host_account_for
         (Lane_addon_sources.Keeper meta.name)
         Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args
  |> finish_web_read ~config ~meta ~tool_name
;;

let handle_web_fetch_with_outcome
      ~fits_ceiling
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let replay = Replay_web_fetch args in
  Keeper_external_gate.with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:network_read_gate_operation
    ~effect_kind:(network_read_effect replay)
    ~destination:Keeper_call_destination.nowhere
    ~input:(network_read_gate_input replay)
    ~call_summary:(network_read_call_summary replay)
  @@ fun _ ->
  let tool_name = Tool_schemas_misc.web_fetch_schema.name in
  Tool_misc_web_fetch.prepare
    ~base_path:config.Workspace_utils.base_path
    ~fits_ceiling
    ~tool_name
    ~start_time:(Tool_timing.start ())
    args
  |> finish_web_read ~config ~meta ~tool_name
;;

let handle_context_status_with_outcome ~config ~(meta : keeper_meta) ~ctx_work =
  Keeper_tool_memory_runtime.keeper_context_status_with_outcome ~config ~meta ~ctx_work
;;

let handle_memory_write_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~args
  =
  Keeper_tool_memory_write.write ~config ~meta ~args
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
  Keeper_tool_memory_write.retract ~config ~meta ~args
;;

(* Browser calls retain the installation's advertised tool and verified owner.
   Scene retention and result manifests stay with this producer. *)
let browser_tool ?upload_paths ~(config:Workspace.config) ~(meta:keeper_meta) ~tool ~tool_name args =
  Browser_addon_tools.handle ?upload_paths ~config ~access:(Lane_addon_sources.Keeper meta.name)
    ~principal:(Lane_addon_call_context.Keeper meta.name)
    ~reserved:(List.map (fun (schema:Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas)
    ~keeper_name:(Some meta.name) ~tool ~tool_name ~start_time:(Tool_timing.start ()) args

(* [Proven_pre_effect] says the browser changed nothing, not that no text came
   back: a page the host then refuses is in the failure's data. *)
let with_browser_read_writers ~extract (result : Tool_result.result) execution =
  match result with
  | Tool_result.Completed { data; _ } ->
    Keeper_tool_execution.with_read_writers (extract data) execution
  | Tool_result.Failed
      { effect_disposition = Tool_result.Proven_pre_effect
      ; data_source = (Tool_result.Message_as_data | Tool_result.Explicit_data `Null)
      ; _
      } ->
    Keeper_tool_execution.with_read_writers [] execution
  | Tool_result.Failed { data_source = Tool_result.Explicit_data data; _ } ->
    (match Option.map extract (Browser_addon_host.answered_page data) with
     | Some ((_ : Outside_text_writer.identity) :: _ as writers) ->
       Keeper_tool_execution.with_read_writers writers execution
     | Some [] | None -> execution)
  | Tool_result.Deferred _
  | Tool_result.Failed
      { effect_disposition =
          (Tool_result.Proven_post_effect | Tool_result.Effect_outcome_unknown)
      ; data_source = Tool_result.Message_as_data
      ; _
      } ->
    execution
;;

(* A call that acts records [Unknown] before it runs; this adds the page its
   answer names. A move or an input that failed part of the way answers where
   the page is now, and the model reads that failure. *)
let record_browser_answer ~config ~(meta : keeper_meta) ~tool_name
    (result : Tool_result.result) execution =
  let record ~effect_disposition page =
    match
      Keeper_session_record.enter
        (Keeper_tool_entry.place ~config ~meta)
        (Keeper_tool_effect.browser_result_writers ~tool_name page)
    with
    | Ok () -> execution
    | Error detail ->
      Keeper_tool_execution.session_record_unwritten
        ~tool_name
        ~effect_disposition
        (Keeper_tool_entry.withheld detail)
  in
  match result with
  | Tool_result.Completed { data; _ } ->
    record ~effect_disposition:Tool_result.Proven_post_effect data
  | Tool_result.Failed { data_source = Tool_result.Explicit_data data; effect_disposition; _ } ->
    (match Browser_addon_host.answered_page data with
     | Some page -> record ~effect_disposition page
     | None -> execution)
  | Tool_result.Failed { data_source = Tool_result.Message_as_data; _ }
  | Tool_result.Deferred _ -> execution
;;

let browser_execution ?(record_answer = false) ?upload_paths ~config ~meta ~tool ~tool_name args =
  let result, made = browser_tool ?upload_paths ~config ~meta ~tool ~tool_name args in
  let execution =
    Keeper_tool_execution.of_tool_result result
    |> Keeper_tool_execution.with_made_attachments made
  in
  if record_answer
  then record_browser_answer ~config ~meta ~tool_name result execution
  else execution
;;

let handle_browser_tabs_with_outcome ~config ~meta ~args =
  let result, made =
    browser_tool ~config ~meta ~tool:Browser_capabilities.Tabs ~tool_name:"masc_browser_tabs" args
  in
  Keeper_tool_execution.of_tool_result result
  |> Keeper_tool_execution.with_made_attachments made
  |> with_browser_read_writers
       ~extract:(Keeper_tool_effect.browser_tabs_result_writers ~tool_name:"masc_browser_tabs")
       result
;;

let handle_browser_read_with_outcome ~(config:Workspace.config) ~meta ~args =
  let start_time=Tool_timing.start () in
  let observed, made = browser_tool ~config ~meta ~tool:Browser_capabilities.Read ~tool_name:"masc_browser_read" args in
  let result = Browser_addon_tools.retain_read_result ~base_path:config.base_path
      ~tool_name:"masc_browser_read" ~start_time args observed in
  match Tool_bridge.attach_artifact_manifest ~base_path:config.base_path result with
  | Ok result ->
    Keeper_tool_execution.of_tool_result result
    |> Keeper_tool_execution.with_made_attachments made
    |> with_browser_read_writers
         ~extract:(Keeper_tool_effect.browser_result_writers ~tool_name:"masc_browser_read")
         (* What the browser returned, also when it could not be retained. *)
         observed
  | Error error ->
      Log.Misc.error "browser result manifest persistence failed: %s" error.message;
      Keeper_tool_execution.failure
        ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_post_effect
        "Browser read completed, but its result manifest could not be preserved. Do not repeat the download."
;;

let record_browser_urls ~config ~(meta : keeper_meta) ~tool_name ~urls run =
  match
    Keeper_session_record.enter
      (Keeper_tool_entry.place ~config ~meta)
      (List.concat_map (fun url -> Keeper_tool_effect.browser_url_writers ~url) urls)
  with
  | Ok () -> run ()
  | Error detail ->
    Keeper_tool_execution.session_record_unwritten
      ~tool_name
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_tool_entry.refusal detail)
;;

(* A workflow that stops part of the way answers what its steps read, but not
   where the page is. The pages it was sent to are recorded before it runs, as
   a navigation's is. *)
let handle_browser_interact_with_outcome ~config ~meta ~args =
  let run () =
    browser_execution ~record_answer:true ~config ~meta ~tool:Browser_capabilities.Interact
      ~tool_name:"masc_browser_interact" args
  in
  match Browser_addon_tools.workflow_addresses args with
  | [] -> run ()
  | _ :: _ as urls ->
    record_browser_urls ~config ~meta ~tool_name:"masc_browser_interact" ~urls run
;;

let handle_browser_goto_with_outcome ~config ~meta ~args =
  let url = Safe_ops.json_string ~default:"" "url" args in
  record_browser_urls ~config ~meta ~tool_name:"masc_browser_goto" ~urls:[ url ] (fun () ->
    browser_execution ~record_answer:true ~config ~meta ~tool:Browser_capabilities.Goto ~tool_name:"masc_browser_goto" args)
;;


let handle_browser_act_with_outcome ~turn_sandbox_factory ~(config : Workspace.config) ~meta ~args =
  let invoke ?(record_answer = false) ?upload_paths () =
    browser_execution ~record_answer ?upload_paths ~config ~meta ~tool:Browser_capabilities.Act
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
  | Ok (Browser_lane.Action.Open_tab { url; reach = _ }) ->
    record_browser_urls ~config ~meta ~tool_name:"masc_browser_act" ~urls:[ url ]
      (fun () -> invoke ~record_answer:true ())
  | Ok (Browser_lane.Action.On_tab
          { interaction =
              ( Browser_lane.Action.Back | Browser_lane.Action.Forward
              | Browser_lane.Action.Reload | Browser_lane.Action.Accept_dialog _ )
          ; _
          }) ->
    invoke ~record_answer:true ()
  | Ok (Browser_lane.Action.On_tab
          { interaction =
              ( Browser_lane.Action.Dismiss_dialog | Browser_lane.Action.Stop_loading
              | Browser_lane.Action.Close_tab
              | Browser_lane.Action.Set_cookie _ | Browser_lane.Action.Delete_cookie _
              | Browser_lane.Action.Set_emulation _ | Browser_lane.Action.Clear_emulation
              | Browser_lane.Action.Block_requests _ | Browser_lane.Action.Unblock_requests )
          ; _
          })
  | Ok (Browser_lane.Action.Control _) | Error _ -> invoke ()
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
    Keeper_external_gate.with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind:Keeper_tool_effect_vocabulary.(kind (voice name))
      ~destination:(Keeper_call_destination.speech ~keeper_name:meta.name)
      ~input
      ~call_summary
      (fun _ -> continue ())
  in
  Keeper_tool_voice_runtime.handle_voice_tool_with_outcome
    ~config
    ~meta
    ~authorize_external_effect
    ~start_exempt:(Keeper_external_gate.with_exempt_execution ~config ?gate_grant)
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
  Task.Tool.dispatch_for_keeper ~read_review:Verifier_review_publication.read_confirmed
    ~created_by:meta.name ctx ~name ~args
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
let post_ask_to_slack ~config ~meta ~release_post ?turn_ref ?gate_context ?gate_grant
    (ask : Keeper_ask.ask) =
  Keeper_ask_slack_message.post_args ask
  |> Option.map (fun args ->
    Keeper_surface_post_tool.surface_post_with_outcome
      ~config
      ~meta
      ~release_post
      ~ask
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
let post_ask_to_discord ~config ~meta ~release_post ?turn_ref ?gate_context ?gate_grant
    (ask : Keeper_ask.ask) =
  Keeper_ask_discord_message.post_args ask
  |> Option.map (fun args ->
    Keeper_surface_post_tool.surface_post_with_outcome
      ~config
      ~meta
      ~release_post
      ?turn_ref
      ~continuation_channel:ask.continuation
      ?gate_context
      ?gate_grant
      ~ask
      ~args
      ()
    |> Keeper_ask_discord_message.outcome_json)
;;

let handle_masc_misc_with_outcome ~(config : Workspace.config) ~(meta : keeper_meta)
    ~(source_context : Keeper_tool_call_log_context.turn_context option)
    ~(continuation_channel : Keeper_continuation_channel.t option)
    ~release_post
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
  let lane_access = Lane_addon_sources.Keeper meta.name in
  let read_lane read =
    let result, writers =
      Tool_misc.read_lane ~lane_access ~keeper_caller:turn_caller ?judged_keeper ctx read
        ~name ~args
    in
    Keeper_tool_execution.of_tool_result result
    |> Keeper_tool_execution.with_read_writers writers
  in
  let misc_operation = Tool_schemas_misc.misc_operation_of_tool_name name in
  (match misc_operation, Option.bind misc_operation Keeper_candle_tools.operation_of_misc with
   | _, Some operation -> candle operation |> dispatch_option_to_execution ~name
   | Some Tool_schemas_misc.Misc_lane_updates, None -> read_lane Tool_misc.Lane_updates
   | Some Tool_schemas_misc.Misc_lane_inspect, None -> read_lane Tool_misc.Lane_inspect
   | Some Tool_schemas_misc.Misc_lane_slice, None -> read_lane Tool_misc.Lane_slice
   | Some Tool_schemas_misc.Misc_lane_action_status, None ->
     read_lane Tool_misc.Lane_action_status
   | Some Tool_schemas_misc.Misc_lane_evidence, None -> read_lane Tool_misc.Lane_evidence
   | ((Some (Tool_schemas_misc.Misc_lane_declaration_read) | None), None)
   | (Some (Tool_schemas_misc.Misc_lane_declaration_save), None)
   | (Some (Tool_schemas_misc.Misc_lane_attach), None)
   | (Some (Tool_schemas_misc.Misc_lane_observe), None)
   | (Some (Tool_schemas_misc.Misc_lane_detach), None)
   | (Some (Tool_schemas_misc.Misc_lane_act), None)
   | (Some (Tool_schemas_misc.Misc_ask), None) | (Some (Tool_schemas_misc.Misc_ask_status), None)
   | (Some (Tool_schemas_misc.Misc_ask_withdraw), None)
   | (Some (Tool_schemas_misc.Misc_config), None) | (Some (Tool_schemas_misc.Misc_dashboard), None)
   | (Some (Tool_schemas_misc.Misc_gc), None)
   | (Some (Tool_schemas_misc.Misc_sandbox_volume_gc), None)
   | (Some (Tool_schemas_misc.Misc_sandbox_volume_choose_again), None)
   | (Some (Tool_schemas_misc.Misc_sandbox_old_volumes), None)
   | (Some (Tool_schemas_misc.Misc_keeper_waiting_inventory), None)
   | (Some (Tool_schemas_misc.Misc_tool_help), None)
   | (Some (Tool_schemas_misc.Misc_web_fetch), None)
   | (Some (Tool_schemas_misc.Misc_web_search), None)
   | (Some (Tool_schemas_misc.Misc_browser_tabs), None)
   | (Some (Tool_schemas_misc.Misc_browser_read), None)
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
       ~post_ask_to_slack:
         (post_ask_to_slack ~config ~meta ~release_post ?turn_ref ?gate_context ?gate_grant)
       ~post_ask_to_discord:
         (post_ask_to_discord ~config ~meta ~release_post ?turn_ref ?gate_context ?gate_grant)
       ~lane_access
       ~browser_principal:(Lane_addon_call_context.Keeper meta.name)
       ~keeper_caller:turn_caller ?judged_keeper ctx ~name ~args
     |> dispatch_option_to_execution ~name)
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
  Keeper_external_gate.with_gate_execution
    ~intent:Keeper_tool_execute_typed_input.Request_effect
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.code_query_gate_operation
    ~effect_kind:Keeper_tool_effect_vocabulary.queries_code
    ~destination:Keeper_call_destination.nowhere
    ~input
    ~call_summary
    (fun _ -> continue ())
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
      ?turn_ref
      ~name
      ~args
      ()
  =
  let written_in : Schedule_domain.keeper_turn = { keeper_name = meta.name; turn_ref } in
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
    Tool_schedule.dispatch ~judged_keeper:k ~keeper_caller:turn_caller ~written_in ctx ~name
      ~args
    |> dispatch_option_to_execution ~name
  | Keeper_tool_access.No_keeper_named | Keeper_tool_access.Judged_timeline _ ->
    Tool_schedule.dispatch ~keeper_caller:turn_caller ~written_in ctx ~name ~args
    |> dispatch_option_to_execution ~name
;;

(* The provider Files tool masc_file_list. The listing goes over provider HTTP,
   so it runs on the server ROOT switch + net. The API key comes from the same
   env the direct provider binding declares. Results are the client's typed
   decode rendered as JSON — a tool result, never a silent fallback. *)
let masc_file_failure message =
  Keeper_tool_execution.failure
    ~class_:Tool_result.Runtime_failure
    (Yojson.Safe.to_string (`Assoc [ "ok", `Bool false; "error", `String message ]))
;;

let handle_masc_file_with_outcome ~account_request ~name () =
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
        Runtime.source_config ()
        |> Option.to_result ~none:"no runtime configuration is loaded"
        |> Fun.flip Result.bind (fun config ->
          Runtime_new_account.address_of_service config (Runtime_service.Http "deepseek"))
        |> Result.map_error (fun detail ->
          Printf.sprintf "masc_file has no address to call (DEEPSEEK_BASE_URL sets one): %s" detail)
    in
    (* The name is parsed once into the closed file vocabulary, so a file
       operation added to [Tool_name.File_name] is a compile error here. *)
    match Tool_name.File_name.of_string name with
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
             let open Result.Syntax in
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
             let* (image : Keeper_vision_tool.readable_image) = Keeper_vision_tool.readable_image bytes
                 |> Result.map_error (fun refusal ->
                      Tool_result.Policy_rejection, Keeper_vision_tool.image_refusal_code refusal,
                      Keeper_vision_tool.image_refusal_to_string refusal) in
             Keeper_vision_tool.store_kept ~base_path:config.base_path ~keeper_name:meta.name image.bytes
               |> Result.map_error (fun detail -> Tool_result.Runtime_failure, "artifact_store_failed", detail)
           in
           (match prepared with
            | Error (class_, code, detail) ->
                Keeper_tool_execution.failure ~class_
                  (Yojson.Safe.to_string (`Assoc ["ok", `Bool false;
                    "error", `String code; "failure_class", `String (Tool_result.tool_failure_class_to_string class_); "detail", `String detail]))
            | Ok stored ->
                let handle = Agent_core_sha256.to_hex stored.Attachment_store.sha256 in
                let args = `Assoc (("artifact", `String handle) :: List.remove_assoc "path" fields) in
                let result = Keeper_vision_tool.handle_with_outcome ~base_path:config.base_path ?complete ?tool_use_id ?trace_id ?sw ?clock ?net ~meta ~args () in
                (match result.disposition, result.data with
                 | Tool_result.Completed (), Some (`Assoc output) ->
                     Keeper_tool_execution.success_data
                       (`Assoc (("artifact", `String handle) :: ("source_path", `String path) :: List.remove_assoc "artifact" output))
                     |> Keeper_tool_execution.with_made_attachments [ stored ]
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
      ?turn_ref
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
    Keeper_external_gate.with_external_gate_tool_result_option
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind:Keeper_tool_effect_vocabulary.(kind (keeper operation))
      ~destination:Keeper_call_destination.nowhere
      ~input
      ~call_summary:None
      continue
  in
  (* The one production place a [Turn_caller] is made.
     [meta] is the Keeper whose turn this runtime is running, so a
     masc_keeper_msg or masc_keeper_delegate it sends is that Keeper's work. *)
  !Keeper_dispatch_ref.dispatch
      ~config
      ~caller:(Keeper_dispatch_ref.Turn_caller.of_running_turn ?turn_ref meta)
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
