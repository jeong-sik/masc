(* server_routes_http_routes_keepers — HTTP routes for keepers.

   [/api/v1/keepers_bulk/*] holds the fleet-wide operations and
   [/api/v1/keepers/*] the per-keeper reads, mutations and lifecycle
   actions. Server_routes_http_routes_dashboard.add_routes registers this
   group in the middle of its own pipeline. *)

open Server_auth
open Server_routes_http_keeper_stream

module Gift_windows = Server_dashboard_http_keeper_gift_windows
module Http = Http_server_eio
module Keeper_api = Server_dashboard_http_keeper_api
module Keeper_chat_operations = Server_dashboard_http_keeper_chat_operations
module Keeper_portrait = Server_dashboard_http_keeper_portrait
module Keeper_items = Server_dashboard_http_keeper_items
module Keeper_memory_scenes = Server_dashboard_http_keeper_memory_scenes
module Keeper_postcards = Server_dashboard_http_keeper_memory_postcards
module Keeper_memory_personal = Server_dashboard_http_keeper_memory_personal
module Keeper_event_queue_operator =
  Server_dashboard_http_keeper_event_queue_operator
module Keeper_shutdown_reconciliation =
  Server_dashboard_http_keeper_shutdown_reconciliation

let keeper_name_of_subpath path =
  let prefix = "/api/v1/keepers/" in
  if not (String.starts_with ~prefix path)
  then None
  else (
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.index_opt rest '/' with
    | None -> None
    | Some idx ->
      let raw = String.sub rest 0 idx |> Uri.pct_decode |> String.trim in
      if String.equal raw "" then None else Some raw)
;;

let with_subpath_keeper_or_admin ~scope ~path ~permission handler request reqd =
  match keeper_name_of_subpath path with
  | Some keeper ->
    Server_auth_gate_wrappers.with_keeper_subpath_auth
      ~scope
      ~keeper
      handler
      request
      reqd
  | None ->
    Server_auth_gate_wrappers.with_token_permission_auth ~permission handler request reqd
;;

let add_routes ~sw ~clock router =
  let direct_request_index = Server_keeper_direct_request_index.create ~sw in
  router
  (* Bulk keeper directive — operator can pause/resume/wakeup N keepers in
     one round-trip with a single batch cache invalidate at the end. The
     URL prefix is intentionally outside [/api/v1/keepers/] so it does not
     collide with the per-name [prefix_post] catch-all below. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers_bulk/directive" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             Keeper_api.handle_keeper_bulk_directive_post
               ~sw ~clock state agent_name req reqd body_str))

  (* Fleet-wide event-queue bulk cancel — dry-run by default, explicit confirm
     to execute, backup before mutation. The URL prefix is intentionally
     outside [/api/v1/keepers/] so it does not collide with the per-name
     [prefix_post] catch-all below. *)
  |> Server_route.post (Server_route.Token_permission Server_dashboard_http_keeper_event_queue_bulk.permission) "/api/v1/keepers_bulk/event-queue" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             Server_dashboard_http_keeper_event_queue_bulk.handle_post
               state
               ~actor:agent_name
               req
               reqd
               body_str))

  |> Server_route.post
       (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/keepers/discord/reply"
       (fun state actor request reqd ->
         Server_discord_operator_reply.handle_send ~sw ~clock ~state ~actor request reqd)
  |> Server_route.post
       (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/keepers/discord/reply/status"
       (fun state actor request reqd ->
         Server_discord_operator_reply.handle_status ~state ~actor request reqd)

  |> Server_route.post (Server_route.Tool_actor { tool_name = Keeper_tool_name.(to_string Keeper_delegate) }) "/api/v1/keepers/chat/stream" (fun state submitted_by request reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           let admitted_body =
             try
               match Workspace.validate_expected_workspace
                   ~config:(Mcp_server.workspace_config state)
                   (Yojson.Safe.from_string body_str) with
               | Ok payload -> Ok (Yojson.Safe.to_string payload)
               | Error error -> Error (Workspace.expected_workspace_error_message error)
             with Yojson.Json_error _ -> Error "invalid JSON body"
           in
           match
             Result.bind admitted_body
               (let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
                parse_keeper_chat_stream_request
                  ~base_path
                  ~media_store:(Tool_blob_media_store.of_base_path ~base_path))
           with
           | Ok payload ->
               Server_auth_gate_wrappers.with_keeper_access
                 reqd
                 ~scope:Server_auth_context.Private_mutate
                 ~keeper:payload.name
                 (fun () ->
                   handle_keeper_chat_stream
                     ~sw
                     ~clock
                     ~submitted_by
                     state
                     request
                     reqd
                     payload)
           | Error message ->
               respond_json_value_with_cors ~status:`Bad_request request reqd
                 (keeper_chat_stream_error_json message)
         )
       )

  (* An AG-UI 1.0 RunAgentInput run, with chat/stream's authority
     (RFC-agui-1-0-conformance D3). *)
  |> Server_route.prefix_post
       (Server_route.Tool_actor { tool_name = Keeper_tool_name.(to_string Keeper_delegate) })
       Server_routes_http_agui_run.path_prefix
       (fun state submitted_by request reqd ->
          match Server_routes_http_agui_run.keeper_of_path (Http.Request.path request) with
          | Some keeper ->
            Server_auth_gate_wrappers.with_keeper_access
              reqd
              ~scope:Server_auth_context.Private_mutate
              ~keeper
              (fun () ->
                Server_routes_http_agui_run.handle ~sw ~clock ~submitted_by state request reqd)
          | None ->
            Server_routes_http_agui_run.handle ~sw ~clock ~submitted_by state request reqd)

  (* Keeper GET sub-routes: /config, /chat/history, /trajectory *)
  |> Server_route.prefix_get (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/" (fun request reqd ->
       let path = Http.Request.path request in
       match Keeper_memory_scenes.route path with
       | Some target ->
         let keeper = Keeper_memory_scenes.keeper target in
         let scope = Server_auth_context.Private_read in
         let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath ~scope ~keeper request in
         Server_auth_gate_wrappers.with_keeper_subpath_auth ~scope ~keeper
           (fun state _actor _req reqd -> Keeper_memory_scenes.handle_get ~reauthorize state reqd target)
           request reqd
       | None ->
       match Keeper_postcards.route path with
       | Some target ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_read ~keeper:(Keeper_postcards.keeper target)
           (fun state _actor _req reqd -> Keeper_postcards.handle_get state reqd target)
           request reqd
       | None ->
       match Keeper_memory_personal.route path with
       | Some name ->
         (* Personal rows: whoever reads the Keeper privately (D4; the shared pool, D6). *)
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_read
           ~keeper:name
           (fun state actor req reqd ->
              (* A read bound to another workspace is refused, as on the other
                 authenticated reads. *)
              with_read_workspace_precondition state
                (fun state _req reqd ->
                   Keeper_memory_personal.handle_get state ~actor reqd name)
                req reqd)
           request reqd
       | None ->
       match Keeper_items.route path with
       | Some name ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_read
           ~keeper:name
           (fun state _actor req reqd -> Keeper_items.handle_get state req reqd name)
           request reqd
       | None ->
       match Gift_windows.route path with
       | Some target ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_read ~keeper:(Gift_windows.keeper target)
           (fun state _actor req reqd -> Gift_windows.handle_get state req reqd target)
           request reqd
       | None ->
       match Keeper_portrait.route path with
       | Some name ->
         Server_auth_gate_wrappers.with_ready_read_signed_in
           (fun state req reqd -> Keeper_portrait.handle_get state req reqd name)
           request reqd
       | None ->
       match Server_dashboard_http_keeper_shop_receipts.route path with
       | Some name ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_read ~keeper:name
           (fun state _actor req reqd ->
             Server_dashboard_http_keeper_shop_receipts.handle_get state req reqd name)
           request reqd
       | None ->
       match Keeper_shutdown_reconciliation.route path with
       | Some target ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Sandbox_or_stop
           ~path
           ~permission:Keeper_shutdown_reconciliation.permission
           (fun state _actor req reqd ->
             Keeper_shutdown_reconciliation.handle_get state req reqd target)
           request reqd
       | None ->
       if path = Server_dashboard_http_hitl_recover.uncertain_path then
         Server_auth_gate_wrappers.with_token_permission_auth
           ~permission:Server_dashboard_http_hitl_recover.permission
           (fun state _actor req reqd -> Server_dashboard_http_hitl_recover.handle_uncertain_get state req reqd)
           request reqd
       else
       match Server_dashboard_http_keeper_child_content.route path with
       | Some route ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Private_read
           ~path
           ~permission:Server_dashboard_http_keeper_child_content.permission
           (fun state _agent_name req reqd ->
             Server_dashboard_http_keeper_child_content.handle_get state req reqd route)
           request reqd
       | None ->
       match Server_dashboard_http_keeper_native_tasks.route path with
       | Some route ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Private_read
           ~path
           ~permission:Server_dashboard_http_keeper_native_tasks.permission
           (fun state _agent_name req reqd ->
             Server_dashboard_http_keeper_native_tasks.handle_get state req reqd route)
           request reqd
       | None ->
       match Server_dashboard_http_keeper_execution_history.route path with
       | Some route ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Private_read
           ~path
           ~permission:Server_dashboard_http_keeper_execution_history.permission
           (fun state _agent_name req reqd ->
             Server_dashboard_http_keeper_execution_history.handle_get state req reqd route)
           request reqd
       | None ->
       match Keeper_chat_operations.get_route path with
       | Some route ->
         let handle state _agent_name req reqd =
           Keeper_chat_operations.handle_get ~direct_request_index ~credential_request:request
             state req reqd route
         in
         (match keeper_name_of_subpath path with
          | Some keeper ->
            Server_auth_gate_wrappers.with_keeper_subpath_auth
              ~scope:Server_auth_context.Private_read
              ~keeper
              handle
              request reqd
          | None ->
            Server_auth_gate_wrappers.with_token_permission_auth
              ~permission:(Keeper_chat_operations.get_permission route)
              handle
              request reqd)
       | None ->
         (match Server_dashboard_http_keeper_get_route.of_path path with
          | Some (Server_dashboard_http_keeper_get_route.Keeper (_keeper_route, keeper)) ->
            Server_auth_gate_wrappers.with_keeper_subpath_auth
              ~scope:Server_auth_context.Private_read
              ~keeper
              (fun state _agent_name req reqd ->
                Keeper_api.handle_keeper_get_subroutes state req request reqd)
              request reqd
          | Some Server_dashboard_http_keeper_get_route.Fleet_composite | None ->
            (match
               Keeper_api.keeper_get_permission
                 ~include_thinking:
                   (Server_utils.bool_query_param request "include_thinking"
                      ~default:false)
                 path
             with
             | Some permission ->
               Server_auth_gate_wrappers.with_token_permission_auth ~permission
                 (fun state _agent_name req reqd ->
                   Keeper_api.handle_keeper_get_subroutes state req request reqd)
                 request reqd
             | None ->
               Server_auth_gate_wrappers.with_ready_read_signed_in
                 (fun state req reqd ->
                   Keeper_api.handle_keeper_get_subroutes state req request reqd)
                 request reqd)))

  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/turn/run-next" (fun state actor req reqd -> Server_routes_http_keeper_control.handle_keeper_run_next state ~actor req reqd)

  (* Fleet Keeper efficiency month view, same read authority as the
     per-keeper [/metrics] tail: month aggregates over the cost and
     tool-call ledgers through the RFC-0162 boundary cache. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       Server_dashboard_http_keeper_efficiency.route_path
       (fun state _agent_name req reqd ->
          Server_dashboard_http_keeper_efficiency.handle_get state req reqd)

  |> Server_route.post (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/turn/interrupt"
       (Server_auth_gate_wrappers.with_keeper_body_mutation_auth
          (fun state actor request reqd ->
             Server_routes_http_keeper_control.handle_keeper_turn_interrupt ~actor state request reqd))

  (* Answers a tool call the keeper is holding. D4: Person Keeper Owner-only
     (Admin DENIED); Operator Keeper Admin-only. *)
  |> Server_route.post (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/tool-approval"
       (Server_auth_gate_wrappers.with_keeper_body_mutation_auth
          (fun state actor request reqd ->
             Server_routes_http_keeper_control.handle_keeper_tool_approval ~actor state request reqd))

  (* What one Keeper is waiting on a human for. *)
  |> Server_route.get (Server_route.Tool { tool_name = "masc_ask_status" }) "/api/v1/keepers/asks" (fun state request reqd ->
         Server_routes_http_keeper_asks.handle_keeper_asks_list ~sw ~clock state request reqd)

  (* Answers a Keeper's question. D4: Person Keeper Owner-only (Admin DENIED);
     Operator Keeper Admin-only. *)
  |> Server_route.post (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/ask-answer"
       (Server_auth_gate_wrappers.with_keeper_body_mutation_auth
          (fun state actor request reqd ->
             Server_routes_http_keeper_asks.handle_keeper_ask_answer ~actor state request reqd))

  (* Lists the tool calls keepers are holding, so a wait whose owning stream
     watcher is gone can still be answered instead of only timing out
     (masc#30034). *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/keepers/tool-approvals" (fun state request reqd ->
         Server_routes_http_keeper_control.handle_keeper_tool_approvals_list state request reqd)

  (* Which keepers are mid-turn right now. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/keepers/turns" (fun state request reqd ->
         Server_routes_http_keeper_control.handle_keeper_turns_list state request reqd)

  (* The per-keeper approval stance the gate consults per call. Its rows follow
     who reads each Keeper privately (D4; the shared pool, D6). *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/keepers/tool-approval-mode" (fun state request reqd ->
         Server_routes_http_keeper_control.handle_keeper_tool_approval_mode_get state request reqd)
  |> Server_route.post (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/tool-approval-mode"
       (Server_auth_gate_wrappers.with_keeper_body_mutation_auth
          (fun state agent_name request reqd ->
             Server_routes_http_keeper_control.handle_keeper_tool_approval_mode_set ~actor:agent_name state request
               reqd))

  (* Keeper POST sub-routes. *)
  |> Server_route.prefix_post (Server_route.Self_authenticated Route_access.Subpath_dispatch) "/api/v1/keepers/" (fun request reqd ->
       let path = Http.Request.path request in
       match Keeper_memory_scenes.route path with
       | Some target ->
         let keeper = Keeper_memory_scenes.keeper target in
         let scope = Server_auth_context.Private_mutate in
         let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath ~scope ~keeper request in
         Server_auth_gate_wrappers.with_keeper_subpath_auth ~scope ~keeper
           (fun state _actor _req reqd -> Http.Request.read_body_async reqd (Keeper_memory_scenes.handle_post ~reauthorize state reqd target))
           request reqd
       | None ->
       match Keeper_postcards.route path with
       | Some target ->
         let keeper = Keeper_postcards.keeper target in
         let scope = Server_auth_context.Private_mutate in
         let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath ~scope ~keeper request in
         Server_auth_gate_wrappers.with_keeper_subpath_auth ~scope ~keeper
           (fun state _actor _req reqd ->
              Http.Request.read_body_async reqd (Keeper_postcards.handle_post ~reauthorize state reqd target))
           request reqd
       | None ->
       match
         Server_dashboard_http_hitl_recover.route path
       with
       | Some approval_id ->
         Server_auth_gate_wrappers.with_token_permission_auth
           ~permission:Server_dashboard_http_hitl_recover.permission
           (fun state actor req reqd ->
              Http.Request.read_body_async reqd (fun body ->
                Server_dashboard_http_hitl_recover.handle_post
                  state
                  ~actor
                  ~approval_id
                  req
                  reqd
                  body))
            request reqd
       | None ->
       if path = Server_dashboard_http_hitl_recover.journal_restore_path then
         Server_auth_gate_wrappers.with_token_permission_auth
           ~permission:Server_dashboard_http_hitl_recover.permission
           (fun state _actor req reqd ->
             Server_dashboard_http_hitl_recover.handle_journal_restore state req reqd)
           request reqd
       else
       match Keeper_shutdown_reconciliation.route path with
       | Some target ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Sandbox_or_stop
           ~path
           ~permission:Keeper_shutdown_reconciliation.permission
           (fun state actor req reqd ->
             Http.Request.read_body_async reqd (fun body ->
               Keeper_shutdown_reconciliation.handle_post state ~actor req reqd target body))
           request reqd
       | None ->
       match Keeper_chat_operations.mutation_route path with
       | Some route ->
         let handle state _actor req reqd =
           Http.Request.read_body_async reqd (fun body_str ->
             Keeper_chat_operations.handle_mutation
               state
               req
               reqd
               route
               body_str)
         in
         (match keeper_name_of_subpath path with
          | Some keeper ->
            Server_auth_gate_wrappers.with_keeper_subpath_auth
              ~scope:Server_auth_context.Private_mutate
              ~keeper
              handle
              request reqd
          | None ->
            Server_auth_gate_wrappers.with_tool_auth
              ~tool_name:Keeper_tool_name.(to_string Keeper_delegate)
              (fun state req reqd -> handle state "" req reqd)
              request reqd)
       | None ->
       match
         Server_dashboard_http_keeper_memory_cleanup.route path
       with
       | Some target ->
         with_subpath_keeper_or_admin
           ~scope:Server_auth_context.Private_mutate
           ~path
           ~permission:Server_dashboard_http_keeper_memory_cleanup.permission
           (fun state actor req reqd ->
             Http.Request.read_body_async reqd (fun body_str ->
               Server_dashboard_http_keeper_memory_cleanup.handle_post
                 state
                 ~actor
                 req
                 reqd
                 target
                 body_str))
           request reqd
       | None ->
       match Server_dashboard_http_keeper_memory_act.route path with
       | Some keeper_name ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Private_mutate
           ~keeper:keeper_name
           (fun state actor req reqd ->
             Http.Request.read_body_async reqd (fun body_str ->
               Server_dashboard_http_keeper_memory_act.handle_post
                 state
                 ~actor
                 req
                 reqd
                 keeper_name
                 body_str))
           request reqd
       | None ->
       match Keeper_event_queue_operator.route path with
       | Some keeper_name ->
         Server_auth_gate_wrappers.with_keeper_subpath_auth
           ~scope:Server_auth_context.Operator_admin
           ~keeper:keeper_name
           (fun state agent_name req reqd ->
             Http.Request.read_body_async reqd (fun body_str ->
               Keeper_event_queue_operator.handle_post
                 state
                 ~actor:agent_name
                 req
                 reqd
                 ~keeper_name
                 body_str))
           request reqd
       | None ->
       match Keeper_api.classify_keeper_post_route path with
       | Keeper_api.Keeper_post_board_attention_quarantine_recovery
           { keeper_name; partition_id } ->
           Server_auth_gate_wrappers.with_keeper_subpath_auth
             ~scope:Server_auth_context.Operator_admin
             ~keeper:keeper_name
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_board_attention_quarantine_recovery_post
                   state
                   agent_name
                   req
                   reqd
                   ~keeper_name
                   ~raw_partition_id:partition_id
                   body_str))
             request reqd
       | Keeper_api.Keeper_post_config ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_config_post ~sw ~clock state agent_name req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_secrets ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_secrets_post state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_github_login ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Keeper_api.handle_keeper_github_login_post ~sw ~clock state req reqd)
             request reqd
       | Keeper_api.Keeper_post_github_token ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_github_token_post state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_identity_refresh ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_identity_refresh_post ~clock state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_identity_switch ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_identity_switch_post state
                   ~actor:agent_name req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_oauth_login ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_oauth_login_post ~clock state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_boot ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Keeper_api.handle_keeper_lifecycle_post ~sw ~clock
                 ~action:Keeper_api.Lifecycle_boot state agent_name req reqd
             ) request reqd
       | Keeper_api.Keeper_post_up ->
           (* D3: active Admin session may create/start an Operator Keeper and
              commit Operator_registered; Person Keepers are refused inside
              handle_keeper_lifecycle_post. *)
           Server_auth_gate_wrappers.with_token_permission_auth ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                   Keeper_api.handle_keeper_lifecycle_post ~body_str ~sw ~clock
                     ~action:Keeper_api.Lifecycle_up
                     state agent_name req reqd
               )
             ) request reqd
       | Keeper_api.Keeper_post_shutdown ->
           (* D4: emergency shutdown permits Admin OR Person Keeper owner. *)
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Sandbox_or_stop
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Keeper_api.handle_keeper_lifecycle_post ~sw ~clock
                 ~action:Keeper_api.Lifecycle_shutdown state agent_name req reqd
             ) request reqd
       | Keeper_api.Keeper_post_reset ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Keeper_api.handle_keeper_lifecycle_post ~sw ~clock
                 ~action:Keeper_api.Lifecycle_reset state agent_name req reqd
             ) request reqd
       | Keeper_api.Keeper_post_clear ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_lifecycle_post ~body_str ~sw ~clock
                   ~action:Keeper_api.Lifecycle_clear
                   state agent_name req reqd
               )
             ) request reqd
       | Keeper_api.Keeper_post_checkpoints ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_checkpoints_post state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_directive ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_directive_post
                   ~sw ~clock state agent_name req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_paused_work ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state _agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_paused_work_post
                   ~sw ~clock state req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_fusion ->
           let handle state _actor req reqd =
             Http.Request.read_body_async reqd (fun body_str ->
               Keeper_api.handle_keeper_fusion_post state req reqd body_str)
           in
           (match keeper_name_of_subpath path with
            | Some keeper ->
              Server_auth_gate_wrappers.with_keeper_subpath_auth
                ~scope:Server_auth_context.Private_mutate
                ~keeper
                handle
                request reqd
            | None ->
              Server_auth_gate_wrappers.with_tool_auth ~tool_name:"masc_fusion"
                (fun state req reqd -> handle state "" req reqd)
                request reqd)
       | Keeper_api.Keeper_post_operator_note ->
           with_subpath_keeper_or_admin
             ~scope:Server_auth_context.Operator_admin
             ~path
             ~permission:Masc_domain.CanAdmin
             (fun state agent_name req reqd ->
               Http.Request.read_body_async reqd (fun body_str ->
                 Keeper_api.handle_keeper_operator_note_post
                   state agent_name req reqd body_str
               )
             ) request reqd
       | Keeper_api.Keeper_post_unknown ->
           Server_dashboard_http_keeper_api_post.respond_error ~status:`Not_found reqd "not found")
