module Api=Telegram_rest_client
module Custody=Telegram_poll_custody
module State=Channel_gate_telegram_state
let ( let* )=Result.bind
let accept_update ?base_dir ~claim_root ~resolve ~dispatch_for_delivery ~bot_user_id ~operation_id (update:Api.update) =
  let ignore reason =
    let* () = Keeper_telegram_ingress_claim.ensure_unclaimed ~root:claim_root ~operation_id
      |> Result.map_error Keeper_telegram_ingress_claim.error_to_string in
    Ok(Custody.Intentionally_ignored reason) in
  match update.kind with
  | Api.Unsupported -> ignore Custody.Unsupported_update
  | Message message | Edited_message message ->
    match message.sender_chat_id,message.from_user with
    | Some _,_ | None,None -> ignore Custody.Unsupported_update
    | None,Some user when user.is_bot -> ignore Custody.Bot_message
    | None,Some user ->
      let content=match message.text,message.caption with Some text,_ -> text | None,Some caption -> caption | None,None -> "" in
      if String.trim content="" then ignore Custody.Empty_message
      else
        let channel_id=Int64.to_string message.chat_id in
        let* keeper=resolve ~channel_id in
        match keeper with
        | None -> ignore Custody.Unbound_chat
        | Some keeper_name ->
          (match base_dir, message.chat_title with
           | Some base_dir, Some title ->
             Keeper_connector_names.remember ~base_dir ~connector:State.channel
               ~scope:Keeper_connector_names.Channel ~id:channel_id ~name:title ()
           | None, (Some _ | None) | Some _, None -> ());
          let reply_to_message_id=Some message.message_id in
          let* continuation_channel=Keeper_continuation_channel.telegram ~bot_user_id ~chat_id:message.chat_id
            ~message_thread_id:message.message_thread_id ~direct_messages_topic_id:message.direct_messages_topic_id
            ~reply_to_message_id ~user_id:user.id in
          let conversation_id=Keeper_telegram_coordinates.conversation_id ~bot_user_id ~chat_id:message.chat_id
            ~message_thread_id:message.message_thread_id ~direct_messages_topic_id:message.direct_messages_topic_id in
          let external_message_id=string_of_int message.message_id in
          let delivery:Gate_keeper_backend.connector_delivery={continuation_channel;fork_candidate=None;mention_source = Gate_keeper_backend.Message_body;
            surface=Keeper_telegram_coordinates.surface ~bot_user_id ~chat_id:message.chat_id
              ~message_thread_id:message.message_thread_id ~direct_messages_topic_id:message.direct_messages_topic_id ~reply_to_message_id;
            conversation_id=Some conversation_id;external_message_id=Some external_message_id;workspace_id=None; attachments=[]} in
          let kind=match update.kind with Message _ -> "message" | Edited_message _ -> "edited_message" | Unsupported -> "unsupported" in
          let inbound:Channel_gate.inbound_message={channel=State.channel;channel_user_id=Int64.to_string user.id;
            channel_user_name=(match user.username with None -> user.first_name | Some username -> username);
            channel_workspace_id="";keeper_name;content;idempotency_key=operation_id;
            metadata=["conversation_id",conversation_id;"external_message_id",external_message_id;
              "telegram.update_id",Int64.to_string update.update_id;"telegram.event_kind",kind;"mentions_bound_keeper","true"]} in
          let submit () =
            let optional value = function None -> `Null | Some v -> value v in
            let string value = `String value in
            let identity = `Assoc [
              "bot_user_id",`Intlit(Int64.to_string bot_user_id);
              "update_id",`Intlit(Int64.to_string update.update_id);
              "inbound",`Assoc ["channel",string inbound.channel;
                "channel_user_id",string inbound.channel_user_id;"channel_user_name",string inbound.channel_user_name;
                "channel_workspace_id",string inbound.channel_workspace_id;"keeper_name",string inbound.keeper_name;
                "content",string inbound.content;"idempotency_key",string inbound.idempotency_key;
                "metadata",`List(List.map(fun(k,v)->`List[string k;string v]) inbound.metadata)];
              "delivery",`Assoc ["continuation_channel",Keeper_continuation_channel.to_yojson delivery.continuation_channel;
                "surface",Surface_ref.to_json delivery.surface;
                "conversation_id",optional string delivery.conversation_id;
                "external_message_id",optional string delivery.external_message_id;
                "workspace_id",optional string delivery.workspace_id]] in
            let* () = Keeper_telegram_ingress_claim.ensure ~root:claim_root ~operation_id ~identity
              |> Result.map_error Keeper_telegram_ingress_claim.error_to_string in
            match Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) inbound with
            | Ok outbound -> Ok(Custody.Accepted outbound)
            | Error(Channel_gate.Validation Gate_protocol.Empty_content) -> ignore Custody.Empty_message
            | Error(Channel_gate.Validation (Gate_protocol.Content_too_long _)) ->
              Log.Server.warn "telegram: update %Ld rejected by Gate content limit" update.update_id;
              ignore Custody.Oversized_message
            | Error ((Channel_gate.Validation (Gate_protocol.Empty_keeper_name | Empty_channel_user_id | Empty_idempotency_key)
                     | Keeper_error _ | Dispatch_unavailable | Internal _) as error) ->
              Error(Channel_gate.gate_error_to_string error)
          in
          match Channel_gate.validate inbound with
          | Ok () -> submit ()
          | Error Gate_protocol.Empty_content -> ignore Custody.Empty_message
          | Error (Gate_protocol.Content_too_long _) -> ignore Custody.Oversized_message
          | Error ((Gate_protocol.Empty_keeper_name | Empty_channel_user_id | Empty_idempotency_key) as error) ->
            Error (Channel_gate.gate_error_to_string (Channel_gate.Validation error))

module For_testing = struct let accept_update=accept_update end

exception Gateway_stopped

type host_runtime = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
}

type fiber_controller = {
  generation : int;
  host_sw : Eio.Switch.t;
  cancel : unit -> unit;
  done_p : unit Eio.Promise.t;
}

let controller_mu = Stdlib.Mutex.create ()
let lifecycle_mu = Eio.Mutex.create ()
let host_runtime_ref : host_runtime option ref = ref None
let active_controller : fiber_controller option ref = ref None
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime_config_projection.config_commit_order option ref = ref None

let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()

let release_host_runtime (host : host_runtime) =
  let controller =
    Stdlib.Mutex.protect controller_mu (fun () ->
      (match !host_runtime_ref with
       | Some current when current == host -> host_runtime_ref := None
       | Some _ | None -> ());
      match !active_controller with
      | Some ctrl when ctrl.host_sw == host.sw ->
        active_controller := None;
        Some ctrl
      | Some _ | None -> None)
  in
  Option.iter (fun ctrl -> ctrl.cancel ()) controller

let stop_controller () =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = !active_controller in
      active_controller := None;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous

let start_supervised_gateway (host : host_runtime) =
  if Option.is_some (Eio.Switch.get_error host.sw) then ()
  else begin
    stop_controller ();
    if Option.is_some (Eio.Switch.get_error host.sw) then ()
    else begin
      let clock = Eio.Stdenv.clock host.env in
      let pause () =
        Eio.Time.sleep clock (Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec ())
      in
      let config = Mcp_server.workspace_config host.state in
      let resolve ~channel_id =
        State.resolve_keeper_for_channel_result ~channel_id
        |> Result.map_error Channel_gate_binding_store.binding_store_error_to_string
      in
      let dispatch_for_delivery delivery =
        Gate_keeper_backend.accept_connector ~delivery ~clock ~config
      in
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
      let controller = { generation; host_sw = host.sw; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        active_controller := Some controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match !active_controller with
          | Some current when current.generation = generation ->
            active_controller := None
          | Some _ | None -> ())
      in
      State.record_starting ();
      try
        Eio.Fiber.fork ~sw:host.sw (fun () ->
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
                            | None -> Eio.Switch.fail child_sw Gateway_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Gateway_stopped;
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Gateway_stopped
                    else begin
                      let rec loop () =
                        Eio.Switch.check child_sw;
                        if is_stopped () then ()
                        else
                          match Env_config_telegram.bot_token_opt () with
                          | None ->
                            State.record_not_configured ()
                          | Some token ->
                            let result =
                              let* client = Api.create ~token |> Result.map_error (fun e -> Custody.Api e) in
                              let bot_root ~bot_user_id =
                                Filename.concat
                                  (Common.connector_state_dir_of_base ~base_path:config.base_path
                                     Common.Connector_telegram)
                                  (Int64.to_string bot_user_id)
                              in
                              let path ~bot_user_id = Filename.concat (bot_root ~bot_user_id) "cursor.json" in
                              let* custody = Custody.open_cursor ~clock ~client ~path () in
                              let bot_user_id = Custody.bot_user_id custody in
                              let* report =
                                Custody.step ~clock custody ~now:(fun () -> Eio.Time.now clock)
                                  ~poll_timeout_sec:30
                                  ~accept:
                                    (accept_update ~base_dir:config.base_path
                                       ~claim_root:(Filename.concat (bot_root ~bot_user_id) "claims")
                                       ~resolve ~dispatch_for_delivery ~bot_user_id)
                                  ()
                              in
                              Ok (bot_user_id, report)
                            in
                            if not (is_stopped ()) then begin
                              (match result with
                               | Ok (bot_user_id, report) ->
                                 State.record_poll_ok ~bot_user_id ~next_offset:report.next_offset
                               | Error error ->
                                 State.record_error (Format.asprintf "%a" Custody.pp_error error);
                                 (match error with
                                  | Custody.Api (Api.Api_error { retry_after = Some seconds; _ }) ->
                                    Eio.Time.sleep clock (float_of_int seconds)
                                  | Api
                                      ( Invalid_request _ | Invalid_response _ | Transport_failed
                                      | Http_status _ | Api_error { retry_after = None; _ } )
                                  | Cursor_refused _ | Acceptance_refused _ | Storage_failed _ ->
                                    pause ()));
                              loop ()
                            end
                      in
                      try loop () with
                      | Eio.Cancel.Cancelled _ as exn -> raise exn
                      | exn ->
                        if not (is_stopped ()) then begin
                          let msg = "gateway failed: " ^ Printexc.exn_slot_name exn in
                          State.record_error msg;
                          Log.Server.error "telegram: %s" msg
                        end
                    end)
                with
                | Gateway_stopped ->
                  Log.Server.info "stopped in-process Telegram gateway"
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Gateway_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped in-process Telegram gateway"
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end

let start_for_host_if_enabled (host : host_runtime) =
  match Env_config_telegram.connector_state () with
  | Env_config_telegram.Invalid_configuration detail ->
    State.record_not_configured ();
    Log.Server.error "%s; Telegram gateway not started" detail;
    Error detail
  | Env_config_telegram.Disabled ->
    State.record_not_configured ();
    Log.Server.info "Telegram connector disabled by [telegram] enabled=false";
    Ok ()
  | Env_config_telegram.Enabled ->
    (match Env_config_telegram.bot_token_opt () with
     | None ->
       State.record_not_configured ();
       Log.Server.warn "TELEGRAM_BOT_TOKEN is unset; in-process Telegram gateway not started";
       Ok ()
     | Some _ ->
       start_supervised_gateway host;
       Ok ())

let set_enabled ?commit_order ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      let superseded =
        match commit_order, !last_enabled_commit_order with
        | Some order, Some prev -> Runtime_config_projection.compare_config_commit_order order prev < 0
        | Some _, None | None, (Some _ | None) -> false
      in
      if superseded then Ok ()
      else begin
        (match commit_order with
         | Some order -> last_enabled_commit_order := Some order
         | None -> ());
        if enabled then begin
          Env_config_telegram.configure_connector Env_config_telegram.Enabled;
          let host_opt =
            Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
          in
          match host_opt with
          | None ->
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Error "Telegram gateway host switch is shutting down"
          | Some host ->
            let already_running =
              Stdlib.Mutex.protect controller_mu (fun () -> Option.is_some !active_controller)
            in
            let res = if already_running then Ok () else start_for_host_if_enabled host in
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            res
        end else begin
          Env_config_telegram.configure_connector Env_config_telegram.Disabled;
          stop_controller ();
          State.record_not_configured ();
          Gate_connector_announce.changed ~connector_id:State.connector_id;
          Ok ()
        end
      end))

let reload_credentials () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_controller ();
      match Env_config_telegram.connector_state () with
      | Env_config_telegram.Disabled | Env_config_telegram.Invalid_configuration _ ->
        State.record_not_configured ();
        Gate_connector_announce.changed ~connector_id:State.connector_id;
        Ok ()
      | Env_config_telegram.Enabled ->
        (match Env_config_telegram.bot_token_opt () with
         | None ->
           State.record_not_configured ();
           Gate_connector_announce.changed ~connector_id:State.connector_id;
           Ok ()
         | Some _ ->
           let host_opt =
             Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
           in
           match host_opt with
           | None ->
             State.record_starting ();
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             Ok ()
           | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             Error "Telegram gateway host switch is shutting down"
           | Some host ->
             let res = start_for_host_if_enabled host in
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             res)))

let start ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_controller ();
    let host = { sw; env; state } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    ignore (start_for_host_if_enabled host : (unit, string) result))
