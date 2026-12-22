(* Server_imessage_in_process_gateway — the iMessage gateway that runs inside
   the server process.

   Shaped after the Slack gateway, minus everything Slack needs and iMessage
   does not: no socket, no handshake, no reconnect, no bot identity, no
   credential. The transport is a local SQLite file and a child process, so
   the only carried state is one integer — the last delivered ROWID. *)

module State = Channel_gate_imessage_state
module Db = Imessage_chat_db

let default_poll_interval_sec = 2.
let min_poll_interval_sec = 0.5

(* Bounded above as well: a cadence measured in hours is a configuration
   mistake that would look like a dead connector. *)
let max_poll_interval_sec = 300.

let resolved_poll_interval_sec () =
  match Env_config_imessage.poll_interval_sec_opt () with
  | None -> Ok default_poll_interval_sec
  | Some raw ->
    (match float_of_string_opt (String.trim raw) with
     | None ->
       Error
         (Printf.sprintf
            "MASC_IMESSAGE_POLL_INTERVAL_SEC is not a number: %S" raw)
     | Some seconds
       when (not (Float.is_finite seconds))
            || seconds < min_poll_interval_sec
            || seconds > max_poll_interval_sec ->
       Error
         (Printf.sprintf
            "MASC_IMESSAGE_POLL_INTERVAL_SEC must be between %g and %g seconds, \
             got %g"
            min_poll_interval_sec max_poll_interval_sec seconds)
     | Some seconds -> Ok seconds)
;;

(* ---- Durable cursor ---- *)

let cursor_path () =
  match Env_config_imessage.cursor_path_opt () with
  | Some path -> Env_config_core.resolve_against_base_path path
  | None ->
    Filename.concat
      (Common.connector_state_dir_of_base
         ~base_path:(Env_config_core.base_path ()) Common.Connector_imessage)
      "cursor.json"
;;

let cursor_to_json rowid =
  Yojson.Safe.to_string (`Assoc [ "last_rowid", `Int rowid ])
;;

(* A cursor file that cannot be read is an error rather than a restart from
   zero: zero would redeliver every message Messages.app has ever stored. *)
let cursor_of_json content =
  match Yojson.Safe.from_string content with
  | exception Yojson.Json_error detail ->
    Error ("cursor file is not JSON: " ^ detail)
  | `Assoc fields ->
    (match List.assoc_opt "last_rowid" fields with
     | Some (`Int rowid) when rowid >= 0 -> Ok rowid
     | Some (`Int rowid) ->
       Error (Printf.sprintf "cursor last_rowid must not be negative: %d" rowid)
     | Some _ -> Error "cursor field last_rowid must be an integer"
     | None -> Error "cursor file has no last_rowid field")
  | _ -> Error "cursor file must be a JSON object"
;;

let read_cursor () =
  let path = cursor_path () in
  match Fs_compat.load_file_opt path with
  | exception Sys_error detail -> Error detail
  | None -> Ok 0
  | Some content -> cursor_of_json content
;;

let write_cursor rowid =
  let path = cursor_path () in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file_atomic path (cursor_to_json rowid)
;;

(* ---- Inbound projection ---- *)

let conversation_id ~chat_identifier =
  Printf.sprintf "imessage:chat:%s" chat_identifier
;;

(* An iMessage conversation is bound to exactly one keeper, so a message
   arriving on a bound conversation is addressed to that keeper by
   construction. There is no @mention to detect and no ambient tier: an
   unbound conversation is not this connector's traffic at all. *)
let inbound_message_of_row ~keeper_name (row : Db.inbound_row) :
  Channel_gate.inbound_message =
  { channel = State.channel
  ; channel_user_id = row.sender
  ; (* Messages.app gives a handle, not a display name; the handle is the
       identity and doubles as the label. [display_name] on the row is the
       group chat's name, not the author's. *)
    channel_user_name = row.sender
  ; (* iMessage has no workspace. The empty string is the gate's stringly
       absence; the typed [delivery.workspace_id] carries [None]. *)
    channel_workspace_id = ""
  ; keeper_name
  ; content = row.text
  ; idempotency_key = Printf.sprintf "imessage-msg-%d" row.rowid
  ; metadata =
      [ "conversation_id", conversation_id ~chat_identifier:row.chat_identifier
      ; "external_message_id", string_of_int row.rowid
      ; "imessage.chat_identifier", row.chat_identifier
      ; "imessage.rowid", string_of_int row.rowid
      ; "mentions_bound_keeper", "true"
      ]
      @
      if String.equal row.display_name "" then []
      else [ "imessage.chat_display_name", row.display_name ]
  }
;;

let delivery_of_row ~(row : Db.inbound_row) :
  (Gate_keeper_backend.connector_delivery, string) result =
  let chat_guid =
    if String.equal (String.trim row.chat_guid) "" then None
    else Some row.chat_guid
  in
  Result.map
    (fun continuation_channel ->
       { Gate_keeper_backend.continuation_channel
       ; fork_candidate = None
       ; mention_source = Gate_keeper_backend.Message_body
       ; surface =
           Surface_ref.Gate
             { label = State.channel
             ; address =
                 [ "connector", State.channel
                 ; ( "conversation_id"
                   , conversation_id ~chat_identifier:row.chat_identifier )
                 ; "external_message_id", string_of_int row.rowid
                 ]
             }
       ; conversation_id =
           Some (conversation_id ~chat_identifier:row.chat_identifier)
       ; external_message_id = Some (string_of_int row.rowid)
       ; attachments = []
       ; workspace_id = None
       })
    (Keeper_continuation_channel.imessage ~chat_identifier:row.chat_identifier
       ~chat_guid ~user_id:row.sender)
;;

(* ---- Cursor decision ---- *)

type disposition =
  | Consume
  | Retry of string

(* The at-least-once boundary, stated once.

   A validation failure is permanent — the same row will fail the same way
   forever — so leaving the cursor on it would wedge the conversation behind
   one bad message. A dispatch or internal failure is the accept not having
   happened, so the row is still owed and the cursor stays. *)
let disposition_of_outcome = function
  | Ok (_ : Channel_gate.outbound_message) -> Consume
  | Error (Channel_gate.Validation error) ->
    Log.Server.warn
      "imessage: dropping a message the gate rejected as invalid (%s)"
      (Channel_gate.validation_error_to_string error);
    Consume
  | Error Channel_gate.Dispatch_unavailable ->
    Retry "keeper dispatch unavailable"
  | Error (Channel_gate.Keeper_error detail) -> Retry ("keeper error: " ^ detail)
  | Error (Channel_gate.Internal detail) -> Retry ("internal error: " ^ detail)
;;

module For_testing = struct
  let cursor_to_json = cursor_to_json
  let cursor_of_json = cursor_of_json
  let read_cursor = read_cursor
  let conversation_id = conversation_id
  let inbound_message_of_row = inbound_message_of_row
  let disposition_of_outcome = disposition_of_outcome
end

(* ---- Poll loop ---- *)

let handle_row ~dispatch_for_delivery ~(row : Db.inbound_row) =
  match State.resolve_keeper_for_channel_result ~channel_id:row.chat_identifier with
  | Error error ->
    (* The binding store could not be read, so whether this row belongs to a
       keeper is unknown. Unknown is not "unbound"; the row is still owed. *)
    Retry
      ("binding store unreadable: "
       ^ Channel_gate_binding_store.binding_store_error_to_string error)
  | Ok None ->
    (* Messages.app carries the operator's whole personal correspondence. A
       conversation nobody bound is not this connector's traffic, and passing
       it to a keeper would forward private mail. *)
    Consume
  | Ok (Some resolution) ->
    (match delivery_of_row ~row with
     | Error detail ->
       Log.Server.warn
         "imessage: skipping row %d with invalid delivery coordinates: %s"
         row.rowid detail;
       Consume
     | Ok delivery ->
       let message =
         inbound_message_of_row ~keeper_name:resolution.State.keeper_name row
       in
       disposition_of_outcome
         (Channel_gate.handle_inbound
            ~dispatch:(dispatch_for_delivery delivery) message))
;;

let refresh_self_chat_guid ~db_path =
  match Env_config_imessage.self_chat_guid_opt () with
  | Some guid -> State.record_self_chat_guid guid
  | None ->
    (match
       Eio_guard.run_in_systhread ~label:"imessage-self-chat-guid" (fun () ->
         Db.resolve_self_chat_guid ~db_path)
     with
     | Ok (Some guid) -> State.record_self_chat_guid guid
     | Ok None | Error _ -> ())
;;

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
let last_enabled_commit_order : Runtime.config_commit_order option ref = ref None
let last_config_commit_order : Runtime.config_commit_order option ref = ref None

let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()
;;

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
;;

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
;;

let start_supervised_poll (host : host_runtime) ~db_path ~reply_mode ~poll_interval ~initial_cursor =
  if Option.is_some (Eio.Switch.get_error host.sw) then ()
  else begin
    stop_controller ();
    if Option.is_some (Eio.Switch.get_error host.sw) then ()
    else begin
      let clock = Eio.Stdenv.clock host.env in
      let dispatch_for_delivery delivery =
        Gate_keeper_backend.accept_connector ~delivery ~clock
          ~config:(Mcp_server.workspace_config host.state)
      in
      Log.Server.info
        "imessage: starting in-process gateway (reply_mode=%s interval=%gs cursor=%d)"
        (State.reply_mode_to_string reply_mode)
        poll_interval initial_cursor;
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
                      let rec loop cursor =
                        Eio.Switch.check child_sw;
                        Eio.Time.sleep clock poll_interval;
                        if is_stopped () then ()
                        else begin
                          (* Self-chat mode needs a target; the conversation may not exist
                             when the server boots, so keep looking rather than deciding
                             once at startup that replies are impossible forever. *)
                          refresh_self_chat_guid ~db_path;
                          match
                            Eio_guard.run_in_systhread ~label:"imessage-chat-db-poll" (fun () ->
                              Db.read_new_batch ~db_path ~after_rowid:cursor)
                          with
                          | Error read_error ->
                            if not (is_stopped ()) then (
                              State.record_poll_error (Db.error_to_string read_error);
                              loop cursor)
                          | Ok batch ->
                            if not (is_stopped ()) then begin
                              let cursor, stopped_reason =
                                Db.process_batch ~cursor ~persist:write_cursor
                                  ~handle:(fun row ->
                                    match handle_row ~dispatch_for_delivery ~row with
                                    | Consume -> Ok ()
                                    | Retry reason -> Error reason)
                                  batch
                              in
                              (match stopped_reason with
                               | None -> State.record_poll_ok ~cursor_rowid:cursor
                               | Some reason ->
                                 State.record_poll_error reason;
                                 Log.Server.warn
                                   "imessage: batch stopped at cursor %d (%s)" cursor reason);
                              loop cursor
                            end
                        end
                      in
                      try loop initial_cursor with
                      | Eio.Cancel.Cancelled _ as e -> raise e
                      | exn ->
                        if not (is_stopped ()) then begin
                          let detail = Printexc.to_string exn in
                          State.record_poll_error ("gateway crashed: " ^ detail);
                          Log.Server.error "imessage: in-process gateway crashed: %s" detail
                        end
                    end)
                with
                | Gateway_stopped ->
                  Log.Server.info "stopped in-process iMessage gateway"
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Gateway_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped in-process iMessage gateway"
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end
;;

let start_for_host_if_enabled (host : host_runtime) =
  match Env_config_imessage.connector_state () with
  | Env_config_imessage.Invalid_configuration detail ->
    State.record_startup_error detail;
    State.record_not_started ();
    Log.Server.error "%s; iMessage gateway not started" detail;
    Error detail
  | Env_config_imessage.Disabled ->
    State.clear_startup_error ();
    State.record_not_started ();
    Log.Server.info "iMessage connector disabled by [imessage] enabled=false";
    Ok ()
  | Env_config_imessage.Enabled ->
    (match State.configured_reply_mode (), resolved_poll_interval_sec () with
     | Error detail, (Ok _ | Error _) | Ok _, Error detail ->
       State.record_startup_error detail;
       State.record_not_started ();
       Log.Server.error
         "imessage: configuration rejected; gateway not started (%s)" detail;
       Error detail
     | Ok reply_mode, Ok poll_interval ->
       let db_path = Db.default_db_path () in
       (match Db.check_access ~db_path with
        | Error denial ->
          let detail = Db.error_to_string denial in
          State.record_startup_error detail;
          State.record_not_started ();
          Log.Server.warn "imessage: in-process gateway not started (%s)" detail;
          Ok ()
        | Ok () ->
          State.record_self_chat_guid "";
          refresh_self_chat_guid ~db_path;
          (match read_cursor () with
           | Error detail ->
             let msg = "cursor unreadable: " ^ detail in
             State.record_startup_error msg;
             State.record_not_started ();
             Log.Server.error
               "imessage: cursor unreadable; gateway not started (%s)" detail;
             Error msg
           | Ok initial_cursor ->
             State.clear_startup_error ();
             start_supervised_poll host ~db_path ~reply_mode ~poll_interval ~initial_cursor;
             Ok ())))
;;

let check_commit_order_superseded cell commit_order =
  let superseded =
    match commit_order, !cell with
    | Some order, Some prev -> Runtime.compare_config_commit_order order prev < 0
    | Some _, None | None, (Some _ | None) -> false
  in
  if not superseded then
    (match commit_order with
     | Some order -> cell := Some order
     | None -> ());
  superseded
;;

let effective_base_path ~base_path ~host_opt =
  match base_path with
  | Some _ as bp -> bp
  | None ->
    Option.map
      (fun (host : host_runtime) ->
         (Mcp_server.workspace_config host.state).Workspace.base_path)
      host_opt
;;

let reload_disk_imessage_config ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Server_connector_credentials.load_imessage_config ~path
;;

let set_enabled ?commit_order ?base_path ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      if check_commit_order_superseded last_enabled_commit_order commit_order then Ok ()
      else if enabled then begin
        let host_opt =
          Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
        in
        let validated =
          match effective_base_path ~base_path ~host_opt with
          | None -> Ok ()
          | Some bp ->
            (match reload_disk_imessage_config ~base_path:bp with
             | Ok (_disk_state, runtime_cfg) ->
               (* Enabling also reads the full section. Fence delayed edits
                  even when the active controller already has these settings. *)
               if not (check_commit_order_superseded last_config_commit_order commit_order)
                  && Env_config_imessage.runtime_config () <> runtime_cfg
               then (
                 stop_controller ();
                 State.record_not_started ();
                 Env_config_imessage.configure_runtime_config runtime_cfg);
               Ok ()
             | Error err ->
               let detail =
                 Server_connector_credentials.connector_config_error_to_string err
               in
               Env_config_imessage.configure_connector
                 (Env_config_imessage.Invalid_configuration detail);
               stop_controller ();
               State.record_startup_error detail;
               State.record_not_started ();
               Log.Server.error
                 "imessage: hot-enable refused due to invalid [imessage] config (%s)"
                 detail;
               Error detail)
        in
        match validated with
        | Error detail ->
          Gate_connector_announce.changed ~connector_id:State.connector_id;
          Error detail
        | Ok () ->
          Env_config_imessage.configure_connector Env_config_imessage.Enabled;
          (match host_opt with
           | None ->
             State.clear_startup_error ();
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             Ok ()
           | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             Error "iMessage gateway host switch is shutting down"
           | Some host ->
             let already_running =
               Stdlib.Mutex.protect controller_mu (fun () -> Option.is_some !active_controller)
             in
             let res =
               if already_running then (
                 State.clear_startup_error ();
                 Ok ())
               else start_for_host_if_enabled host
             in
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             res)
      end else begin
        Env_config_imessage.configure_connector Env_config_imessage.Disabled;
        stop_controller ();
        State.clear_startup_error ();
        State.record_not_started ();
        Gate_connector_announce.changed ~connector_id:State.connector_id;
        Ok ()
      end))
;;

let reload_config ?commit_order ?base_path ?runtime_config () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      if check_commit_order_superseded last_config_commit_order commit_order then Ok ()
      else begin
        let host_opt =
          Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
        in
        (* An in-flight poll must finish persisting its cursor to the old path. *)
        stop_controller ();
        State.record_not_started ();
        Option.iter Env_config_imessage.configure_runtime_config runtime_config;
        (* When recovering from Invalid_configuration (e.g. an invalid
           [imessage] setting fixed via imessage/config or config/patch),
           re-read committed runtime.toml so valid configs transition out of
           Invalid_configuration according to [imessage].enabled. *)
        (match Env_config_imessage.connector_state () with
         | Env_config_imessage.Invalid_configuration _ ->
           (match effective_base_path ~base_path ~host_opt with
            | Some bp ->
              (match reload_disk_imessage_config ~base_path:bp with
               | Ok (disk_state, disk_cfg) ->
                 Env_config_imessage.configure_runtime_config
                   (Option.value ~default:disk_cfg runtime_config);
                 Env_config_imessage.configure_connector disk_state;
                 State.clear_startup_error ()
               | Error err ->
                 let detail =
                   Server_connector_credentials.connector_config_error_to_string err
                 in
                 Env_config_imessage.configure_connector
                   (Env_config_imessage.Invalid_configuration detail);
                 State.record_startup_error detail)
            | None -> ())
         | Env_config_imessage.Enabled | Env_config_imessage.Disabled -> ());
        match Env_config_imessage.connector_state () with
        | Env_config_imessage.Disabled ->
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:State.connector_id;
          Ok ()
        | Env_config_imessage.Invalid_configuration detail ->
          State.record_startup_error detail;
          Gate_connector_announce.changed ~connector_id:State.connector_id;
          Error detail
        | Env_config_imessage.Enabled ->
          match host_opt with
          | None ->
            State.clear_startup_error ();
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Error "iMessage gateway host switch is shutting down"
          | Some host ->
            let res = start_for_host_if_enabled host in
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            res
      end))
;;

let start ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_controller ();
    let host = { sw; env; state } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    ignore (start_for_host_if_enabled host : (unit, string) result))
;;
