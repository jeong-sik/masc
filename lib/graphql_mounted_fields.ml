module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Runtime observables                                                       *)
(* ------------------------------------------------------------------------- *)

let runtime_observables_field =
  Graphql_runtime_observables.make_field ~read:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"runtimeObservables" with
    | Error msg -> Error msg
    | Ok _ -> Ok (Otel_runtime_observables.store_observations ()))

(* A hearth is a Board topic; the count is the posts of it the caller may read.
   A Service or a Player is refused, and a caller without a Board reader gets an error instead of
   the Board read as anyone. *)
let board_hearth_typ =
  Schema.obj "BoardHearth"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _) : string * int) -> name)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, count) : string * int) -> count)
      ]

let read_board_hearths (live : Graphql_request_context.live_ctx) =
  if not (Auth_gate.is_human_member live.Graphql_request_context.caller) then
    Error
      (Gql_field_error.Forbidden
         "member access requires an active workspace member")
  else
    match live.Graphql_request_context.board_reader with
    | None -> Error (Gql_field_error.Failed "Board reader is not configured")
    | Some reader ->
        Ok
          (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               Board_dispatch.list_hearths ~reader ()))

let tool_series_types = Graphql_tool_series.make ()

let patchbay_read_access_of_live (live : Graphql_request_context.live_ctx) : Lane_addon_sources.access =
  Patchbay_caller.read_access live.Graphql_request_context.caller

let patchbay_caller_of_live (live : Graphql_request_context.live_ctx) : Patchbay_toml.caller =
  Patchbay_caller.writer live.Graphql_request_context.caller

(* Only an active OAuth owner can repair the path for a current guest. *)
let guest_keepers_of_live (live : Graphql_request_context.live_ctx) =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access
  | Runtime_account_access.No_keeper_access -> []
  | Runtime_account_access.Multi_account_zone zone -> (
      match Authz_zone.read zone with
      | Error (_ : Authz_zone.uncertain) -> []
      | Ok trusted ->
          let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          let installation engine =
            let keeper_name = Authz_types.Engine_name.to_string engine in
            match Slack_apps.open_keeper_bot ~keeper_name with
            | Some (bot, _) -> Some (bot.bot_app_id, bot.team_id)
            | None -> None
          in
          Authz_slack_guest.current_keepers trusted ~principal:live.Graphql_request_context.caller.principal ~installation
          |> List.map Authz_types.Engine_name.to_string
          |> List.filter (fun keeper ->
                 Keeper_access.check ~state
                   ~caller:(Keeper_access.Caller live.Graphql_request_context.caller)
                   ~scope:Keeper_access_scope.Private_mutate ~keeper))

let patchbay_query_fields, patchbay_mutation_fields =
  Graphql_patchbay.make_fields
    ~authorize_read:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            patchbay_read_access_of_live live,
            Keeper_access.Caller live.Graphql_request_context.caller,
            guest_keepers_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbay"))
    ~authorize_patch_write:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            patchbay_caller_of_live live,
            patchbay_read_access_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"savePatch"))
    ~authorize_patch_delete:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, patchbay_caller_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"deletePatch"))
    ~authorize_group_write:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"saveKeeperGroup"))
    ~authorize_group_delete:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"deleteKeeperGroup"))
    ~authorize_check_harness_upload:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"uploadCheckHarness"))
    ~authorize_check_run_cancel:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"cancelCheckRun"))
    ~authorize_keeper_group_assign:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"setKeeperGroup"))
    ~authorize_cover_generate:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field:"generateLaneCover"))
    ~authorize_dock:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            patchbay_read_access_of_live live,
            patchbay_caller_of_live live,
            Keeper_access.Caller live.Graphql_request_context.caller ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDock"))
    ~authorize_dock_targets:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            patchbay_read_access_of_live live,
            patchbay_caller_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDockTargets"))
    ~authorize_draft:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, patchbay_read_access_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDraft"))
    ~authorize_reseat:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, patchbay_read_access_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayReseat"))
    ~authorize_cable_passages:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, patchbay_read_access_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayCablePassages"))

(* Each asked name is judged by the caller's per-Keeper read right, as
   [visible_keeper_tool_approval_modes] judges its rows. The judge runs on the
   request fiber; only the store read goes to the I/O pool. *)
let keeper_identity_connections_field =
  Graphql_keeper_identity_connections.make_field
    ~read:(fun ctx ~keepers ->
      match
        Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"keeperIdentityConnections"
      with
      | Error msg -> Error msg
      | Ok live ->
          (match live.Graphql_request_context.reads_keeper with
           | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
           | Some reads_keeper ->
               (* The judge comes first, as in [read_readable_keeper]: a name
                  the caller may not read gets no row and no word about its
                  shape. A readable name becomes a path segment of the store,
                  so it has to be a Keeper name. *)
               let readable = List.filter reads_keeper keepers in
               (match
                  List.find_opt
                    (fun keeper -> not (Keeper_config.validate_name keeper))
                    readable
                with
                | Some invalid ->
                    Error
                      (Gql_field_error.Failed
                         (Keeper_config.invalid_name_error invalid))
                | None ->
                    let base_path = live.Graphql_request_context.workspace_config.base_path in
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        Graphql_keeper_identity_connections.read ~base_path
                          ~keepers:readable
                        |> Result.map_error Gql_field_error.failed))))

(* Each row is judged by the caller's per-Keeper read right, as
   [keeper_identity_connections_field] judges its names. The file read hops to
   a system thread inside [Lane_addon_subscription.configured]; the judge runs
   on the request fiber. *)
let keeper_addon_subscriptions_field =
  Graphql_keeper_addon_subscriptions.make_field ~read:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"keeperAddonSubscriptions" with
    | Error msg -> Error msg
    | Ok live ->
        (match live.Graphql_request_context.reads_keeper with
         | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
         | Some reads_keeper ->
             Graphql_keeper_addon_subscriptions.read
               ~config:live.Graphql_request_context.workspace_config ~reads_keeper
             |> Result.map_error Gql_field_error.failed))

let dashboard_shell_field =
  Graphql_dashboard_shell.make_field ~authorize:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"dashboardShell" with
    | Error msg -> Error msg
    | Ok live -> Ok live.Graphql_request_context.workspace_config)

let host_disk_field =
  Graphql_host_disk.make_field ~authorize:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"hostDisk" with
    | Error msg -> Error msg
    | Ok live -> Ok live.Graphql_request_context.workspace_config)

let keeper_cleanup_field =
  Graphql_keeper_cleanup.make_field ~authorize:(fun ctx ->
    Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"keeperCleanup" |> Result.map ignore)

let shared_storage_field =
  Graphql_shared_storage.make_field ~read:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"sharedStorage" with
    | Error msg -> Error msg
    | Ok live ->
        let reads_keeper = Option.value live.Graphql_request_context.reads_keeper ~default:(Fun.const false) in
        let base_path = live.Graphql_request_context.workspace_config.base_path in
        Keeper_storage.inspect ~base_path ~reads_keeper
        |> Result.map (fun folders -> base_path, folders)
        |> Result.map_error (fun e ->
               Gql_field_error.Failed (Keeper_storage.error_message e)))

let storage_candidate_fields, storage_mutation_fields =
  Graphql_shared_storage.make_grant_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_shared_storage.config = live.Graphql_request_context.workspace_config
          ; reads_keeper = live.Graphql_request_context.reads_keeper
          ; actor = Auth_gate.actor_of_principal live.Graphql_request_context.caller.Auth_gate.principal
          })

let web_push_query_fields, web_push_mutation_fields =
  Graphql_web_push.make_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_web_push.dir =
              Filename.concat (Workspace.masc_dir live.Graphql_request_context.workspace_config)
                Web_push_file.dir_name
          ; caller = live.Graphql_request_context.caller.Auth_gate.principal
          })

(* The check of a Board field of [Query] or [Mutation]: its permission row,
   then the active workspace member, then the Board reader. A Board Node takes
   the check of its root (RFC every-entity-is-a-node §3.1 point 2). *)
let authorize_board ~parent ctx ~field =
  match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
  | Error msg -> Error msg
  | Ok live ->
      if not (Auth_gate.is_human_member live.Graphql_request_context.caller) then
        Error
          (Gql_field_error.Forbidden
             "member access requires an active workspace member")
      else
        match live.Graphql_request_context.board_reader with
        | None -> Error (Gql_field_error.Failed "Board reader is not configured")
        | Some reader ->
            Ok
              { Graphql_board.base_path = live.Graphql_request_context.workspace_config.base_path
              ; reader
              ; actor =
                  Auth_gate.actor_of_principal
                    live.Graphql_request_context.caller.Auth_gate.principal
              ; charge = Graphql_request_context.consume_entity_edge_budget live
              }

let board_bundle =
  Graphql_board.make_bundle ~authorize:(authorize_board ~parent:"Query")
    ~page_info_typ:Graphql_connections.page_info_typ

(* A Board mutation answers with the post or comment it changed, so its caller
   is also one who may read the Board. Whether they may read that post is asked
   by each mutation. *)
let board_mutation_fields =
  Graphql_board_mutations.make_fields board_bundle ~authorize:(fun ctx ~field ->
      match authorize_board ~parent:"Query" ctx ~field:"boardPost" with
      | Error _ as refused -> refused
      | Ok _ -> authorize_board ~parent:"Mutation" ctx ~field)

(* A row shows one Keeper's memory next to the post it was read from, so the
   caller needs both rights: to read that Keeper and to read that post. *)
let board_post_memories_field =
  Graphql_board_post_memories.make_field ~read:(fun ctx ->
    let field = "boardPostMemories" in
    match
      ( Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field
      , authorize_board ~parent:"Query" ctx ~field )
    with
    | Error msg, _ | _, Error msg -> Error msg
    | Ok live, Ok { Graphql_board.base_path; reader; _ } ->
        (match live.Graphql_request_context.reads_keeper with
         | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
         | Some reads_keeper ->
             (* Decodes the memory snapshot of every Keeper the caller may read. *)
             Domain_pool_ref.submit_cpu_or_inline
               ~name:"Graphql_api.board_post_memories" (fun () ->
                 Graphql_board_post_memories.read ~base_path ~reads_keeper ~reader)
             |> Result.map_error Gql_field_error.failed))

let make_board_node_entry node_type ~load typ =
  {
    typ;
    Graphql_nodes.as_node = Schema.add_type Graphql_nodes.node_typ typ;
    Graphql_nodes.authorize =
      (fun ctx ->
        authorize_board ~parent:"Query" ctx
          ~field:(Graphql_field_permissions.node_root_field node_type));
    load;
  }

let board_post_node =
  make_board_node_entry Graphql_node_ref.Board_post_node
    ~load:Graphql_board.load_post board_bundle.post_typ

let board_comment_node =
  make_board_node_entry Graphql_node_ref.Board_comment_node
    ~load:Graphql_board.load_comment board_bundle.comment_typ

let board_sub_board_node =
  make_board_node_entry Graphql_node_ref.Board_sub_board_node
    ~load:Graphql_board.load_sub_board board_bundle.sub_board_typ

(* Queries reach an attachment through a Board post or comment, so its type
   check is theirs. The attachment itself is then judged as its HTTP route
   judges it. *)
let authorize_attachment ctx =
  let field = Graphql_field_permissions.node_root_field Graphql_node_ref.Attachment_node in
  match
    ( Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field
    , authorize_board ~parent:"Query" ctx ~field )
  with
  | Error msg, _ | _, Error msg -> Error msg
  | Ok live, Ok { Graphql_board.base_path; _ } -> (
      match live.Graphql_request_context.reads_attachment with
      | None ->
          Error (Gql_field_error.Failed "Attachment access is not configured")
      | Some reads_attachment ->
          Ok
            { Graphql_board.store = Attachment_store.create ~base_path
            ; reads_attachment
            })

let attachment_node =
  {
    Graphql_nodes.typ = board_bundle.attachment_typ;
    as_node = Schema.add_type Graphql_nodes.node_typ board_bundle.attachment_typ;
    authorize = authorize_attachment;
    load = Graphql_board.load_attachment;
  }

let authorize_gate ctx ~parent ~field =
  match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
  | Error msg -> Error msg
  | Ok live ->
      Ok
        { Graphql_gate.config = live.Graphql_request_context.workspace_config
        ; reads_keeper = live.Graphql_request_context.reads_keeper
        ; answers_keeper = Graphql_field_permissions.caller_answers_keeper live
        }

let gate_bundle = Graphql_gate.make_bundle ~authorize:authorize_gate ~keeper:Graphql_entity_graph.keeper_edge

let keeper_ask_node =
  {
    Graphql_nodes.typ = gate_bundle.keeper_ask_typ;
    as_node = Schema.add_type Graphql_nodes.node_typ gate_bundle.keeper_ask_typ;
    authorize =
      (fun ctx ->
        authorize_gate ctx ~parent:"Query"
          ~field:(Graphql_field_permissions.node_root_field Graphql_node_ref.Keeper_ask_node));
    load = Graphql_gate.load_keeper_ask;
  }

let authorize_published_artifacts ctx ~parent ~field =
  Result.map
    (fun (live : Graphql_request_context.live_ctx) ->
      { Graphql_published_artifacts.config = live.Graphql_request_context.workspace_config
      ; caller = live.Graphql_request_context.caller
      })
    (Graphql_field_permissions.authorize_entry ctx ~parent ~field)

let published_artifacts_bundle =
  Graphql_published_artifacts.make_bundle
    ~authorize:authorize_published_artifacts

let published_artifact_node =
  let typ = published_artifacts_bundle.artifact_typ in
  {
    typ;
    Graphql_nodes.as_node = Schema.add_type Graphql_nodes.node_typ typ;
    Graphql_nodes.authorize =
      (fun ctx ->
        let field = Graphql_field_permissions.node_root_field Graphql_node_ref.Published_artifact_node in
        Result.bind (authorize_published_artifacts ctx ~parent:"Query" ~field)
          (fun auth ->
            Result.map (fun () -> auth)
              (Graphql_published_artifacts.require_human_member auth)));
    Graphql_nodes.load = Graphql_published_artifacts.load_published_artifact;
  }

(* [CanAdmin] is what the resolve route asks first. It then asks
   [Keeper_access.gate_decider] of the Keeper, and so does each original input
   here. A caller without [CanAdmin] is judged Keeper by Keeper, as
   [visible_keeper_tool_approvals] judges its waits. *)
let dashboard_gate_fields =
  Graphql_dashboard_gate.make_fields ~keeper:Graphql_entity_graph.keeper_edge
    ~authorize:(fun ctx ~parent ~field ->
      let ( let* ) = Result.bind in
      let* live = Graphql_field_permissions.authorize_entry ctx ~parent ~field in
      let* reader =
        match Auth_gate.holds live.Graphql_request_context.caller Masc_domain.CanAdmin, live.Graphql_request_context.reads_keeper with
        | Ok _, _ ->
            let decides keeper =
              match live.Graphql_request_context.authz_state with
              | None -> false
              | Some state ->
                  Option.is_some
                    (Keeper_access.gate_decider ~state ~caller:live.Graphql_request_context.caller ~keeper)
            in
            Ok (Graphql_dashboard_gate.Decides_requests { decides })
        | Error _, Some reads_keeper -> Ok (Graphql_dashboard_gate.Reads_keepers reads_keeper)
        | Error _, None ->
            Error (Gql_field_error.Failed "Keeper read judge is not configured")
      in
      Ok { Graphql_dashboard_gate.config = live.Graphql_request_context.workspace_config; reader })

let keepers_query_fields =
  Graphql_keepers.make_fields
    ~roster_page_typ:Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_keeper_roster_page_typ
    ~authorize:(fun ctx ~parent ~field ->
      Result.map Graphql_request_context.keepers_reader (Graphql_field_permissions.authorize_entry ctx ~parent ~field))

let sandboxes_query_fields =
  Graphql_sandboxes.make_fields ~tool_series_stat_typ:tool_series_types.stat
    ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_sandboxes.fleet = live.Graphql_request_context.sandbox_request
          ; caller = live.Graphql_request_context.caller
          ; authz_state = live.Graphql_request_context.authz_state
          })

let candle_query_fields =
  Graphql_candle.make_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live -> Ok live.Graphql_request_context.candle_request)

let runtime_tools_usage_query_fields =
  Graphql_runtime_tools_usage.make_fields
    ~window_kind_typ:Graphql_accounts.usage_window_kind_typ
    ~window_kind_of:Graphql_accounts.usage_window_kind_of
    ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_runtime_tools_usage.request = Lazy.force live.Graphql_request_context.runtime_tools_usage_request
          ; caller = live.Graphql_request_context.caller
          ; authz_state = live.Graphql_request_context.authz_state
          })


let logs_and_keeper_memory_query_fields =
  Graphql_logs_and_keeper_memory.make_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_logs_and_keeper_memory.config = live.Graphql_request_context.workspace_config
          ; caller = live.Graphql_request_context.caller
          ; reads_keeper = live.Graphql_request_context.reads_keeper
          ; authz_state = live.Graphql_request_context.authz_state
          })

let ops_core_query_fields =
  Graphql_ops_core.make_fields
    ~authorize:(fun ctx ~parent ~field ->
      match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_ops_core.config = live.Graphql_request_context.workspace_config
            ; operator_id =
                Auth_gate.actor_of_principal live.Graphql_request_context.caller.Auth_gate.principal
            ; reads_keeper = live.Graphql_request_context.reads_keeper
            })
    ~goal_typ:Graphql_entity_graph.goal_typ ~task_typ:Graphql_entity_graph.task_typ ~goal_store_unavailable_typ:Graphql_planning.goal_store_unavailable_typ

let authorize_lane_addons ctx ~parent ~field =
  match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
  | Error msg -> Error msg
  | Ok live ->
      Ok
        { Graphql_lane_addons.request = live.Graphql_request_context.lane_addons_request
        ; caller = live.Graphql_request_context.caller
        ; access = patchbay_read_access_of_live live
        }

let lane_addons_bundle =
  Graphql_lane_addons.make_bundle
    ~receipt_readers:(fun ctx ->
      match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"laneAddonWebhookReceipts" with
      | Error err -> Error err
      | Ok live ->
          Graphql_merged_activity.webhook_receipt_readers
            { config = live.Graphql_request_context.workspace_config; caller = live.Graphql_request_context.caller
            ; reads_keeper = live.Graphql_request_context.reads_keeper; authz_state = live.Graphql_request_context.authz_state })
    ~authorize:authorize_lane_addons ()

let lane_addon_ask_node =
  {
    Graphql_nodes.typ = lane_addons_bundle.ask_typ;
    as_node = Schema.add_type Graphql_nodes.node_typ lane_addons_bundle.ask_typ;
    authorize =
      (fun ctx ->
        authorize_lane_addons ctx ~parent:"Query"
          ~field:(Graphql_field_permissions.node_root_field Graphql_node_ref.Lane_addon_ask_node));
    load = Graphql_lane_addons.load_ask;
  }

let merged_activity_query_fields =
  Graphql_merged_activity.make_fields ~page_info_typ:Graphql_connections.page_info_typ ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_merged_activity.config = live.Graphql_request_context.workspace_config
          ; caller = live.Graphql_request_context.caller
          ; reads_keeper = live.Graphql_request_context.reads_keeper
          ; authz_state = live.Graphql_request_context.authz_state
          })

let authorize_connector_turns ctx ~parent ~field =
  Result.map
    (fun (live : Graphql_request_context.live_ctx) ->
      { Graphql_connector_turns.config = live.Graphql_request_context.workspace_config
      ; reads_keeper = live.Graphql_request_context.reads_keeper
      })
    (Graphql_field_permissions.authorize_entry ctx ~parent ~field)

(* What a turn points at, read through the record of that object's own type. A
   refusal of the object is null here and not an error: the reader may read the
   turn, and its page must not fail because one of its turns is about a post
   this reader may not see. A store that could not be read stays an error. *)
let pointed_from_turn (entry : (_, _, _) Graphql_nodes.node_entry) ~id_of :
    (Graphql_request_context.ctx, _) Graphql_node_ref.pointed =
  let visible = function
    | Ok _ as value -> value
    | Error (Gql_field_error.Forbidden _) -> Ok None
    | Error (Gql_field_error.Keeper_roster_unavailable _ | Gql_field_error.Failed _) as
      failure ->
        failure
  in
  let read ctx raw_id =
    match id_of raw_id with
    | None -> Ok None
    | Some id ->
        visible
          (Result.bind (entry.Graphql_nodes.authorize ctx) (fun reader ->
               Result.bind (Graphql_request_context.consume_entity_edge_budget (Graphql_request_context.require_live ctx) 1) (fun () ->
                   Graphql_node_ref.answer_one (entry.Graphql_nodes.load reader id))))
  in
  { typ = entry.Graphql_nodes.typ; read }

let connector_turns_bundle =
  Graphql_connector_turns.make_bundle ~page_info_typ:Graphql_connections.page_info_typ
    ~authorize:authorize_connector_turns
    ~keeper:
      (pointed_from_turn Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_keeper ~id_of:(fun name ->
           Result.to_option (Keeper_id.Keeper_name.of_string name)))
    ~task:(pointed_from_turn Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_task ~id_of:Option.some)
    ~board_post:
      (pointed_from_turn board_post_node ~id_of:(fun post_id ->
           Result.to_option (Board_types.Post_id.of_string post_id)))

let keeper_turn_node =
  {
    Graphql_nodes.typ = connector_turns_bundle.turn_typ;
    as_node = Schema.add_type Graphql_nodes.node_typ connector_turns_bundle.turn_typ;
    authorize =
      (fun ctx ->
        authorize_connector_turns ctx ~parent:"Query"
          ~field:(Graphql_field_permissions.node_root_field Graphql_node_ref.Keeper_turn_node));
    load = Graphql_connector_turns.load_turn;
  }

let with_lane_cover_generator_for_test ~is_available ~generate f =
  Graphql_lane_covers.with_lane_cover_generator_for_test
    { is_available; generate } f

let wiki_bundle =
  Graphql_wiki.make_bundle ~page_info_typ:Graphql_connections.page_info_typ ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_wiki.config = live.Graphql_request_context.workspace_config
          ; caller = live.Graphql_request_context.caller
          })

let world_memory_and_skills_fields =
  Graphql_world_memory_and_skills.make_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_world_memory_and_skills.config = live.Graphql_request_context.workspace_config
          ; reads_keeper = live.Graphql_request_context.reads_keeper
          })

(* ------------------------------------------------------------------------- *)
(* node(id:): the WikiPage record (backed by Graphql_wiki via wiki_bundle),  *)
(* and the match over [node_ref] that picks each type's record.              *)
(* ------------------------------------------------------------------------- *)

let wiki_page_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Wiki_page_node
    ~load:(fun (live : Graphql_request_context.live_ctx) slug ->
      wiki_bundle.load_wiki_page_node
        ~base_path:live.Graphql_request_context.workspace_config.base_path slug)
    wiki_bundle.wiki_page_typ

(* The list is read here and not [Repo_store.find], whose error is the same for
   a missing id and for a file it cannot read. *)
let repository_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Repository_node
    ~load:(fun (live : Graphql_request_context.live_ctx) id ->
      match Graphql_repositories.read_repository_rows ~base_path:live.Graphql_request_context.workspace_config.base_path with
      | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
      | Ok rows ->
          (match
             List.find_opt
               (fun (row : Graphql_repositories.repository_row) -> String.equal row.Graphql_repositories.repository.id id)
               rows
           with
           | Some row -> Graphql_node_ref.Found row
           | None -> Graphql_node_ref.Hidden))
    Graphql_repositories.repository_typ

let answer_node ctx entry id =
  match entry.Graphql_nodes.authorize ctx with
  | Error error -> Error error
  | Ok reader ->
      Result.map (Option.map entry.Graphql_nodes.as_node)
        (Graphql_node_ref.answer_one (entry.Graphql_nodes.load reader id))

let refetch_node ctx = function
  | Graphql_node_ref.Goal goal_id ->
      answer_node ctx Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_goal goal_id
  | Graphql_node_ref.Mcp_client name -> answer_node ctx Graphql_mcp_clients.mcp_client_node name
  | Graphql_node_ref.Task task_id ->
      answer_node ctx Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_task task_id
  | Graphql_node_ref.Verification_run verification_id ->
      answer_node ctx Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_verification_run verification_id
  | Graphql_node_ref.Keeper_group group ->
      answer_node ctx Graphql_keeper_groups.keeper_group_node group
  | Graphql_node_ref.Goal_verification_review_run run_id ->
      answer_node ctx Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_goal_verification_review_run run_id
  | Graphql_node_ref.Keeper_tool_approval approval_id ->
      answer_node ctx Graphql_tool_approvals.keeper_tool_approval_node approval_id
  | Graphql_node_ref.Wiki_page slug -> answer_node ctx wiki_page_node slug
  | Graphql_node_ref.Board (Graphql_node_ref.Post post_id) ->
      answer_node ctx board_post_node post_id
  | Graphql_node_ref.Board (Graphql_node_ref.Comment comment_id) ->
      answer_node ctx board_comment_node comment_id
  | Graphql_node_ref.Board (Graphql_node_ref.Sub_board sub_board_id) ->
      answer_node ctx board_sub_board_node sub_board_id
  | Graphql_node_ref.Keeper_ask ask -> answer_node ctx keeper_ask_node ask
  | Graphql_node_ref.Lane_addon (Graphql_node_ref.Ask ask) ->
      answer_node ctx lane_addon_ask_node ask
  | Graphql_node_ref.Attachment id -> answer_node ctx attachment_node id
  | Graphql_node_ref.Repository id -> answer_node ctx repository_node id
  | Graphql_node_ref.Published_artifact id ->
      answer_node ctx published_artifact_node id
  | Graphql_node_ref.Keeper name -> answer_node ctx Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_keeper name
  | Graphql_node_ref.Keeper_turn turn -> answer_node ctx keeper_turn_node turn

(* The aggregate comes from a read that every reader of the window shares and
   that a first read holds for as long as the ledger takes. The request's own
   fiber waits for it ([Graphql_execution.create]'s [read_first_fields]); the
   fields below take their values from the aggregate, on a pool domain. *)
let models_metrics_query_field =
  Schema.io_field "modelsMetrics"
    ~typ:(Schema.non_null Graphql_runtime_metrics.models_metrics_typ)
    ~args:
      Arg.
        [ Arg.arg "windowMinutes" ~typ:(Arg.non_null Arg.int)
        ; Arg.arg "bucketMinutes" ~typ:Arg.int
        ]
    ~resolve:(fun info () window_minutes bucket_minutes ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"modelsMetrics"
      with
      | Error msg -> Error msg
      | Ok live ->
          (match live.Graphql_request_context.models_metrics with
           | None ->
               Error
                 (Gql_field_error.Failed
                    "Models metrics reader is not configured")
           | Some read ->
               read ~window_minutes
                 ~bucket_minutes:(Option.value bucket_minutes ~default:0)
               |> Result.map_error Gql_field_error.failed))

(* Executes on a pool domain ([Graphql_execution.create]'s [pool_fields]): the
   root reads the runtime snapshot, the quota cells and the slots of each
   account held in memory, looks for each program of a client once and lists
   the keeper directory, and every field below it takes its value from what the
   root read. A field added below it that reaches state of the main domain
   breaks that. *)
let runtime_resolved_query_field =
  Schema.io_field "runtimeResolved"
    ~typ:(Schema.non_null Graphql_runtime_config.runtime_resolved_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"runtimeResolved" with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_runtime_config.rr_generated_at = Masc_domain.now_iso ()
            ; rr_view =
                Runtime_resolved_view.load
                  ~now:(Time_compat.now ())
                  ~config:live.Graphql_request_context.workspace_config
            })
