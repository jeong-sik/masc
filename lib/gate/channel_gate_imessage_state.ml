(* Channel_gate_imessage_state — iMessage in-process connector state.

   Liveness is held in [Atomic] values the poll fiber owns, so no reader can
   disagree with the writer about a file path, an env var, freshness or
   meaning.

   Shaped after {!Channel_gate_slack_state}. iMessage differs in what carries
   messages — a local SQLite file and osascript rather than a socket and REST —
   and in having no bot identity, no credential and no message editing. *)

module Store = Channel_gate_binding_store

type binding = Store.binding =
  { channel_id : string
  ; keeper_name : string
  }

let connector_id = "imessage"
let display_name = "iMessage"
let channel = "imessage"
let imessage_path ~filename () =
  Filename.concat
    (Common.connector_state_dir_of_base
       ~base_path:(Env_config_core.base_path ()) Common.Connector_imessage)
    filename
;;

let binding_store_path = imessage_path ~filename:Common.connector_bindings_filename
let binding_audit_path = imessage_path ~filename:Common.connector_binding_audit_filename

(* iMessage has no Discord-style guild, so audit events omit guild_id. *)
let binding_store =
  Store.create ~connector_id ~binding_store_path ~binding_store_read_path:binding_store_path
    ~binding_audit_path ~binding_audit_read_path:binding_audit_path
    ~guild_id_field:Store.Omit
;;

let read_bindings_result () = Store.read_bindings_result binding_store
let read_recent_audit ~limit = Store.read_recent_audit binding_store ~limit

(* ---- Reply routing ---- *)

type reply_mode =
  | Self_chat
  | Source_chat

let reply_mode_to_string = function
  | Self_chat -> "self-chat"
  | Source_chat -> "source-chat"
;;

let parse_reply_mode raw =
  match String.lowercase_ascii (String.trim raw) with
  | "self-chat" -> Ok Self_chat
  | "source-chat" -> Ok Source_chat
  | other ->
    Error
      (Printf.sprintf
         "unknown reply mode %S: expected \"self-chat\" or \"source-chat\""
         other)
;;

(* Unset and unrecognised are different answers. Unset takes the documented
   default; a typo is reported, because a reply routed to the wrong
   conversation is only visible to whoever wrongly received it. *)
let configured_reply_mode () =
  match Env_config_imessage.reply_mode_opt () with
  | None -> Ok Self_chat
  | Some raw -> parse_reply_mode raw
;;

(* ---- Liveness ----

   The poll is the transport, so the poll is the liveness. One definition,
   read both by [status_json] and by the [Channel_gate_connector.STATUS] export
   [connected]. *)

type poll_state =
  | Not_started
  | Polling
  | Degraded of string

(* What the last look for the note-to-self conversation found. Not having
   looked, finding none and failing to look ask something else of the operator,
   so each is its own answer. *)
type self_chat =
  | Not_looked_up
  | Known of string
  | Absent
  | Unreadable of string

let poll_state_ref : poll_state Atomic.t = Atomic.make Not_started
let cursor_rowid_ref : int Atomic.t = Atomic.make 0
let self_chat_ref : self_chat Atomic.t = Atomic.make Not_looked_up
let startup_error : string option Atomic.t = Atomic.make None

let equal_poll_state previous next =
  match previous, next with
  | Not_started, Not_started | Polling, Polling -> true
  | Degraded previous, Degraded next -> String.equal previous next
  | (Not_started | Polling | Degraded _), (Not_started | Polling | Degraded _) -> false
;;

let equal_self_chat previous next =
  match previous, next with
  | Not_looked_up, Not_looked_up | Absent, Absent -> true
  | Known previous, Known next | Unreadable previous, Unreadable next ->
    String.equal previous next
  | ( (Not_looked_up | Known _ | Absent | Unreadable _)
    , (Not_looked_up | Known _ | Absent | Unreadable _) ) -> false
;;

(* The poll state, the self chat and the startup error each feed what the
   connector list draws, so a write that changes one tells its readers
   (RFC-0480 §3.4). The cursor moves with every poll and is not drawn. *)
let publish cell ~equal next =
  let previous = Atomic.exchange cell next in
  if not (equal previous next) then Gate_connector_announce.changed ~connector_id
;;

let record_poll_ok ~cursor_rowid =
  Atomic.set cursor_rowid_ref cursor_rowid;
  publish poll_state_ref ~equal:equal_poll_state Polling
;;

let record_poll_error message =
  publish poll_state_ref ~equal:equal_poll_state (Degraded message)
;;

let record_not_started () =
  publish poll_state_ref ~equal:equal_poll_state Not_started
;;

let record_self_chat next = publish self_chat_ref ~equal:equal_self_chat next
let forget_self_chat () = record_self_chat Not_looked_up

(* One failed look says nothing against a conversation that was found, so
   replies keep going there. *)
let record_self_chat_look = function
  | Ok (Some guid) -> record_self_chat (Known guid)
  | Ok None -> record_self_chat Absent
  | Error reason ->
    (match Atomic.get self_chat_ref with
     | Known _ -> ()
     | Not_looked_up | Absent | Unreadable _ -> record_self_chat (Unreadable reason))
;;

(* A configured handle needs no look, so it serves before the gateway starts
   and while chat.db cannot be read. *)
let self_chat () =
  match Env_config_imessage.self_chat_guid_opt () with
  | Some guid -> Known guid
  | None -> Atomic.get self_chat_ref
;;

let record_startup_error message =
  publish startup_error ~equal:(Option.equal String.equal) (Some message)
;;

let clear_startup_error () =
  publish startup_error ~equal:(Option.equal String.equal) None
;;

let poll_state_connected = function
  | Polling -> true
  | Not_started | Degraded _ -> false
;;

let poll_state_error = function
  | Degraded reason -> reason
  | Not_started | Polling -> ""
;;

(* ---- Status ---- *)

let chat_db_path () = Imessage_chat_db.default_db_path ()

let chat_db_error () =
  match Imessage_chat_db.check_access ~db_path:(chat_db_path ()) with
  | Ok () -> ""
  | Error denial -> Imessage_chat_db.error_to_string denial
;;

(* Where a reply goes in self-chat mode, or why it cannot go out. The status
   and the reply itself give the same reason. *)
let self_chat_target = function
  | Known guid -> Ok guid
  | Not_looked_up ->
    Error
      "iMessage has not started, so it has not looked for the note-to-self \
       conversation and no reply can go out"
  | Absent ->
    Error
      "Messages.app holds no note-to-self conversation: iMessage receives but \
       every reply fails. Send yourself a message there, or set \
       MASC_IMESSAGE_SELF_CHAT_GUID"
  | Unreadable reason ->
    Error
      ("the note-to-self conversation could not be looked up, so every reply \
        fails: " ^ reason)
;;

(* In self-chat mode a reply needs a note-to-self handle. Without one the
   connector receives and cannot answer, which is the same kind of half-working
   Slack reports for a missing bot token, so it is part of the verdict rather
   than a surprise at send time. *)
let reply_target_error ~self_chat reply_mode =
  match reply_mode with
  | Source_chat -> ""
  | Self_chat ->
    (match self_chat_target self_chat with Ok _ -> "" | Error message -> message)
;;

(* One reading of the connector. The poll state and the self chat are each read
   once: the rendered [connected] is computed from [poll_state], and [error] is
   built from the same two values the record shows. *)
type status =
  { available : bool
  ; enabled : bool
  ; config_state : Channel_gate_connector.config_state
  ; error : string
  ; poll_state : poll_state
  ; reply_mode : reply_mode
  ; self_chat : self_chat
  ; cursor_rowid : int
  ; chat_db_path : string
  ; chat_db_readable : bool
  ; binding_store_path : string
  ; audit_path : string
  ; binding_read : (binding list, string) result
  ; recent_audit : Yojson.Safe.t list
  ; updated_at : string
  }

let imessage_config_value () : Channel_gate_connector.imessage_config =
  let self_chat_guid_opt = Env_config_imessage.self_chat_guid_opt () in
  let masked_self_chat_guid =
    match self_chat_guid_opt with
    | Some guid -> Imessage_chat_db.redact_chat_guid guid
    | None -> ""
  in
  { Channel_gate_connector.reply_mode =
      Option.value ~default:"" (Env_config_imessage.reply_mode_opt ())
  ; poll_interval_sec = Result.to_option (Env_config_imessage.poll_interval_sec ())
  ; chat_db_path = Option.value ~default:"" (Env_config_imessage.chat_db_path_opt ())
  ; self_chat_guid = masked_self_chat_guid
  ; self_chat_guid_configured = Option.is_some self_chat_guid_opt
  ; cursor_path = Option.value ~default:"" (Env_config_imessage.cursor_path_opt ())
  }
;;

let imessage_poll_state_of : poll_state -> Channel_gate_connector.imessage_poll_state =
  function
  | Not_started -> Imessage_not_started
  | Polling -> Imessage_polling
  | Degraded _ -> Imessage_degraded
;;

let imessage_reply_mode_of : reply_mode -> Channel_gate_connector.imessage_reply_mode =
  function
  | Self_chat -> Imessage_self_chat
  | Source_chat -> Imessage_source_chat
;;

let imessage_self_chat_of : self_chat -> Channel_gate_connector.imessage_self_chat =
  function
  | Not_looked_up -> Self_chat_not_looked_up
  | Known _ -> Self_chat_known
  | Absent -> Self_chat_absent
  | Unreadable reason -> Self_chat_unreadable reason
;;

let read_status ~audit_limit =
  let setting = Env_config_imessage.connector_state () in
  let config_state = Channel_gate_connector.config_state_of_switch setting in
  let enabled = setting = Env_config_imessage.Enabled in
  let startup_error = Atomic.get startup_error in
  let startup_ok = Option.is_none startup_error in
  let poll_state = Atomic.get poll_state_ref in
  let self_chat = self_chat () in
  let binding_read =
    read_bindings_result () |> Result.map_error Store.binding_store_error_to_string
  in
  let binding_store_read_ok = Result.is_ok binding_read in
  let binding_error =
    match binding_read with Ok _ -> None | Error error -> Some error
  in
  let reply_mode_result = configured_reply_mode () in
  let reply_mode_error =
    match reply_mode_result with Ok _ -> "" | Error message -> message
  in
  let reply_mode =
    match reply_mode_result with Ok mode -> mode | Error _ -> Self_chat
  in
  let chat_db_error = chat_db_error () in
  let reply_target_error = reply_target_error ~self_chat reply_mode in
  let available =
    enabled && startup_ok && binding_store_read_ok
    && String.equal chat_db_error ""
    && String.equal reply_mode_error ""
    && String.equal reply_target_error ""
  in
  (* NDT-OK: status_json is a dashboard observation boundary; this timestamp
     reports freshness and is not used for control flow. *)
  let updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
  (* A recorded startup error is why the gateway is not running and everything
     else is downstream of it, so it stays the whole message. Otherwise report
     every independent reason at once rather than letting one mask the rest. *)
  let error =
    match startup_error with
    | Some message -> message
    | None ->
      (match setting with
       | Env_config_imessage.Disabled ->
         Option.value binding_error ~default:""
       | Env_config_imessage.Invalid_configuration detail ->
         [ binding_error; Some detail ]
         |> List.filter_map Fun.id
         |> String.concat "; "
       | Env_config_imessage.Enabled ->
         [ binding_error
         ; (if String.equal chat_db_error "" then None else Some chat_db_error)
         ; (if String.equal reply_mode_error "" then None else Some reply_mode_error)
         ; (if String.equal reply_target_error "" then None
            else Some reply_target_error)
         ; (let poll_error = poll_state_error poll_state in
            if String.equal poll_error "" then None else Some poll_error)
         ]
         |> List.filter_map Fun.id
         |> String.concat "; ")
  in
  { available
  ; enabled
  ; config_state
  ; error
  ; poll_state
  ; reply_mode
  ; self_chat
  ; cursor_rowid = Atomic.get cursor_rowid_ref
  ; chat_db_path = chat_db_path ()
  ; chat_db_readable = String.equal chat_db_error ""
  ; binding_store_path = binding_store_path ()
  ; audit_path = binding_audit_path ()
  ; binding_read
  ; recent_audit = read_recent_audit ~limit:audit_limit
  ; updated_at
  }
;;

let snapshot_of_status (status : status) : Channel_gate_connector.snapshot =
  { available = status.available
  ; connected = status.enabled && poll_state_connected status.poll_state
  ; stale = false
  ; error = status.error
  ; updated_at = status.updated_at
  ; bot_token_present = None
  ; credential_source = None
  ; imessage =
      Some
        { Channel_gate_connector.poll_state = imessage_poll_state_of status.poll_state
        ; reply_mode = imessage_reply_mode_of status.reply_mode
        ; self_chat = imessage_self_chat_of status.self_chat
        ; cursor_rowid = status.cursor_rowid
        ; chat_db_readable = status.chat_db_readable
        }
  ; imessage_config = Some (imessage_config_value ())
  ; runtime = Channel_gate_connector.Polling status.config_state
  ; details =
      [ "status_source", `String "in_process_gateway"
      ; "chat_db_path", `String status.chat_db_path
      ]
  }

let rows_of_status (status : status) : Channel_gate_connector.rows =
  { binding_read = status.binding_read
  ; target_rows = Channel_gate_connector.Channel_rows
  ; binding_store_path = status.binding_store_path
  ; audit_path = status.audit_path
  ; recent_audit = status.recent_audit
  }

let read ?(audit_limit = 10) () =
  let status = read_status ~audit_limit in
  snapshot_of_status status, rows_of_status status

let snapshot () = fst (read ())

let status_json () =
  let snapshot, rows = read () in
  Channel_gate_connector.snapshot_status_json ~channel ~rows snapshot

let bind ~channel_id ~keeper_name ~actor_name =
  Store.bind binding_store ~channel_id ~keeper_name ~actor_name
  |> Result.map (fun () -> status_json ())

let bind_if ~still ~channel_id ~keeper_name ~actor_name =
  Store.bind ~still binding_store ~channel_id ~keeper_name ~actor_name

let unbind_internal ?expected_keeper_name ~channel_id ~actor_name () =
  Store.unbind binding_store ?expected_keeper_name ~channel_id ~actor_name ()
  |> Result.map (fun () -> status_json ())

let unbind ~channel_id ~actor_name =
  unbind_internal ~channel_id ~actor_name ()
;;

let unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name =
  unbind_internal ~expected_keeper_name ~channel_id ~actor_name ()
;;

(* ---- In-process gateway support ---- *)

type keeper_binding_resolution =
  { keeper_name : string
  ; incoming_channel_id : string
  ; bound_channel_id : string
  }

(* An iMessage conversation has one identifier and no thread hierarchy, so
   resolution is a single exact lookup — no parent fallback like Discord. *)
let resolve_keeper_for_channel_result ~channel_id =
  let normalized = String.trim channel_id in
  if String.equal normalized "" then Ok None
  else (
    match read_bindings_result () with
    | Error error -> Error error
    | Ok candidates ->
      (match Store.find_binding_by_channel_id candidates ~channel_id:normalized with
       | Some b ->
         Ok
           (Some
              { keeper_name = b.keeper_name
              ; incoming_channel_id = normalized
              ; bound_channel_id = b.channel_id
              })
       | None -> Ok None))
;;

(* Presence surface. Recomputed per call — no cached state. *)
let bound_channels ~keeper_name =
  Store.bound_channels_result binding_store ~keeper_name
;;

let connected () =
  Env_config_imessage.is_enabled () && poll_state_connected (Atomic.get poll_state_ref)

(* ---- Outbound ---- *)

let reply_target ~chat_guid =
  match Env_config_imessage.unavailable_reason () with
  | Some reason -> Error reason
  | None ->
    (match configured_reply_mode () with
     | Error message -> Error message
     | Ok Source_chat ->
       (match chat_guid with
        | Some guid when not (String.equal (String.trim guid) "") -> Ok (String.trim guid)
        | Some _ | None ->
          Error
            "source-chat reply mode, but the message carried no Messages.app chat \
             handle to reply to")
     | Ok Self_chat -> self_chat_target (self_chat ()))
;;

let send_message ?timeout_sec ~chat_guid ~content () =
  Imessage_applescript.send ?timeout_sec ~chat_guid ~text:content ()
;;
