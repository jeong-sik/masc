module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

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
   the bot token belongs to and the bot's name. A failure that may pass is
   retried in the app's own fiber. The scopes Slack names for the token are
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
  |> Result.map (fun bot -> bot.Server_slack_open_call.identity)

module For_testing = struct
  let after_question_ack = Server_slack_controls.after_question_ack
  let from_current_socket = Server_slack_gateway_app.from_current_socket
  let submit_event = Server_slack_event_intake.submit_event ?prior_join:None
  let with_sender_team = Server_slack_names.with_sender_team
  let submit_ambient_event = Server_slack_event_intake.submit_ambient_event
  let submit_thread_message = Server_slack_event_intake.submit_thread_message
  let suggested_prompts_for_keeper = Server_slack_inbound.suggested_prompts_for_keeper
  (* A message without files: the Keeper reads what was written. *)
  let record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id ~channel_name
      ~thread_ts ~ts ~user_id ~user_name ~content ~mentions_bot ~route ~urgency =
    Server_slack_original_messages.record_external_attention ~admission:[] ~activity_team_id:None ~base_dir ~keeper_name ~team_id
      ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~authored_text:content ~text:content
      ~files:[] ~mentions_bot ~route ~urgency
  let resolve_event_identity = Server_slack_names.resolve_event_identity
end

(* ---------------------------------------------------------------- *)
(* Start                                                            *)
(* ---------------------------------------------------------------- *)

let workspace_moved =
  "Slack gateway workspace changed; reconnect its owner before accepting events"

(* One app's socket. Its events reach the receiving sites with this app's
   Keeper, bot and token (RFC a-keeper-has-its-own-slack-app §3.3). *)
let run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
    ~app ~(identity : Slack_socket_client.identity) ~app_token ?initial ?team_id ?user_directory () =
  let bot_user_id = Some identity.bot.Slack_app.bot_user_id in
  let with_config submit ev =
    let config = Mcp_server.workspace_config state in
    if not (String.equal config.Workspace.base_path gateway_base_path) then
      Server_slack_gateway_app.ingress_refusal workspace_moved
    else
      Server_slack_gateway_app.from_current_socket ~app @@ fun () ->
      let* ev = Server_slack_names.with_sender_team ~clock ?user_directory ev in
      (* A users.info lookup may have yielded during an app replacement. *)
      Server_slack_gateway_app.from_current_socket ~app @@ fun () ->
      submit
        ~dispatch_for_delivery:(fun delivery ->
          Gate_keeper_backend.accept_connector ~delivery ~clock ~config)
        ~base_dir:config.base_path ev
  in
  Slack_socket_client.run ~sw ~env ~identity ~app_token ?initial
    ~ping_every_s:(Env_config_slack.ping_interval_sec ())
    ~reconnect_waits:(reconnect_waits ())
    ~trigger_policy:Server_slack_trigger_policy.current_trigger_policy
    ~on_event:
      (Server_slack_controls.after_question_ack ~app ~clock ~bot_user_id
         (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
            Server_slack_event_intake.submit_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
              ~dispatch_for_delivery ~clock ~base_dir ev)))
    ~on_ambient:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         Server_slack_event_intake.submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_thread_message:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         Server_slack_event_intake.submit_thread_message ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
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

exception Keeper_app_stopped

type fiber_controller = {
  generation : int;
  cancel : unit -> unit;
  done_p : unit Eio.Promise.t;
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

let keeper_controllers : (string, fiber_controller) Hashtbl.t = Hashtbl.create 8
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime.config_commit_order option ref = ref None

(* Serialize owner-domain lifecycle transitions ([start_gateways],
   [set_enabled], app reload, reconciliation and stop) without poisoning
   the mutex on exception or failing outside an Eio fiber in unit tests. *)
let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()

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
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await [done_p]. *)
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_all_controllers () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:false)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers;
  List.iter (fun ctrl -> Eio.Promise.await ctrl.done_p) controllers

let cancel_all_controllers_nowait () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:true)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_keeper_controller ~keeper_name =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = Hashtbl.find_opt keeper_controllers keeper_name in
      Hashtbl.remove keeper_controllers keeper_name;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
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
        |> Option.map (Result.map (fun bot -> bot, None))
      | From_save checked -> Some (Ok (checked.bot.identity, Some checked.opening))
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
    | Some (Ok (bot, initial)) ->
      if not (is_stopped ()) then begin
        Slack_apps.set_workspace_id ~keeper_name (Some bot.team_id);
        Server_slack_names.learn_channel_names ~sw ~clock ~keeper_name ~bot_token:tokens.bot_token;
        Server_slack_names.learn_usergroup_names ~sw ~clock ~base_dir:gateway_base_path ~keeper_name
          ~bot_token:tokens.bot_token;
        run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
          ~app:{ keeper_name; Server_slack_gateway_app.team_id = bot.team_id; Server_slack_gateway_app.bot_token = tokens.bot_token }
          ~identity:{ Slack_socket_client.keeper_name; bot }
          ~app_token:tokens.app_token ?initial ~team_id:bot.team_id
          ~user_directory:(Server_slack_names.user_directory_of ~clock ~bot_token:tokens.bot_token) ()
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
  if Option.is_some (Eio.Switch.get_error sup.sw) then ()
  else begin
    stop_keeper_controller ~keeper_name;
    if Option.is_some (Eio.Switch.get_error sup.sw) then ()
    else begin
      let generation = Atomic.fetch_and_add next_controller_gen 1 + 1 in
      let stopped = Atomic.make false in
      let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
      let done_p, resolve_done = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let finish_once () =
        if Atomic.compare_and_set resolved false true then
          Eio.Promise.resolve resolve_done ()
      in
      let cancel () =
        Atomic.set stopped true;
        match Atomic.exchange cancel_fn None with
        | Some fn -> fn ()
        | None -> ()
      in
      let controller = { generation; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        Hashtbl.replace keeper_controllers keeper_name controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match Hashtbl.find_opt keeper_controllers keeper_name with
          | Some current when current.generation = generation ->
            Hashtbl.remove keeper_controllers keeper_name
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:sup.sw (fun () ->
          Fun.protect
            ~finally:(fun () ->
              clear_if_current ();
              finish_once ())
            (fun () ->
              if is_stopped () then ()
              else
                try
                  Eio.Switch.run (fun child_sw ->
                    Eio.Switch.on_release child_sw (fun () -> Atomic.set cancel_fn None);
                    Atomic.set cancel_fn
                      (Some
                         (fun () ->
                            match Eio.Switch.get_error child_sw with
                            | Some _ -> ()
                            | None -> Eio.Switch.fail child_sw Keeper_app_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    (* Yield after wiring the child switch so hot-reload callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    run_keeper_gateway_on_switch ~is_stopped ~sw:child_sw ~env:sup.env
                      ~state:sup.state ~ingress:sup.ingress ~clock:sup.clock
                      ~gateway_base_path:sup.gateway_base_path
                      ~context_cache:sup.context_cache launch)
                with
                | Keeper_app_stopped ->
                  Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Keeper_app_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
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
      let superseded =
        match commit_order, !last_enabled_commit_order with
        | Some order, Some prev -> Runtime.compare_config_commit_order order prev < 0
        | Some _, None | None, (Some _ | None) -> false
      in
      if superseded then Ok ()
      else begin
        (match commit_order with
         | Some order -> last_enabled_commit_order := Some order
         | None -> ());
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
            match Server_slack_trigger_policy.resolved_trigger_policy_for_base_path ~base_path with
            | Error error ->
              let detail = Server_slack_trigger_policy.trigger_policy_load_error_to_string error in
              State.record_startup_error detail;
              Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
              Log.Server.error
                "Slack trigger-policy configuration rejected during hot-enable (%s)"
                detail;
              Error detail
            | Ok configured ->
              Server_slack_trigger_policy.apply_trigger_policy ?commit_order configured;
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
    match Server_slack_trigger_policy.resolved_trigger_policy_for_base_path ~base_path with
    | Error error ->
      let detail = Server_slack_trigger_policy.trigger_policy_load_error_to_string error in
      Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      State.record_startup_error detail;
      Log.Server.error
        "Slack trigger-policy configuration rejected; gateway not \
         started (%s)"
        detail
    | Ok configured ->
      (* Publish configuration before disabled/token admission; transport state
         must not substitute a baseline for the operator's configured policy.
         Once for every app: the policy is not per app (RFC
         a-keeper-has-its-own-slack-app §3.3). *)
      Server_slack_trigger_policy.apply_trigger_policy configured;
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
