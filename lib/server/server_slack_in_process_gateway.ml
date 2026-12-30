module State = Channel_gate_slack_state
module Gw = Slack_gateway_state

(* How long a Slack app waits before it opens again, from [slack_socket] in
   runtime.toml. *)
let reconnect_waits () : Gw.reconnect_waits =
  { first_wait_sec = Env_config_slack.reconnect_first_wait_sec ()
  ; max_wait_sec = Env_config_slack.reconnect_max_wait_sec ()
  }
;;

(* A Keeper's own app reads its bot before it opens (RFC
   a-keeper-has-its-own-slack-app §3.3 step 2): [auth.test] for the bot user,
   workspace and bot id and the workspace name, then [bots.info] for the app
   the bot token belongs to. A failure that may pass is retried in the app's
   own fiber. [users.info] for the bot's name is asked once: no app waits for a
   name. The scopes Slack names for the token are
   written before [bots.info]: without [users:read] that call closes the app,
   and its card should still say what the token holds. *)
let keeper_bot_identity ~clock ~bot_token ~on_scopes =
  let sleep = Eio.Time.sleep clock in
  let waits = reconnect_waits () in
  Server_slack_open_call.identify
    ~on_scopes
    ~auth_test:(fun () ->
      Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep ~call:(fun () ->
        Slack_rest_client.auth_test ~clock ~token:bot_token ()))
    ~bots_info:(fun ~bot_id ->
      Server_slack_open_call.until_settled ~what:"bots.info" ~waits ~sleep ~call:(fun () ->
        Slack_rest_client.bots_info ~clock ~token:bot_token ~bot_id ()))
    ~users_info:(fun ~user_id ->
      Slack_rest_client.users_info ~wait:Return_at_once ~clock ~token:bot_token ~user_id ())
  |> Result.map (fun bot -> bot.Server_slack_open_call.identity)

(* ---------------------------------------------------------------- *)
(* Start                                                            *)
(* ---------------------------------------------------------------- *)

let workspace_moved =
  "Slack gateway workspace changed; reconnect its owner before accepting events"

(* One app's socket. Its events reach the receiving sites with this app's
   Keeper, bot and token (RFC a-keeper-has-its-own-slack-app §3.3). *)
let run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
    ~app ~mention_channels ~(identity : Slack_socket_client.identity) ~app_token ?initial ?user_directory () =
  let bot_user_id = Some identity.bot.Slack_app.bot_user_id in
  let with_config submit ev =
    let config = Mcp_server.workspace_config state in
    if not (String.equal config.Workspace.base_path gateway_base_path) then
      Server_slack_gateway_app.ingress_refusal workspace_moved
    else
      Server_slack_gateway_app.from_current_socket ~app @@ fun () ->
      Server_slack_names.with_sender_team ~clock ~keeper_name:app.keeper_name ?user_directory ev @@ fun ev ->
      (* A users.info lookup may have yielded during an app replacement. *)
      Server_slack_gateway_app.from_current_socket ~app @@ fun () ->
      submit
        ~dispatch_for_delivery:(fun delivery ->
          Gate_keeper_backend.accept_connector ~delivery ~clock ~config)
        ~base_dir:config.base_path ev
  in
  Slack_socket_client.run ~sw ~env ~identity ~app_token ?initial
    ~on_invalid_bot_identity:(fun coordinates ->
      let event_id =
        match coordinates with
        | Some { channel_id; ts } -> Keeper_external_attention.slack_message_event_id ~channel_id ~ts
        | None -> "unavailable"
      in
      Log.Slack.warn "Slack message refused keeper=%s event_id=%s reason=invalid_bot_identity"
        app.keeper_name event_id)
    ~ping_every_s:(Env_config_slack.ping_interval_sec ())
    ~reconnect_waits:(reconnect_waits ())
    ~trigger_policy:Server_slack_trigger_policy.current_trigger_policy
    ~on_event:
      (Server_slack_controls.after_question_ack ~app ~clock ~bot_user_id
         (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
            Server_slack_event_intake.submit_event ~app ~mention_channels ?user_directory ?bot_user_id ~context_cache ingress
              ~dispatch_for_delivery ~clock ~base_dir ev)))
    ~on_ambient:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         Server_slack_event_intake.submit_ambient_event ~app ?user_directory ?bot_user_id ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_thread_message:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         Server_slack_event_intake.submit_thread_message ~app ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ()

type host_runtime = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  context_cache : Slack_context_cache.t;
  mutable ingress : Connector_ingress_lane.t option;
}

type supervisor = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  ingress : Connector_ingress_lane.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  gateway_base_path : string;
  context_cache : Slack_context_cache.t;
}


type supervisor_state =
  | Never_started
  | Running of supervisor
  | Stopped

let controller_mu = Stdlib.Mutex.create ()
let lifecycle_mu = Eio.Mutex.create ()
let host_runtime_ref : host_runtime option ref = ref None
let supervisor_state : supervisor_state ref = ref Never_started

let approval_ingress () =
  Stdlib.Mutex.protect controller_mu (fun () ->
    match !supervisor_state with
    | Running sup -> Some sup.ingress
    | Never_started | Stopped -> None)
;;

let keeper_controllers : (string, Server_gateway_fiber.t) Hashtbl.t = Hashtbl.create 8
let enabled_order = Server_config_commit_fence.create ()

(* Serialize owner-domain lifecycle transitions ([start_gateways],
   [set_enabled], app reload, reconciliation and stop). *)
let with_lifecycle_lock f =
  Server_gateway_fiber.with_lifecycle_lock lifecycle_mu f

let detach_all_controllers_locked ~force_stopped =
  (if force_stopped then supervisor_state := Stopped
   else
     match !supervisor_state with
     | Running _ | Stopped -> supervisor_state := Stopped
     | Never_started -> ());
  let active_keepers =
    Hashtbl.fold (fun _ ctrl acc -> ctrl :: acc) keeper_controllers []
  in
  Hashtbl.clear keeper_controllers;
  active_keepers

let release_host_runtime (host : host_runtime) =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      (match !host_runtime_ref with
       | Some current when current == host -> host_runtime_ref := None
       | Some _ | None -> ());
      match !supervisor_state with
      | Running current when current.sw == host.sw ->
        detach_all_controllers_locked ~force_stopped:true
      | Running _ | Never_started | Stopped -> [])
  in
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await. *)
  List.iter Server_gateway_fiber.cancel controllers

let stop_all_controllers () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:false)
  in
  List.iter Server_gateway_fiber.cancel controllers;
  List.iter Server_gateway_fiber.await controllers

let cancel_all_controllers_nowait () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:true)
  in
  List.iter Server_gateway_fiber.cancel controllers

let stop_keeper_controller ~keeper_name =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = Hashtbl.find_opt keeper_controllers keeper_name in
      Hashtbl.remove keeper_controllers keeper_name;
      prev)
  in
  Option.iter
    (fun ctrl ->
       Server_gateway_fiber.cancel ctrl;
       Server_gateway_fiber.await ctrl)
    previous

type launch =
  | From_file of (string * Server_slack_keeper_apps.tokens)
  | From_save of Server_slack_app_token_check.checked

let assignment = function
  | From_file pair -> pair
  | From_save checked -> checked.keeper_name, checked.tokens

let run_keeper_gateway_on_switch ~is_stopped ~sw ~env ~state ~ingress ~clock
    ~gateway_base_path ~context_cache launch =
  let keeper_name, tokens = assignment launch in
  Log.Server.info "starting the Slack app of keeper=%s" keeper_name;
  try
    let checked =
      match launch with
      | From_file _ ->
        Slack_apps.verify_file_bot ~keeper_name ~bot_token:tokens.bot_token
          ~identify:(keeper_bot_identity ~clock)
        |> Option.map (Result.map (fun (identity, granted_scopes) ->
          { Server_slack_open_call.identity; granted_scopes }, None))
      | From_save checked -> Some (Ok (checked.bot, Some checked.opening))
    in
    match checked with
    | None -> ()
    | Some (Error error) ->
      if not (is_stopped ()) then begin
        (* RFC §3.3: a failure that does not pass closes the app. *)
        Slack_apps.set_connection ~keeper_name (Gw.Failed (Slack_app.Rejected error));
        Log.Server.error "Slack app of keeper=%s closed before opening: %s" keeper_name
          (Slack_app.call_error_to_string error)
      end
    | Some (Ok (checked, initial)) ->
      if not (is_stopped ()) then begin
        let bot = checked.identity in
        Slack_apps.set_workspace_id ~keeper_name (Some bot.team_id);
        let directory =
          Server_slack_names.open_directories ~sw ~base_dir:gateway_base_path ~keeper_name ~checked
            ~fetch_page:(fun ~types ~cursor ->
              Slack_rest_client.users_conversations ~clock ~token:tokens.bot_token ~types ~cursor ())
            ~fetch_groups:(fun () -> Slack_rest_client.usergroups_list ~clock ~token:tokens.bot_token ())
        in
        let mention_channels =
          Server_slack_names.mention_channels ~sw ~directory ~fetch:(fun ~channel_id ->
            Slack_rest_client.conversations_info ~clock ~token:tokens.bot_token ~channel_id ())
        in
        run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache ~mention_channels
          ~app:{ keeper_name; Server_slack_gateway_app.team_id = bot.team_id; Server_slack_gateway_app.bot_token = tokens.bot_token }
          ~identity:{ Slack_socket_client.keeper_name; bot }
          ~app_token:tokens.app_token ?initial
          ~user_directory:(Server_slack_names.user_directory ~sw ~clock ~fetch:(fun ~user_id ->
            Slack_rest_client.users_info ~clock ~token:tokens.bot_token ~user_id ())) ()
      end
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    if not (is_stopped ()) then begin
      (* Nothing receives for this app any more: its status says so. *)
      Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error "Slack app gateway of keeper=%s crashed: %s" keeper_name
        (Printexc.to_string exn)
    end

let start_supervised_keeper_gateway (sup : supervisor) launch =
  let keeper_name, _ = assignment launch in
  let live () = Option.is_none (Eio.Switch.get_error sup.sw) in
  if live () then begin
    stop_keeper_controller ~keeper_name;
    if live () then
      Server_gateway_fiber.start ~sw:sup.sw
        ~register:(fun fiber ->
          Stdlib.Mutex.protect controller_mu (fun () ->
            Hashtbl.replace keeper_controllers keeper_name fiber))
        ~unregister:(fun fiber ->
          Stdlib.Mutex.protect controller_mu (fun () ->
            match Hashtbl.find_opt keeper_controllers keeper_name with
            | Some current when current == fiber ->
              Hashtbl.remove keeper_controllers keeper_name
            | Some _ | None -> ()))
        ~on_stopped:(fun () ->
          Log.Server.info "stopped the Slack app of keeper=%s" keeper_name)
        (fun ~sw ~is_stopped ->
          run_keeper_gateway_on_switch ~is_stopped ~sw ~env:sup.env
            ~state:sup.state ~ingress:sup.ingress ~clock:sup.clock
            ~gateway_base_path:sup.gateway_base_path
            ~context_cache:sup.context_cache launch)
  end

let reload_keeper_app_locked ~state (checked : Server_slack_app_token_check.checked) =
  let keeper_name = checked.keeper_name in
  match Env_config_slack.unavailable_reason () with
  | Some reason ->
    stop_keeper_controller ~keeper_name;
    Error reason
  | None ->
    stop_keeper_controller ~keeper_name;
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Bot_checked { bot_token = checked.tokens.bot_token; bot = checked.bot.identity });
    Slack_apps.set_granted_scopes ~keeper_name checked.bot.granted_scopes;
    let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
    match current with
    | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
      let gateway_base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      start_supervised_keeper_gateway { sup with state; gateway_base_path } (From_save checked);
      Ok ()
    | Never_started ->
      Log.Server.info
        "Slack app of keeper=%s updated in state without an active gateway supervisor"
        keeper_name;
      Ok ()
    | Running _ | Stopped ->
      Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error
        "Slack app of keeper=%s saved, but gateway supervisor is stopped or unavailable"
        keeper_name;
      Error
        "Slack gateway supervisor is unavailable; app configuration was saved \
         but its live socket could not be started"

let reload_keeper_app ~state checked =
  (* [sup.sw] and each Keeper's [child_sw] belong to the owner domain, while
     HTTP routes may execute on the isolated serving domain. Dispatch switch
     operations onto the owner domain and await prior fiber teardown before
     updating [Slack_apps] and spawning the replacement fiber. *)
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      reload_keeper_app_locked ~state checked))

let stop_keeper_app ~keeper_name =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_keeper_controller ~keeper_name;
      Slack_apps.remove_keeper_app ~keeper_name))

(* RFC a-keeper-has-its-own-slack-app §3.1, §3.7: what each app file becomes,
   once per start. Each app that does not start says why in the log and in
   the connector's error ({!Slack_apps.keeper_app_problems}). *)
let load_keeper_apps ~state =
  match Server_slack_keeper_apps.load ~config:(Mcp_server.workspace_config state) with
  | Error detail ->
    Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread detail ] [];
    Log.Server.error "Slack app files unread; no Keeper app starts: %s" detail;
    []
  | Ok { decisions; stray_files; reservations } ->
    Slack_apps.set_keeper_apps ~reservations
      ~folder_problems:(List.map (fun name -> Slack_apps.Stray_file name) stray_files)
      (List.map
         (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
            match decision with
            | Server_slack_keeper_apps.Refused refusal -> (keeper_name, Slack_apps.Not_starting refusal)
            | Server_slack_keeper_apps.Starts { bot_token; _ } ->
              (keeper_name, Slack_apps.Starting { bot_token }))
         decisions);
    List.iter
      (fun name -> Log.Server.error "Slack app file %s names no Keeper; it is not opened" name)
      stray_files;
    List.filter_map
      (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
         match decision with
         | Server_slack_keeper_apps.Refused refusal ->
           Log.Server.error "Slack app of keeper=%s not started: %s" keeper_name
             (Slack_app.refusal_to_string refusal);
           None
         | Server_slack_keeper_apps.Starts tokens -> Some (keeper_name, tokens))
      decisions

let ensure_ingress (host : host_runtime) =
  match host.ingress with
  | Some ingress -> ingress
  | None ->
    let ingress =
      Connector_ingress_lane.create ~sw:host.sw
        ~on_failure:(fun failure ->
          Log.Server.error "Slack ingress callback failed lane=%s event=%s: %s"
            (Connector_ingress_lane.lane_to_string failure.lane)
            (Connector_ingress_lane.event_id_to_string failure.event_id)
            (Connector_ingress_lane.failure_reason_to_string failure.reason))
        ()
    in
    host.ingress <- Some ingress;
    ingress

let start_supervisor_for_host (host : host_runtime) =
  Slack_apps.begin_keeper_app_load ();
  let keeper_apps =
    try load_keeper_apps ~state:host.state with
    | Eio.Cancel.Cancelled _ as e ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      raise e
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Printexc.raise_with_backtrace exn bt
  in
  (* One clock and supervisor for every gateway: bounds the opening calls,
     durable accept, outbound ACK sends, and live hot-reload fibers even
     when no app is configured yet at server startup. *)
  let ingress = ensure_ingress host in
  let gateway_base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
  let sup =
    { sw = host.sw
    ; env = host.env
    ; state = host.state
    ; ingress
    ; clock = host.clock
    ; gateway_base_path
    ; context_cache = host.context_cache
    }
  in
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Running sup);
  List.iter (fun pair -> start_supervised_keeper_gateway sup (From_file pair)) keeper_apps

let set_enabled ?commit_order ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      if not (Server_config_commit_fence.admits enabled_order commit_order) then Ok ()
      else begin
        if enabled then begin
          Env_config_slack.configure_connector Env_config_slack.Enabled;
          let host_opt =
            Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
          in
          match host_opt with
          | None ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Error "Slack gateway host switch is shutting down"
          | Some host -> (
            let base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
            match Server_slack_trigger_policy.take_saved_trigger_policy ~base_path with
            | Error error ->
              let detail =
                Connector_trigger_policy.gateway_left_off (Server_slack_trigger_policy.trigger_policy_load_error_to_string error)
              in
              State.record_startup_error detail;
              Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
              Log.Server.error
                "Slack trigger-policy configuration rejected during hot-enable (%s)"
                detail;
              Error detail
            | Ok (_ : Gw.trigger_policy) ->
              State.clear_startup_error ();
              let already_running =
                Stdlib.Mutex.protect controller_mu (fun () ->
                  match !supervisor_state with
                  | Running sup -> Option.is_none (Eio.Switch.get_error sup.sw)
                  | Never_started | Stopped -> false)
              in
              try
                if not already_running then start_supervisor_for_host host;
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Ok ()
              with
              | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
              | exn ->
                let detail = Printexc.to_string exn in
                cancel_all_controllers_nowait ();
                State.record_startup_error ("Slack gateway hot-enable failed: " ^ detail);
                Slack_apps.set_keeper_apps ~folder_problems:[] [];
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Error detail)
        end else begin
          Env_config_slack.configure_connector Env_config_slack.Disabled;
          stop_all_controllers ();
          Slack_apps.set_keeper_apps ~folder_problems:[] [];
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
          Ok ()
        end
      end))

let prepare_without_gateway ~state =
  (* stdio restores the same Owner queues, but runs no socket. Load the
     Keeper apps and close each one: no socket receives its hello. *)
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
  match Env_config_slack.connector_state () with
  | Disabled | Invalid_configuration _ ->
    Slack_apps.set_keeper_apps ~folder_problems:[] []
  | Enabled ->
    List.iter
      (fun (keeper_name, _) ->
        Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable))
      (load_keeper_apps ~state)

let start_gateways ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_all_controllers ();
    let clock = Eio.Stdenv.clock env in
    let context_cache =
      Slack_context_cache.create ~max_entries:(Env_config_slack.context_max_entries ()) ()
    in
    let host = { sw; env; state; clock; context_cache; ingress = None } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    match Server_slack_trigger_policy.take_saved_trigger_policy ~base_path with
    | Error error ->
      let detail =
        Connector_trigger_policy.gateway_left_off (Server_slack_trigger_policy.trigger_policy_load_error_to_string error)
      in
      Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      State.record_startup_error detail;
      Log.Server.error
        "Slack trigger-policy configuration rejected; gateway not \
         started (%s)"
        detail
    | Ok (_ : Gw.trigger_policy) ->
      (* In force before disabled/token admission: transport state must not
         substitute a baseline for the policy in the file. One for every app:
         the policy is not per app (RFC a-keeper-has-its-own-slack-app §3.3). *)
      State.clear_startup_error ();
      match Env_config_slack.connector_state () with
      | Invalid_configuration detail ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        State.record_startup_error detail;
        Log.Server.error "%s; Slack gateway not started" detail
      | Disabled ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        Log.Server.info "Slack connector disabled by [slack] enabled=false"
      | Enabled -> start_supervisor_for_host host)

let start ~sw ~env ~state =
  match start_gateways ~sw ~env ~state with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* The auxiliary supervisor isolates startup exceptions. Release any
       restored replies and settle pending discovery before returning the
       original cause to it. *)
    cancel_all_controllers_nowait ();
    State.record_startup_error "Slack gateway startup failed";
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Printexc.raise_with_backtrace exn backtrace
