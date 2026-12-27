open Result.Syntax
module Cloud = Lane_webhook_cloudevent
module Github_event = Lane_webhook_github_event
module Wire = Lane_webhook_wire
module Sql = Keeper_sqlite_observation_io
module F = Patchbay_first_class
module A = Patchbay_addon_chain

type origin = {
  run_id : string; installation_id : string; binding_id : string;
  output_id : string; identity : Lane_webhook_config.identity; protocol : Lane_webhook_config.protocol;
  principal_fingerprint : string; authority_revision : string; configuration_revision : string;
}
type source = Sender of Lane_webhook_wire.delivery | Test_signal
type row = {
  context : Wire.context;
  origin : origin; source : source; event_id : string; body_digest : string;
  revision : string; previous : string option; receipt : string; observed_at : float;
}
type repeat = Same_bytes | Same_name
type acceptance = Retained | Already_retained
type handoff = Offer | Keep
type error = Conflicting_delivery | Other_format of int64 | Storage_error of string

(* The only stored format this build reads or writes. A file in any other
   format is refused, never converted. *)
let format = 4L

let error_to_string = function
  | Conflicting_delivery -> "this delivery ID already identifies different content or authority"
  | Other_format version ->
      Printf.sprintf "the webhook inbox is in stored format %Ld and this build reads only format %Ld; \
        delete it as the Fresh state required entry says" version format
  | Storage_error detail -> detail

let database_filename = "lane-webhook-inbound.sqlite3"
let path_of_base ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) database_filename
let database_path config = path_of_base ~base_path:config.Workspace.base_path
let text value = Sqlite3.Data.TEXT value
let optional = function None -> Sqlite3.Data.NULL | Some value -> text value
let identity_name = function Lane_webhook_config.Installation -> None | Keeper keeper -> Some keeper
let digest = Agent_core_sha256.hex
let string s = `String s
let nullable = function None -> `Null | Some s -> string s
let hash fields = digest (Yojson.Safe.to_string (`List fields))

let is_event_id = Patchbay_signal.is_webhook_event_id

let protocol_name = Lane_webhook_config.protocol_to_string
let decode_protocol value =
  match Lane_webhook_config.protocol_of_string value with
  | Ok protocol -> Ok protocol
  | Error _ -> Error (Storage_error "unknown retained webhook wire protocol")

let delivery_of = function
  | Sender (Named delivery) -> Some delivery
  | Sender Unnamed | Test_signal -> None

let valid_context (origin:origin) source (context:Wire.context) =
  match origin.protocol, context with
  | (Cloudevents_v1 | Cloudevents_hmac_v1), Cloud_event event ->
      (origin.protocol = Cloudevents_v1 || Cloud.mode event = Cloud.Structured)
      && (match source with
          | Sender (Named delivery) -> String.equal delivery (Cloud.delivery_id event)
          (* A CloudEvent always names itself. Only the operator's test
             signal, which is never a retry, keeps no delivery. *)
          | Test_signal -> true
          | Sender Unnamed -> false)
  | (Cloudevents_v1 | Cloudevents_hmac_v1), (Plain | Github_event _) -> false
  (* A GitHub-style sender always names its event. The operator's test
     signal comes from masc, not from the sender, and names none. *)
  | Github_v1, Github_event _ ->
      (match source with Sender _ -> true | Test_signal -> false)
  | Github_v1, Plain ->
      (match source with Test_signal -> true | Sender _ -> false)
  | Github_v1, Cloud_event _ -> false
  | (Masc_v1 | Standard_v1 | Stripe_v1 | Slack_v1 | Discord_v1
    | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1), Plain -> true
  | (Masc_v1 | Standard_v1 | Stripe_v1 | Slack_v1 | Discord_v1
    | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1), (Cloud_event _ | Github_event _) -> false

(* The two stored columns of a context, CloudEvents context and GitHub event.
   At most one holds a value; the schema checks the same. *)
let context_columns : Wire.context -> string option * string option = function
  | Plain -> None, None
  | Cloud_event event -> Some (Cloud.storage event), None
  | Github_event event -> None, Some (Github_event.to_string event)

let named_event_id (origin:origin) delivery =
  Webhook_protocol.named_event_id ~installation_id:origin.installation_id
    ~binding_id:origin.binding_id ~delivery_id:delivery

(* Nothing names an unnamed arrival or a test signal again, so its event ID
   is chosen once, here, and only the stored row keeps it. *)
let arrival_event_id (origin:origin) =
  "webhook:" ^ hash [string "lane-webhook-arrival-v1"; string origin.installation_id;
    string origin.binding_id; string (Random_id.uuid_v7 ())]

(* The revision binds who named the arrival as well as what arrived, so a
   stored row cannot turn from a sender's arrival into a test signal, or lose
   its delivery, without failing the read. A named delivery is bound again
   through its event ID. *)
let source_label = function
  | Sender (Named _) -> "sender"
  | Sender Unnamed -> "unnamed"
  | Test_signal -> "test-signal"

let make_row origin ~source ~event_id ~body_digest ~previous ~observed_at ~context =
  let revision = hash [string "lane-webhook-output-v1"; string event_id; string (source_label source);
    string origin.run_id; string origin.output_id; string (protocol_name origin.protocol);
    nullable (identity_name origin.identity); string origin.principal_fingerprint; string origin.authority_revision;
    string body_digest] in
  (* A binary CloudEvent's authenticated context and a GitHub event live
     outside the body bytes, so the revision binds them as well. *)
  let revision = match (context : Wire.context) with
    | Plain -> revision
    | Cloud_event event -> hash [string "lane-cloudevent-v1"; string revision; string (Cloud.storage event)]
    | Github_event event ->
        hash [string "lane-github-event-v1"; string revision; string (Github_event.to_string event)] in
  let receipt = hash [string "lane-webhook-inbox-v1"; nullable previous; string event_id; string revision] in
  {origin;source;event_id;body_digest;revision;previous;receipt;observed_at;context}

let pointer row =
  A.make_observation_output_ref ~run_id:row.origin.run_id ~installation_id:row.origin.installation_id
    ~output_id:row.origin.output_id ~revision_digest:row.revision

let envelope row =
  let owner = F.Mod_addon {run_id=row.origin.run_id;installation_id=row.origin.installation_id} in
  let+ () = F.validate_out_jack {owner;port=F.Out_addon_output row.origin.output_id}
    |> Result.map_error (fun errors -> String.concat ", " (List.map F.jack_error_to_string errors)) in
  Patchbay_producer.envelope (Addon_output_committed
    {event_id=row.event_id;run_id=row.origin.run_id;installation_id=row.origin.installation_id;
     output_id=row.origin.output_id;output_ref=pointer row})

let sql_error ~operation ~detail = Storage_error (operation ^ ": " ^ detail)
let cleanup ~operation ~detail = Log.Keeper.warn "webhook inbox %s: %s" operation detail
let execute db ~operation sql bindings =
  Sql.statement ~error:sql_error ~on_cleanup:cleanup db ~operation sql (fun st ->
    let* () = Sql.bind ~error:sql_error db st bindings in
    Sql.done_ ~error:sql_error db st ~operation)
let choose db ~operation sql bindings decode =
  Sql.statement ~error:sql_error ~on_cleanup:cleanup db ~operation sql (fun st ->
    let* () = Sql.bind ~error:sql_error db st bindings in
    match Sql.step st with
    | Sql.Done -> Ok None
    | Failed rc -> Error (Sql.failure ~error:sql_error db ~operation rc)
    | Row ->
        let* value = decode st in
        let+ () = Sql.done_ ~error:sql_error db st ~operation in
        Some value)

let collect db ~operation sql bindings decode =
  Sql.statement ~error:sql_error ~on_cleanup:cleanup db ~operation sql (fun st ->
    let* () = Sql.bind ~error:sql_error db st bindings in
    let rec loop acc = match Sql.step st with
      | Sql.Done -> Ok (List.rev acc)
      | Failed rc -> Error (Sql.failure ~error:sql_error db ~operation rc)
      | Row -> let* item = decode st in loop (item::acc) in
    loop [])

let settled_observations_index_name = "settled_observations_at"
let settled_observations_index_sql =
  "CREATE INDEX IF NOT EXISTS " ^ settled_observations_index_name
  ^ " ON observations(accepted, at) WHERE accepted = 1"

(* [delivery] holds an ID the sender chose, or the name the connection's
   [event_key] made, which no sender can choose. It is NULL for an unnamed
   arrival and for a test signal, so the uniqueness below compares names with
   names. The first arrival is observations.at. Each later verified repeat
   gets a redeliveries row without a new trigger, payload or authority. *)
let schema = Printf.sprintf {|CREATE TABLE observations (
  sequence INTEGER PRIMARY KEY, event TEXT NOT NULL UNIQUE, run TEXT NOT NULL,
  installation TEXT NOT NULL, binding TEXT NOT NULL, output TEXT NOT NULL, keeper TEXT,
  authority TEXT NOT NULL, configuration TEXT NOT NULL, delivery TEXT,
  principal TEXT NOT NULL, protocol TEXT NOT NULL, body BLOB NOT NULL, body_digest TEXT NOT NULL, revision TEXT NOT NULL UNIQUE,
  previous TEXT, receipt TEXT NOT NULL UNIQUE, at REAL NOT NULL,
  test_signal INTEGER NOT NULL CHECK(test_signal IN (0,1)), cloud_event TEXT, github_event TEXT,
  accepted INTEGER NOT NULL CHECK(accepted IN (0,1)),
  CHECK(test_signal=0 OR delivery IS NULL),
  CHECK(cloud_event IS NULL OR github_event IS NULL),
  UNIQUE(installation,binding,delivery)
) STRICT;
CREATE TABLE keeper_receivers (
  event TEXT NOT NULL REFERENCES observations(event), keeper TEXT NOT NULL, principal TEXT NOT NULL,
  PRIMARY KEY(event,keeper)
) STRICT;
CREATE TABLE redeliveries (
  event TEXT NOT NULL REFERENCES observations(event),
  attempt INTEGER NOT NULL CHECK(attempt>=2), at REAL NOT NULL,
  PRIMARY KEY(event,attempt)
) STRICT;
CREATE INDEX pending_observations ON observations(sequence) WHERE accepted=0;
%s;
PRAGMA user_version=%Ld;|} settled_observations_index_sql format

type mode = Read | Admit | Acknowledge | Prune
let present path =
  match Unix.lstat path with
  | stat when stat.st_kind=Unix.S_REG && stat.st_nlink=1 && stat.st_uid=Unix.geteuid ()
              && stat.st_perm land 0o077=0 -> Ok true
  | _ -> Error (Storage_error "webhook inbox is not an owner-private regular file")
  | exception Unix.Unix_error (Unix.ENOENT,_,_) -> Ok false

(* auto_vacuum must be set outside a transaction and before the first table is
   created so SQLite persists INCREMENTAL (2) in the header. *)
let prepare_auto_vacuum db =
  let* version = Sql.scalar ~error:sql_error ~on_cleanup:cleanup db "PRAGMA user_version" in
  match Sqlite3.Data.to_int64 version with
  | Some 0L ->
      let* tables = Sql.scalar ~error:sql_error ~on_cleanup:cleanup db
        "SELECT count(*) FROM sqlite_master WHERE type='table'" in
      (match Sqlite3.Data.to_int64 tables with
       | Some 0L ->
           Sql.exec ~error:sql_error db ~operation:"set auto_vacuum incremental"
             "PRAGMA auto_vacuum=INCREMENTAL"
       | Some _ | None -> Ok ())
  | Some _ | None -> Ok ()

let transaction_at ~path ~mode ~missing ?(after_commit = fun _ _ -> ()) run =
  Eio_guard.run_in_systhread ~label:"lane-webhook-inbox" (fun () ->
    try
      let* exists = present path in
      match mode,exists with
      | Read,false | Prune,false -> Ok missing
      | Acknowledge,false -> Error (Storage_error "webhook inbox disappeared at handoff")
      | (Read | Acknowledge | Prune),true | Admit,_ ->
          let prepare () =
            (if mode=Admit then
               match Unix.openfile path [Unix.O_CREAT;Unix.O_EXCL;Unix.O_WRONLY;Unix.O_CLOEXEC] 0o600 with
               | fd -> Unix.close fd
               | exception Unix.Unix_error (Unix.EEXIST,_,_) -> ());
            let* valid = present path in
            if valid then Ok () else Error (Storage_error "webhook inbox is unavailable") in
          let write = mode<>Read in
          Sql.with_database ~label:"lane-webhook-transaction" ~before_open:prepare
            ~open_writer:(fun file -> Sqlite3.db_open ~mode:`NO_CREATE file) ~error:sql_error ~on_cleanup:cleanup
            ~close:Sqlite3.db_close ~journal:Sqlite_file.Delete ~create:write ~path (fun db ->
            let exec = Sql.exec ~error:sql_error db in
            let* () = if write then
              let* () = Sqlite_file.configure_lock_wait db
                |> Result.map_error (fun detail -> Storage_error detail) in
              let* () = if mode=Admit then prepare_auto_vacuum db else Ok () in
              let* () = exec ~operation:"require the original webhook for each grant" "PRAGMA foreign_keys=ON" in
              let* () = Sqlite_file.set_journal db Delete |> Result.map_error (fun e ->
                Storage_error (Sqlite_file.journal_error_to_string e)) in
              exec ~operation:"set inbox durability" "PRAGMA synchronous=EXTRA"
              else Ok () in
            let* () = exec ~operation:"begin inbox transaction" (if write then "BEGIN IMMEDIATE" else "BEGIN") in
            let* version = Sql.scalar ~error:sql_error ~on_cleanup:cleanup db "PRAGMA user_version" in
            let* value = match Sqlite3.Data.to_int64 version with
              | None -> Error (Storage_error "the webhook inbox version is not an integer")
              | Some 0L ->
                  (match mode with
                   | Admit -> let* () = exec ~operation:"initialize webhook inbox" schema in run db
                   | Read | Prune -> Ok missing
                   | Acknowledge -> Error (Storage_error "webhook inbox disappeared at handoff"))
              | Some version when Int64.equal version format -> run db
              | Some version -> Error (Other_format version) in
            let* () = exec ~operation:"commit webhook inbox" "COMMIT" in
            after_commit db value;
            if write then Directory_fsync.run (Filename.dirname path);
            Ok value)
    with
    | Unix.Unix_error (code,operation,_) -> Error (sql_error ~operation ~detail:(Unix.error_message code))
    | Sys_error detail | Sqlite3.Error detail | Sqlite3.SqliteError detail
    | Sqlite3.DataTypeError detail | Sqlite3.InternalError detail -> Error (Storage_error detail))

(* Every write opens its own connection, and SQLite stops waiting for another
   connection's transaction after five seconds. When one write took longer
   than that, every arrival behind it was refused and lost. One server
   process writes this file, so its writes wait for one another here instead,
   as fibers and without a limit. [use_ro] opens the line again when a write
   raises; its connection is closed by then, which rolls the write back. *)
let writers = Eio.Mutex.create ()

(* A wait this long means that an earlier write is slow or that many are ahead. *)
let long_wait_s = 5.0

let in_line write =
  match Eio_guard.execution_context () with
  (* Only a fiber can wait for the mutex. Outside one, a taken mutex would raise
     with its inner lock held and stop the domain that holds it, so this write
     competes for SQLite's own lock. *)
  | Non_eio -> write ()
  | Eio_fiber ->
    let asked = Monotonic_deadline.start () in
    Eio.Mutex.use_ro writers (fun () ->
      let waited = Monotonic_deadline.elapsed_seconds asked in
      if waited >= long_wait_s
      then Log.Keeper.warn "webhook inbox write waited %.1fs behind earlier writes" waited;
      write ())

let with_db_at ~path ~mode ~missing ?after_commit run =
  let transaction () = transaction_at ~path ~mode ~missing ?after_commit run in
  match mode with
  | Read -> transaction ()
  | Admit | Acknowledge | Prune -> in_line transaction

let with_db ~config ~mode ~missing ?after_commit run =
  with_db_at ~path:(database_path config) ~mode ~missing ?after_commit run

(* Reclaim freed pages in bounded chunks that each release [writers], so a
   large backlog of expired payloads shrinks without stalling incoming
   webhooks. 1024 x 4 KiB = 4 MiB per chunk, up to 1 GiB per daily prune. *)
let incremental_vacuum_pages = 1024
let max_incremental_vacuum_steps = 256

let pragma_int64 db pragma =
  match Sql.scalar ~error:sql_error ~on_cleanup:cleanup db pragma with
  | Error err ->
      Log.Keeper.warn "webhook inbox %s" (error_to_string err);
      None
  | Ok data -> Sqlite3.Data.to_int64 data

(* Runs one bounded [PRAGMA incremental_vacuum] chunk on an open writer
   connection. Returns [true] when freed pages remain and this chunk made
   forward progress, so the caller can release [writers] and run another chunk. *)
let incremental_vacuum_once db =
  match pragma_int64 db "PRAGMA auto_vacuum" with
  | Some 2L ->
      (match pragma_int64 db "PRAGMA freelist_count" with
       | Some before when Int64.compare before 0L > 0 ->
           let sql = Printf.sprintf "PRAGMA incremental_vacuum(%d)" incremental_vacuum_pages in
           (match Sql.exec ~error:sql_error db ~operation:"incremental vacuum webhook inbox" sql with
            | Error err ->
                Log.Keeper.warn "webhook inbox %s" (error_to_string err);
                false
            | Ok () ->
                (match pragma_int64 db "PRAGMA freelist_count" with
                 | Some after -> Int64.compare after 0L > 0 && Int64.compare after before < 0
                 | None -> false))
       | Some _ | None -> false)
  | Some _ | None -> false

let run_post_prune_maintenance ~more_freelist db =
  (match Sql.exec ~error:sql_error db ~operation:"optimize webhook inbox" "PRAGMA optimize" with
   | Ok () -> ()
   | Error err -> Log.Keeper.warn "webhook inbox %s" (error_to_string err));
  more_freelist := incremental_vacuum_once db

let rec reclaim_freelist ~config ~remaining =
  if remaining <= 0 then ()
  else
    let more = ref false in
    match
      with_db ~config ~mode:Prune ~missing:()
        ~after_commit:(fun db () -> more := incremental_vacuum_once db)
        (fun _ -> Ok ())
    with
    | Ok () -> if !more then reclaim_freelist ~config ~remaining:(remaining - 1)
    | Error err -> Log.Keeper.warn "webhook inbox %s" (error_to_string err)

let delete_count db ~operation sql bindings =
  Sql.statement ~error:sql_error ~on_cleanup:cleanup db ~operation sql (fun st ->
    let* () = Sql.bind ~error:sql_error db st bindings in
    let+ () = Sql.done_ ~error:sql_error db st ~operation in
    Sqlite3.changes db)

(* Never delete pending observations (accepted=0), nor settled observations
   that still have a redelivery inside the retention window. *)
let settled_observation_predicate =
  "accepted=1 AND at < ? AND NOT EXISTS \
   (SELECT 1 FROM redeliveries r WHERE r.event=observations.event AND r.at >= ?)"

(* Arrivals wait in line behind a prune, so it removes expired rows in batches
   of this size and lets arrivals in between. *)
let rows_per_prune_step = 500

type prune_state = {
  newest : int64 option;
  has_settled_index : bool;
  has_removable : bool;
  incremental_vacuum : bool;
  freelist_count : int64;
}

let inspect_prune_state ~cutoff db =
  let* newest = choose db ~operation:"find the newest webhook"
    "SELECT sequence FROM observations ORDER BY sequence DESC LIMIT 1" []
    (fun st -> Ok (Sqlite3.column_int64 st 0)) in
  let* index_row = choose db ~operation:"check settled webhook index"
    "SELECT 1 FROM sqlite_master WHERE type='index' AND name=?"
    [ text settled_observations_index_name ]
    (fun _ -> Ok ()) in
  let has_settled_index = Option.is_some index_row in
  let* auto_vacuum = Sql.scalar ~error:sql_error ~on_cleanup:cleanup db "PRAGMA auto_vacuum" in
  let* freelist = Sql.scalar ~error:sql_error ~on_cleanup:cleanup db "PRAGMA freelist_count" in
  let* has_removable = match newest, has_settled_index with
    | Some last, true ->
        let+ found = choose db ~operation:"check expired webhook observations"
          ("SELECT 1 FROM observations WHERE " ^ settled_observation_predicate
           ^ " AND sequence<=? ORDER BY at ASC, sequence ASC LIMIT 1")
          [ Sqlite3.Data.FLOAT cutoff; Sqlite3.Data.FLOAT cutoff; Sqlite3.Data.INT last ]
          (fun _ -> Ok ()) in
        Option.is_some found
    | Some _, false -> Ok true
    | None, (true | false) -> Ok false in
  Ok (Some {
    newest;
    has_settled_index;
    has_removable;
    incremental_vacuum = Sqlite3.Data.to_int64 auto_vacuum = Some 2L;
    freelist_count = Option.value ~default:0L (Sqlite3.Data.to_int64 freelist);
  })

type prune_batch = {
  removed : int;
  next_min_at : float option;
}

let rec last_at_of = function
  | [] -> None
  | [ (_, _, at) ] -> Some at
  | _ :: (_ :: _ as rest) -> last_at_of rest

let delete_batch db rows =
  match rows with
  | [] -> Ok 0
  | _ :: _ ->
      let count = List.length rows in
      let places = String.concat "," (List.init count (fun _ -> "?")) in
      let event_bindings = List.map (fun (_, event) -> text event) rows in
      let seq_bindings = List.map (fun (seq, _) -> Sqlite3.Data.INT seq) rows in
      let* receivers = delete_count db ~operation:"prune settled webhook receivers"
        ("DELETE FROM keeper_receivers WHERE event IN (" ^ places ^ ")") event_bindings in
      let* redeliveries = delete_count db ~operation:"prune settled webhook redeliveries"
        ("DELETE FROM redeliveries WHERE event IN (" ^ places ^ ")") event_bindings in
      let+ observations = delete_count db ~operation:"prune settled webhook observations"
        ("DELETE FROM observations WHERE sequence IN (" ^ places ^ ")") seq_bindings in
      receivers + redeliveries + observations

(* Removes up to [rows_per_prune_step] expired settled rows up to [last],
   seeking through [settled_observations_at] so recent rows and their body
   overflow pages are not scanned. Keeps row [sequence = last] alive until the
   final step so SQLite's rowid assignment never gives a concurrent arrival a
   [sequence <= last] that a later step of this prune could delete. *)
let prune_step_indexed ~cutoff ~min_at ~last db =
  let lower_bound, lower_bindings = match min_at with
    | None -> "", []
    | Some floor_at -> " AND at >= ?", [ Sqlite3.Data.FLOAT floor_at ] in
  let select_sql =
    "SELECT sequence, event, at FROM observations WHERE "
    ^ settled_observation_predicate ^ lower_bound
    ^ " AND sequence<? ORDER BY at ASC, sequence ASC LIMIT ?" in
  let select_bindings =
    [ Sqlite3.Data.FLOAT cutoff; Sqlite3.Data.FLOAT cutoff ]
    @ lower_bindings
    @ [ Sqlite3.Data.INT last; Sqlite3.Data.INT (Int64.of_int rows_per_prune_step) ] in
  let* rows = collect db ~operation:"find expired webhook observations" select_sql select_bindings
    (fun st -> Ok (Sqlite3.column_int64 st 0, Sqlite3.column_text st 1, Sqlite3.column_double st 2)) in
  let count = List.length rows in
  let base = List.map (fun (seq, event, _) -> seq, event) rows in
  let* batch_rows =
    if count < rows_per_prune_step then
      let+ tail = choose db ~operation:"check final webhook observation"
        ("SELECT sequence, event FROM observations WHERE sequence=? AND "
         ^ settled_observation_predicate)
        [ Sqlite3.Data.INT last; Sqlite3.Data.FLOAT cutoff; Sqlite3.Data.FLOAT cutoff ]
        (fun st -> Ok (Sqlite3.column_int64 st 0, Sqlite3.column_text st 1)) in
      match tail with
      | None -> base
      | Some row -> row :: base
    else Ok base in
  let+ removed = delete_batch db batch_rows in
  let next_min_at =
    if count < rows_per_prune_step then None else last_at_of rows in
  { removed; next_min_at }

(* Fallback for existing format-4 databases without [settled_observations_at]:
   walk [sequence] in bounded steps so arrivals interleave between commits
   without ever taking a full-table DDL lock. [sequence = last] is only reached
   on the final step, preserving the same concurrent-arrival boundary. *)
let prune_step_by_sequence ~cutoff ~after ~last db =
  let* step_end = choose db ~operation:"find the end of a webhook prune step"
    "SELECT sequence FROM observations WHERE sequence>? AND sequence<? ORDER BY sequence LIMIT 1 OFFSET ?"
    [ Sqlite3.Data.INT after; Sqlite3.Data.INT last; Sqlite3.Data.INT (Int64.of_int (rows_per_prune_step - 1)) ]
    (fun st -> Ok (Sqlite3.column_int64 st 0)) in
  let upto = Option.value step_end ~default:last in
  let* rows = collect db ~operation:"find expired webhook observations in step"
    ("SELECT sequence, event FROM observations WHERE sequence>? AND sequence<=? AND "
     ^ settled_observation_predicate)
    [ Sqlite3.Data.INT after; Sqlite3.Data.INT upto;
      Sqlite3.Data.FLOAT cutoff; Sqlite3.Data.FLOAT cutoff ]
    (fun st -> Ok (Sqlite3.column_int64 st 0, Sqlite3.column_text st 1)) in
  let+ removed = delete_batch db rows in
  upto, removed

(* An arrival's time is taken before it waits to be stored, and a clock can be
   set back, so old rows may lie behind recent ones. When the partial index
   [settled_observations_at] is present, expired rows up to [last] are fetched
   directly by arrival time; older format-4 databases without that index keep
   walking [sequence] in bounded steps without taking a live DDL lock. *)
let prune_settled ~config ~retention_days =
  if retention_days <= 0 then Ok 0
  else
    let cutoff =
      Time_compat.now () -. Masc_time_constants.days_to_seconds retention_days
    in
    if not (Float.is_finite cutoff) then Ok 0
    else
      let* state = with_db ~config ~mode:Read ~missing:None (inspect_prune_state ~cutoff) in
      match state with
      | None -> Ok 0
      | Some state ->
          match state.newest, state.has_settled_index, state.has_removable with
          | Some last, true, true ->
              let more_freelist = ref false in
              let rec walk ~min_at total =
                let* batch = with_db ~config ~mode:Prune
                  ~missing:{ removed = 0; next_min_at = None }
                  ~after_commit:(fun db batch ->
                    if Option.is_none batch.next_min_at then
                      run_post_prune_maintenance ~more_freelist db)
                  (prune_step_indexed ~cutoff ~min_at ~last) in
                let total = total + batch.removed in
                match batch.next_min_at with
                | None -> Ok total
                | Some _ as next -> walk ~min_at:next total in
              let* total = walk ~min_at:None 0 in
              if !more_freelist then
                reclaim_freelist ~config ~remaining:(max_incremental_vacuum_steps - 1);
              Ok total
          | Some last, false, (true | false) ->
              let more_freelist = ref false in
              let rec walk ~after total =
                let* upto, removed = with_db ~config ~mode:Prune
                  ~missing:(last, 0)
                  ~after_commit:(fun db (upto, _) ->
                    if Int64.equal upto last then
                      run_post_prune_maintenance ~more_freelist db)
                  (prune_step_by_sequence ~cutoff ~after ~last) in
                let total = total + removed in
                if Int64.equal upto last then Ok total else walk ~after:upto total in
              let* total = walk ~after:0L 0 in
              if !more_freelist then
                reclaim_freelist ~config ~remaining:(max_incremental_vacuum_steps - 1);
              Ok total
          | Some _, true, false | None, (true | false), (true | false) ->
              if state.incremental_vacuum && Int64.compare state.freelist_count 0L > 0 then
                reclaim_freelist ~config ~remaining:max_incremental_vacuum_steps;
              Ok 0

let select_columns body =
  "run,installation,binding,output,keeper,authority,configuration,delivery,event,body_digest,revision,previous,receipt,at,"
  ^ body ^ ",protocol,principal,test_signal,cloud_event,github_event"
let columns = select_columns "body"
(* Columns [select_columns] reads, from 0. *)
let column_count = 20
let nullable_column st n =
  match Sqlite3.column st n with
  | Sqlite3.Data.NULL -> Ok None
  | TEXT value -> Ok (Some value)
  | NONE | INT _ | FLOAT _ | BLOB _ -> Error (Storage_error "invalid nullable webhook receipt field")

let read_context st : (Wire.context, error) result =
  let* cloud = nullable_column st 18 in
  let* github = nullable_column st 19 in
  match cloud, github with
  | None, None -> Ok Wire.Plain
  | Some bytes, None ->
      Cloud.restore bytes
      |> Result.map (fun event -> Wire.Cloud_event event)
      |> Result.map_error (fun _ -> Storage_error "invalid stored CloudEvents context")
  | None, Some name ->
      Github_event.restore name
      |> Result.map (fun event -> Wire.Github_event event)
      |> Result.map_error (fun _ -> Storage_error "invalid stored GitHub event")
  | Some _, Some _ -> Error (Storage_error "a stored webhook receipt holds two contexts")

let read_source st =
  let* delivery = nullable_column st 7 in
  match Sqlite3.column st 17, delivery with
  | Sqlite3.Data.INT 0L, Some delivery -> Ok (Sender (Named delivery))
  | INT 0L, None -> Ok (Sender Unnamed)
  | INT 1L, None -> Ok Test_signal
  | INT 1L, Some _ -> Error (Storage_error "a stored test signal names a delivery")
  | (INT _ | NONE | NULL | FLOAT _ | TEXT _ | BLOB _), _ ->
      Error (Storage_error "invalid stored webhook source")

let read_metadata ~body_digest st =
  let col = Sqlite3.column_text st in
  let* keeper = nullable_column st 4 in
  let* previous = nullable_column st 11 in
  let identity = match keeper with Some keeper -> Lane_webhook_config.Keeper keeper | None -> Installation in
  let* protocol = decode_protocol (col 15) in
  let origin = {protocol;run_id=col 0;installation_id=col 1;binding_id=col 2;output_id=col 3;
    identity;principal_fingerprint=col 16;authority_revision=col 5;configuration_revision=col 6} in
  let* source = read_source st in
  let* context = read_context st in
  let stored_event = col 8 in
  let event_id = match delivery_of source with
    | Some delivery -> named_event_id origin delivery
    | None -> stored_event in
  let row = make_row origin ~source ~event_id ~context ~body_digest ~previous ~observed_at:(Sqlite3.column_double st 13) in
  if not (valid_context origin source context && is_event_id row.event_id && String.equal stored_event row.event_id
    && String.equal (col 9) row.body_digest && String.equal (col 10) row.revision && String.equal (col 12) row.receipt)
  then Error (Storage_error "stored webhook receipt does not match its original bytes and origin")
  else Ok row

let read_row st =
  let body = Sqlite3.column_blob st 14 in
  let+ row = read_metadata ~body_digest:(digest body) st in
  row, body

let lookup db predicate bindings =
  choose db ~operation:"read webhook receipt" ("SELECT " ^ columns ^ " FROM observations " ^ predicate) bindings read_row

let admit ~config ~origin ~observed_at ~source ~repeat ~context ~handoff ~body =
  let* () = if valid_context origin source context && Float.is_finite observed_at
    then Ok () else Error (Storage_error "invalid webhook context") in
  let body_digest = digest body in
  let* result = with_db ~config ~mode:Admit ~missing:None (fun db ->
    let* existing = match delivery_of source with
      | Some delivery ->
          lookup db "WHERE installation=? AND binding=? AND delivery=?"
            [text origin.installation_id;text origin.binding_id;text delivery]
      | None -> Ok None in
    match existing with
    | Some (row,_) ->
        let same_body = match repeat with
          | Same_bytes -> String.equal row.body_digest body_digest
          | Same_name -> true in
        if same_body && row.origin.protocol=origin.protocol && row.origin.principal_fingerprint=origin.principal_fingerprint
           && row.origin.run_id=origin.run_id && row.origin.output_id=origin.output_id && row.origin.identity=origin.identity
           && context_columns row.context = context_columns context
        then
          let+ () = execute db ~operation:"record a webhook redelivery"
            {|INSERT INTO redeliveries(event,attempt,at)
              SELECT ?,COALESCE(MAX(attempt),1)+1,? FROM redeliveries WHERE event=?|}
            [text row.event_id; Sqlite3.Data.FLOAT observed_at; text row.event_id] in
          Some (row,Already_retained)
        else Error Conflicting_delivery
    | None ->
        let* previous = choose db ~operation:"read prior webhook receipt"
          "SELECT receipt FROM observations ORDER BY sequence DESC LIMIT 1" [] (fun st -> Ok (Sqlite3.column_text st 0)) in
        let delivery = delivery_of source in
        let event_id = match delivery with
          | Some delivery -> named_event_id origin delivery
          | None -> arrival_event_id origin in
        let row = make_row origin ~source ~event_id ~context ~body_digest ~previous ~observed_at in
        let cloud_column, github_column = context_columns context in
        let* _ = envelope row |> Result.map_error (fun detail -> Storage_error detail) in
        let test_signal = match source with Test_signal -> 1L | Sender _ -> 0L in
        let places = String.concat "," (List.init column_count (fun _ -> "?")) in
        let accepted = match handoff with Offer -> 0L | Keep -> 1L in
        let+ () = execute db ~operation:"retain signed webhook"
          ("INSERT INTO observations (" ^ columns ^ ",accepted) VALUES(" ^ places ^ ",?)")
          [text origin.run_id;text origin.installation_id;text origin.binding_id;text origin.output_id;
           optional (identity_name origin.identity);text origin.authority_revision;text origin.configuration_revision;
           optional delivery;text row.event_id;text body_digest;text row.revision;optional previous;text row.receipt;
           Sqlite3.Data.FLOAT observed_at;Sqlite3.Data.BLOB body;text (protocol_name origin.protocol);text origin.principal_fingerprint;
           Sqlite3.Data.INT test_signal;optional cloud_column;optional github_column;
           Sqlite3.Data.INT accepted] in
        Some (row,Retained)) in
  match result with
  | None -> Error (Storage_error "webhook admission unavailable")
  | Some (row,acceptance) ->
      (* Only the first body is kept, so the log says which event the other one was taken for. *)
      if not (String.equal row.body_digest body_digest) then
        Log.Keeper.info "webhook %s/%s took a delivery with another body for a repeat of %s: its event_key is the same"
          origin.installation_id origin.binding_id row.event_id;
      Ok (row,acceptance)

let rec drain ~config ~accept =
  let get () = with_db ~config ~mode:Read ~missing:None (fun db ->
    lookup db "WHERE accepted=0 ORDER BY sequence LIMIT 1" []) |> Result.map_error error_to_string in
  let* next = get () in
  match next with
  | None -> Ok ()
  | Some (row,_) ->
      (match accept row with
       | Ok () ->
          let* () = with_db ~config ~mode:Acknowledge ~missing:() (fun db ->
            let* () = execute db ~operation:"acknowledge webhook source"
              "UPDATE observations SET accepted=1 WHERE event=? AND receipt=?" [text row.event_id;text row.receipt] in
            if Sqlite3.changes db=1 then Ok () else Error (Storage_error "original webhook receipt missing at acknowledgement"))
            |> Result.map_error error_to_string in
          drain ~config ~accept
       | Error detail ->
          (* A different drainer may already have offered and acknowledged this exact row. *)
          let* current = get () in
          (match current with
           | Some (other,_) when other.receipt=row.receipt -> Error detail
           | Some _ | None -> drain ~config ~accept))

type decode_payload = protocol:Lane_webhook_config.protocol -> body:string -> (Yojson.Safe.t, string) result

let evidence_json ~decode row body =
  let+ payload = match row.context with
    | Cloud_event context -> Cloud.payload context ~body
    | Plain | Github_event _ -> decode ~protocol:row.origin.protocol ~body in
  let origin = row.origin in
  let principal = Lane_webhook_config.identity_to_json origin.identity in
  let test_signal = match row.source with Test_signal -> true | Sender _ -> false in
  (* The body alone does not say which GitHub event it is. *)
  let github_event = match row.context with
    | Github_event event -> ["github_event",string (Github_event.to_string event)]
    | Plain | Cloud_event _ -> [] in
  `Assoc (["event_id",string row.event_id;"delivery_id",nullable (delivery_of row.source);"test_signal",`Bool test_signal;
          "protocol",string (protocol_name origin.protocol);"run_id",string origin.run_id;"installation_id",string origin.installation_id;
          "binding_id",string origin.binding_id;"output_id",string origin.output_id;"identity",principal;
          "body_sha256",string row.body_digest] @ github_event @ ["payload",payload])
let readers db event =
  let operation = "read concrete webhook recipients" in
  Sql.statement ~error:sql_error ~on_cleanup:cleanup db ~operation
    "SELECT keeper,principal FROM keeper_receivers WHERE event=?" (fun st ->
    let* () = Sql.bind ~error:sql_error db st [text event] in
    let rec collect acc = match Sql.step st with
      | Sql.Done -> Ok acc
      | Row -> collect ((Sqlite3.column_text st 0,Sqlite3.column_text st 1)::acc)
      | Failed rc -> Error (Sql.failure ~error:sql_error db ~operation rc) in
    collect [])

let authorized_body ~config ~operator ~can_read_keeper ~event_id =
  let* found = with_db ~config ~mode:Read ~missing:None (fun db ->
    let* row = lookup db "WHERE event=?" [text event_id] in
    match row with
    | None -> Ok None
    | Some (row,body) ->
        let+ receivers = readers db event_id in
        Some (row,body,receivers)) |> Result.map_error error_to_string in
  let permitted (keeper,expected) =
    can_read_keeper keeper &&
    (match Lane_webhook_binding.keeper_subject keeper with
     | Ok current -> String.equal current expected
     | Error _ -> false) in
  match found with
  | None -> Ok None
  | Some (row,body,receivers) ->
      let owner = match row.origin.identity with
        | Lane_webhook_config.Installation -> operator
        | Keeper name -> permitted (name,row.origin.principal_fingerprint) in
      if owner || List.exists permitted receivers then Ok (Some (row,body)) else Ok None

type body_unread = Reader_unread | Receipt_unread of string
let body_unread_to_string = function
  | Reader_unread -> Lane_webhook_binding.(error_to_string Identity_unread)
  | Receipt_unread detail -> detail

let owned_body ~config ~access ~event_id =
  let body ~operator ~can_read_keeper =
    authorized_body ~config ~operator ~can_read_keeper ~event_id
    |> Result.map_error (fun detail -> Receipt_unread detail) in
  match access with
  | Lane_addon_sources.Unauthenticated -> Ok None
  | Operator_configuration -> body ~operator:true ~can_read_keeper:(fun _ -> false)
  | Keeper keeper ->
      (* Asked before the lookup, so the answer never says whether the event is there. *)
      (match Keeper_connection_subject.keeper_subject keeper with
       | Error Authorization_unread -> Error Reader_unread
       | Error Not_admitted | Ok _ -> body ~operator:false ~can_read_keeper:(String.equal keeper))

type attempt = { number : int; at : float }

let read_attempt st offset =
  let number = Sqlite3.column_int st offset and at = Sqlite3.column_double st (offset+1) in
  if number < 1 || not (Float.is_finite at) then Error (Storage_error "invalid webhook attempt")
  else Ok {number;at}

(* The activity page already selected a bounded set of visible receipt
   IDs. Recheck the stored principal before returning any event labels.
   This path never selects a body column or reads delivery payloads. *)
let visible_receipts ~config ~operator ~can_read_keeper ~event_ids =
  let ids = List.filter is_event_id event_ids in
  if ids = [] then Ok [] else
  with_db ~config ~mode:Read ~missing:[] (fun db ->
    let places = String.concat "," (List.map (fun _ -> "?") ids) in
    let query = "SELECT " ^ select_columns "NULL" ^ {|,
      COALESCE((SELECT MAX(attempt) FROM redeliveries WHERE event=observations.event),1),
      COALESCE((SELECT at FROM redeliveries WHERE event=observations.event ORDER BY attempt DESC LIMIT 1),at)
      FROM observations WHERE event IN (|} ^ places ^ ")" in
    let+ receipts = collect db ~operation:"describe visible webhook receipts" query (List.map text ids)
      (fun st ->
        let* row = read_metadata ~body_digest:(Sqlite3.column_text st 9) st in
        let+ last = read_attempt st column_count in
        row,last) in
    List.filter (fun (row,_) -> match row.origin.identity with
      | Installation -> operator
      | Keeper name -> can_read_keeper ~name ~principal:row.origin.principal_fingerprint) receipts)
  |> Result.map_error error_to_string

let recent_attempts ~config ~(row:row) ~limit =
  if limit <= 0 then Ok [] else
  with_db ~config ~mode:Read ~missing:[] (fun db ->
    let first = {number=1;at=row.observed_at} in
    let* retries = collect db ~operation:"read authorized webhook attempts"
      {|SELECT r.attempt,r.at FROM redeliveries r
        JOIN observations o ON o.event=r.event
        WHERE r.event=? AND o.receipt=? ORDER BY r.attempt DESC LIMIT ?|}
      [text row.event_id;text row.receipt;Sqlite3.Data.INT (Int64.of_int limit)]
      (fun st -> read_attempt st 0) in
    let page = if List.length retries < limit then retries @ [first] else retries in
    let rec consecutive = function
      | head::(next::_ as tail) -> head.number - 1 = next.number && consecutive tail
      | [_] | [] -> true in
    if consecutive page && List.for_all (fun a -> Float.is_finite a.at) page then Ok page
    else Error (Storage_error "invalid webhook delivery history"))
  |> Result.map_error error_to_string

let recipient_delivery ~config ~principal ~input_schema ~arguments =
  let module C = Lane_addon_call_context in
  let* recipient_schema = C.webhook_input_schema input_schema
    |> Result.map_error (fun detail -> C.Rejected detail) in
  let requested = Option.is_some recipient_schema in
  let event_ids = match arguments with
    | `Assoc fields when requested ->
        List.filter_map (function "webhook_event_id", value -> Some value | _ -> None) fields
    | _ -> [] in
  let refuse () = Error (C.Rejected "This Keeper has no delivery for the requested webhook") in
  match event_ids with
  | [] -> Ok None
  | [`String event_id] when is_event_id event_id ->
      (match principal with
       | C.Keeper keeper ->
           (match owned_body ~config ~access:(Lane_addon_sources.Keeper keeper) ~event_id with
            | Error (Reader_unread as unread) -> Error (C.Unavailable (body_unread_to_string unread))
            | Error (Receipt_unread _) -> Error (C.Unavailable "Webhook delivery records unavailable")
            | Ok None -> refuse ()
            | Ok (Some (row, _)) ->
                (match row.origin.identity with
                 | Lane_webhook_config.Installation -> Ok (Some row)
                 | Keeper _ -> refuse ()))
       | C.Authenticated_agent _ | Host_actor _ | Operator | Anonymous -> refuse ())
  | _ :: _ -> refuse ()

let recipient_admission ~config ~principal ~input_schema ~arguments =
  let+ found = recipient_delivery ~config ~principal ~input_schema ~arguments in
  Option.map (fun (row : row) -> Lane_addon_call_context.Webhook_recipient row.event_id) found

let evidence ~decode ~config ~access ~event_id =
  let* found = owned_body ~config ~access ~event_id in
  match found with None -> Ok None | Some (row,body) ->
    let+ value = evidence_json ~decode row body |> Result.map_error (fun detail -> Receipt_unread detail) in
    Some (row,value)

let source_event_ids (event:Patchbay_signal.trigger_envelope) =
  if is_event_id event.event_id then [event.event_id] else []

let resolve_ref ~decode ~config ~owns (reference:F.payload_ref) =
  if not (F.equal_payload_ref_kind reference.kind F.Addon_output_ref) then Ok None else
  let* row = with_db ~config ~mode:Read ~missing:None (fun db ->
    lookup db "WHERE revision=?" [text reference.revision_digest]) |> Result.map_error error_to_string in
  match row with
  | None -> Ok None
  | Some (row,body) ->
      if F.equal_payload_ref (pointer row) reference && owns row then Result.map Option.some (evidence_json ~decode row body)
      else Error "the webhook receipt belongs to a different source or Add-on output"

let read_event_ref ~decode ~config ~event reference =
  match source_event_ids {event with refs=[reference]} with
  | [] -> Ok None
  | ids ->
      let* found = resolve_ref ~decode ~config ~owns:(fun row -> List.mem row.event_id ids) reference in
      match found with
      | Some _ -> Ok found
      | None -> Error "the original webhook receipt named by this output is unavailable"

let grant_keeper ~config ~keeper ~principal_at_selection (event:Patchbay_signal.trigger_envelope) =
  let ids = source_event_ids event in
  let outputs = List.filter (fun (ref_:F.payload_ref) -> F.equal_payload_ref_kind ref_.kind F.Addon_output_ref) event.refs in
  if ids=[] then Ok () else
  let direct = is_event_id event.event_id in
  if outputs=[] then (if direct then Error "original webhook lacks its output pointer" else Ok ()) else
  let* found = with_db ~config ~mode:Read ~missing:None (fun db ->
    let+ rows = List.fold_left (fun result id ->
      let* selected = result in
      let* matched = lookup db "WHERE event=?" [text id] in
      match matched with
      | None -> Error (Storage_error "original webhook receipt is unavailable")
      | Some (row,_) ->
          if List.exists (F.equal_payload_ref (pointer row)) outputs then Ok (row.event_id::selected)
          else if direct && id=event.event_id then Error (Storage_error "original webhook output pointer has changed")
          else Ok selected) (Ok []) ids in Some rows)
    |> Result.map_error error_to_string in
  let* events = match found with Some events -> Ok events | None -> Error "original webhook store is unavailable" in
  if events=[] then Ok () else
  with_db ~config ~mode:Acknowledge ~missing:() (fun db ->
    List.fold_left (fun result event ->
      let* () = result in
      let* () = execute db ~operation:"grant original webhook recipient"
        "INSERT INTO keeper_receivers(event,keeper,principal) VALUES(?,?,?) ON CONFLICT(event,keeper) DO NOTHING"
        [text event;text keeper;text principal_at_selection] in
      let* existing = choose db ~operation:"verify original webhook recipient"
        "SELECT principal FROM keeper_receivers WHERE event=? AND keeper=?" [text event;text keeper]
        (fun st -> Ok (Sqlite3.column_text st 0)) in
      if existing = Some principal_at_selection then Ok () else Error (Storage_error "the original recipient identity has changed"))
      (Ok ()) events)
  |> Result.map_error error_to_string

(* The check runs beside a live server, and SQLite refuses an arrival that has
   waited five seconds for a reader. So this lets go of the file after every
   row, and [f] runs while nothing holds it. *)
let inspect ~base_path ~init ~f =
  let path = path_of_base ~base_path in
  let operation = "inspect webhook inbox" in
  let next_row =
    "SELECT " ^ columns ^ ",sequence FROM observations WHERE sequence>? ORDER BY sequence LIMIT 1" in
  let walked = with_db_at ~path ~mode:Read ~missing:init (fun db ->
    let rec walk ~after seen =
      let* next = choose db ~operation next_row [Sqlite3.Data.INT after] (fun st ->
        let sequence = Sqlite3.column_int64 st column_count in
        let verdict = read_row st |> Result.map ignore |> Result.map_error (fun error ->
          Printf.sprintf "%s observation %Ld: %s" path sequence (error_to_string error)) in
        Ok (sequence, verdict)) in
      match next with
      | None -> Ok seen
      | Some (sequence, verdict) ->
          let* () = Sql.exec ~error:sql_error db ~operation "COMMIT" in
          let seen = f seen verdict in
          let* () = Sql.exec ~error:sql_error db ~operation "BEGIN" in
          walk ~after:sequence seen in
    walk ~after:0L init) in
  match walked with
  | Ok seen -> Ok seen
  | Error (Other_format _ as error) -> Ok (f init (Error (path ^ ": " ^ error_to_string error)))
  | Error (Conflicting_delivery | Storage_error _ as error) -> Error (path ^ ": " ^ error_to_string error)
