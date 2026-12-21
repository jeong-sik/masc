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

type payload =
  { surface : Surface_ref.t
  ; author_id : string
  ; display_name : string option
  ; content : string
  ; reaction_emoji : string option
  }

type pending =
  { sequence : int64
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

let path ~base_path =
  Filename.concat (Keeper_chat_store.chat_dir base_path) "discord_passive_inbox.sqlite3"
;;

let error ~operation ~detail = operation ^ ": " ^ detail

let on_cleanup ~operation ~detail =
  Log.Keeper.warn "Discord passive inbox %s: %s" operation detail
;;

let journal = Sqlite_file.Delete

let file_exists path =
  match Unix.lstat path with
  | stat ->
    if stat.Unix.st_kind = Unix.S_REG && stat.st_nlink = 1 then Ok true
    else Error "Discord passive inbox path is not a uniquely linked regular file"
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
;;

type access = Read | Admit | Settle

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

let with_db ~base_path ~access ~missing f =
  Eio_guard.run_in_systhread ~label:__FUNCTION__ (fun () ->
    let path = path ~base_path in
    let writable = access <> Read in
    let* present = file_exists path in
    let before_open () =
      match access with
      | Read | Settle -> file_exists path |> Result.map (fun _ -> ())
      | Admit ->
        (match
           Keeper_fs_durable_directory.ensure ~before_prepare:(fun () -> ())
             ~before_directory_fsync:(fun _ -> ()) ~ownership_root:base_path
             (Filename.dirname path)
         with
         | Error (Directory_chain_failed _) -> Error "cannot prepare passive inbox directory"
         | Error (Operation_failed (exn, _)) -> Error (Printexc.to_string exn)
         | Ok _ -> file_exists path |> Result.map (fun _ -> ()))
    in
    let open_writer path =
      match access with
      | Admit -> Sqlite3.db_open path
      | Read | Settle -> Sqlite3.db_open ~mode:`NO_CREATE path
    in
    match access, present with
    | Read, false -> Ok missing
    | Settle, false -> Error "passive inbox disappeared before settlement"
    | (Read | Settle), true | Admit, _ ->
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
            | (Admit | Settle), _ ->
              let* () = if version = 0L then initialize db else Ok () in
              let* value = f db in
              (* Keep SQLite's locking discipline on the data inode. EXTRA
                 syncs the database. This sync confirms its directory entry. *)
              Keeper_fs_durable_directory.fsync_directory (Filename.dirname path);
              Ok value)
      with
      | Sys_error detail -> Error detail
      | Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
      | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error detail)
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

let payload_to_json payload =
  `Assoc
    [ "surface", Surface_ref.to_json payload.surface
    ; "author_id", `String payload.author_id
    ; "display_name", Json_util.string_opt_to_json payload.display_name
    ; "content", `String payload.content
    ; "reaction_emoji", Json_util.string_opt_to_json payload.reaction_emoji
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
         = [ "author_id"; "content"; "display_name"; "reaction_emoji"; "surface" ] ->
    let json = `Assoc fields in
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
    Ok { surface; author_id; display_name; content; reaction_emoji }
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
  | [ receipt ] -> Ok receipt
  | _ -> Error "expected one passive admission result"
;;

let store ~base_path ~keeper_name ~conversation_id ~message_id ~identity encoded =
  with_db ~base_path ~access:Admit ~missing:Already_pending (fun db ->
    store_receipt db ~keeper_name ~conversation_id ~message_id ~identity encoded)
;;

let until_purged ~base_path ~keeper_name =
  let owner = replay_owner ~base_path ~keeper_name in
  let lifetime = Atomic.get owner.lifetime in
  fun () -> Atomic.get owner.lifetime == lifetime
;;

(* SQLite can refuse a write before any durable receipt exists. Keep only
   the redacted first payload for each identity, in reverse admission order.
   The per-Keeper replay mutex serializes a store attempt with replay/purge.
   The short registry lock never spans I/O. *)
let unstored = ref []
let unstored_lock = Mutex.create ()

let waiting key = Mutex.protect unstored_lock (fun () -> List.assoc_opt key !unstored)

let store_or_remember
      ((base_path, keeper_name, conversation_id, message_id, identity) as key) encoded =
  let outcome = store ~base_path ~keeper_name ~conversation_id ~message_id ~identity encoded in
  Mutex.protect unstored_lock (fun () ->
    match outcome with
    | Ok _ -> unstored := List.remove_assoc key !unstored
    | Error _ when not (List.mem_assoc key !unstored) -> unstored := (key, encoded) :: !unstored
    | Error _ -> ());
  outcome
;;

let retain_payload ~base_path ~keeper_name ~current_owner ~attention
      ~conversation_id ~message_id payload =
  let* () = check_keeper keeper_name in
  let* () = check_coordinates ~conversation_id ~message_id payload.surface in
  let item = item_of_payload payload in
  let* () = check_item ~message_id item in
  let identity = event_id ~conversation_id ~message_id item in
  Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    match Keeper_lifecycle_reservation.authorize ~base_path ~keeper_name () with
    | Error ({ purpose = Configuration_removal; _ } as removal) ->
      Error (Keeper_lifecycle_reservation.snapshot_to_string removal)
    | Ok () | Error { purpose = Paused_work_disposition | Keepalive_launch; _ } ->
      Cross_context_mutex.with_lock (replay_owner ~base_path ~keeper_name).mutex (fun () ->
        if not (current_owner ()) then Error "passive receipt owner changed before admission"
        else
          let key = base_path, keeper_name, conversation_id, message_id, identity in
          match waiting key with
          | Some encoded ->
            (* A message key omits its speaker and thread parent. A delivery
               with different coordinates cannot settle the first receipt. *)
            let* () =
              match attention with
              | None -> Ok ()
              | Some (_, confirm) -> confirm ()
            in
            store_or_remember key encoded
          | None ->
            let redact =
              Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name
              |> Keeper_secret_redaction.redact_text
            in
            (* Commit attention first. If the receipt write is interrupted,
               its route and first payload still govern redelivery. *)
            let candidate : message =
              { surface = payload.surface; display_name = payload.display_name
              ; content = payload.content }
            in
            let* original =
              match attention with
              | None -> Ok candidate
              | Some (record, _) -> record { candidate with content = redact candidate.content }
            in
            let* () = check_coordinates ~conversation_id ~message_id original.surface in
            (* An older original can predate the current redaction policy. *)
            let payload =
              { payload with surface = original.surface; display_name = original.display_name
              ; content = redact original.content }
            in
            store_or_remember key (Yojson.Safe.to_string (payload_to_json payload))))
;;

let retain ~base_path ~keeper_name ~current_owner ~record_attention ~confirm_attention
      ~conversation_id ~message_id ~surface ~author_id ~display_name ~content =
  retain_payload ~base_path ~keeper_name ~current_owner
    ~attention:(Some (record_attention, confirm_attention)) ~conversation_id
    ~message_id { surface; author_id; display_name; content; reaction_emoji = None }
;;

let retain_reaction ~base_path ~keeper_name ~current_owner ~conversation_id ~message_id
      ~surface ~user_id ~display_name ~emoji ~content =
  retain_payload ~base_path ~keeper_name ~current_owner ~attention:None
    ~conversation_id ~message_id
    { surface; author_id = user_id; display_name; content; reaction_emoji = Some emoji }
;;

let retry_unstored ~base_path ~keeper_name ~scope =
  let matching ((base, keeper, conversation, message, key), _) =
    String.equal base base_path && String.equal keeper keeper_name &&
    match scope with
    | All -> true
    | One { conversation_id; message_id; item } ->
      String.equal conversation conversation_id
      && String.equal key (event_id ~conversation_id ~message_id item)
    | Before { conversation_id; trigger_message_id } ->
      String.equal conversation conversation_id
      && Keeper_passive_context.message_precedes_trigger ~trigger_message_id message
  in
  let entries = Mutex.protect unstored_lock (fun () -> List.rev (List.filter matching !unstored)) in
  match entries with
  | [] -> Ok ()
  | _ :: _ ->
    let* () =
      with_db ~base_path ~access:Admit ~missing:() (fun db ->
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
      unstored := List.filter (fun entry -> not (matching entry)) !unstored);
    Ok ()
;;

let text_column stmt index =
  match Sqlite3.column stmt index with
  | Sqlite3.Data.TEXT value -> Some value
  | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> None
;;

let pending_of_row stmt =
  match Sqlite3.Data.to_int64 (Sqlite3.column stmt 0), text_column stmt 1,
        text_column stmt 2, text_column stmt 3, text_column stmt 4 with
  | Some sequence, Some conversation_id, Some message_id, Some stored_identity, Some encoded ->
    let* payload = payload_of_string encoded in
    let* () = check_coordinates ~conversation_id ~message_id payload.surface in
    let item = item_of_payload payload in
    let* () = check_item ~message_id item in
    if String.equal stored_identity (event_id ~conversation_id ~message_id item)
    then Ok { sequence; conversation_id; message_id; identity = stored_identity; payload; encoded }
    else Error "passive receipt identity does not match its payload"
  | _ -> Error "invalid passive inbox row"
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
        ("SELECT sequence, conversation, message, identity, payload FROM pending WHERE keeper = ?"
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
  Cross_context_mutex.with_lock (replay_owner ~base_path ~keeper_name).mutex (fun () ->
    if not (current_owner ()) then Ok Owner_changed
    else (
      let retried = finish_step (fun () -> retry_unstored ~base_path ~keeper_name ~scope) in
      let* pending = read_pending ~base_path ~keeper_name ~scope in
      let confirmed, projection =
        List.fold_left
          (fun (confirmed, first_error) item ->
             match finish_step (fun () -> project ~base_path ~keeper_name item) with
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
      Ok Replayed))
;;

let replay ~base_path ~keeper_name ~scope =
  replay_if_owned ~base_path ~keeper_name ~scope ~current_owner:(fun () -> true)
  |> Result.map (function Replayed | Owner_changed -> ())
;;

let pending_keepers ~base_path =
  let* durable = with_db ~base_path ~access:Read ~missing:[] (fun db ->
    rows db ~operation:"read passive inbox owners"
      "SELECT DISTINCT keeper FROM pending ORDER BY keeper;" [] (fun stmt ->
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
  let path = path
end
