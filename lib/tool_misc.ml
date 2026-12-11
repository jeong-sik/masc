(** Tool_misc — Miscellaneous operations (facade).

    Dispatches config introspection and tool inventory helpers to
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
   - [Workspace.gc] / [Dashboard.generate] assume success or raise.
   - The volume reclamation and the connector binding handlers map their
     backends' typed errors to [Runtime_failure], [Dependency_unavailable],
     [Policy_rejection] or [Workflow_rejection] at each construction site. *)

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

(* The operator's connector binding: the change the dashboard makes through
   POST /api/v1/gate/connector/bind and unbind, made by the same
   [Gate_connector_binding_change]. [connector] names the connector; the
   other arguments are the route's body. The catalog holds both tools at
   CanAdmin and judges the Keeper [keeper_name] names before this runs.

   Connectors are registered where the server assembles its HTTP routes, so a
   process that runs no gateway (masc-stdio) has none; the refusal lists what
   this process has. *)
let gate_connector_field = "connector"
let gate_keeper_field = "keeper_name"

let registered_connector_ids () =
  Channel_gate_connector.all ()
  |> List.map (fun (module C : Channel_gate_connector.S) -> C.connector_id)
  |> List.sort String.compare

let refused_before_effect ~tool_name ~start_time ~class_ message =
  Tool_result.make_err
    ~tool_name
    ~start_time
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
    message

let with_gate_connector ~tool_name ~start_time args run =
  let refuse = refused_before_effect ~tool_name ~start_time ~class_:Tool_result.Policy_rejection in
  match args with
  | `Assoc fields ->
    (match List.assoc_opt gate_connector_field fields with
     | None | Some `Null -> refuse "connector is required"
     | Some (`String name) when String.trim name = "" -> refuse "connector is required"
     | Some (`String name) ->
       let name = String.trim name in
       (match Channel_gate_connector.find name with
        | None ->
          let registered =
            match registered_connector_ids () with
            | [] -> "none in this process"
            | ids -> String.concat ", " ids
          in
          refuse (Printf.sprintf "unknown connector: %s (registered: %s)" name registered)
        | Some connector ->
          run connector (`Assoc (List.remove_assoc gate_connector_field fields)))
     | Some _ -> refuse "connector must be a string")
  | _ -> refuse "arguments must be an object"

let handle_gate_connector_bind ~tool_name ~start_time (ctx : context) args =
  with_gate_connector ~tool_name ~start_time args (fun connector body ->
    let refuse = refused_before_effect ~tool_name ~start_time in
    match
      Gate_connector_binding_change.bind
        ~config:ctx.config ~actor_name:ctx.agent_name connector body
    with
    | Ok data -> Tool_result.make_ok ~tool_name ~start_time ~data ()
    | Error (Gate_connector_binding_change.Bind_invalid message) ->
      refuse ~class_:Tool_result.Policy_rejection message
    | Error (Gate_connector_binding_change.Bind_unknown_keeper keeper_name) ->
      refuse ~class_:Tool_result.Policy_rejection ("unknown keeper: " ^ keeper_name)
    | Error (Gate_connector_binding_change.Bind_keeper_unreadable detail) ->
      refuse ~class_:Tool_result.Dependency_unavailable detail
    | Error (Gate_connector_binding_change.Bind_failed detail) ->
      Tool_result.runtime_err ~tool_name ~start_time detail)

(* The route also removes a row whoever owns it when the body names no
   Keeper. The tool always names the owner, so the Keeper whose row goes is
   the one the catalog judged. *)
let handle_gate_connector_unbind ~tool_name ~start_time (ctx : context) args =
  with_gate_connector ~tool_name ~start_time args (fun connector body ->
    let refuse = refused_before_effect ~tool_name ~start_time in
    match Option.map String.trim (get_string_opt body gate_keeper_field) with
    | None | Some "" ->
      refuse
        ~class_:Tool_result.Policy_rejection
        "keeper_name is required: the row is removed only while that Keeper owns it"
    | Some _ ->
    match Gate_connector_binding_change.unbind ~actor_name:ctx.agent_name connector body with
    | Ok data -> Tool_result.make_ok ~tool_name ~start_time ~data ()
    | Error (Gate_connector_binding_change.Unbind_invalid message) ->
      refuse ~class_:Tool_result.Policy_rejection message
    | Error Gate_connector_binding_change.Unbind_not_found ->
      refuse ~class_:Tool_result.Workflow_rejection "binding not found"
    | Error Gate_connector_binding_change.Unbind_owner_changed ->
      refuse
        ~class_:Tool_result.Workflow_rejection
        "binding changed: the row belongs to another Keeper"
    | Error (Gate_connector_binding_change.Unbind_failed detail) ->
      Tool_result.runtime_err ~tool_name ~start_time detail)

let handle_keeper_waiting_inventory ~tool_name ~start_time ctx args : Tool_result.result =
  match expect_no_args ~tool_name ~start_time args with
  | Error result -> result
  | Ok () ->
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(Server_keeper_waiting_inventory.dashboard_json ctx.config)
        ()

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
   the typed result straight through. *)
let handle_web_search ~lane_access ~tool_name ~start_time ctx args : Tool_result.result =
  Tool_misc_web_enrichment.handle
    ~base_path:ctx.config.Workspace_utils.base_path
    ~host:(Lane_addon_sources.host_account_for lane_access Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args

let handle_web_fetch ~tool_name ~start_time ctx args : Tool_result.result =
  Tool_misc_web_fetch.handle
    ~base_path:ctx.config.Workspace_utils.base_path
    ~tool_name
    ~start_time
    args

(* ================================================================ *)
(* Public re-exports from sub-modules                               *)
(* ================================================================ *)

let tool_inventory_json ctx ~include_hidden =
  Tool_misc_introspection.tool_inventory_json ctx ~include_hidden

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

(* The wire name is parsed once and the operations are matched, so an operation
   added to [Tool_schemas_misc.misc_operation] is a compile error here. [None]
   means the name is not this facade's -- the tag dispatcher owns that case. *)
let dispatch ?ask_source_turn_ref ?(lane_access = Lane_addon_sources.Unauthenticated)
    ?(browser_principal=Lane_addon_call_context.Anonymous) ?keeper_caller ?judged_keeper ctx ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  let browser tool=Browser_addon_tools.handle ~config:ctx.config ~access:lane_access
    ~principal:browser_principal
    ~reserved:(List.map (fun (schema:Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas)
    ~keeper_name:(match lane_access with Lane_addon_sources.Keeper name -> Some name
      | Operator_configuration|Unauthenticated -> None)
    ~tool ~tool_name:name ~start_time:start args in
  (* Lane ownership uses the verified Keeper principal. The session name is
     still the attribution for unrelated tools and operator calls. *)
  let lane_caller = match lane_access with
    | Lane_addon_sources.Keeper keeper -> keeper
    | Lane_addon_sources.Operator_configuration
    | Lane_addon_sources.Unauthenticated -> ctx.agent_name in
  let lane_error error =
    let message = Lane_addon_runtime.error_to_string error in
    match error with
    | Lane_addon_runtime.Policy_rejected _ ->
      Tool_result.make_err
        ~tool_name:name
        ~start_time:start
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        message
    | Lane_addon_runtime.Request_rejected _ ->
      Tool_result.make_err
        ~tool_name:name ~start_time:start ~class_:Tool_result.Workflow_rejection message
    | Runtime_failed _ ->
      Tool_result.make_err
        ~tool_name:name ~start_time:start ~class_:Tool_result.Runtime_failure message
  in
  match Tool_schemas_misc.misc_operation_of_tool_name name with
  | None -> None
  | Some (Tool_schemas_misc.Misc_lane_declaration_read | Tool_schemas_misc.Misc_lane_declaration_save as operation) ->
      let result = match operation with
        | Tool_schemas_misc.Misc_lane_declaration_read -> Lane_addon_runtime.read_declaration ~access:lane_access ~config:ctx.config args
        | Tool_schemas_misc.Misc_lane_declaration_save | Tool_schemas_misc.Misc_lane_updates
        | Tool_schemas_misc.Misc_lane_attach | Tool_schemas_misc.Misc_lane_inspect
        | Tool_schemas_misc.Misc_lane_observe | Tool_schemas_misc.Misc_lane_slice
        | Tool_schemas_misc.Misc_lane_detach | Tool_schemas_misc.Misc_lane_evidence
        | Tool_schemas_misc.Misc_lane_act | Tool_schemas_misc.Misc_lane_action_status
        | Tool_schemas_misc.Misc_ask | Tool_schemas_misc.Misc_ask_status
        | Tool_schemas_misc.Misc_ask_withdraw | Tool_schemas_misc.Misc_config
        | Tool_schemas_misc.Misc_dashboard | Tool_schemas_misc.Misc_gc
        | Tool_schemas_misc.Misc_sandbox_volume_gc
        | Tool_schemas_misc.Misc_gate_connector_bind
        | Tool_schemas_misc.Misc_gate_connector_unbind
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
        | Tool_schemas_misc.Misc_dos_pass | Tool_schemas_misc.Misc_dos_save
        | Tool_schemas_misc.Misc_dos_restore | Tool_schemas_misc.Misc_pull_requests -> Lane_addon_runtime.save_declaration ~access:lane_access ~config:ctx.config args in
      Some (match result with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error ->
            let class_ = match error.Lane_addon_declaration.code with
              | Io_error -> Tool_result.Runtime_failure
              | Invalid_request | Invalid_declaration | Revision_conflict | Not_found -> Tool_result.Workflow_rejection in
            Tool_result.make_err ~tool_name:name ~start_time:start ~class_
              ~data:(Lane_addon_declaration.error_to_json error) error.message)
  | Some Tool_schemas_misc.Misc_lane_updates ->
      Some (match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Lane_addon_subscription.handle ~access:lane_access ?keeper_caller ~config:ctx.config ~caller:lane_caller args) with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error message when Auth_gate.is_keeper_policy_message message ->
            Tool_result.make_err ~tool_name:name ~start_time:start
              ~class_:Tool_result.Policy_rejection
              ~effect_disposition:Tool_result.Proven_pre_effect
              message
        | Error message -> Tool_result.make_err ~tool_name:name ~start_time:start
            ~class_:Tool_result.Workflow_rejection message)
  | Some (Tool_schemas_misc.Misc_candle_balance | Tool_schemas_misc.Misc_candle_catalog
      | Tool_schemas_misc.Misc_candle_purchase
      | Tool_schemas_misc.Misc_candle_equip
      | Tool_schemas_misc.Misc_candle_gift) -> None
  | Some Tool_schemas_misc.Misc_lane_action_status ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Action_status args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_act ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Act args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_attach ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Attach args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_inspect ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Inspect args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_observe ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Observe args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_slice ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Slice args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_detach ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ~config:ctx.config ~operation:Lane_addon_runtime.Detach args with
        | Ok data -> Tool_result.make_ok ~tool_name:name ~start_time:start ~data ()
        | Error error -> lane_error error)
  | Some Tool_schemas_misc.Misc_lane_evidence ->
      Some (match Lane_addon_runtime.dispatch ~caller:lane_caller ~access:lane_access ?keeper_caller ?judged_keeper ~config:ctx.config ~operation:Lane_addon_runtime.Evidence args with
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
        | Error error -> lane_error error)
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
      Some (handle_keeper_waiting_inventory ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_pull_requests ->
      Some (Tool_pull_requests.handle ~tool_name:name ~start_time:start ~caller:lane_caller args)
  | Some Tool_schemas_misc.Misc_gc ->
      Some (handle_gc ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_sandbox_volume_gc ->
      Some (handle_sandbox_volume_gc ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_gate_connector_bind ->
      Some (handle_gate_connector_bind ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_gate_connector_unbind ->
      Some (handle_gate_connector_unbind ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_tool_help ->
      Some (handle_tool_help ~schemas:ctx.help_schemas ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Misc_ask ->
      Mcp_tool_runtime_ask.handle_ask ?source_turn_ref:ask_source_turn_ref ~tool_name:name ~start_time:start
        (ask_context ctx args)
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
  | Some Tool_schemas_misc.Misc_dos_save
  | Some Tool_schemas_misc.Misc_dos_restore -> None

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

let is_read_only = function
  | Tool_schemas_misc.Misc_lane_declaration_read -> true
  | Tool_schemas_misc.Misc_lane_declaration_save
  | Tool_schemas_misc.Misc_candle_balance
  | Tool_schemas_misc.Misc_candle_purchase
  | Tool_schemas_misc.Misc_candle_equip
  | Tool_schemas_misc.Misc_candle_gift
  | Tool_schemas_misc.Misc_play_room
  | Tool_schemas_misc.Misc_lane_updates -> false
  | Tool_schemas_misc.Misc_lane_action_status
  | Tool_schemas_misc.Misc_lane_inspect
  | Tool_schemas_misc.Misc_lane_slice -> true
  | Tool_schemas_misc.Misc_lane_act
  | Tool_schemas_misc.Misc_lane_attach
  | Tool_schemas_misc.Misc_lane_observe
  | Tool_schemas_misc.Misc_lane_detach
  | Tool_schemas_misc.Misc_lane_evidence -> false
  | Tool_schemas_misc.Misc_dashboard
  | Tool_schemas_misc.Misc_keeper_waiting_inventory
  | Tool_schemas_misc.Misc_tool_help
  | Tool_schemas_misc.Misc_candle_catalog
  (* Reads the stored snapshot of the open pull requests; nothing is written
     and GitHub is not called. *)
  | Tool_schemas_misc.Misc_pull_requests
  (* Read-back only: records nothing, matching the descriptor's readonly flag
     and the MCP lane's runtime_tool_policy. *)
  | Tool_schemas_misc.Misc_ask_status -> true
  | Tool_schemas_misc.Misc_msx tool -> Msx_tool.reads_only tool
  (* Browser readers change nothing in the browser; the verb set in
     Browser_lane is this classification's source of truth. *)
  | Tool_schemas_misc.Misc_browser_tabs
  | Tool_schemas_misc.Misc_browser_read
  (* Reads the machine without moving its time. *)
  | Tool_schemas_misc.Misc_dos_screen -> true
  (* RAM introspection reads memory and moves nothing. *)
  | Tool_schemas_misc.Misc_dos_peek ->
    true
  | Tool_schemas_misc.Misc_dos_meta
  | Tool_schemas_misc.Misc_dos_inventory -> true
  (* Booting, ejecting, pressing and typing change the shared machine. *)
  | Tool_schemas_misc.Misc_dos_load
  | Tool_schemas_misc.Misc_dos_eject
  | Tool_schemas_misc.Misc_dos_pass
  | Tool_schemas_misc.Misc_dos_press
  | Tool_schemas_misc.Misc_dos_click
  | Tool_schemas_misc.Misc_dos_type
  | Tool_schemas_misc.Misc_dos_step
  (* Saving writes a named slot; restoring replaces the shared machine. *)
  | Tool_schemas_misc.Misc_dos_save
  | Tool_schemas_misc.Misc_dos_restore
  (* Binding a Goal to an ego Space changes which browser later calls use. *)
  | Tool_schemas_misc.Misc_browser_session
  | Tool_schemas_misc.Misc_ask
  | Tool_schemas_misc.Misc_ask_withdraw
  | Tool_schemas_misc.Misc_config
  | Tool_schemas_misc.Misc_gc
  | (* Volume reclamation deletes volumes when asked to execute; the
       report-only call is folded into the same classification. *)
    Tool_schemas_misc.Misc_sandbox_volume_gc
  (* A binding decides which Keeper receives a channel's messages. *)
  | Tool_schemas_misc.Misc_gate_connector_bind
  | Tool_schemas_misc.Misc_gate_connector_unbind
  | (* A navigation reaches the web from a keeper-owned profile — the same
       classification the web fetch carries. *)
    Tool_schemas_misc.Misc_browser_goto
  | Tool_schemas_misc.Misc_browser_act
  | Tool_schemas_misc.Misc_browser_interact
  | Tool_schemas_misc.Misc_web_fetch
  | Tool_schemas_misc.Misc_web_search -> false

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
           (Tool_spec.create
              ~name:(Tool_schemas_misc.misc_tool_name operation)
              ~description:schema.description
              ~module_tag:Tool_dispatch.Mod_misc
              ~input_schema:schema.input_schema
              ~handler_binding:Tag_dispatch
              ~is_read_only:(is_read_only operation)
              ()))
let with_web_search_simulation_for_test ~outcomes f =
  Tool_misc_web_search.with_simulated_search_for_test ~outcomes f

let with_web_fetch_http_get_for_test http_get f =
  Tool_misc_web_fetch.with_http_get_for_test http_get f
