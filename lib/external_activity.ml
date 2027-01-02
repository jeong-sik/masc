open Result.Syntax
module Sql = Keeper_sqlite_observation_io
module Scopes = Map.Make (String)
module Uploads = External_activity_upload
module Arrival = External_activity_arrival

type owner = Installation | Keeper of { name : string; principal : string }
type channel =
  | Discord of { guild_id : string option }
  | Slack of { team_id : string option }
  | Telegram
  | Imessage
type outcome = Confirmed | Not_sent | Unconfirmed [@@deriving enumerate]
type reservation = Bot_thread_reserved of Slack_ts.t
type interaction = Message | Ambient | Not_taken of reservation | Reply of outcome | Post of outcome
type chat_source = External_activity_chat_source.t =
  | Attention of { event_id : string }
  | Operation_reply of { operation_id : string; turn_ref : string }
  | Posted_message of { message_id : string }
type detail_code =
  | Signature_invalid
  | Missing_credential
  | Payload_invalid
  | Delivery_conflict
  | Dns_failed
  | Connect_failed
  | Timeout
  | Http_error
  | Authority_changed
  | Transport_unavailable

let detail_code_to_string = function
  | Signature_invalid -> "signature_invalid"
  | Missing_credential -> "missing_credential"
  | Payload_invalid -> "payload_invalid"
  | Delivery_conflict -> "delivery_conflict"
  | Dns_failed -> "dns_failed"
  | Connect_failed -> "connect_failed"
  | Timeout -> "timeout"
  | Http_error -> "http_error"
  | Authority_changed -> "authority_changed"
  | Transport_unavailable -> "transport_unavailable"

type webhook =
  | Received
  | Kept
  | Rejected of int
  | Acknowledged of int
  | Not_dispatched
  | Unknown of int option

type event =
  | Chat of { channel : channel; room : string option; interaction : interaction }
  | Webhook of { installation : string; binding : string; delivery : webhook }

type error = Invalid_cursor | Unavailable

let keeper name =
  match Keeper_connection_subject.keeper_subject name with
  | Ok principal -> Some (Keeper { name; principal })
  | Error _ -> None

let digest values =
  let bytes = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) values)) in
  Agent_core_sha256.hex bytes

let scope = function
  | Installation -> "installation"
  | Keeper { name; principal } -> digest [name; principal]

let origin = function
  | Discord { guild_id } -> "discord", guild_id
  | Slack { team_id } -> "slack", team_id
  | Telegram -> "telegram", None
  | Imessage -> "imessage", None

let status = function
  | Confirmed -> "confirmed" | Not_sent -> "not_sent" | Unconfirmed -> "unconfirmed"

let outcome_of_status state =
  List.find_opt (fun outcome -> String.equal state (status outcome)) all_of_outcome

let fields = function
  | Chat { channel; room; interaction } ->
      let kind, state = match interaction with
        | Message | Not_taken _ -> "message", "received" | Ambient -> "ambient", "received"
        | Reply result -> "reply", status result | Post result -> "post", status result in
      let service, tenant_id = origin channel in
      service, kind, state, room, None, None, tenant_id
  | Webhook { installation; binding; delivery } ->
      let kind, state, http = match delivery with
        | Received | Kept -> "webhook_in", "received", None
        | Rejected code -> "webhook_rejected", "rejected", Some code
        | Acknowledged code -> "webhook_out", "confirmed", Some code
        | Not_dispatched -> "webhook_out", "not_sent", None
        | Unknown code -> "webhook_out", "unconfirmed", code in
      "webhook", kind, state, Some binding, Some installation, http, None

(* No body, URL, headers, user handle, secrets or freeform diagnostic text.
   [receipt_id] is restricted to opaque RBAC-guarded webhook event IDs, and
   [detail] is restricted to closed diagnostic codes. *)
let activity_table = {|
  CREATE TABLE activity (
    id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(32)))),
    event_key TEXT UNIQUE NOT NULL, scope TEXT NOT NULL, at REAL NOT NULL CHECK(at>0),
    service TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL,
    label TEXT, installation TEXT, http INTEGER,
    receipt_id TEXT, detail TEXT,
    tenant_id TEXT CHECK (tenant_id IS NULL OR service IN ('slack','discord')),
    CHECK (service IN ('slack','discord','telegram','imessage','webhook')),
    CHECK (CASE WHEN service='webhook'
      THEN kind IN ('webhook_in','webhook_out','webhook_rejected') AND installation IS NOT NULL AND label IS NOT NULL
      ELSE kind IN ('message','ambient','reply','post') AND installation IS NULL AND http IS NULL END),
    CHECK (CASE WHEN kind IN ('message','ambient','webhook_in')
      THEN state='received'
      WHEN kind='webhook_rejected'
      THEN state='rejected'
      ELSE state IN ('confirmed','not_sent','unconfirmed') END),
    CHECK (CASE WHEN kind='webhook_out' AND state='confirmed'
      THEN http IS NOT NULL AND http BETWEEN 200 AND 299
      WHEN kind='webhook_out' AND state='unconfirmed'
      THEN http IS NULL OR (http BETWEEN 100 AND 599 AND http NOT BETWEEN 200 AND 299)
      WHEN kind='webhook_rejected'
      THEN http IS NOT NULL AND http BETWEEN 400 AND 599
      ELSE http IS NULL END),
    CHECK (CASE WHEN kind='webhook_in'
      THEN receipt_id IS NULL OR receipt_id LIKE 'webhook:%'
      ELSE receipt_id IS NULL END),
    CHECK (detail IS NULL OR detail IN (
      'signature_invalid','missing_credential','payload_invalid','delivery_conflict',
      'dns_failed','connect_failed','timeout','http_error','authority_changed',
      'transport_unavailable'))
  ) STRICT;
|}

type webhook_visibility = All | Problems | Hidden

(* Keep the cursor, page and partial index predicates identical. SQLite can
   then seek past a burst of successful deliveries within a single scope. *)
let visibility_clause prefix = function
  | All -> ""
  | Problems -> prefix ^ "(service <> 'webhook' OR state NOT IN ('received','confirmed'))"
  | Hidden -> prefix ^ "service <> 'webhook'"

let webhook_clause = visibility_clause " AND "

let outcome_key = "(service||':'||kind||':'||state)"

let latest_index =
  "CREATE INDEX by_scope_outcome ON activity(scope,"
  ^ outcome_key ^ ",at DESC,id DESC);"

(* A direct link seeks into the recorded source, even after many newer
   events have arrived. *)
let source_index =
  "CREATE INDEX by_activity_source ON activity(\
   scope,service,installation,label,tenant_id,at DESC,id DESC);"

let format_version = 3L

let schema =
  let index name view =
    Printf.sprintf "CREATE INDEX %s ON activity(scope, at DESC, id DESC)%s;\n"
      name (visibility_clause " WHERE " view) in
  activity_table
  ^ index "by_scope" All
  ^ index "by_scope_problems" Problems
  ^ index "by_scope_hidden" Hidden
  ^ latest_index ^ source_index
  ^ Printf.sprintf "PRAGMA user_version=%Ld;" format_version

let storage_failure ~operation ~detail =
  Log.Keeper.warn "external activity %s: %s" operation detail;
  Unavailable

let cleanup ~operation ~detail = ignore (storage_failure ~operation ~detail : error)
let exec db = Sql.exec ~error:storage_failure db
let statement db = Sql.statement ~error:storage_failure ~on_cleanup:cleanup db
let bind db = Sql.bind ~error:storage_failure db
let text s = Sqlite3.Data.TEXT s
let optional f = function None -> Sqlite3.Data.NULL | Some v -> f v

let private_file path =
  match Unix.lstat path with
  | st when st.st_kind = Unix.S_REG && st.st_nlink = 1
            && st.st_uid = Unix.geteuid () && st.st_perm land 0o077 = 0 -> Ok true
  | _ -> Error Unavailable
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false

let has_table db count_query =
  let* count = Sql.scalar ~error:storage_failure ~on_cleanup:cleanup db count_query in
  match Sqlite3.Data.to_int64 count with
  | Some 0L -> Ok false
  | Some 1L -> Ok true
  | Some _ | None -> Error Unavailable

let table_exists db =
  has_table db "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='activity'"

type stored = Empty | Current

let stored_format db =
  let* version = Sql.scalar ~error:storage_failure ~on_cleanup:cleanup db "PRAGMA user_version" in
  let refuse detail = Error (storage_failure ~operation:"read format" ~detail) in
  match Sqlite3.Data.to_int64 version with
  | Some version when Int64.equal version format_version -> Ok Current
  | Some 0L ->
      let* exists = table_exists db in
      if exists then refuse "activity rows without a format version" else Ok Empty
  | Some version -> refuse (Printf.sprintf "format %Ld, this build reads %Ld" version format_version)
  | None -> refuse "the format version is not a number"

(* auto_vacuum must be set outside a transaction and before the first table is
   created so SQLite persists INCREMENTAL (2) in the header. *)
let prepare_auto_vacuum db =
  let* stored = stored_format db in
  match stored with
  | Current -> Ok ()
  | Empty -> exec db ~operation:"set auto_vacuum incremental" "PRAGMA auto_vacuum=INCREMENTAL"

let ensure_schema db =
  let* () = exec db ~operation:"begin schema check" "BEGIN IMMEDIATE" in
  let run () =
    let* stored = stored_format db in
    match stored with
    | Current -> Ok ()
    | Empty -> exec db ~operation:"initialize" schema
  in
  match run () with
  | Ok () -> exec db ~operation:"commit schema check" "COMMIT"
  | Error _ as err ->
      ignore (exec db ~operation:"rollback schema check" "ROLLBACK" : (unit, error) result);
      err

let with_store ~base_path ~write ?(create_file = write) ~missing f =
  let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) Masc_entry.(name External_activity) in
  let prepare () =
    (if create_file then
       match Unix.openfile path [Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC] 0o600 with
       | fd -> Unix.close fd
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let* present = private_file path in
    if present then Ok () else Error Unavailable in
  try
    Eio_guard.run_in_systhread ~label:"external-activity" (fun () ->
      let* exists = private_file path in
      if not (create_file || exists) then missing
      else
        Sql.with_database ~label:"external-activity-io" ~before_open:prepare
          ~open_writer:(fun file -> Sqlite3.db_open ~mode:`NO_CREATE file)
          ~error:storage_failure ~on_cleanup:cleanup ~close:Sqlite3.db_close
          ~journal:Sqlite_file.Delete ~create:write ~path (fun db ->
            let* () =
              if not write then Ok ()
              else
                let* () = Sqlite_file.configure_lock_wait db |> Result.map_error (fun _ -> Unavailable) in
                let* () = prepare_auto_vacuum db in
                let* () = Sqlite_file.set_journal db Delete |> Result.map_error (fun _ -> Unavailable) in
                (* A chat source belongs to its activity row and goes with it.
                   SQLite ignores the pragma when it was built without
                   foreign keys, so read it back. *)
                let* () = exec db ~operation:"enforce chat source ownership" "PRAGMA foreign_keys=ON" in
                let* enforced = Sql.scalar ~error:storage_failure ~on_cleanup:cleanup db "PRAGMA foreign_keys" in
                let* () = match Sqlite3.Data.to_int64 enforced with
                  | Some 1L -> Ok ()
                  | Some _ | None -> Error (storage_failure ~operation:"enforce chat source ownership"
                      ~detail:"SQLite foreign keys are not enabled") in
                ensure_schema db in
            f db))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error _ | Sys_error _ | Sqlite3.Error _ | Sqlite3.SqliteError _
  | Sqlite3.DataTypeError _ | Sqlite3.InternalError _ -> Error Unavailable

let incremental_vacuum_pages = 64

let run_post_prune_maintenance db =
  (match exec db ~operation:"optimize activity" "PRAGMA optimize" with
   | Ok () -> ()
   | Error Unavailable | Error Invalid_cursor -> ());
  match Sql.scalar ~error:storage_failure ~on_cleanup:cleanup db "PRAGMA auto_vacuum" with
  | Error Unavailable | Error Invalid_cursor -> ()
  | Ok data ->
      (match Sqlite3.Data.to_int64 data with
       | Some 2L ->
           let sql = Printf.sprintf "PRAGMA incremental_vacuum(%d)" incremental_vacuum_pages in
           (match exec db ~operation:"incremental vacuum activity" sql with
            | Ok () -> ()
            | Error Unavailable | Error Invalid_cursor -> ())
       | Some _ | None -> ())

let prune ~base_path ~retention_days =
  if retention_days <= 0 then Ok 0
  else
    let cutoff =
      Time_compat.now () -. Masc_time_constants.days_to_seconds retention_days
    in
    if not (Float.is_finite cutoff) then Ok 0
    else
      with_store ~base_path ~write:true ~create_file:false ~missing:(Ok 0) (fun db ->
        let* () = exec db ~operation:"begin prune" "BEGIN IMMEDIATE" in
        let delete_result =
          statement db ~operation:"prune activity"
            "DELETE FROM activity WHERE at < ?" (fun st ->
              let* () = bind db st [ Sqlite3.Data.FLOAT cutoff ] in
              let* () = Sql.done_ ~error:storage_failure db st ~operation:"prune activity" in
              Ok (Sqlite3.changes db))
        in
        match delete_result with
        | Error _ as err ->
            ignore (exec db ~operation:"rollback prune" "ROLLBACK" : (unit, error) result);
            err
        | Ok deleted ->
            let* () = exec db ~operation:"commit prune" "COMMIT" in
            run_post_prune_maintenance db;
            Ok deleted)

(* A fork's reply has no turn. Its text gets its own conversation row, as a
   post's does, so it names that row. *)
let source_fits source interaction = match source, interaction with
  | Attention _, (Message | Ambient) | Operation_reply _, Reply _
  | Posted_message _, (Post _ | Reply _) -> true
  | Attention _, (Reply _ | Post _) | Operation_reply _, (Message | Ambient | Post _)
  | Posted_message _, (Message | Ambient) | _, Not_taken _ -> false

(* Whether a received Webhook was offered to Patchbay is a separate fact from
   its receipt, so the row stays as it is and this names the exceptions. *)
let is_kept = function
  | Webhook { delivery = Kept; _ } -> true
  | Webhook { delivery = Received | Rejected _ | Acknowledged _ | Not_dispatched | Unknown _; _ }
  | Chat _ -> false

(* Same lifetime and read scope as the receipt. No original, user, upload,
   message text or thread content is persisted for a skipped bot request. *)
let reserved_table = "slack_bot_reservations"
let kept_table = "webhook_kept"

let record_reservation db ~event_key ts =
  let operation = "record Slack thread reservation" in
  let* () = exec db ~operation {|
    CREATE TABLE IF NOT EXISTS slack_bot_reservations (
      event_key TEXT PRIMARY KEY REFERENCES activity(event_key) ON DELETE CASCADE,
      message_ts TEXT NOT NULL
    ) STRICT;
  |} in
  statement db ~operation
    "INSERT INTO slack_bot_reservations(event_key,message_ts) VALUES (?,?)" (fun st ->
      let* () = bind db st [text event_key; text (Slack_ts.to_string ts)] in
      Sql.done_ ~error:storage_failure db st ~operation)

let reservation_timestamp = function
  | Webhook _ | Chat { interaction = Message | Ambient | Post _ | Reply _; _ } -> Ok None
  | Chat { channel; interaction = Not_taken (Bot_thread_reserved ts); _ } ->
    (match channel with
     | Slack { team_id = Some team } when not (String.equal team "") -> Ok (Some ts)
     | Slack _ | Discord _ | Telegram | Imessage -> Error Unavailable)

let write_row ~base_path ~owner ~key ~at ?receipt_id ?arrival ?detail ?source ?(uploads = []) ?webhook_run event =
  let* reservation = reservation_timestamp event in
  let service, kind, state, label, installation, http, tenant_id = fields event in
  let visibility = scope owner in
  (* Provider event ids can recur in different workspaces. The reader
     still authorizes on the frozen owner alone. *)
  let webhook_run = if service = "webhook" then webhook_run else None in
  (* The run indexes the first observation without changing delivery identity. *)
  let event_key = digest ([visibility; service; kind; key]
    @ Option.to_list tenant_id) in
  let valid_scope = match owner, event with
    | Installation, Chat _ -> false
    | Installation, Webhook _ -> true
    | Keeper { name; principal }, (Chat _ | Webhook _) -> name <> "" && principal <> "" in
  let receipt_id =
    match kind, receipt_id with
    | "webhook_in", Some id when Patchbay_signal.is_webhook_event_id id -> Some id
    | _, _ -> None
  in
  let detail_str = Option.map detail_code_to_string detail in
  (* A source that does not belong to this row is left out with its reason.
     The row itself is still evidence of the traffic. *)
  let source = match source with
    | None -> None
    | Some source ->
        let fits = match owner, event with
          | Keeper _, Chat { channel = Discord _ | Slack _; interaction; room = _ } ->
              source_fits source interaction
          | Keeper _, (Chat { channel = Telegram | Imessage; _ } | Webhook _)
          | Installation, (Chat _ | Webhook _) -> false in
        if not (External_activity_chat_source.valid source) then
          (Log.Keeper.warn "external activity chat source left out: an empty identifier"; None)
        else if not fits then
          (Log.Keeper.warn "external activity chat source left out: it does not belong to a %s %s row" service kind;
           None)
        else Some source in
  let batches =
    match event with
    | Chat { channel = Slack _; interaction = Reply _ | Post _; _ } ->
      Uploads.encode Slack uploads
    | Chat { channel = Discord _; interaction = Reply _ | Post _; _ } ->
      Uploads.encode Discord uploads
    | Chat { channel = Slack _ | Discord _; interaction = Message | Ambient | Not_taken _; _ }
    | Chat { channel = Telegram | Imessage; _ } | Webhook _ -> None
  in
  if not valid_scope || key = "" || not (Float.is_finite at) then Error Unavailable
  else
    with_store ~base_path ~write:true ~missing:(Error Unavailable) (fun db ->
      let record () =
        let operation = "record" in
        let* () = statement db ~operation
          {|INSERT INTO activity(event_key,scope,at,service,kind,state,label,installation,http,receipt_id,detail,tenant_id)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(event_key) DO NOTHING|} (fun st ->
          let* () = bind db st [text event_key; text visibility; Sqlite3.Data.FLOAT at;
            text service; text kind; text state; optional text label; optional text installation;
            optional (fun n -> Sqlite3.Data.INT (Int64.of_int n)) http;
            optional text receipt_id; optional text detail_str; optional text tenant_id] in
          Sql.done_ ~error:storage_failure db st ~operation) in
        let inserted = Sqlite3.changes db = 1 in
        let* () = match reservation with
          | Some ts when inserted -> record_reservation db ~event_key ts
          | Some _ | None -> Ok () in
        let* () = match webhook_run with
          | Some run when inserted ->
              let operation = "index webhook run receipt" in
              let* () = exec db ~operation {|
                CREATE TABLE IF NOT EXISTS webhook_runs (
                  event_key TEXT PRIMARY KEY REFERENCES activity(event_key) ON DELETE CASCADE,
                  run_id TEXT NOT NULL, installation TEXT NOT NULL, scope TEXT NOT NULL,
                  at REAL NOT NULL
                ) STRICT;
                CREATE INDEX IF NOT EXISTS webhook_receipts_by_run
                  ON webhook_runs(run_id,installation,scope,at DESC,event_key DESC);
              |} in
              statement db ~operation
                "INSERT INTO webhook_runs(event_key,run_id,installation,scope,at) VALUES (?,?,?,?,?)"
                (fun st ->
                  let* () = bind db st [text event_key; text run; text (Option.get installation);
                    text visibility; Sqlite3.Data.FLOAT at] in
                  Sql.done_ ~error:storage_failure db st ~operation)
          | _ -> Ok () in
        let* () =
          if not (inserted && is_kept event) then Ok ()
          else
            let operation = "record kept webhook" in
            let* () = exec db ~operation {|
              CREATE TABLE IF NOT EXISTS webhook_kept (
                event_key TEXT PRIMARY KEY REFERENCES activity(event_key) ON DELETE CASCADE
              ) STRICT;
            |} in
            statement db ~operation "INSERT INTO webhook_kept(event_key) VALUES (?)" (fun st ->
              let* () = bind db st [text event_key] in
              Sql.done_ ~error:storage_failure db st ~operation) in
        let* () = match receipt_id, arrival with
          | Some _, Some arrival ->
              let* () = exec db ~operation:"prepare webhook arrivals" Arrival.ddl in
              let operation = "record webhook arrival" in
              statement db ~operation Arrival.record (fun st ->
                let* () = bind db st (Arrival.bindings ~event_key arrival) in
                Sql.done_ ~error:storage_failure db st ~operation)
          | None, (Some _ | None) | Some _, None -> Ok () in
        (* File evidence and the answer must come from the same first
           observation, even when that observation had no chat source. *)
        let* () = match batches with
          | Some reports when inserted ->
            let* () = exec db ~operation:"prepare upload receipts" Uploads.ddl in
            let operation = "record upload receipts" in
            statement db ~operation Uploads.insert (fun st ->
              let* () = bind db st [text reports; text event_key] in
              Sql.done_ ~error:storage_failure db st ~operation)
          | Some _ | None -> Ok () in
        (* A retry keeps the first row, and with it the first row's source. *)
        match source with
        | Some source when inserted ->
            let* () = exec db ~operation:"prepare chat sources" External_activity_chat_source.ddl in
            let operation = "record chat source" in
            statement db ~operation External_activity_chat_source.insert (fun st ->
              let* () = bind db st (External_activity_chat_source.bindings ~event_key source) in
              Sql.done_ ~error:storage_failure db st ~operation)
        | Some _ | None -> Ok () in
      let* () = exec db ~operation:"begin record" "BEGIN IMMEDIATE" in
      match record () with
      | Ok () -> exec db ~operation:"commit record" "COMMIT"
      | Error _ as err ->
          ignore (exec db ~operation:"rollback record" "ROLLBACK" : (unit, error) result);
          err)

let observe ~base_path ~owner ~key ~at ?receipt_id ?arrival ?detail ?source ?uploads ?webhook_run event =
  let warn () = Log.Keeper.warn "external activity observation unavailable" in
  match write_row ~base_path ~owner ~key ~at ?receipt_id ?arrival ?detail ?source ?uploads ?webhook_run event with
  | Ok () -> ()
  | Error (Unavailable | Invalid_cursor) -> warn ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> warn ()

(* This is a projection of the existing Tool_approval_settled event, never
   consulted by the gate. Keep it separate from the receipt table so both
   old readers and their cursors continue to work unchanged. *)
let observe_settlement ~base_path ~owner ~approval_id ~tool ~asked_at ~at outcome =
  let write () =
    match owner with
    | Installation -> Error Unavailable
    | Keeper { name; principal } ->
      if name = "" || principal = "" || tool = "" || approval_id = ""
         || not (Float.is_finite at && Float.is_finite asked_at) || at <= 0. || asked_at <= 0.
      then Error Unavailable
      else with_store ~base_path ~write:true ~missing:(Error Unavailable) (fun db ->
        let* () = exec db ~operation:"prepare tool decision index" {|
          CREATE TABLE IF NOT EXISTS tool_decisions (
            id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(32)))),
            scope TEXT NOT NULL, at REAL NOT NULL CHECK(at>0), asked_at REAL NOT NULL CHECK(asked_at>0),
            approval_id TEXT NOT NULL, tool TEXT NOT NULL, outcome TEXT NOT NULL,
            UNIQUE(scope,approval_id)
          ) STRICT;
          CREATE INDEX IF NOT EXISTS decisions_by_scope ON tool_decisions(scope,at DESC,id DESC);
        |} in
        let operation = "index tool decision" in
        (* The two messages can reach the reader in either order. Only
           the matching positive answer can be refined. Never replace
           the row or move a timeline cursor when reporting a stop. *)
        let replaces =
          let open Keeper_chat_events in
          match outcome with
          | Stopped_after_approval (source, _) -> text (approval_settlement_to_string (approved source))
          | Answered_approve | Answered_deny | Remembered_approve | Remembered_deny
          | Remembered_withheld | Timed_out | Displaced | Cancelled | Failed -> Sqlite3.Data.NULL
        in
        statement db ~operation {|
          INSERT INTO tool_decisions(scope,at,asked_at,approval_id,tool,outcome) VALUES (?,?,?,?,?,?)
          ON CONFLICT(scope,approval_id) DO UPDATE SET outcome=excluded.outcome
          WHERE tool_decisions.outcome=? AND tool_decisions.tool=excluded.tool
            AND tool_decisions.asked_at=excluded.asked_at
        |} (fun st ->
          let* () = bind db st [text (scope owner); Sqlite3.Data.FLOAT at; Sqlite3.Data.FLOAT asked_at;
            text approval_id; text tool; text (Keeper_chat_events.approval_settlement_to_string outcome);
            replaces] in
          Sql.done_ ~error:storage_failure db st ~operation))
  in
  match write () with
  | Ok () -> ()
  | Error _ -> Log.Keeper.warn "tool decision observation unavailable"
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> Log.Keeper.warn "tool decision observation failed"

(* A resolved Gate row retains its opaque operation and approval ID, but
   never the input. Correlate just the two identity tool labels. The key is
   scoped to the original private principal and cannot be used for replay. *)
let service_key owner approval_id = digest [ "gate"; scope owner; approval_id ]

let tool_label s =
  s <> "" && String.for_all (function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
    | _ -> false) s

let gate_identity ~keeper ~approval_id ~provider_id ~remote_name =
  if not (tool_label provider_id && tool_label remote_name) then None
  else Some (`Assoc ["keeper", `String keeper; "approval_id", `String approval_id;
                     "provider_id", `String provider_id; "remote_name", `String remote_name])

let observe_gate_identity ~base_path ~owner ~approval_id ~provider_id ~remote_name =
  let operation = "index Gate service" in
  let write () =
    match owner with
    | Installation -> Ok false
    | Keeper { name; principal } ->
      if name = "" || principal = "" || approval_id = ""
         || not (tool_label provider_id && tool_label remote_name) then Ok false
      else with_store ~base_path ~write:true ~missing:(Error Unavailable) (fun db ->
        let* () = exec db ~operation {|
          CREATE TABLE IF NOT EXISTS gate_services (
            id TEXT PRIMARY KEY, provider TEXT NOT NULL, remote TEXT NOT NULL
          ) STRICT
        |} in
        statement db ~operation
          "INSERT INTO gate_services VALUES (?,?,?) ON CONFLICT(id) DO NOTHING"
          (fun st ->
            let* () = bind db st [text (service_key owner approval_id); text provider_id; text remote_name] in
            let* () = Sql.done_ ~error:storage_failure db st ~operation in
            Ok (Sqlite3.changes db > 0)))
  in
  match write () with
  | Ok inserted -> inserted
  | Error _ -> Log.Keeper.warn "Gate service observation unavailable"; false
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> Log.Keeper.warn "Gate service observation failed"; false

(* The caller supplies only visible, already resolved Gate rows. No scan,
   no record of a read and no change to a Gate verdict if the index is absent. *)
let gate_identities ~base_path requests =
  let operation = "look up Gate services" in
  let read db =
    let* exists = Sql.scalar ~error:storage_failure ~on_cleanup:cleanup db
        "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='gate_services'" in
    if Sqlite3.Data.to_int64 exists <> Some 1L then Ok []
    else statement db ~operation "SELECT provider,remote FROM gate_services WHERE id=?"
      (fun st ->
        let rec project acc = function
          | [] -> Ok (List.rev acc)
          | (Installation, _) :: rest -> project acc rest
          | ((Keeper { name; principal } as owner), approval_id) :: rest ->
            if principal = "" then project acc rest
            else (
              let* () = bind db st [text (service_key owner approval_id)] in
              let* item = match Sql.step st with
                | Done -> Ok None
                | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
                | Row -> Ok (gate_identity ~keeper:name ~approval_id
                    ~provider_id:(Sqlite3.column_text st 0) ~remote_name:(Sqlite3.column_text st 1)) in
              let rc = Sqlite3.reset st in
              if Sqlite3.Rc.is_success rc
              then project (Option.fold ~none:acc ~some:(fun row -> row :: acc) item) rest
              else Error (Sql.failure ~error:storage_failure db ~operation rc))
        in
        project [] requests)
  in
  if List.is_empty requests then []
  else match with_store ~base_path ~write:false ~missing:(Ok []) read with
    | Ok rows -> rows
    | Error _ -> []
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception _ -> Log.Keeper.warn "Gate service labels unavailable"; []

type link = History of string | Single_chat of string
type view = Receipts of webhook_visibility | Linked of link | Decisions | Latest

let table = function Receipts _ | Linked _ | Latest -> "activity" | Decisions -> "tool_decisions"
let schema_name = function
  | Receipts _ | Linked _ -> "masc.external_activity.v1"
  | Decisions -> "masc.tool_decisions.v1"
  | Latest -> "masc.external_activity.latest.v1"

let settlement_json scopes st =
  let col = Sqlite3.column_text st in
  let at = Sqlite3.column_double st 2 in
  let asked_at = Sqlite3.column_double st 3 in
  match Scopes.find_opt (col 1) scopes, Keeper_chat_events.approval_settlement_of_string (col 6) with
  | Some (Keeper { name; _ }), Some _ when Float.is_finite at && Float.is_finite asked_at
                                           && at > 0. && asked_at > 0. ->
    Ok (`Assoc ["id", `String (col 0); "keeper", `String name;
      "ts", `Float at; "asked_at", `Float asked_at; "approval_id", `String (col 4);
      "tool", `String (col 5); "outcome", `String (col 6)])
  | (None | Some (Installation | Keeper _)), (Some _ | None) -> Error Unavailable

(* Bound the response to a page. Only authorized rows consume the window.
   The id breaks ties when events share the same provider timestamp. *)
type webhook_receipt = {
  observed_at : float;
  direction : string;
  status : string;
  http_status : int option;
}

let webhook_receipts ~base_path ~installation_id ~run_id ~readers =
  match List.sort_uniq String.compare (List.map scope readers) with
  | [] -> Ok []
  | scopes ->
      with_store ~base_path ~write:false ~missing:(Ok []) (fun db ->
        let* exists = has_table db
          "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='webhook_runs'" in
        if not exists then Ok []
        else
          let placeholders = String.concat "," (List.map (fun _ -> "?") scopes) in
          let query =
            "SELECT a.at,a.kind,a.state,a.http FROM webhook_runs r \
             JOIN activity a ON a.event_key=r.event_key \
             WHERE r.run_id=? AND r.installation=? AND r.scope IN (" ^ placeholders
            ^ ") AND a.kind IN ('webhook_in','webhook_out') \
                 ORDER BY r.at DESC,r.event_key DESC LIMIT 50" in
          let operation = "read webhook run receipts" in
          statement db ~operation query (fun st ->
            let* () = bind db st (List.map text (run_id :: installation_id :: scopes)) in
            let rec collect rows =
              match Sql.step st with
              | Done -> Ok (List.rev rows)
              | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
              | Row ->
                  let row = {
                    observed_at = Sqlite3.column_double st 0;
                    direction = (if Sqlite3.column_text st 1 = "webhook_in"
                                 then "INBOUND" else "OUTBOUND");
                    status = Sqlite3.column_text st 2;
                    http_status = Option.map Int64.to_int (Sqlite3.Data.to_int64 (Sqlite3.column st 3));
                  } in
                  collect (row :: rows)
            in
            collect []))

let page_size = 100
let response view entries next =
  `Assoc ["schema", `String (schema_name view); "entries", `List entries;
          "next", (match next with None -> `Null | Some id -> `String id)]

let row_json scopes st =
  let col = Sqlite3.column_text st in
  let optional_string i = match Sqlite3.column st i with
    | Sqlite3.Data.TEXT value -> `String value
    | NULL -> `Null
    | NONE | INT _ | FLOAT _ | BLOB _ -> raise (Sqlite3.Error "invalid activity label") in
  let http = match Sqlite3.column st 8 with
    | Sqlite3.Data.INT code -> `Int (Int64.to_int code)
    | NULL -> `Null
    | NONE | FLOAT _ | TEXT _ | BLOB _ -> raise (Sqlite3.Error "invalid activity status") in
  let at = Sqlite3.column_double st 2 in
  let* owner = Scopes.find_opt (col 1) scopes |> Option.to_result ~none:Unavailable in
  if not (Float.is_finite at) || at <= 0. then Error Unavailable
  else
    let keeper = match owner with Installation -> `Null | Keeper { name; _ } -> `String name in
    let kept = match Sqlite3.column st 12 with
      | Sqlite3.Data.INT 0L -> []
      | INT 1L -> ["kept", `Bool true]
      | NONE | NULL | INT _ | FLOAT _ | TEXT _ | BLOB _ -> raise (Sqlite3.Error "invalid kept mark") in
    let+ arrival = Arrival.of_row st 13
      |> Result.map_error (fun detail -> storage_failure ~operation:"read webhook arrival" ~detail) in
    let delivery = match arrival with
      | Some arrival -> ["delivery", Arrival.to_json ~first_at:at arrival]
      | None -> [] in
    let service = col 3 and kind = col 4 in
    let reserved =
      match service, kind, Sqlite3.column st 16 with
      | "slack", "message", Sqlite3.Data.TEXT ts ->
        (match Slack_ts.of_string ts with
         | Ok id -> ["bot_thread_reserved", `String (Slack_ts.to_string id)]
         | Error _ -> raise (Sqlite3.Error "invalid Slack receipt timestamp"))
      | _, _, NULL -> []
      | _, _, (NONE | INT _ | FLOAT _ | TEXT _ | BLOB _) ->
        raise (Sqlite3.Error "invalid Slack reservation receipt")
    in
    let uploads = Uploads.fields ~service ~kind (Sqlite3.column st 17) in
    `Assoc (uploads @ ["id", `String (col 0); "keeper", keeper; "ts", `Float at;
      "service", `String service; "kind", `String kind; "state", `String (col 5);
      "label", optional_string 6; "installation", optional_string 7; "http_status", http;
      "receipt_id", optional_string 9; "detail", optional_string 10;
      "tenant_id", optional_string 11] @ kept @ delivery @ reserved)

(* Both an inclusive start and an exclusive continuation must be present
   in this reader's view. Resolve them inside the same read transaction. *)
let locate db scopes ~table ~columns ~where ~params id extract =
  let sql = "SELECT scope,at" ^ columns ^ " FROM " ^ table ^ " WHERE id=?" ^ where in
  statement db ~operation:"resolve cursor" sql (fun st ->
    let* () = bind db st (text id :: params) in
    match Sql.step st with
    | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation:"cursor" rc)
    | Done -> Error Invalid_cursor
    | Row ->
        let key = Sqlite3.column_text st 0 in
        match Scopes.find_opt key scopes with
        | None -> Error Invalid_cursor
        | Some owner -> Ok (extract st key owner))

(* Read at most one window per authorized principal, in index order. Empty
   scopes only cost an index seek, even for a very active private workspace. *)
type item = { at : float; id : string }
let newest a b =
  match Float.compare b.at a.at with
  | 0 -> String.compare b.id a.id
  | order -> order

let unbounded = "", []

let selection ~view db scopes =
  match view with
  | Decisions | Latest -> Ok (scopes, ("", []), unbounded)
  | Receipts mode -> Ok (scopes, (webhook_clause mode, []), unbounded)
  | Linked (Single_chat id) ->
      let* key, owner = locate db scopes ~table:(table view) ~columns:""
          ~where:" AND service IN (?,?)"
          ~params:[text (fst (origin (Slack { team_id = None })));
                   text (fst (origin (Discord { guild_id = None })))] id
          (fun _ key owner -> key, owner) in
      (match owner with
       | Installation -> Error Invalid_cursor
       | Keeper _ -> Ok (Scopes.singleton key owner, (" AND id=?", [text id]), unbounded))
  | Linked (History id) ->
      locate db scopes ~table:(table view) ~columns:",service,installation,label,tenant_id"
        ~where:"" ~params:[] id (fun st key owner ->
          let col = Sqlite3.column st in
          let installation = col 3 in
          let scopes = if installation = Sqlite3.Data.NULL then Scopes.singleton key owner else scopes in
          scopes,
          (" AND service=? AND installation IS ? AND label IS ? AND tenant_id IS ?",
           [col 2; installation; col 4; col 5]),
          (" AND (at,id)<=(?,?)", [col 1; text id]))

(* Optional evidence is created on first use. Inspect the schema once
   inside the page's read transaction, never on the decisions path. *)
let evidence_tables db =
  let operation = "list activity evidence tables" in
  statement db ~operation
    "SELECT name FROM sqlite_master WHERE type='table' AND name IN (?,?,?,?)" (fun st ->
      let* () = bind db st (List.map text [kept_table; Arrival.table; reserved_table; Uploads.table]) in
      let rec read tables =
        match Sql.step st with
        | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
        | Done -> Ok tables
        | Row -> read (Sqlite3.column_text st 0 :: tables)
      in
      read [])

let details ~view db scopes page =
  let operation = "load visible page" in
  let* tables = match view, page with
    | Decisions, _ | (Receipts _ | Linked _ | Latest), [] -> Ok []
    | (Receipts _ | Linked _ | Latest), _ :: _ -> evidence_tables db in
  let kept = if List.mem kept_table tables
    then ",EXISTS(SELECT 1 FROM webhook_kept k WHERE k.event_key=activity.event_key)"
    else ",0" in
  let reservation = if List.mem reserved_table tables
    then ",(SELECT message_ts FROM slack_bot_reservations b WHERE b.event_key=activity.event_key)"
    else ",NULL" in
  let sql, decode = match view with
    | Receipts _ | Linked _ | Latest ->
      ("SELECT id,scope,at,service,kind,state,label,installation,http,receipt_id,detail,tenant_id"
       ^ kept ^ Arrival.columns ~present:(List.mem Arrival.table tables)
       ^ reservation ^ Uploads.select_suffix ~present:(List.mem Uploads.table tables)), row_json
    | Decisions ->
      "SELECT id,scope,at,asked_at,approval_id,tool,outcome FROM tool_decisions WHERE id=?",
      settlement_json in
  statement db ~operation sql
    (fun st ->
      let rec read acc = function
        | [] -> Ok (List.rev acc)
        | item :: tail ->
            let* () = bind db st [text item.id] in
            match Sql.step st with
            | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
            | Done -> Error Unavailable
            | Row ->
                let* json = decode scopes st in
                let rc = Sqlite3.reset st in
                if Sqlite3.Rc.is_success rc then read (json :: acc) tail
                else Error (Sql.failure ~error:storage_failure db ~operation rc) in
      read [] page)

type period = { from : float; until : float option }

let period_clause = function
  | None -> unbounded
  | Some { from; until = None } -> " AND at>=?", [Sqlite3.Data.FLOAT from]
  | Some { from; until = Some until } ->
      " AND at>=? AND at<?", [Sqlite3.Data.FLOAT from; Sqlite3.Data.FLOAT until]

(* The rows of one scope that a read goes through. A period bounds the scan
   and never the cursor: a reader asks for an earlier stretch with the cursor
   its newest page ended on. *)
let bounded ~view ~period db scopes before =
  let* scopes, (where, params), start = selection ~view db scopes in
  let+ more, cursor_params = match before with
    | None -> Ok start
    | Some id ->
        (* Check the original bound on the cursor lookup only. Keeping
           both bounds on the range scan would re-read earlier pages. *)
        let bound, values = start in
        locate db scopes ~table:(table view) ~columns:"" ~where:(where ^ bound)
          ~params:(params @ values) id
          (fun st _ _ -> " AND (at,id)<(?,?)", [Sqlite3.column st 1; text id]) in
  let within, period_params = period_clause period in
  scopes, where ^ more ^ within, params @ cursor_params @ period_params

let window ~view ~period db scopes before =
  let* scopes, where, params = bounded ~view ~period db scopes before in
  let query = "SELECT id,at FROM " ^ table view ^ " WHERE scope=?"
    ^ where ^ " ORDER BY at DESC,id DESC LIMIT ?" in
  let operation = "page" in
  statement db ~operation query (fun st ->
    let limit = page_size + 1 in
    let rec collect rows =
      match Sql.step st with
      | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
      | Done -> Ok (List.rev rows)
      | Row ->
          let row = { at = Sqlite3.column_double st 1; id = Sqlite3.column_text st 0 } in
          collect (row :: rows) in
    let add key _ previous =
      let* previous = previous in
      let* () = bind db st (text key :: params @ [Sqlite3.Data.INT (Int64.of_int limit)]) in
      let* rows = collect [] in
      let rc = Sqlite3.reset st in
      if not (Sqlite3.Rc.is_success rc) then Error (Sql.failure ~error:storage_failure db ~operation rc)
      else match rows with
        | [] -> Ok previous
        | _ :: _ -> Ok (List.take limit (List.merge newest previous rows)) in
    let* rows = Scopes.fold add scopes (Ok []) in
    let page = List.take page_size rows in
    let next = match List.rev page with
      | last :: _ when List.length rows > page_size -> Some last.id
      | [] | _ :: _ -> None in
    let+ entries = details ~view db scopes page in
    response view entries next)

(* Local clocks stand a whole number of these from UTC, so a reader in any
   time zone can add them up to the stretches of its own clock. *)
let count_step_seconds = 300

(* A count visits every row of its period, and this store takes no write while
   it is read. A write that waits past the busy timeout loses its receipt. *)
let longest_count = 172_800.

let tally ~webhooks ~period db scopes before =
  let* scopes, where, params = bounded ~view:(Receipts webhooks) ~period:(Some period) db scopes before in
  let operation = "count activity" in
  let query =
    Printf.sprintf
      "SELECT CAST(at/%d AS INTEGER),service,kind,state,count(*) FROM activity WHERE scope=?%s \
       GROUP BY 1,2,3,4"
      count_step_seconds where in
  statement db ~operation query (fun st ->
    let count keeper =
      let whole i = match Sqlite3.column st i with
        | Sqlite3.Data.INT value -> Int64.to_int value
        | NONE | NULL | FLOAT _ | TEXT _ | BLOB _ -> raise (Sqlite3.Error "invalid activity count") in
      let col = Sqlite3.column_text st in
      `Assoc ["at", `Int (whole 0 * count_step_seconds); "keeper", keeper;
              "service", `String (col 1); "kind", `String (col 2); "state", `String (col 3);
              "count", `Int (whole 4)] in
    let rec collect keeper counts =
      match Sql.step st with
      | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
      | Done -> Ok counts
      | Row -> collect keeper (count keeper :: counts) in
    let add key owner counts =
      let* counts = counts in
      let keeper = match owner with Installation -> `Null | Keeper { name; _ } -> `String name in
      let* () = bind db st (text key :: params) in
      let* counts = collect keeper counts in
      let rc = Sqlite3.reset st in
      if Sqlite3.Rc.is_success rc then Ok counts
      else Error (Sql.failure ~error:storage_failure db ~operation rc) in
    Scopes.fold add scopes (Ok []))

module Outcomes = Map.Make (String)

(* All three fields have closed alphabets without ':'. A single expression
   lets SQLite seek strictly past an outcome. A tuple > (?,?,?) can start
   at the first equal tuple and visit every row of a very busy outcome. *)
let latest_window db scopes =
  let operation = "latest external activity" in
  let query = "SELECT " ^ outcome_key ^ ",at,id FROM activity WHERE scope=? AND "
    ^ outcome_key ^ ">? ORDER BY " ^ outcome_key ^ ",at DESC,id DESC LIMIT 1" in
  statement db ~operation query (fun st ->
    let reset () =
      let rc = Sqlite3.reset st in
      if Sqlite3.Rc.is_success rc then Ok ()
      else Error (Sql.failure ~error:storage_failure db ~operation rc) in
    let rec seek key after found =
      let* () = bind db st [text key; text after] in
      match Sql.step st with
      | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
      | Done -> let+ () = reset () in found
      | Row ->
          let outcome = Sqlite3.column_text st 0 in
          let entry = {at = Sqlite3.column_double st 1; id = Sqlite3.column_text st 2} in
          let keep = function
            | Some prior when newest prior entry <= 0 -> Some prior
            | Some _ | None -> Some entry in
          let found = Outcomes.update outcome keep found in
          let* () = reset () in
          seek key outcome found
    in
    let add key _ acc =
      let* found = acc in
      seek key "" found in
    let* found = Scopes.fold add scopes (Ok Outcomes.empty) in
    let rows = Outcomes.bindings found |> List.map snd |> List.sort newest in
    let+ entries = details ~view:Latest db scopes rows in
    response Latest entries None)

let visible_scopes ~view readers =
  let readers = match view with
    | Receipts (All | Problems) | Linked _ | Latest -> readers
    | Decisions | Receipts Hidden -> List.filter (function Installation -> false | Keeper _ -> true) readers in
  List.fold_left (fun m owner -> Scopes.add (scope owner) owner m) Scopes.empty readers

(* One snapshot of the store. Without a scope, a store or a row, the answer is
   [empty]. *)
let in_snapshot ~base_path ~scopes ~empty read =
  if Scopes.is_empty scopes then empty
  else
    with_store ~base_path ~write:false ~missing:empty (fun db ->
      let* () = exec db ~operation:"begin page" "BEGIN" in
      let read_result =
        let* stored = stored_format db in
        match stored with
        | Empty -> empty
        | Current -> read db in
      let* () = exec db ~operation:"end page" "COMMIT" in
      read_result)

let read_page ~view ~period ~base_path ~readers ~before =
  let scopes = visible_scopes ~view readers in
  let empty = match view, before with
    | Linked _, _ | (Decisions | Receipts _ | Latest), Some _ -> Error Invalid_cursor
    | (Decisions | Receipts _ | Latest), None -> Ok (response view [] None) in
  in_snapshot ~base_path ~scopes ~empty (fun db ->
    match view with
    | Latest -> latest_window db scopes
    | Receipts _ | Linked _ -> window ~view ~period db scopes before
    | Decisions ->
        let* exists = has_table db
          "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='tool_decisions'" in
        if exists then window ~view ~period db scopes before else empty)

let counts ~webhooks ~from ~until ~base_path ~readers ~before =
  let answer counts =
    `Assoc ["schema", `String "masc.external_activity.counts.v1";
            "step", `Int count_step_seconds; "from", `Float from; "counts", `List counts] in
  let empty = match before with
    | Some _ -> Error Invalid_cursor
    | None -> Ok (answer []) in
  let scopes = visible_scopes ~view:(Receipts webhooks) readers in
  in_snapshot ~base_path ~scopes ~empty (fun db ->
    Result.map answer (tally ~webhooks ~period:{ from; until = Some until } db scopes before))

let page_in_period ~webhooks ~period = read_page ~view:(Receipts webhooks) ~period:(Some period)
let page_with_visibility ~webhooks = read_page ~view:(Receipts webhooks) ~period:None
let page = page_with_visibility ~webhooks:All
let from_receipt ~id = read_page ~view:(Linked (History id)) ~period:None
let chat_receipt ~id ~base_path ~readers =
  read_page ~view:(Linked (Single_chat id)) ~period:None ~base_path ~readers ~before:None
let settlements = read_page ~view:Decisions ~period:None
let latest ~base_path ~readers =
  read_page ~view:Latest ~period:None ~base_path ~readers ~before:None

let chat_sources ~base_path = function
  | [] -> Ok []
  | ids ->
      with_store ~base_path ~write:false ~missing:(Ok []) (fun db ->
        let* present = has_table db External_activity_chat_source.count_table in
        if not present then Ok []
        else
          let operation = "read chat sources" in
          statement db ~operation (External_activity_chat_source.select (List.length ids)) (fun st ->
            let* () = bind db st (List.map text ids) in
            let rec collect found =
              match Sql.step st with
              | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
              | Done -> Ok found
              | Row ->
                  match External_activity_chat_source.of_row st with
                  | Some source -> collect ((Sqlite3.column_text st 0, source) :: found)
                  | None -> Error (storage_failure ~operation ~detail:"a stored chat source has an unknown shape") in
            collect []))
