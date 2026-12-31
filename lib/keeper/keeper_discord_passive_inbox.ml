open Result.Syntax
module Sql = Keeper_sqlite_observation_io

type item = Message | Reaction of { user_id : string; emoji : string }

type scope =
  | All
  | One of { conversation_id : string; message_id : string; item : item }
  | Before of { conversation_id : string; trigger_message_id : string }

type receipt = Retained | Already_pending
type replay_outcome = Replayed | Owner_changed

type message =
  { surface : Surface_ref.t
  ; display_name : string option
  ; content : string
  }

type admission_error = Unavailable of string | Incompatible of string

(* A standalone transcript can be owned by its caller without a Keeper
   record. It must never inherit a registered Keeper's pending messages. *)
type recipient = Identified of Keeper_id.Uid.t | Uidless | Transcript_only

let recipient ~base_path ~keeper_name =
  let of_id = function Some uid -> Identified uid | None -> Uidless in
  match Keeper_registry.get ~base_path keeper_name with
  | Some current -> Ok (of_id current.meta.keeper_id)
  | None ->
    let path = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
        (Keeper_runtime_root_entry.keeper_basename ~keeper_name Metadata) in
    match Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_path path with
    | Ok (Some meta) when String.equal meta.name keeper_name -> Ok (of_id meta.keeper_id)
    | Ok None -> Ok Transcript_only
    | Ok (Some meta) ->
      Error (Printf.sprintf "cannot verify Discord Keeper metadata: %s names %s" path meta.name)
    | Error Keeper_meta_store.(Unreadable detail | Invalid_json detail | Not_current detail) ->
      Error (Printf.sprintf "cannot verify Discord Keeper metadata: %s: %s" path detail)
;;

type ownership = Current | Replaced | Unknown

let ownership ~current expected =
  match current, expected with
  | Identified live, Identified original ->
    if Keeper_id.Uid.equal live original then Current else Replaced
  | Uidless, Uidless | Transcript_only, Transcript_only -> Current
  | Transcript_only, (Identified _ | Uidless) -> Unknown
  | Identified _, (Uidless | Transcript_only) | Uidless, (Identified _ | Transcript_only) -> Replaced
;;

let capture_keeper ~base_path ~keeper_name =
  let read () = recipient ~base_path ~keeper_name in
  let no_metadata = "the Keeper has no metadata" in
  match read () with
  | Error detail -> Fun.const (Error detail)
  | Ok Transcript_only -> Fun.const (Error no_metadata)
  | Ok ((Identified _ | Uidless) as expected) ->
    fun () ->
      let* current = read () in
      match ownership ~current expected with
      | Current -> Ok ()
      | Replaced -> Error "the Keeper was replaced"
      | Unknown -> Error no_metadata
;;

type attention =
  { author_is_user_message : bool
  ; prepare : redact:(string -> string) -> message ->
      refresh:(string -> string) -> (message, admission_error) result
  ; reauthorize : unit -> (unit, admission_error) result
  ; confirm : unit -> (unit, string) result
  }

type payload =
  { surface : Surface_ref.t
  ; author_id : string
  ; display_name : string option
  ; content : string
  ; reaction_emoji : string option
  }

type pending =
  { sequence : int64
  ; recipient : recipient
  ; conversation_id : string
  ; message_id : string
  ; identity : string
  ; payload : payload
  ; encoded : string
  }

let event_id ~conversation_id ~message_id item =
  let key =
    match item with
    | Message ->
      Keeper_external_attention.discord_message_dedupe_key ~conversation_id ~message_id
    | Reaction { user_id; emoji } ->
      (* This is also the delivery identity of reactions already in chat history. *)
      String.concat "\n" [ "discord-reaction"; conversation_id; message_id; user_id; emoji ]
  in
  Keeper_external_attention.event_id_of_dedupe_key key
;;

let item_of_payload payload =
  match payload.reaction_emoji with
  | None -> Message
  | Some emoji -> Reaction { user_id = payload.author_id; emoji }
;;

let database_name = "discord_passive_inbox.sqlite3"
let journal_name = database_name ^ Common.sqlite_journal_suffix

let path ~base_path =
  Filename.concat (Keeper_chat_store.chat_dir base_path) database_name
;;

let error ~operation ~detail = operation ^ ": " ^ detail

let on_cleanup ~operation ~detail =
  Log.Keeper.warn "Discord passive inbox %s: %s" operation detail
;;

let journal = Sqlite_file.Delete

let file_exists ?(lookup = false) path =
  match Unix.lstat path with
  | stat ->
    if lookup && stat.Unix.st_kind = Unix.S_DIR then Ok false
    else if stat.Unix.st_kind = Unix.S_REG && stat.st_nlink = 1 then Ok true
    else Error "Discord passive inbox path is not a uniquely linked regular file"
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
;;

type access = Read | Admit of { ownership_root : string } | Settle

let initialize db =
  Sql.exec ~error db ~operation:"initialize passive inbox"
    {|BEGIN IMMEDIATE;
      CREATE TABLE IF NOT EXISTS pending (
        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
        keeper TEXT NOT NULL,
        conversation TEXT NOT NULL,
        message TEXT NOT NULL,
        identity TEXT NOT NULL,
        payload TEXT NOT NULL,
        confirmation INTEGER NOT NULL DEFAULT 0 CHECK (confirmation IN (0, 1, 2)),
        UNIQUE (keeper, conversation, identity)
      );
      PRAGMA user_version=1;
      COMMIT;|}
;;

let schema_version db =
  let* value = Sql.scalar ~error ~on_cleanup db "PRAGMA user_version;" in
  match Sqlite3.Data.to_int64 value with
  | Some (0L | 1L as version) -> Ok version
  | Some _ | None -> Error "unsupported passive inbox schema version"
;;

let with_db_at ?(lookup = false) ~path ~access ~missing f =
  Eio_guard.run_in_systhread ~label:__FUNCTION__ (fun () ->
    let writable = match access with Read -> false | Admit _ | Settle -> true in
    let* present = file_exists ~lookup path in
    let before_open () =
      match access with
      | Read | Settle -> file_exists path |> Result.map (fun _ -> ())
      | Admit { ownership_root } ->
        (match
           Keeper_fs_durable_directory.ensure ~before_prepare:(fun () -> ())
             ~before_directory_fsync:(fun _ -> ()) ~ownership_root
             (Filename.dirname path)
         with
         | Error (Directory_chain_failed _) -> Error "cannot prepare passive inbox directory"
         | Error (Operation_failed (exn, _)) -> Error (Printexc.to_string exn)
         | Ok _ -> file_exists path |> Result.map (fun _ -> ()))
    in
    let open_writer path =
      match access with
      | Admit _ -> Sqlite3.db_open path
      | Read | Settle -> Sqlite3.db_open ~mode:`NO_CREATE path
    in
    match access, present with
    | Read, false -> Ok missing
    | Settle, false -> Error "passive inbox disappeared before settlement"
    | (Read | Settle), true | Admit _, _ ->
      try
        Sql.with_database ~open_writer ~label:__FUNCTION__ ~before_open ~error ~on_cleanup
          ~close:Sqlite3.db_close ~journal ~create:writable ~path
          (fun db ->
            let* () =
              if writable then (
                let* () = Sql.exec ~error db ~operation:"set busy timeout"
                    "PRAGMA busy_timeout=5000;" in
                let* () =
                  Sqlite_file.set_journal db journal
                  |> Result.map_error Sqlite_file.journal_error_to_string
                in
                Sql.exec ~error db ~operation:"set durability"
                  "PRAGMA synchronous=EXTRA;")
              else Ok ()
            in
            let* version = schema_version db in
            match access, version with
            | Read, 0L -> Ok missing
            | Settle, 0L -> Error "passive inbox schema disappeared before settlement"
            | Read, _ -> f db
            | (Admit _ | Settle), _ ->
              let* () = if version = 0L then initialize db else Ok () in
              let* value = f db in
              (* Keep SQLite's locking discipline on the data inode. EXTRA
                 syncs the database. This sync confirms its directory entry. *)
              Directory_fsync.run (Filename.dirname path);
              Ok value)
      with
      | Sys_error detail -> Error detail
      | Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
      | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error detail)
;;

let with_db ?lookup ~base_path ~access ~missing f =
  with_db_at ?lookup ~path:(path ~base_path) ~access ~missing f
;;

let text value = Sqlite3.Data.TEXT value

let execute db ~operation query bindings =
  Sql.statement ~error ~on_cleanup db ~operation query (fun stmt ->
    let* () = Sql.bind ~error db stmt bindings in
    Sql.done_ ~error db stmt ~operation)
;;

let rows db ~operation query bindings read =
  Sql.statement ~error ~on_cleanup db ~operation query (fun stmt ->
    let* () = Sql.bind ~error db stmt bindings in
    let rec collect acc =
      match Sql.step stmt with
      | Done -> Ok (List.rev acc)
      | Failed rc -> Error (Sql.failure ~error db ~operation rc)
      | Row ->
        let* row = read stmt in
        collect (row :: acc)
    in
    collect [])
;;

let payload_to_json ~recipient payload =
  `Assoc
    [ "recipient", (match recipient with
        | Identified uid -> Keeper_id.uid_to_yojson uid
        | Uidless -> `Null
        | Transcript_only -> `String "transcript")
    ; "surface", Surface_ref.to_json payload.surface
    ; "author_id", `String payload.author_id
    ; "display_name", Json_encode.string_opt payload.display_name
    ; "content", `String payload.content
    ; "reaction_emoji", Json_encode.string_opt payload.reaction_emoji
    ]
;;

let discord_surface = function
  | Surface_ref.Discord _ as surface -> Ok surface
  | Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _ ->
    Error "passive Discord receipt has a different surface"
;;

let payload_of_string raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> Error detail
  | `Assoc fields
    when List.sort String.compare (List.map fst fields)
         = [ "author_id"; "content"; "display_name"; "reaction_emoji"; "recipient"; "surface" ] ->
    let json = `Assoc fields in
    let* recipient =
      match List.assoc_opt "recipient" fields with
      | Some `Null -> Ok Uidless
      | Some (`String "transcript") -> Ok Transcript_only
      | Some (`String uid) ->
        Keeper_id.Uid.of_string uid |> Result.map (fun id -> Identified id)
        |> Result.map_error (fun _ -> "invalid passive receipt Keeper ID")
      | _ -> Error "invalid passive receipt recipient"
    in
    let* surface =
      match List.assoc_opt "surface" fields with
      | None -> Error "passive receipt lacks its surface"
      | Some value -> Result.bind (Surface_ref.of_json value) discord_surface
    in
    let* author_id = Json_util.require_string json "author_id" in
    let* content = Json_util.require_string json "content" in
    let* display_name =
      match List.assoc_opt "display_name" fields with
      | Some `Null -> Ok None
      | Some (`String name) -> Ok (Some name)
      | None | Some _ -> Error "invalid passive receipt display name"
    in
    let* reaction_emoji =
      match List.assoc_opt "reaction_emoji" fields with
      | Some `Null -> Ok None
      | Some (`String emoji) -> Ok (Some emoji)
      | None | Some _ -> Error "invalid passive receipt reaction emoji"
    in
    Ok (recipient, { surface; author_id; display_name; content; reaction_emoji })
  | _ -> Error "passive receipt is not an object"
;;

let check_coordinates ~conversation_id ~message_id surface =
  let* surface = discord_surface surface in
  match surface with
  | Surface_ref.Discord { guild_id; channel_id; _ }
    when String.equal conversation_id (Keeper_discord_conversation.id ~guild_id ~channel_id)
         && Keeper_passive_context.is_message_id message_id -> Ok ()
  | Discord _ | Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _ ->
    Error "passive receipt coordinates do not match its Discord surface"
;;

let check_item ~message_id = function
  | Message -> Ok ()
  | Reaction { user_id; emoji } ->
    if Keeper_passive_context.is_message_id user_id
    then Keeper_chat_store_row_codec.check_reaction { emoji; reacted_message_id = message_id }
    else Error "a passive reaction needs a Discord user id"
;;

let check_keeper keeper_name =
  Keeper_id.Keeper_name.of_string keeper_name |> Result.map (fun _ -> ())
;;

type replay_owner =
  { mutex : Cross_context_mutex.t
  ; lifetime : unit ref Atomic.t
  }

let replay_owners = Hashtbl.create 8
let replay_registry_lock = Mutex.create ()

let replay_owner ~base_path ~keeper_name =
  let key = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  Mutex.protect replay_registry_lock (fun () ->
    match Hashtbl.find_opt replay_owners key with
    | Some owner -> owner
    | None ->
      let owner = { mutex = Cross_context_mutex.create (); lifetime = Atomic.make (ref ()) } in
      Hashtbl.add replay_owners key owner;
      owner)
;;

let with_write_transaction db f =
  let* () = Sql.exec ~error db ~operation:"begin passive inbox write" "BEGIN IMMEDIATE;" in
  let rollback () =
    match Sql.exec ~error db ~operation:"rollback passive inbox write" "ROLLBACK;" with
    | Ok () -> ()
    | Error detail -> on_cleanup ~operation:"rollback" ~detail
  in
  match f () with
  | Ok value ->
    (match Sql.exec ~error db ~operation:"commit passive inbox write" "COMMIT;" with
     | Ok () -> Ok value
     | Error _ as failure -> rollback (); failure)
  | Error _ as failure -> rollback (); failure
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    rollback ();
    Printexc.raise_with_backtrace exn backtrace
;;

let store_receipt db ~keeper_name ~conversation_id ~message_id ~identity encoded =
  let* receipts =
    rows db ~operation:"retain passive receipt"
      {|INSERT INTO pending (keeper, conversation, message, identity, payload)
        VALUES (?, ?, ?, ?, ?) ON CONFLICT (keeper, conversation, identity)
        DO UPDATE SET confirmation = CASE pending.confirmation WHEN 1 THEN 2 ELSE 1 END
        RETURNING confirmation;|}
      [ text keeper_name; text conversation_id; text message_id; text identity; text encoded ]
      (fun stmt ->
         match Sqlite3.Data.to_int64 (Sqlite3.column stmt 0) with
         | Some 0L -> Ok Retained
         | Some (1L | 2L) -> Ok Already_pending
         | Some _ | None -> Error "invalid passive receipt confirmation")
  in
  match receipts with
  | [ receipt ] ->
    (* A passive candidate retires only once an admitted receipt exists.
       The two can coexist across a crash and still share one event key. *)
    let* () =
      if String.equal identity (event_id ~conversation_id ~message_id Message) then
        execute db ~operation:"confirm deferred passive admission"
          "DELETE FROM pending WHERE keeper = ? AND conversation = ? AND identity = ?;"
          [ text keeper_name; text conversation_id; text ("deferred:" ^ identity) ]
      else Ok () in
    Ok receipt
  | _ -> Error "expected one passive admission result"
;;

let store ~base_path ~keeper_name ~conversation_id ~message_id ~identity encoded =
  with_db ~base_path ~access:(Admit { ownership_root = base_path }) ~missing:Already_pending (fun db ->
    store_receipt db ~keeper_name ~conversation_id ~message_id ~identity encoded)
;;

let text_column stmt index =
  match Sqlite3.column stmt index with
  | Sqlite3.Data.TEXT value -> Some value
  | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> None
;;

(* Every row, whichever of the two payload codecs wrote it. A receipt that
   predates owner attribution stays here until purge and still names what it
   names, so no codec decides which rows are read. *)
let decode_live_blob_references_json path =
  with_db_at ~path ~access:Read ~missing:None (fun db ->
    let+ payloads =
      rows db ~operation:"read pending payloads for blob references"
        "SELECT payload FROM pending ORDER BY sequence;" [] (fun stmt ->
          let* raw =
            Option.to_result ~none:"a pending row has no payload text" (text_column stmt 0)
          in
          match Yojson.Safe.from_string raw with
          | json -> Ok json
          | exception Yojson.Json_error detail ->
            Error ("a pending payload is not JSON: " ^ detail))
    in
    Some (`List payloads))
;;

module Deferred = struct
  module Binding = Channel_gate_discord_binding
  module Attention = Keeper_external_attention

  type candidate =
    { item : Keeper_external_attention.item
    ; activity_text : string
    ; authored_text : string option
    ; binding : Channel_gate_discord_binding.row
    ; user_message : bool
    }

  type t =
    { candidate : candidate
    ; sequence : int64
    ; recipient : recipient
    ; message_id : string
    }

  let candidate held = held.candidate
  let message_id held = held.message_id
  let identity id = "deferred:" ^ id

  (* Both snapshots apply. A delayed write may discover a new secret,
     but a removed secret must not reappear after a restart. *)
  let mask ~base_path data =
    let item = data.item in
    let redact = Keeper_chat_store_redaction.redaction_for ~base_dir:base_path
        ~keeper_name:item.keeper_name |> Keeper_secret_redaction.redact_text in
    let mask = Option.map redact in
    let file (a : Attention.attachment) =
      let file = Attention.attachment ~name:(mask a.name)
          ~media_type:(mask a.media_type) ~bytes:a.bytes in
      match a.file_id with None -> file | Some id -> Attention.with_file_id id file
    in
    let surface = match item.conversation.surface with
      | Surface_ref.Discord room -> Surface_ref.Discord { room with channel_name = mask room.channel_name }
      | Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _ -> item.conversation.surface
    in
    let external_message = Option.map
      (fun (m : Attention.external_message_ref) -> { m with surface }) item.external_message in
    let item =
      { item with conversation = { item.conversation with surface }; external_message
      ; content_preview = redact item.content_preview
      ; actor = { item.actor with display_name = mask item.actor.display_name }
      ; attachments = Option.map (List.map file) item.attachments }
    in
    { data with item; activity_text = redact data.activity_text
    ; authored_text = mask data.authored_text }
  ;;

  let coordinates ~conversation_id ~message_id (binding : Binding.row) surface =
    match binding.stance.unmentioned with
    | Ignore -> Error "cannot defer an ignored Discord message"
    | Passive -> check_coordinates ~conversation_id ~message_id surface
    | Wake ->
      (* Only passive history uses snowflake ordering. Wakes retain the
         same connector request identity accepted on the live path. *)
      let* _ = Keeper_chat_delivery_identity.Request_id.of_string message_id in
      match surface with
      | Surface_ref.Discord { guild_id; channel_id; _ }
        when conversation_id = Keeper_discord_conversation.id ~guild_id ~channel_id -> Ok ()
      | Discord _ | Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _ ->
        Error "Discord wake coordinates changed"
  ;;

  let hold ~base_path ~message_id data =
    let keeper_name = data.item.keeper_name in
    let conversation_id = data.item.conversation.conversation_id in
    let* () = coordinates ~conversation_id ~message_id data.binding data.item.conversation.surface in
    let* recipient = recipient ~base_path ~keeper_name in
    let* owner = match recipient with
      | Identified uid -> Ok (Keeper_id.uid_to_yojson uid)
      | Uidless -> Ok `Null
      | Transcript_only -> Error "cannot defer a Discord message without its Keeper"
    in
    let data = mask ~base_path data in
    let encoded = Yojson.Safe.to_string (`Assoc [
      "recipient", owner; "attention", Attention.item_to_json data.item;
      "binding", Binding.encode [data.binding]; "user", `Bool data.user_message;
      "activity", `String data.activity_text;
      "authored", Json_encode.string_opt data.authored_text ])
    in
    store ~base_path ~keeper_name ~conversation_id ~message_id
      ~identity:(identity data.item.event_id) encoded |> Result.map ignore
  ;;

  let decode ~keeper_name stmt =
    let column n = Option.to_result ~none:"invalid deferred Discord column" (text_column stmt n) in
    let* conversation_id = column 1 in
    let* message_id = column 2 in
    let* key = column 3 in
    let* raw = column 4 in
    let malformed = Error "invalid deferred Discord admission" in
    match Sqlite3.Data.to_int64 (Sqlite3.column stmt 0), Yojson.Safe.from_string raw with
    | exception Yojson.Json_error _ -> malformed
    | Some sequence, (`Assoc fields as json) ->
      let field name = Option.to_result ~none:"missing deferred Discord field"
          (List.assoc_opt name fields) in
      let* owner = field "recipient" in
      let* recipient = match owner with
        | `Null -> Ok Uidless
        | `String id -> Keeper_id.Uid.of_string id |> Result.map (fun uid -> Identified uid)
                        |> Result.map_error (fun _ -> "invalid deferred Discord Keeper")
        | _ -> malformed in
      let* binding = field "binding" in
      let* binding = match Binding.decode binding with
        | Ok [row] -> Ok row
        | Ok ([] | _ :: _ :: _) | Error _ -> malformed in
      let* item = Result.bind (field "attention") Attention.item_of_json in
      let* activity_text = Json_util.require_string json "activity" in
      let* user_message = match List.assoc_opt "user" fields with
        | Some (`Bool user) -> Ok user | _ -> malformed in
      let* authored_text = match List.assoc_opt "authored" fields with
        | Some `Null -> Ok None | Some (`String s) -> Ok (Some s) | _ -> malformed in
      let* () = coordinates ~conversation_id ~message_id binding item.conversation.surface in
      if binding.keeper_name <> keeper_name || item.keeper_name <> keeper_name
         || item.conversation.conversation_id <> conversation_id
         || key <> identity item.event_id || item.event_id <> event_id ~conversation_id ~message_id Message
      then malformed
      else Ok { candidate = {item; activity_text; authored_text; binding; user_message};
                recipient; sequence; message_id }
    | _ -> malformed
  ;;

  let pending ~base_path ~keeper_name ?event_id () =
    let filter, params = match event_id with
      | Some id -> "identity = ?", [text (identity id)]
      | None -> "identity GLOB 'deferred:*'", [] in
    (* A directory in place of the DB cannot contain an earlier claim.
       A damaged regular file, a link or an I/O failure are not absence. *)
    with_db ~lookup:true ~base_path ~access:Read ~missing:[] (fun db ->
      rows db ~operation:"read deferred Discord admissions"
        ("SELECT sequence, conversation, message, identity, payload FROM pending WHERE keeper = ? AND "
         ^ filter ^ " ORDER BY sequence;") (text keeper_name :: params) (decode ~keeper_name))
  ;;

  let current ~base_path held =
    let* current = recipient ~base_path ~keeper_name:held.candidate.item.keeper_name in
    match ownership ~current held.recipient with
    | Current -> Ok true
    | Replaced -> Ok false
    | Unknown -> Error "cannot verify deferred Discord Keeper"
  ;;

  let retire ~base_path held =
    let item = held.candidate.item in
    with_db ~base_path ~access:Settle ~missing:() (fun db ->
      execute db ~operation:"settle deferred Discord admission"
        "DELETE FROM pending WHERE keeper = ? AND identity = ? AND sequence = ?;"
        [text item.keeper_name; text (identity item.event_id); Sqlite3.Data.INT held.sequence])
  ;;
end

let until_purged ~base_path ~keeper_name =
  let owner = replay_owner ~base_path ~keeper_name in
  let lifetime = Atomic.get owner.lifetime in
  fun () -> Atomic.get owner.lifetime == lifetime
;;

(* The live callback also supports in-process history reads and an inbox
   storage outage. A deferred candidate is never an admitted receipt. *)
type deferred =
  { recipient : recipient
  ; author : string
  ; user_message : bool
  ; route : Surface_ref.t
  ; resume : refresh:(string -> string) -> (message, admission_error) result
  }

type retry = Awaiting_attention of deferred | Awaiting_storage of string

(* First redacted payload per identity, in reverse admission order. The
   per-Keeper replay mutex serializes changes. Never hold this lock over I/O. *)
let unstored = ref []
let unstored_lock = Mutex.create ()

let waiting key =
  Mutex.protect unstored_lock (fun () -> Option.map (!) (List.assoc_opt key !unstored))
;;

type active_admission = May_record | Confirm_only
type active_message =
  { base_path : string
  ; keeper_name : string
  ; current_owner : unit -> (unit, string) result
  ; held : unit -> bool
  ; held_on_arrival : bool
  }

let active_message ~base_path ~keeper_name ~capture_owner ~conversation_id ~message_id =
  let identity = event_id ~conversation_id ~message_id Message in
  let key = base_path, keeper_name, conversation_id, message_id, identity in
  let held () =
    Option.is_some (waiting key) ||
    match Deferred.pending ~base_path ~keeper_name ~event_id:identity () with
    | Ok pending ->
      List.exists (fun held ->
        (Deferred.candidate held).binding.stance.unmentioned = Channel_gate_discord_binding.Passive)
        pending
    | Error detail ->
      Log.Keeper.warn
        "Discord passive inbox lookup failed for %s, confirming existing work only: %s"
        keeper_name detail;
      true
  in
  let same_lifetime = until_purged ~base_path ~keeper_name in
  let held_on_arrival = held () in
  let present = capture_owner () in
  let current_owner () =
    let* () = present () in
    if same_lifetime () then Ok () else Error "the Keeper's conversation was purged"
  in
  { base_path; keeper_name; current_owner; held; held_on_arrival }
;;

let configuration_available ~base_path ~keeper_name =
  match Keeper_lifecycle_reservation.authorize ~base_path ~keeper_name () with
  | Error ({ purpose = Configuration_removal; _ } as removal) ->
    Error (Keeper_lifecycle_reservation.snapshot_to_string removal)
  | Ok () | Error { purpose = Paused_work_disposition | Keepalive_launch; _ } -> Ok ()
;;

let active_current message =
  let* () = message.current_owner () in
  configuration_available ~base_path:message.base_path ~keeper_name:message.keeper_name
;;

let remember key retry =
  Mutex.protect unstored_lock (fun () ->
    match List.assoc_opt key !unstored with
    | Some slot -> slot := retry
    | None -> unstored := (key, ref retry) :: !unstored)
;;

let forget key =
  Mutex.protect unstored_lock (fun () -> unstored := List.remove_assoc key !unstored)
;;

let store_or_remember
      ((base_path, keeper_name, conversation_id, message_id, identity) as key) encoded =
  let outcome = store ~base_path ~keeper_name ~conversation_id ~message_id ~identity encoded in
  (match outcome with Ok _ -> forget key | Error _ -> remember key (Awaiting_storage encoded));
  outcome
;;

let with_admission_lock ~base_path ~keeper_name f =
  Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    let* () = configuration_available ~base_path ~keeper_name in
    Cross_context_mutex.with_lock (replay_owner ~base_path ~keeper_name).mutex f)
;;

let with_active_admission message f =
  with_admission_lock ~base_path:message.base_path ~keeper_name:message.keeper_name (fun () ->
    let* () = message.current_owner () in
    if message.held_on_arrival || message.held () then f Confirm_only
    else f May_record)
;;

let redactor ~base_path ~keeper_name =
  Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name
  |> Keeper_secret_redaction.redact_text
;;

let encode (_, _, conversation_id, message_id, _) ~recipient ~redact ~author_id ~reaction_emoji
      (original : message) =
  let* () = check_coordinates ~conversation_id ~message_id original.surface in
  (* An older original can predate the current redaction policy. *)
  let payload =
    { surface = original.surface; author_id; display_name = original.display_name
    ; content = redact original.content; reaction_emoji }
  in
  Ok (Yojson.Safe.to_string (payload_to_json ~recipient payload))
;;

let resume ((base_path, keeper_name, _, _, _) as key) deferred =
  let redact = redactor ~base_path ~keeper_name in
  match deferred.resume ~refresh:redact with
  | Error (Unavailable detail) -> Error detail
  | Error (Incompatible detail) -> forget key; Error detail
  | Ok original ->
    let* encoded = encode key ~recipient:deferred.recipient ~redact
        ~author_id:deferred.author ~reaction_emoji:None original in
    remember key (Awaiting_storage encoded);
    Ok encoded
;;

let retain_payload ~base_path ~keeper_name ~current_owner ~attention
      ~conversation_id ~message_id payload =
  let* () = check_keeper keeper_name in
  let* () = check_coordinates ~conversation_id ~message_id payload.surface in
  let item = item_of_payload payload in
  let* () = check_item ~message_id item in
  let identity = event_id ~conversation_id ~message_id item in
  with_admission_lock ~base_path ~keeper_name (fun () ->
    let* recipient = recipient ~base_path ~keeper_name in
    if not (current_owner ()) then Error "passive receipt owner changed before admission"
    else
      let key = base_path, keeper_name, conversation_id, message_id, identity in
      let route = match payload.surface with
        | Surface_ref.Discord room -> Surface_ref.Discord { room with channel_name = None }
        | Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _ -> payload.surface in
      let* encoded =
        match waiting key with
        | Some (Awaiting_storage encoded) ->
          (* A message key omits its speaker and thread parent. *)
          let* () = match attention with None -> Ok () | Some a -> a.confirm () in
          Ok encoded
        | Some (Awaiting_attention deferred)
          when ownership ~current:recipient deferred.recipient = Replaced ->
          forget key;
          Error "passive redelivery changed Keeper"
        | Some (Awaiting_attention deferred) ->
          (match attention with
           | Some a when String.equal deferred.author payload.author_id
                      && deferred.user_message = a.author_is_user_message
                      && Surface_ref.equal deferred.route route -> resume key deferred
           | None | Some _ -> Error "passive redelivery changed sender or parent")
        | None ->
          let redact = redactor ~base_path ~keeper_name in
          let candidate : message =
            { surface = payload.surface; display_name = payload.display_name
            ; content = payload.content }
          in
          let* original =
            match attention with
            | None -> Ok candidate
            | Some { prepare; reauthorize; author_is_user_message; confirm = _ } ->
              let admit = prepare ~redact { candidate with content = redact candidate.content } in
              match admit ~refresh:Fun.id with
              | Ok original -> Ok original
              | Error (Incompatible detail) -> Error detail
              | Error (Unavailable detail) ->
                let resume ~refresh =
                  (* A transcript reader can request replay while the Keeper
                     metadata is unreadable. Purge removes its own candidates
                     under this same mutex. *)
                  if not (current_owner ()) then Error (Unavailable "cannot verify passive owner")
                  else let* () = reauthorize () in admit ~refresh
                in
                remember key (Awaiting_attention
                  { recipient; author = payload.author_id; user_message = author_is_user_message
                  ; route; resume });
                Error detail
          in
          encode key ~recipient ~redact ~author_id:payload.author_id ~reaction_emoji:payload.reaction_emoji original
      in
      store_or_remember key encoded)
;;

let retain ~base_path ~keeper_name ~current_owner ~attention
      ~conversation_id ~message_id ~surface ~author_id ~display_name ~content =
  retain_payload ~base_path ~keeper_name ~current_owner
    ~attention:(Some attention) ~conversation_id
    ~message_id { surface; author_id; display_name; content; reaction_emoji = None }
;;

let retain_reaction ~base_path ~keeper_name ~current_owner ~conversation_id ~message_id
      ~surface ~user_id ~display_name ~emoji ~content =
  retain_payload ~base_path ~keeper_name ~current_owner ~attention:None
    ~conversation_id ~message_id
    { surface; author_id = user_id; display_name; content; reaction_emoji = Some emoji }
;;

let selected ~base_path ~keeper_name ~scope (base, keeper, conversation, message, key) =
  String.equal base base_path && String.equal keeper keeper_name &&
  match scope with
  | All -> true
  | One { conversation_id; message_id; item } ->
    String.equal conversation conversation_id
    && String.equal key (event_id ~conversation_id ~message_id item)
  | Before { conversation_id; trigger_message_id } ->
    String.equal conversation conversation_id
    && Keeper_passive_context.message_precedes_trigger ~trigger_message_id message
;;

let snapshot select =
  Mutex.protect unstored_lock (fun () ->
    List.fold_left (fun acc ((key, _) as entry) ->
      match select entry with None -> acc | Some value -> (key, value) :: acc)
      [] !unstored)
;;

(* Admission takes the lifecycle lock before the replay lock. Recheck the
   selected slots under both, as a purge could have won the first race. *)
let retry_attention ~base_path ~keeper_name ~scope ~current_owner =
  let waiting_attention (key, slot) =
    match !slot with
    | Awaiting_attention candidate when selected ~base_path ~keeper_name ~scope key -> Some candidate
    | Awaiting_attention _ | Awaiting_storage _ -> None
  in
  let needed = Mutex.protect unstored_lock (fun () ->
    List.exists (fun entry -> Option.is_some (waiting_attention entry)) !unstored) in
  if not needed then Ok ()
  else
    with_admission_lock ~base_path ~keeper_name (fun () ->
      if not (current_owner ()) then Ok ()
      else
        let* current = recipient ~base_path ~keeper_name in
        List.fold_left (fun result (key, deferred) ->
          match ownership ~current deferred.recipient with
          | Replaced ->
            forget key;
            let _, _, _, _, event_id = key in
            let* claims = Deferred.pending ~base_path ~keeper_name ~event_id () in
            List.fold_left (fun result claim ->
              let* same = Deferred.current ~base_path claim in
              if same then result
              else let* () = Deferred.retire ~base_path claim in result) result claims
          | Unknown -> Error "cannot verify passive owner"
          | Current ->
            match resume key deferred with
            | Ok _ -> result
            | Error _ as failure -> failure)
          (Ok ()) (snapshot waiting_attention))
;;

let retry_unstored ~base_path ~keeper_name ~scope =
  let ready (key, slot) =
    match !slot with
    | Awaiting_storage encoded when selected ~base_path ~keeper_name ~scope key -> Some encoded
    | Awaiting_attention _ | Awaiting_storage _ -> None
  in
  let entries = snapshot ready in
  match entries with
  | [] -> Ok ()
  | _ :: _ ->
    let* () =
      with_db ~base_path ~access:(Admit { ownership_root = base_path }) ~missing:() (fun db ->
        with_write_transaction db (fun () ->
          let rec write = function
            | [] -> Ok ()
            | ((_, _, conversation_id, message_id, identity), encoded) :: rest ->
              let* _receipt =
                store_receipt db ~keeper_name ~conversation_id ~message_id ~identity encoded
              in
              write rest
          in
          write entries))
    in
    (* Under the replay mutex, no admission to this Keeper can replace a
       selected entry before the committed batch's directory sync completes. *)
    Mutex.protect unstored_lock (fun () ->
      unstored := List.filter (fun entry -> Option.is_none (ready entry)) !unstored);
    Ok ()
;;

let pending_of_row stmt =
  match Sqlite3.Data.to_int64 (Sqlite3.column stmt 0), text_column stmt 1,
        text_column stmt 2, text_column stmt 3, text_column stmt 4 with
  | Some sequence, Some conversation_id, Some message_id, Some stored_identity, Some encoded ->
    let* recipient, payload = payload_of_string encoded in
    let* () = check_coordinates ~conversation_id ~message_id payload.surface in
    let item = item_of_payload payload in
    let* () = check_item ~message_id item in
    if String.equal stored_identity (event_id ~conversation_id ~message_id item)
    then Ok { sequence; recipient; conversation_id; message_id; identity = stored_identity; payload; encoded }
    else Error "passive receipt identity does not match its payload"
  | _ -> Error "invalid passive inbox row"
;;

(* Pre-attribution receipts cannot prove which Keeper received them. Leave
   their bytes available to purge without keeping an active replay job.
   Malformed JSON must still reach the strict reader. *)
let attributed =
  "CASE WHEN json_valid(payload) THEN json_type(payload, '$.recipient') IS NOT NULL ELSE 1 END"
;;

let read_pending ~base_path ~keeper_name ~scope =
  let filter, bindings =
    match scope with
    | All -> "", []
    | One { conversation_id; message_id; item } ->
      ( " AND conversation = ? AND identity = ?"
      , [ text conversation_id; text (event_id ~conversation_id ~message_id item) ] )
    | Before { conversation_id; _ } -> " AND conversation = ?", [ text conversation_id ]
  in
  let* pending =
    with_db ~base_path ~access:Read ~missing:[] (fun db ->
      rows db ~operation:"read passive receipts"
        ("SELECT sequence, conversation, message, identity, payload FROM pending WHERE keeper = ? AND identity NOT GLOB 'deferred:*' AND " ^ attributed
         ^ filter ^ " ORDER BY sequence;")
        (text keeper_name :: bindings) pending_of_row)
  in
  match scope with
  | All | One _ -> Ok pending
  | Before { trigger_message_id; _ } ->
    Ok
      (List.filter
         (fun item ->
            Keeper_passive_context.message_precedes_trigger ~trigger_message_id item.message_id)
         pending)
;;

type settlement = Settled | Receipt_changed

let settle_receipt db ~keeper_name { sequence; conversation_id; identity; encoded; _ } =
  let coordinates = [ text keeper_name; text conversation_id; text identity ] in
  let* () =
    execute db ~operation:"settle passive receipt"
      {|DELETE FROM pending WHERE keeper = ? AND conversation = ? AND identity = ?
        AND sequence = ? AND payload = ?;|}
      (coordinates @ [ Sqlite3.Data.INT sequence; text encoded ])
  in
  let* remaining =
    rows db ~operation:"check passive receipt settlement"
      "SELECT 1 FROM pending WHERE keeper = ? AND conversation = ? AND identity = ?;"
      coordinates (fun _ -> Ok ())
  in
  match remaining with
  | [] -> Ok Settled
  | _ :: _ -> Ok Receipt_changed
;;

let settle ~base_path ~keeper_name = function
  | [] -> Ok ()
  | _ :: _ as items ->
    let* outcome =
      with_db ~base_path ~access:Settle ~missing:Settled (fun db ->
        with_write_transaction db (fun () ->
          let rec remove outcome = function
            | [] -> Ok outcome
            | item :: rest ->
              let* result = settle_receipt db ~keeper_name item in
              let outcome =
                match result with
                | Settled -> outcome
                | Receipt_changed -> Receipt_changed
              in
              remove outcome rest
          in
          remove Settled items))
    in
    match outcome with
    | Settled -> Ok ()
    | Receipt_changed -> Error "passive receipt changed during transcript projection"
;;

let project ~base_path ~keeper_name { conversation_id; message_id; identity; payload; _ } =
  let* id = Keeper_chat_delivery_identity.Request_id.of_string identity in
  let delivery_key = Keeper_chat_delivery_identity.Connector_message id in
  let speaker : Keeper_chat_store.speaker =
    { speaker_id = Some payload.author_id
    ; speaker_name = payload.display_name
    ; speaker_authority = External
    }
  in
  let disposition, external_message_id =
    match item_of_payload payload with
    | Message -> Keeper_chat_store.Passive_row, Some message_id
    | Reaction { emoji; _ } ->
      Keeper_chat_store.Reaction_row { emoji; reacted_message_id = message_id }, None
  in
  let* result =
    Keeper_chat_store.append_user_message_once ~base_dir:base_path ~keeper_name
      ~delivery_key ~content:payload.content ~surface:payload.surface ~conversation_id
      ?external_message_id ~speaker ~mention_policy:Passive_context ~disposition ()
  in
  Keeper_chat_store.confirm_user_append
    ~base_dir:base_path ~keeper_name ~delivery_key result
;;

let finish_step f =
  if Eio_guard.is_eio_fiber () then (
    let result = Eio.Cancel.protect f in
    Eio.Fiber.check ();
    result)
  else f ()
;;

let replay_if_owned ~base_path ~keeper_name ~scope ~current_owner =
  let* () = check_keeper keeper_name in
  let admitted = finish_step (fun () ->
    retry_attention ~base_path ~keeper_name ~scope ~current_owner) in
  Cross_context_mutex.with_lock (replay_owner ~base_path ~keeper_name).mutex (fun () ->
    if not (current_owner ()) then Ok Owner_changed
    else (
      let retried = finish_step (fun () -> retry_unstored ~base_path ~keeper_name ~scope) in
      let* pending = read_pending ~base_path ~keeper_name ~scope in
      let current = lazy (recipient ~base_path ~keeper_name) in
      let project_if_current (item : pending) =
        let* current = Lazy.force current in
        match ownership ~current item.recipient with
        | Unknown -> Error "cannot verify passive owner"
        | Replaced -> Ok ()
        | Current -> project ~base_path ~keeper_name item
      in
      let confirmed, projection =
        List.fold_left
          (fun (confirmed, first_error) item ->
             match finish_step (fun () -> project_if_current item) with
             | Ok () -> item :: confirmed, first_error
             | Error _ as failure ->
               let error = match first_error with Ok () -> failure | Error _ -> first_error in
               confirmed, error)
          ([], Ok ())
          pending
      in
      (* A failed admission already spent the writer attempt for this pass.
         The transcript is readable when its receipts still await settlement. *)
      let* () = retried in
      let settled = finish_step (fun () -> settle ~base_path ~keeper_name (List.rev confirmed)) in
      let* () = projection in
      let* () = settled in
      let* () = admitted in
      Ok Replayed))
;;

let replay ~base_path ~keeper_name ~scope =
  replay_if_owned ~base_path ~keeper_name ~scope ~current_owner:(fun () -> true)
  |> Result.map (function Replayed | Owner_changed -> ())
;;

let pending_keepers ~base_path =
  let* durable = with_db ~base_path ~access:Read ~missing:[] (fun db ->
    rows db ~operation:"read passive inbox owners"
      ("SELECT DISTINCT keeper FROM pending WHERE " ^ attributed ^ " ORDER BY keeper;") [] (fun stmt ->
        match text_column stmt 0 with
        | Some keeper ->
          let* () = check_keeper keeper in
          Ok keeper
        | None -> Error "invalid passive inbox owner")) in
  let volatile = Mutex.protect unstored_lock (fun () ->
    List.filter_map (fun ((base, keeper, _, _, _), _) ->
      if String.equal base base_path then Some keeper else None) !unstored) in
  Ok (List.sort_uniq String.compare (durable @ volatile))
;;

let purge ~base_path ~keeper_name ~remove_transcript =
  let owner = replay_owner ~base_path ~keeper_name in
  Cross_context_mutex.with_lock owner.mutex (fun () ->
    let* present = Eio_guard.run_in_systhread ~label:__FUNCTION__ (fun () ->
        file_exists (path ~base_path)) in
    let* () =
      if present then
        with_db ~base_path ~access:Settle ~missing:() (fun db ->
          execute db ~operation:"purge passive receipts"
            "DELETE FROM pending WHERE keeper = ?;" [ text keeper_name ])
      else Ok ()
    in
    Mutex.protect unstored_lock (fun () ->
      unstored := List.filter (fun ((base, keeper, _, _, _), _) ->
        not (String.equal base base_path && String.equal keeper keeper_name)) !unstored);
    let* result = remove_transcript () in
    Atomic.set owner.lifetime (ref ());
    Ok result)
;;

module For_testing = struct
  let forget_callbacks ~base_path ~keeper_name =
    Mutex.protect unstored_lock (fun () ->
      unstored := List.filter (fun ((base, keeper, _, _, _), _) ->
        not (String.equal base base_path && String.equal keeper keeper_name)) !unstored)
  ;;
  let path = path
end
