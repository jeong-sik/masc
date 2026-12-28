(** Tool_misc — Miscellaneous operations (facade).

    Dispatches config introspection to
    [Tool_misc_introspection], and the masc_ask family to
    [Mcp_tool_runtime_ask], whose handlers the MCP and agent-core lanes share.

    Retains: dashboard, verify_handoff, gc, tool_stats, tool_help.

    @since 2.187.0 — Decomposed from monolithic tool_misc.ml *)

open Tool_args

type tool_result = Tool_result.result

type context = {
  config: Workspace.config;
  agent_name: string;
  help_schemas: Masc_domain.tool_schema list;
}


(* ================================================================ *)
(* Handlers (retained in facade)                                    *)
(* ================================================================ *)

(* Facade handlers return typed [Tool_result.result].
   Failure-class mapping (caller-input violations only in this cluster):
   - [Workflow_rejection] : undeclared dashboard argument; missing
                            tool_name; unknown tool.
   - No [Runtime_failure] / [Dependency_unavailable] sites here — the
     [Workspace.gc] / [Dashboard.generate]
     backends assume-success or raise. When a backend later returns
     a typed Error variant, the construction site here gets the
     appropriate class at that time. *)

let text_ok ~tool_name ~start_time body : Tool_result.result =
  Tool_result.ok ~tool_name ~start_time body

let workflow_err = Tool_result.workflow_err

let expect_no_args ~tool_name ~start_time args =
  match args with
  | `Assoc [] -> Ok ()
  | `Assoc fields ->
      let names = fields |> List.map fst |> String.concat ", " in
      Error
        (workflow_err
           ~tool_name
           ~start_time
           (Printf.sprintf "%s does not accept arguments: %s" tool_name names))
  | _ ->
      Error
        (workflow_err
           ~tool_name
           ~start_time
           (Printf.sprintf "%s arguments must be an object" tool_name))

let dashboard_handler =
  ref (fun ~tool_name ~start_time _ctx _args ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "Dashboard handler not registered"
  )

let register_dashboard_handler f =
  dashboard_handler := f

let handle_dashboard ~tool_name ~start_time ctx args =
  !dashboard_handler ~tool_name ~start_time ctx args

let handle_gc ~tool_name ~start_time ctx args : Tool_result.result =
  match get_int_opt args "days" with
  | None -> workflow_err ~tool_name ~start_time "days is required"
  | Some days when days < 1 ->
    workflow_err ~tool_name ~start_time "days must be >= 1"
  | Some days ->
    let gc_result = Workspace.gc ctx.config ~days () in
    text_ok ~tool_name ~start_time gc_result

(* [execute] reclaims only the keepers the call names, by the keeper names a
   report's verdicts carry, so the second call cannot reach a keeper the
   operator did not see. A report takes no names, since names on a report
   would read as a delete that never happens. *)
let sandbox_volume_gc_keepers_field = "keepers"

let sandbox_volume_gc_request args =
  let missing_names = "execute needs keepers: the reclaim candidates a report listed" in
  match
    get_bool args "execute" false, Json_util.assoc_member_opt sandbox_volume_gc_keepers_field args
  with
  | false, None -> Ok Keeper_volume_gc.Report_only
  | false, Some _ -> Error "keepers names what execute reclaims; a report takes no keepers"
  | true, None -> Error missing_names
  | true, Some _ ->
    (match Json_util.json_string_list_member_strict sandbox_volume_gc_keepers_field args with
     | None -> Error "keepers must be a list of non-blank keeper names"
     | Some [] -> Error missing_names
     | Some names -> Ok (Keeper_volume_gc.Reclaim_named (Json_util.dedupe_keep_order names)))

(* The operator's Apple-volume reclamation: a report the operator reads
   before anything is deleted, then an execute that names the report's
   candidates. The image argument names either a sandbox
   image catalog entry (resolved for the Apple store) or a full reference;
   without it there is no claim evidence, and every unowned keeper stays
   kept as unverified rather than reclaimed on a guess. *)
let handle_sandbox_volume_gc ~tool_name ~start_time (ctx : context) args : Tool_result.result =
  let base_path = ctx.config.Workspace.base_path in
  match get_float_opt args "timeout_sec" with
  | Some seconds when seconds <= 0. ->
    workflow_err ~tool_name ~start_time "timeout_sec must be > 0"
  | timeout_opt ->
    let timeout_sec =
      Option.value timeout_opt ~default:(Keeper_volume_gc_host.default_timeout_sec ())
    in
    let image_argument = String.trim (get_string args "image" "") in
    match sandbox_volume_gc_request args with
    | Error detail -> workflow_err ~tool_name ~start_time detail
    | Ok request ->
    match Keeper_volume_gc_host.resolve_claims_image ~base_path image_argument with
    | Error detail -> workflow_err ~tool_name ~start_time detail
    | Ok claims_image ->
    match Keeper_volume_gc_host.apple_container_ready () with
    | Error reason ->
      (* Without an answering Apple Container there are no Keeper volumes to
         read, so the tool refuses before running a command that cannot start. *)
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Dependency_unavailable
        ~start_time
        ("Apple Container is not available on this host: " ^ reason)
    | Ok ready ->
      (match
         Keeper_volume_gc_host.run ready ~base_path ~claims_image ~timeout_sec ~request
       with
       | Error detail ->
         Tool_result.make_err
           ~tool_name
           ~class_:Tool_result.Runtime_failure
           ~start_time
           detail
       | Ok report ->
         Tool_result.make_ok
           ~tool_name
           ~start_time
           ~data:
             (Keeper_volume_gc_answer.to_json
                (Keeper_volume_gc_answer.of_report
                   ~executed:
                     (match request with
                      | Keeper_volume_gc.Report_only -> false
                      | Keeper_volume_gc.Reclaim_named _ -> true)
                   ~image_given:(Option.is_some claims_image)
                   report))
           ())

(* One question to the operator, about a Keeper whose guest runs on Apple
   Container: the other backends do not record which volume a Keeper uses. *)
let handle_sandbox_volume_choose_again ~tool_name ~start_time (ctx : context) args
  : Tool_result.result
  =
  let refuse = workflow_err ~tool_name ~start_time in
  let failed class_ detail = Tool_result.make_err ~tool_name ~class_ ~start_time detail in
  let name = String.trim (get_string args "keeper" "") in
  if String.equal name ""
  then refuse "keeper is required"
  else
    match Keeper_meta_store.read_effective_meta_resolved ctx.config name with
    | Error detail -> failed Tool_result.Runtime_failure detail
    | Ok None -> refuse (Printf.sprintf "there is no Keeper named %s" name)
    | Ok (Some (_, meta)) ->
      let uses_apple_container =
        match meta.Keeper_meta_contract.sandbox_profile, meta.microvm_backend with
        | Keeper_types_profile_sandbox.Micro_vm, Some Keeper_microvm_backend.Apple_container -> true
        | ( Keeper_types_profile_sandbox.Micro_vm
          , ( Some Keeper_microvm_backend.(Microsandbox | Nerdctl_kata)
            | None ) )
        | ( Keeper_types_profile_sandbox.(Docker | Remote_ssh)
          , ( Some Keeper_microvm_backend.(Apple_container | Microsandbox | Nerdctl_kata)
            | None ) ) -> false
      in
      if not uses_apple_container
      then refuse (Printf.sprintf "%s does not use the apple_container backend" meta.name)
      else (
        match Keeper_volume_gc_host.apple_container_ready () with
        | Error reason ->
          failed Tool_result.Dependency_unavailable
            ("Apple Container is not available on this host: " ^ reason)
        | Ok ready ->
          (match
             Keeper_volume_gc_host.choose_volume_again ready
               ~base_path:ctx.config.Workspace.base_path
               ~timeout_sec:(Keeper_volume_gc_host.default_timeout_sec ())
               ~keeper_name:meta.name ~created_at:meta.created_at
           with
           | Error detail -> failed Tool_result.Runtime_failure detail
           | Ok ask_id ->
             Tool_result.make_ok ~tool_name ~start_time
               ~data:
                 (`Assoc
                     [ "ask_id", `String ask_id
                     ; "keeper", `String meta.name
                     ; ( "applies"
                       , `String
                           "The next time this Keeper's sandbox starts after the answer. \
                            masc_keeper_sandbox_stop makes that its next command." )
                     ])
               ()))

(* What marks a volume is read with the image the periodic report uses, unless
   the operator names another. *)
let handle_sandbox_old_volumes ~tool_name ~start_time (ctx : context) args : Tool_result.result =
  let base_path = ctx.config.Workspace.base_path in
  let refuse = workflow_err ~tool_name ~start_time in
  let failed class_ detail = Tool_result.make_err ~tool_name ~class_ ~start_time detail in
  match Keeper_microvm_old_volume_answer.request_of_args args with
  | Error detail -> refuse detail
  | Ok request ->
    (match
       Keeper_volume_gc_host.resolve_claims_image ~base_path
         (String.trim (get_string args "image" Keeper_volume_gc_host.claims_image))
     with
     | Error detail -> refuse detail
     | Ok None -> refuse "image must not be blank"
     | Ok (Some image) ->
       (match Keeper_volume_gc_host.apple_container_ready () with
        | Error reason ->
          failed Tool_result.Dependency_unavailable
            ("Apple Container is not available on this host: " ^ reason)
        | Ok ready ->
          (match
             Keeper_volume_gc_host.old_volumes ready ~base_path ~image
               ~timeout_sec:(Keeper_volume_gc_host.default_timeout_sec ()) request
           with
           | Error detail -> failed Tool_result.Runtime_failure detail
           | Ok data -> Tool_result.make_ok ~tool_name ~start_time ~data ())))

let handle_keeper_waiting_inventory ~keeper_caller ~tool_name ~start_time ctx args
  : Tool_result.result =
  match expect_no_args ~tool_name ~start_time args with
  | Error result -> result
  | Ok () ->
    (match Keeper_access.refusal_without_judgment () with
     | Keeper_access.Unjudged (_ : Authz_zone.uncertain) as unread ->
       (* The inventory of the Keepers the caller may read would be empty. *)
       Keeper_tool_access.keeper_refusal ~tool_name ~start_time unread
     | Keeper_access.Denied (_ : Keeper_access.denial) ->
       Tool_result.make_ok
         ~tool_name
         ~start_time
         ~data:(Server_keeper_waiting_inventory.dashboard_json ~caller:keeper_caller ctx.config)
         ())

let strip_mcp_prefix = Tool_transport_prefix.strip

(* TEL-OK: help schema selection and formatting are read-only; the outer tool
   execution boundary owns invocation telemetry for every caller projection. *)
let handle_tool_help ~schemas ~tool_name ~start_time _ctx args : Tool_result.result =
  let raw_name = String.trim (get_string args "tool_name" "") in
  if String.equal raw_name "" then
    workflow_err ~tool_name ~start_time "tool_name is required"
  else
    let target_name = strip_mcp_prefix raw_name in
    match Tool_help_registry.find_entry schemas target_name with
    | None ->
        workflow_err ~tool_name ~start_time
          (Printf.sprintf "unknown tool: %s" raw_name)
    | Some entry ->
        Tool_result.make_ok
          ~tool_name
          ~start_time
          ~data:(Tool_help_registry.entry_json entry)
          ()

(* PR-1b.8 / PR-1b.9 web_* handlers are already typed at the source.
   With dispatch lifting internally now, these wrappers can pass
   the typed result straight through. An MCP client is sent the whole
   result, however long it is. *)
let handle_web_search ~lane_access ~tool_name ~start_time ctx args : Tool_result.result =
  Tool_misc_web_enrichment.handle
    ~base_path:ctx.config.Workspace_utils.base_path
    ~fits_ceiling:(fun _ -> true)
    ~host:(Lane_addon_sources.host_account_for lane_access Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args

let handle_web_fetch ~tool_name ~start_time ctx args : Tool_result.result =
  Tool_misc_web_fetch.handle
    ~base_path:ctx.config.Workspace_utils.base_path
    ~fits_ceiling:(fun _ -> true)
    ~tool_name
    ~start_time
    args

(* ================================================================ *)
(* Dispatch (facade)                                                *)
(* ================================================================ *)

(* The ask handlers are shared with the MCP lane and take their own narrow
   context; the misc context already carries everything they read. *)
let ask_context (ctx : context) arguments : Mcp_tool_runtime_ask.context =
  { Mcp_tool_runtime_ask.config = ctx.config
  ; agent_name = ctx.agent_name
  ; arguments
  }

(* Lane ownership uses the verified Keeper principal. The session name is
   still the attribution for unrelated tools and operator calls. *)
let lane_caller_of (ctx : context) = function
  | Lane_addon_sources.Keeper keeper -> keeper
  | Lane_addon_sources.Operator_configuration
  | Lane_addon_sources.Unauthenticated -> ctx.agent_name

let lane_error_result ~tool_name ~start_time error : Tool_result.result =
  let message = Lane_addon_operation.error_to_string error in
  match error with
  | Lane_addon_operation.Policy_rejected _ ->
    Tool_result.make_err
      ~tool_name
      ~start_time
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      message
  | Lane_addon_operation.Authorization_unread _ ->
    Tool_result.make_err
      ~tool_name
      ~start_time
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_pre_effect
      message
  | Lane_addon_operation.Request_rejected _ ->
    Tool_result.make_err
      ~tool_name ~start_time ~class_:Tool_result.Workflow_rejection message
  | Runtime_failed _ ->
    Tool_result.make_err
      ~tool_name ~start_time ~class_:Tool_result.Runtime_failure message

type lane_read = Lane_updates | Lane_inspect | Lane_slice | Lane_action_status | Lane_evidence

let read_lane ?(lane_access = Lane_addon_sources.Unauthenticated) ~keeper_caller ?judged_keeper
    (ctx : context) read ~name ~args : Tool_result.result * Outside_text_writer.identity list =
  let start = Tool_timing.start () in
  let caller = lane_caller_of ctx lane_access in
  let answered outputs data =
    Tool_result.make_ok ~tool_name:name ~start_time:start ~data (),
    Outside_text_laws.addon_writers outputs in
  let unanswered result = result, Outside_text_laws.addon_writers [] in
  let lane_error error = lane_error_result ~tool_name:name ~start_time:start error in
  (* The rows of one answer can come from any of an installation's outputs, so
     the tool that read them stands for the output. *)
  let runtime operation =
    match Lane_addon_runtime.dispatch_attributed ~caller ~access:lane_access ~keeper_caller
      ~config:ctx.config ~operation args with
    | Ok (data, installations) ->
        answered (List.map (fun installation -> installation, name) installations) data
    | Error error -> unanswered (lane_error error) in
  match read with
  | Lane_updates ->
      (match
         Lane_addon_subscription.handle_attributed ~access:lane_access ~keeper_caller ~config:ctx.config ~caller args with
        | Ok (data, output) -> answered (Option.to_list output) data
        | Error (Lane_addon_subscription.Policy_rejected message) ->
            unanswered (Tool_result.make_err ~tool_name:name ~start_time:start
              ~class_:Tool_result.Policy_rejection
              ~effect_disposition:Tool_result.Proven_pre_effect
              message)
        | Error (Lane_addon_subscription.Authorization_unread message) ->
            unanswered (Tool_result.make_err ~tool_name:name ~start_time:start
              ~class_:Tool_result.Runtime_failure
              ~effect_disposition:Tool_result.Proven_pre_effect
              message)
        | Error (Lane_addon_subscription.Request_rejected message) ->
            unanswered (Tool_result.make_err ~tool_name:name ~start_time:start
              ~class_:Tool_result.Workflow_rejection message))
  | Lane_action_status -> runtime Lane_addon_operation.Action_status
  | Lane_inspect ->
      runtime (match args with
        | `Assoc [] | `Null -> Lane_addon_operation.List_live
        | `Assoc (_ :: _) | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Lane_addon_operation.Inspect)
  | Lane_slice -> runtime Lane_addon_operation.Slice
  | Lane_evidence ->
      let webhook_event_lookup =
        match args with
        | `Assoc fields ->
            let names = List.map fst fields in
            if List.length names <> List.length (List.sort_uniq String.compare names) then
              Some (Error "duplicate or unknown Lane request field")
            else
              let non_null = List.filter (fun (_, v) -> v <> `Null) fields in
              (match List.assoc_opt "webhook_event_id" non_null with
               | Some (`String event_id) when List.length non_null = 1 ->
                   if String.trim event_id = "" then Some (Error "webhook_event_id must be a non-blank string")
                   else Some (Ok event_id)
               | Some (`String _) ->
                   Some (Error "webhook_event_id must be supplied alone without other fields")
               | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
                   Some (Error "webhook_event_id must be a string")
               | None -> None)
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
      in
      (match webhook_event_lookup with
       | Some (Error detail) ->
           unanswered (lane_error (Lane_addon_operation.Request_rejected detail))
       | Some (Ok event_id) ->
           (match Lane_webhook_ingress_store.evidence ~decode:Lane_webhook_wire.payload
             ~config:ctx.config ~access:lane_access ~event_id with
             | Ok (Some (row,data)) -> answered [row.origin.installation_id,row.origin.output_id] data
             | Ok None -> unanswered (lane_error (Lane_addon_operation.Request_rejected "webhook evidence unavailable"))
             | Error (Lane_webhook_ingress_store.Reader_unread as unread) ->
                 unanswered (lane_error (Lane_addon_operation.Authorization_unread
                   (Lane_webhook_ingress_store.body_unread_to_string unread)))
             | Error (Lane_webhook_ingress_store.Receipt_unread _) ->
                 unanswered (lane_error (Lane_addon_operation.Runtime_failed "webhook evidence unavailable")))
       | None ->
           let dispatch_args =
             match args with
             | `Assoc fields ->
                 `Assoc
                   (List.filter
                      (fun (k, v) ->
                        not (String.equal k "webhook_event_id")
                        || (match v with
                            | `Null -> false
                            | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ -> true))
                      fields)
             | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> args
           in
           (* Rows kept as evidence are named by digest, not shown. *)
           (match Lane_addon_runtime.dispatch ~caller ~access:lane_access ~keeper_caller ?judged_keeper ~config:ctx.config ~operation:Lane_addon_operation.Evidence dispatch_args with
        | Ok data ->
            let result = Tool_result.make_ok ~tool_name:name ~start_time:start ~data () in
            (match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              Tool_projection.attach_artifact_manifest
                ~projection:Tool_output.Inline_with_reference
                ~base_path:ctx.config.base_path result) with
             | Ok result -> result
             | Error error ->
                 Tool_result.make_err ~tool_name:name ~start_time:start
                   ~class_:Tool_result.Runtime_failure
                   ~effect_disposition:Tool_result.Effect_outcome_unknown ~data
                   ("Lane evidence result manifest unavailable: " ^ error.message))
        | Error error -> lane_error error), [])

(* The wire name is parsed once and the operations are matched, so an operation
   added to [Tool_schemas_misc.misc_operation] is a compile error here. [None]
   means the name is not this facade's -- the tag dispatcher owns that case. *)
let dispatch ?ask_source_turn_ref ?ask_continuation_channel ?ask_discord_origin ?post_ask_to_slack
    ?post_ask_to_discord ?(lane_access = Lane_addon_sources.Unauthenticated)
    ?(browser_principal=Lane_addon_call_context.Anonymous) ~keeper_caller ?judged_keeper ctx ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  (* An MCP caller's row is written by the MCP call path, which the chat stream
     does not read, so the stored screenshot is named only by the result's
     attachment fields. A Keeper's own runtime names it in its row. *)
  let browser tool=fst (Browser_addon_tools.handle ~config:ctx.config ~access:lane_access
    ~principal:browser_principal
    ~reserved:(List.map (fun (schema:Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas)
    ~keeper_name:(match lane_access with Lane_addon_sources.Keeper name -> Some name
      | Operator_configuration|Unauthenticated -> None)
    ~tool ~tool_name:name ~start_time:start args) in
  let lane_caller = lane_caller_of ctx lane_access in
  let lane_error error = lane_error_result ~tool_name:name ~start_time:start error in
  let lane read = Some (fst (read_lane ~lane_access ~keeper_caller ?judged_keeper ctx read ~name ~args)) in
  match Tool_schemas_misc.misc_operation_of_tool_name name with
  | None -> None
  | Some (Tool_schemas_misc.Misc_lane_declaration_read | Tool_schemas_misc.Misc_lane_declaration_save as operation) ->
      let result = match operation with
        | Tool_schemas_misc.Misc_lane_declaration_read -> Lane_addon_declaration_files.read_declaration ~access:lane_access ~config:ctx.config args
        | Tool_schemas_misc.Misc_lane_declaration_save | Tool_schemas_misc.Misc_lane_updates
        | Tool_schemas_misc.Misc_lane_attach | Tool_schemas_misc.Misc_lane_inspect
        | Tool_schemas_misc.Misc_lane_observe | Tool_schemas_misc.Misc_lane_slice
        | Tool_schemas_misc.Misc_lane_detach | Tool_schemas_misc.Misc_lane_evidence
        | Tool_schemas_misc.Misc_lane_act | Tool_schemas_misc.Misc_lane_action_status
        | Tool_schemas_misc.Misc_ask | Tool_schemas_misc.Misc_ask_status
        | Tool_schemas_misc.Misc_ask_withdraw | Tool_schemas_misc.Misc_config
        | Tool_schemas_misc.Misc_dashboard | Tool_schemas_misc.Misc_gc
        | Tool_schemas_misc.Misc_sandbox_volume_gc
        | Tool_schemas_misc.Misc_sandbox_volume_choose_again
        | Tool_schemas_misc.Misc_sandbox_old_volumes
        | Tool_schemas_misc.Misc_keeper_waiting_inventory | Tool_schemas_misc.Misc_tool_help
        | Tool_schemas_misc.Misc_web_fetch | Tool_schemas_misc.Misc_web_search
        | Tool_schemas_misc.Misc_browser_tabs | Tool_schemas_misc.Misc_browser_read
        | Tool_schemas_misc.Misc_browser_session | Tool_schemas_misc.Misc_browser_goto
        | Tool_schemas_misc.Misc_browser_act | Tool_schemas_misc.Misc_browser_interact
        | Tool_schemas_misc.Misc_msx _
        | Tool_schemas_misc.Misc_candle_balance | Tool_schemas_misc.Misc_candle_catalog
        | Tool_schemas_misc.Misc_candle_purchase | Tool_schemas_misc.Misc_candle_equip
        | Tool_schemas_misc.Misc_candle_gift | Tool_schemas_misc.Misc_dos_load
        | Tool_schemas_misc.Misc_dos_meta | Tool_schemas_misc.Misc_dos_inventory
        | Tool_schemas_misc.Misc_dos_eject | Tool_schemas_misc.Misc_dos_screen
        | Tool_schemas_misc.Misc_dos_step | Tool_schemas_misc.Misc_dos_press
        | Tool_schemas_misc.Misc_dos_click | Tool_schemas_misc.Misc_dos_type
        | Tool_schemas_misc.Misc_dos_peek | Tool_schemas_misc.Misc_play_room
        | Tool_schemas_misc.Misc_dos_pass | Tool_schemas_misc.Misc_dos_save | Tool_schemas_misc.Misc_dos_delete
        | Tool_schemas_misc.Misc_dos_restore | Tool_schemas_misc.Misc_pull_requests -> Lane_addon_declaration_files.save_declaration ~access:lane_access ~config:ctx.config args in
      Some (match result with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error ->
            let class_ = match error.Lane_addon_declaration.code with
              | Io_error -> Tool_result.Runtime_failure
              | Invalid_request | Invalid_declaration | Revision_conflict | Not_found -> Tool_result.Workflow_rejection in
            Tool_result.make_err ~tool_name:name ~start_time:start ~class_
              ~data:(Lane_addon_declaration.error_to_json error) error.message)
  | Some Tool_schemas_misc.Misc_lane_updates -> lane Lane_updates
  | Some (Tool_schemas_misc.Misc_candle_balance | Tool_schemas_misc.Misc_candle_catalog
      | Tool_schemas_misc.Misc_candle_purchase
      | Tool_schemas_misc.Misc_candle_equip
      | Tool_schemas_misc.Misc_candle_gift) -> None
  | Some Tool_schemas_misc.Misc_lane_action_status -> lane Lane_action_status
  | Some Tool_schemas_misc.Misc_lane_act ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ~keeper_caller ~config:ctx.config ~operation:Lane_addon_operation.Act args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_attach ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ~keeper_caller ~config:ctx.config ~operation:Lane_addon_operation.Attach args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_inspect -> lane Lane_inspect
  | Some Tool_schemas_misc.Misc_lane_observe ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ~keeper_caller ~config:ctx.config ~operation:Lane_addon_operation.Observe args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_slice -> lane Lane_slice
  | Some Tool_schemas_misc.Misc_lane_detach ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ~keeper_caller ~config:ctx.config ~operation:Lane_addon_operation.Detach args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_evidence -> lane Lane_evidence
  | Some Tool_schemas_misc.Misc_play_room ->
      let speaker = match lane_access with
        | Lane_addon_sources.Keeper _ -> Play_room.Keeper
        | Operator_configuration | Unauthenticated -> Play_room.Participant in
      Some (match Result.bind (Play_room.parse_action args) (fun action ->
        Play_room_presence.perform_with_change ~base_path:ctx.config.base_path ~who:lane_caller ~speaker action) with
        | Ok (snapshot, change) ->
            (match change with
             | Some change when change.message_committed || change.membership_changed ->
               Workspace_dataset_event.announce (Workspace_dataset_event.Play_room { machine = change.machine })
             | Some _ | None -> ());
            Tool_result.make_ok ~tool_name:name ~start_time:start
              ~data:(Play_room.snapshot_json ~viewer:lane_caller snapshot) ()
        | Error error ->
            let class_ = match error with
              | Play_room.Invalid_request _ | Conflict _ -> Tool_result.Workflow_rejection
              | Unavailable _ -> Tool_result.Runtime_failure in
            Tool_result.make_err ~tool_name:name ~start_time:start ~class_ (Play_room.error_message error))
  | Some Tool_schemas_misc.Misc_config ->
      Some (Tool_misc_introspection.handle_config ~tool_name:name ~start_time:start args)
  | Some Tool_schemas_misc.Misc_dashboard ->
      Some (handle_dashboard ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_keeper_waiting_inventory ->
      Some
        (handle_keeper_waiting_inventory
           ~keeper_caller
           ~tool_name:name
           ~start_time:start
           ctx
           args)
  | Some Tool_schemas_misc.Misc_pull_requests ->
      Some (Tool_pull_requests.handle ~tool_name:name ~start_time:start ~caller:lane_caller args)
  | Some Tool_schemas_misc.Misc_gc ->
      Some (handle_gc ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_sandbox_volume_gc ->
      Some (handle_sandbox_volume_gc ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_sandbox_volume_choose_again ->
      Some (handle_sandbox_volume_choose_again ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_sandbox_old_volumes ->
      Some (handle_sandbox_old_volumes ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_tool_help ->
      Some (handle_tool_help ~schemas:ctx.help_schemas ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_ask ->
      Mcp_tool_runtime_ask.handle_ask ?source_turn_ref:ask_source_turn_ref
        ?continuation_channel:ask_continuation_channel ?discord_origin:ask_discord_origin
        ?post_to_slack:post_ask_to_slack ?post_to_discord:post_ask_to_discord
        ~tool_name:name ~start_time:start (ask_context ctx args)
  | Some Tool_schemas_misc.Misc_ask_status ->
      Mcp_tool_runtime_ask.handle_ask_status ~tool_name:name ~start_time:start
        (ask_context ctx args)
  | Some Tool_schemas_misc.Misc_ask_withdraw ->
      Mcp_tool_runtime_ask.handle_ask_withdraw ~tool_name:name ~start_time:start
        (ask_context ctx args)
  | Some Tool_schemas_misc.Misc_web_search ->
      Some (handle_web_search ~lane_access ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_web_fetch ->
      Some (handle_web_fetch ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_browser_tabs ->
      Some (browser Browser_capabilities.Tabs)
  | Some Tool_schemas_misc.Misc_browser_read ->
      Some (browser Browser_capabilities.Read)
  | Some Tool_schemas_misc.Misc_browser_session ->
      Some (browser Browser_capabilities.Session)
  | Some Tool_schemas_misc.Misc_browser_interact ->
      Some (browser Browser_capabilities.Interact)
  | Some Tool_schemas_misc.Misc_browser_goto ->
      Some (browser Browser_capabilities.Goto)
  | Some Tool_schemas_misc.Misc_browser_act ->
      Some (browser Browser_capabilities.Act)
  | Some (Tool_schemas_misc.Misc_msx _)
  | Some Tool_schemas_misc.Misc_dos_load
  | Some Tool_schemas_misc.Misc_dos_meta
  | Some Tool_schemas_misc.Misc_dos_inventory
  | Some Tool_schemas_misc.Misc_dos_eject
  | Some Tool_schemas_misc.Misc_dos_screen
  | Some Tool_schemas_misc.Misc_dos_step
  | Some Tool_schemas_misc.Misc_dos_pass
  | Some Tool_schemas_misc.Misc_dos_press
  | Some Tool_schemas_misc.Misc_dos_click
  | Some Tool_schemas_misc.Misc_dos_type
  | Some Tool_schemas_misc.Misc_dos_peek
  | Some (Tool_schemas_misc.Misc_dos_save | Tool_schemas_misc.Misc_dos_delete)
  | Some Tool_schemas_misc.Misc_dos_restore -> None

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

(* Registration walks the same list [dispatch] matches, so this facade can no
   longer register a name it does not route. It used to register the whole
   [Tool_schemas_misc.schemas] list: masc_broadcast, masc_messages, masc_start
   and the three masc_plan_* names went in under [Mod_misc] with no route here,
   and answered correctly only because Tool_plan and Mcp_tool_runtime link later
   and overwrite the tag. *)
let () =
  Tool_schemas_misc.misc_operations
  |> List.iter (fun operation ->
       match Tool_schemas_misc.misc_registered_schema operation with
       | None -> ()
       | Some (schema : Masc_domain.tool_schema) ->
         Tool_spec.register
           (Tool_spec.of_catalog
              ~name:(Tool_schemas_misc.misc_tool_name operation)
              ~description:schema.description
              ~module_tag:Tool_dispatch.Mod_misc
              ~input_schema:schema.input_schema
              ~handler_binding:Tag_dispatch))
let with_web_search_simulation_for_test ~outcomes f =
  Tool_misc_web_search.with_simulated_search_for_test ~outcomes f

let with_web_fetch_http_get_for_test http_get f =
  Tool_misc_web_fetch.with_http_get_for_test http_get f
