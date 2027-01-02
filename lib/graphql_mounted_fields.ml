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
    let reader = live.Graphql_request_context.sources.board_reader in
    Ok
      (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
           Board_dispatch.list_hearths ~reader ()))

let tool_series_types = Graphql_tool_series.make ()

let lane_reader_of_live (live : Graphql_request_context.live_ctx) =
  Lane_addon_visibility.reader_of_request live.Graphql_request_context.caller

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

(* Who the reader changes a patch as, for a field that only says whether they
   may: it starts no mutation, so the request keeps what it has read. *)
let patch_caller ~field ctx =
  Graphql_field_permissions.authorize_entry ctx ~parent:"Mutation" ~field
  |> Result.map patchbay_caller_of_live
  |> Result.to_option

let keeper_turn_outcome_typ = Graphql_connector_turns.make_outcome_typ ()
let turn_history_typ = Graphql_patchbay.make_turn_history_typ ~outcome_typ:keeper_turn_outcome_typ

let patch_change_of_live (live : Graphql_request_context.live_ctx) =
  { Graphql_patchbay.config = live.workspace_config
  ; caller = patchbay_caller_of_live live
  ; reader = lane_reader_of_live live
  ; actor = Auth_gate.actor_of_principal live.caller.Auth_gate.principal
  }

let patchbay_query_fields, patchbay_mutation_fields =
  Graphql_patchbay.make_fields
    ~outcome_typ:keeper_turn_outcome_typ
    ~history_typ:turn_history_typ
    ~authorize_read:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            lane_reader_of_live live,
            guest_keepers_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbay"))
    ~authorize_patch_write:(fun ctx ->
      Result.map patch_change_of_live
        (Graphql_field_permissions.start_mutation ctx ~field:"savePatch"))
    ~patch_writer:(patch_caller ~field:"savePatch")
    ~authorize_patch_delete:(fun ctx ->
      Result.map patch_change_of_live
        (Graphql_field_permissions.start_mutation ctx ~field:"deletePatch"))
    ~patch_deleter:(patch_caller ~field:"deletePatch")
    ~authorize_group_write:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"saveKeeperGroup"))
    ~authorize_group_delete:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"deleteKeeperGroup"))
    ~authorize_check_harness_upload:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"uploadCheckHarness"))
    ~authorize_check_run_cancel:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"cancelCheckRun"))
    ~authorize_keeper_group_assign:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"setKeeperGroup"))
    ~authorize_cover_generate:(fun ctx ->
      Result.map
        (fun live -> live.Graphql_request_context.workspace_config)
        (Graphql_field_permissions.start_mutation ctx ~field:"generateLaneCover"))
    ~authorize_dock:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            lane_reader_of_live live,
            patchbay_caller_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDock"))
    ~authorize_dock_targets:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            lane_reader_of_live live,
            patchbay_caller_of_live live ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDockTargets"))
    ~authorize_draft:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, lane_reader_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayDraft"))
    ~authorize_reseat:(fun ctx ->
      Result.map
        (fun live -> (live.Graphql_request_context.workspace_config, lane_reader_of_live live))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayReseat"))
    ~authorize_cable_passages:(fun ctx ->
      Result.map
        (fun live ->
          ( live.Graphql_request_context.workspace_config,
            (lane_reader_of_live live).Lane_addon_visibility.access ))
        (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"patchbayCablePassages"))
    ~reads_keeper:(fun ctx ->
      (Graphql_request_context.require_live ctx).Graphql_request_context.sources.reads_keeper)

(* Each asked name is judged by the caller's per-Keeper read right, as
   [visible_keeper_tool_approval_modes] judges its rows. *)
let keeper_identity_connections_field =
  Graphql_keeper_identity_connections.make_field
    ~read:(fun ctx ~keepers ->
      match
        Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"keeperIdentityConnections"
      with
      | Error msg -> Error msg
      | Ok live ->
          (* The judge comes first, as in [Graphql_keeper_access.readable]: a
             name the caller may not read gets no row and no word about its
             shape. A readable name becomes a path segment of the store, so it
             has to be a Keeper name. *)
          let readable =
            List.filter live.Graphql_request_context.sources.reads_keeper keepers
          in
          (match
             List.find_opt
               (fun keeper -> not (Keeper_config.validate_name keeper))
               readable
           with
           | Some invalid ->
               Error (Gql_field_error.Failed (Keeper_config.invalid_name_error invalid))
           | None ->
               let base_path = live.Graphql_request_context.workspace_config.base_path in
               Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Graphql_keeper_identity_connections.read ~base_path ~keepers:readable
                   |> Result.map_error Gql_field_error.failed)))

(* Each row is judged by the caller's per-Keeper read right, as
   [keeper_identity_connections_field] judges its names. *)
let keeper_addon_subscriptions_field =
  Graphql_keeper_addon_subscriptions.make_field ~read:(fun ctx ->
    match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"keeperAddonSubscriptions" with
    | Error msg -> Error msg
    | Ok live ->
        Graphql_keeper_addon_subscriptions.read
          ~config:live.Graphql_request_context.workspace_config
          ~reads_keeper:live.Graphql_request_context.sources.reads_keeper
        |> Result.map_error Gql_field_error.failed)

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
        let reads_keeper = live.Graphql_request_context.sources.reads_keeper in
        let base_path = live.Graphql_request_context.workspace_config.base_path in
        Keeper_storage.inspect ~base_path ~reads_keeper
        |> Result.map (fun folders -> base_path, folders)
        |> Result.map_error (fun e ->
               Gql_field_error.Failed (Keeper_storage.error_message e)))

let storage_candidate_fields, storage_mutation_fields =
  let authorized (live : Graphql_request_context.live_ctx) =
    { Graphql_shared_storage.config = live.workspace_config
    ; reads_keeper = live.sources.reads_keeper
    ; actor = Auth_gate.actor_of_principal live.caller.Auth_gate.principal
    }
  in
  Graphql_shared_storage.make_grant_fields
    ~authorize:(fun ctx ~parent ~field ->
      Result.map authorized (Graphql_field_permissions.authorize_entry ctx ~parent ~field))
    ~start_mutation:(fun ctx ~field ->
      Result.map authorized (Graphql_field_permissions.start_mutation ctx ~field))

let web_push_query_fields, web_push_mutation_fields =
  let authorized (live : Graphql_request_context.live_ctx) =
    { Graphql_web_push.dir =
        Filename.concat (Workspace.masc_dir live.workspace_config) Web_push_file.dir_name
    ; caller = live.caller.Auth_gate.principal
    }
  in
  Graphql_web_push.make_fields
    ~authorize:(fun ctx ~parent ~field ->
      Result.map authorized (Graphql_field_permissions.authorize_entry ctx ~parent ~field))
    ~start_mutation:(fun ctx ~field ->
      Result.map authorized (Graphql_field_permissions.start_mutation ctx ~field))

let global_search_query_fields =
  Graphql_global_search.make_fields ~authorize:(fun ctx ~parent ~field ->
    Result.map
      (fun (live : Graphql_request_context.live_ctx) ->
        { Global_search.base_path = live.workspace_config.base_path
        ; is_human_member = Auth_gate.is_human_member live.caller
        ; board_reader = live.sources.board_reader
        ; reads_keeper = live.sources.reads_keeper
        ; load_tasks =
            (fun () ->
              Result.map
                (fun (mt : Graphql_goal_ledgers.memoized_tasks) -> mt.mt_tasks)
                (Graphql_request_context.load_tasks_memoized live))
        ; load_goals =
            (fun () ->
              Result.map
                (fun (mg : Graphql_request_context.memoized_goals) -> mg.mg_goals)
                (Graphql_request_context.load_goals_memoized live))
        })
      (Graphql_field_permissions.authorize_entry ctx ~parent ~field))

let turn_diagnostics_query_fields =
  Graphql_turn_diagnostics.make_fields ~authorize:(fun ctx ~parent ~field ->
    Result.map
      (fun (live : Graphql_request_context.live_ctx) ->
        { Graphql_turn_diagnostics.config = live.workspace_config
        ; include_input_prompt_link = live.sources.include_input_prompt_link
        ; include_turn_evidence = live.sources.include_turn_evidence
        ; reads_keeper = live.sources.reads_keeper
        })
      (Graphql_field_permissions.authorize_entry ctx ~parent ~field))

(* What a Board field asks after its permission row: that the caller is an
   active workspace member. *)
let board_access (live : Graphql_request_context.live_ctx) =
  if not (Auth_gate.is_human_member live.caller) then
    Error
      (Gql_field_error.Forbidden
         "member access requires an active workspace member")
  else
    Ok
      { Graphql_board.base_path = live.workspace_config.base_path
      ; reader = live.sources.board_reader
      ; actor = Auth_gate.actor_of_principal live.caller.Auth_gate.principal
      ; charge = Graphql_request_context.consume_entity_edge_budget live
      }

(* The check of a Board field of [Query]. A Board Node takes the check of its
   root (RFC every-entity-is-a-node §3.1 point 2). *)
let authorize_board ctx ~field =
  Result.bind (Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field) board_access

let board_bundle =
  Graphql_board.make_bundle ~authorize:authorize_board
    ~page_info_typ:Graphql_connections.page_info_typ

(* A Board mutation answers with the post or comment it changed, so its caller
   is also one who may read the Board. Whether they may read that post is asked
   by each mutation. *)
let board_mutation_fields =
  Graphql_board_mutations.make_fields board_bundle ~authorize:(fun ctx ~field ->
      Result.bind (authorize_board ctx ~field:"boardPost") (fun (_ : Graphql_board.authorized) ->
          Result.bind (Graphql_field_permissions.start_mutation ctx ~field) board_access))

(* A row shows one Keeper's memory next to the post it was read from, so the
   caller needs both rights: to read that Keeper and to read that post. *)
let board_post_memories_field =
  Graphql_board_post_memories.make_field ~read:(fun ctx ->
    let field = "boardPostMemories" in
    match
      ( Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field
      , authorize_board ctx ~field )
    with
    | Error msg, _ | _, Error msg -> Error msg
    | Ok live, Ok (_ : Graphql_board.authorized) ->
        live.Graphql_request_context.board_post_memories ()
        |> Result.map_error Gql_field_error.failed)

let make_board_node_entry node_type ~load typ =
  {
    typ;
    Graphql_nodes.as_node = Schema.add_type Graphql_nodes.node_typ typ;
    Graphql_nodes.authorize =
      (fun ctx ->
        authorize_board ctx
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
    , authorize_board ctx ~field )
  with
  | Error msg, _ | _, Error msg -> Error msg
  | Ok live, Ok { Graphql_board.base_path; _ } ->
      Ok
        { Graphql_board.store = Attachment_store.create ~base_path
        ; reads_attachment = live.Graphql_request_context.sources.reads_attachment
        }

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
        ; caller = live.Graphql_request_context.caller
        ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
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

(* The same per-Keeper read right applies to every caller, including
   administrators. The decision route on each visible request also
   controls access to the original input. The write checks it again. *)
let dashboard_gate_fields =
  Graphql_dashboard_gate.make_fields ~history_typ:turn_history_typ ~keeper:Graphql_entity_graph.keeper_edge
    ~authorize:(fun ctx ~parent ~field ->
      let open Result.Syntax in
      let* live = Graphql_field_permissions.authorize_entry ctx ~parent ~field in
      Ok
        { Graphql_dashboard_gate.config = live.Graphql_request_context.workspace_config
        ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
        ; decision_route =
            Keeper_approval_reviewer.route
              ~state:live.Graphql_request_context.sources.authz_state
              ~caller:live.Graphql_request_context.caller
        })

let keepers_query_fields =
  Graphql_keepers.make_fields
    ~roster_page_typ:Graphql_entity_graph.entity_graph.Graphql_entity_graph.eg_keeper_roster_page_typ
    ~authorize:(fun ctx ~parent ~field ->
      Result.map Graphql_request_context.keepers_reader (Graphql_field_permissions.authorize_entry ctx ~parent ~field))

(* The request's own fiber reads the fleet: a stale fleet starts a probe on the
   server's switch, which belongs to the main domain. The fleet is one lazy
   value per request, so the fields below it take their values from that read on
   a pool domain ([Graphql_execution.create]'s [read_first_fields]). *)
let sandboxes_query_fields =
  Graphql_sandboxes.make_fields ~tool_series_stat_typ:tool_series_types.stat
    ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_sandboxes.fleet = live.Graphql_request_context.sandbox_request
          ; caller = live.Graphql_request_context.caller
          ; authz_state = live.Graphql_request_context.sources.authz_state
          })

let candle_query_fields =
  Graphql_candle.make_fields ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_candle.request = live.Graphql_request_context.candle_request
          ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
          })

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
          ; authz_state = live.Graphql_request_context.sources.authz_state
          })


let logs_and_keeper_memory_bundle =
  Graphql_logs_and_keeper_memory.make_bundle ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_logs_and_keeper_memory.config = live.Graphql_request_context.workspace_config
          ; caller = live.Graphql_request_context.caller
          ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
          ; authz_state = live.Graphql_request_context.sources.authz_state
          })

let ops_core_query_fields =
  Graphql_ops_core.make_fields
    ~authorize:(fun ctx ~parent ~field ->
      match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_ops_core.config = live.Graphql_request_context.workspace_config })
    ~task_typ:Graphql_entity_graph.task_typ

let goal_mutation_fields =
  Graphql_goal_confirmation.make_fields
    ~authorize:(fun ctx ~field ->
      match Graphql_field_permissions.start_mutation ctx ~field with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_goal_confirmation.config = live.Graphql_request_context.workspace_config
            ; operator_id =
                Auth_gate.actor_of_principal live.Graphql_request_context.caller.Auth_gate.principal
            })
    ~goal_typ:Graphql_entity_graph.goal_typ

let authorize_lane_addons ctx ~parent ~field =
  match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
  | Error msg -> Error msg
  | Ok live ->
      Ok
        { Graphql_lane_addons.request = live.Graphql_request_context.lane_addons_request
        ; caller = live.Graphql_request_context.caller
        ; access = (lane_reader_of_live live).Lane_addon_visibility.access
        }

let lane_addons_bundle =
  Graphql_lane_addons.make_bundle
    ~receipt_readers:(fun ctx ->
      match Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"laneAddonWebhookReceipts" with
      | Error err -> Error err
      | Ok live ->
          Graphql_merged_activity.webhook_receipt_readers
            { config = live.Graphql_request_context.workspace_config
            ; caller = live.Graphql_request_context.caller
            ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
            ; authz_state = live.Graphql_request_context.sources.authz_state
            })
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
          ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
          ; authz_state = live.Graphql_request_context.sources.authz_state
          })

let authorize_connector_turns ctx ~parent ~field =
  Result.map
    (fun (live : Graphql_request_context.live_ctx) ->
      { Graphql_connector_turns.config = live.Graphql_request_context.workspace_config
      ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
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
    | Error
        ( Gql_field_error.Keeper_roster_unavailable _
        | Gql_field_error.Unavailable _
        | Gql_field_error.Failed _ ) as failure ->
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
    ~outcome_typ:keeper_turn_outcome_typ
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
  let authorized (live : Graphql_request_context.live_ctx) =
    { Graphql_wiki.config = live.workspace_config; caller = live.caller }
  in
  Graphql_wiki.make_bundle ~page_info_typ:Graphql_connections.page_info_typ
    ~authorize:(fun ctx ~parent ~field ->
      Result.map authorized (Graphql_field_permissions.authorize_entry ctx ~parent ~field))
    ~start_mutation:(fun ctx ~field ->
      Result.map authorized (Graphql_field_permissions.start_mutation ctx ~field))

let world_memory_reviews =
  let reader (live : Graphql_request_context.live_ctx) =
    World_memory_review.reader ~config:live.workspace_config live.caller
  in
  Graphql_world_memory_review.make
    ~reader:(function
      | Graphql_request_context.Introspection_only -> None
      | Live { live; _ } -> reader live)
    ~start_mutation:(fun ctx ~field ->
      let open Result.Syntax in
      let* live = Graphql_field_permissions.start_mutation ctx ~field in
      match reader live with
      | None -> Error (Gql_field_error.forbidden "personal review needs a member session")
      | Some owner -> Ok (owner, live.Graphql_request_context.sources.reads_keeper))

let save_world_memory_review = Graphql_world_memory_review.save_field world_memory_reviews

let world_memory_and_skills_fields =
  Graphql_world_memory_and_skills.make_fields ~reviews:world_memory_reviews ~authorize:(fun ctx ~parent ~field ->
    match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_world_memory_and_skills.config = live.Graphql_request_context.workspace_config
          ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
          ; verification_page = live.Graphql_request_context.verification_page
          })

let world_constitution_field =
  Graphql_world_constitution.make_field ~authorize:(fun ctx ->
    let open Result.Syntax in
    let+ live =
      Graphql_field_permissions.authorize_entry ctx ~parent:"Query" ~field:"worldConstitution"
    in
    live.Graphql_request_context.workspace_config, live.sources.reads_keeper)

let memory_diff_query_fields =
  Graphql_memory_diff.make_fields ~reviews:world_memory_reviews
    ~authorize:(fun ctx ~parent ~field ->
      match Graphql_field_permissions.authorize_entry ctx ~parent ~field with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_memory_diff.config = live.Graphql_request_context.workspace_config
            ; reads_keeper = live.Graphql_request_context.sources.reads_keeper
            })
    ~world:world_memory_and_skills_fields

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
               (fun row -> String.equal (Graphql_repositories.repository_row_id row) id)
               rows
           with
           | Some row -> Graphql_node_ref.Found row
           | None -> Graphql_node_ref.Hidden))
    Graphql_repositories.repository_typ

(* One prompt file is read for each. *)
let prompt_item_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Prompt_item_node
    ~load:(fun (_ : Graphql_request_context.live_ctx) key ->
      Graphql_nodes.loaded_of_option
        (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             Prompt_registry.find_prompt key)))
    Graphql_prompts.prompt_item_typ

let prompt_override_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Prompt_override_node
    ~load:(fun (_ : Graphql_request_context.live_ctx) key ->
      Graphql_nodes.loaded_of_option
        (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             Prompt_registry.find_saved_override key)))
    Graphql_prompts.prompt_override_typ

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
  | Graphql_node_ref.Prompt (Item key) -> answer_node ctx prompt_item_node key
  | Graphql_node_ref.Prompt (Override key) ->
      answer_node ctx prompt_override_node key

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
          live.Graphql_request_context.sources.models_metrics ~window_minutes
            ~bucket_minutes:(Option.value bucket_minutes ~default:0)
          |> Result.map_error Gql_field_error.failed)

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
