module Fork = Keeper_fork
module Laws = Keeper_fork_laws

type t = { path : string; device : int; inode : int }
type error =
  | Invalid of string
  | Unavailable of string
  | Corrupt of string
  | Input_conflict
  | Stale_revision
  | Invalid_transition
  | Receipt_mismatch

type claims = { first : float; last : float; count : int; returned : float option }

type row =
  { database : t
  ; id : string
  ; ticket : int64
  ; admission_digest : string
  ; input : Fork.input
  ; created : float
  ; revision : int64
  ; phase : Fork.phase
  ; claims : claims option
  ; settled : (int64 * float) option
  ; joined : float option
  ; last_delivery_failure : (float * string) option
  ; resolution : string option
  }

type admission = Created of row | Existing of row

type change =
  | Capture of Fork.invitation * string
  | Cancel
  | Worker_stopped
  | Propose of Fork.draft
  | Begin_effect of Fork.draft * Laws.clearance
  | Applied of string
  | Refused of string
  | Outcome_unknown of string
  | Writer_exited of string
  | Delivery_failed of string
  | Acknowledge of string
  | Destination_closed of string

let describe = function
  | Invalid s -> "invalid fork request: " ^ s
  | Unavailable s -> "fork store unavailable: " ^ s
  | Corrupt s -> "inconsistent fork journal: " ^ s
  | Input_conflict -> "fork identity already holds another input"
  | Stale_revision -> "fork changed"
  | Invalid_transition -> "fork does not admit this transition"
  | Receipt_mismatch -> "unconfirmed fork delivery"
;;

let ( let* ) = Result.bind
let held r =
  let channel = match r.input.source with
    | Dialogue _ -> true
    | Thought _ | Panel _ | Panel_delivery _ -> false in
  Laws.held channel r.phase
    (match r.resolution with None -> Unresolved | Some _ -> Destination_closed)
;;

let outstanding r = Option.is_none r.joined || held r

let ready_in_order rows =
  List.filter_map
    (fun row ->
       match row.phase, row.settled with
       | Ready _, Some (sequence, _) -> Some (sequence, row)
       | (Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Ready _ | Joined _), _ -> None)
    rows
  |> List.sort (fun (a, _) (b, _) -> Int64.compare a b)
  |> List.map snd
;;

let receipt r =
  match r.settled, Laws.settled r.phase with
  | Some (sequence, _), Some result ->
    Some (Fork.digest (`List [`String r.id; `String (Int64.to_string sequence);
                             Fork.input_to_json r.input; Fork.result_to_json result]))
  | None, _ | Some _, None -> None
;;

(* Claims are internal. A public change cannot bypass the scheduler. *)
type event = Claim | Update of change

let event_json = function
  | Claim -> `List [`String "claim"]
  | Update c ->
    match c with
    | Capture (p,context) ->
      let snapshot = `List [Fork.invitation_to_json p; `String context] in
      `List [`String "capture";snapshot;`String (Fork.digest snapshot)]
    | Cancel -> `List [`String "cancel"]
    | Worker_stopped -> `List [`String "stopped"]
    | Propose d -> `List [`String "proposal"; Fork.draft_to_json d]
    | Begin_effect (d, clearance) ->
      let name = match clearance with
        | Authorized -> "authorized" | Revoked -> "revoked"
        | Stale -> "stale" | Unreadable -> "unreadable" in
      `List [`String "dispatch"; Fork.draft_to_json d; `String name]
    | Applied proof -> `List [`String "applied"; `String proof]
    | Refused detail -> `List [`String "refused"; `String detail]
    | Outcome_unknown detail -> `List [`String "unknown"; `String detail]
    | Writer_exited detail -> `List [`String "exited"; `String detail]
    | Delivery_failed detail -> `List [`String "delivery_failed"; `String detail]
    | Acknowledge proof -> `List [`String "ack"; `String proof]
    | Destination_closed proof -> `List [`String "closed"; `String proof]
;;

let event_of_json = function
  | `List [`String "claim"] -> Ok Claim
  | `List [`String "capture"; (`List [data;`String context] as snapshot); `String checksum]
    when String.trim context <> "" && String.equal checksum (Fork.digest snapshot) ->
    let* p = Fork.invitation_of_json data in Ok (Update (Capture (p,context)))
  | `List [`String "cancel"] -> Ok (Update Cancel)
  | `List [`String "stopped"] -> Ok (Update Worker_stopped)
  | `List [`String "proposal"; d] ->
    let* draft = Fork.draft_of_json d in Ok (Update (Propose draft))
  | `List [`String "dispatch"; d; `String "authorized"] ->
    let* draft = Fork.draft_of_json d in Ok (Update (Begin_effect (draft, Authorized)))
  | `List [`String tag; `String detail] when String.trim detail <> "" ->
    (match tag with
     | "applied" -> Ok (Update (Applied detail))
     | "refused" -> Ok (Update (Refused detail))
     | "unknown" -> Ok (Update (Outcome_unknown detail))
     | "exited" -> Ok (Update (Writer_exited detail))
     | "delivery_failed" -> Ok (Update (Delivery_failed detail))
     | "ack" -> Ok (Update (Acknowledge detail))
     | "closed" -> Ok (Update (Destination_closed detail))
     | _ -> Error "unknown fork event")
  | _ -> Error "invalid fork event"
;;

let evolve r ~expected ~sequence ~now event =
  let step action =
    let* () = match r.input.source with
      | Dialogue d ->
        let verified (draft:Fork.draft) = Keeper_fork_dialogue.verified d ~answer:draft.text in
        (match Laws.check_reply verified r.phase action with
         | Check_step -> Ok ()
         | No_proposal -> Error Invalid_transition
         | Bad_receipt -> Error Receipt_mismatch)
      | Thought _ | Panel _ | Panel_delivery _ -> Ok () in
    match Laws.transition Int64.equal (Fork.scope r.input) r.revision expected r.phase action with
      | None -> Error Invalid_transition
      | Some phase ->
        let claims =
          match phase with
          | Running ->
            (match r.claims with
             | None -> Some {first=now;last=now;count=1;returned=None}
             | Some c -> Some {c with last=now;count=c.count+1;returned=None})
          | Waiting -> Option.map (fun c -> {c with returned=Some now}) r.claims
          | Awaiting_snapshot | Stopping | Dispatching _ | Ready _ | Joined _ -> r.claims in
        let settled =
          match phase with
          | Ready _ -> Some (sequence, now)
          | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Joined _ -> r.settled in
        let joined =
          match phase with
          | Joined _ -> Some now
          | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Ready _ -> r.joined in
        Ok { r with phase; revision = sequence; claims; settled; joined }
  in
  if not (Int64.equal r.revision expected) then Error Stale_revision
  else if not (Float.is_finite now) || Int64.compare sequence expected <= 0
  then Error (Invalid "invalid time or sequence")
  else
    match event with
    | Claim -> step Start
    | Update c ->
      match c with
      | Capture (p, context) ->
        (match r.input.source with
         | Panel_delivery initial when String.equal initial.event p.event
                                       && String.equal initial.output p.output
                                       && String.equal initial.installation p.installation ->
           let* sealed = step (Seal Authorized) in
           Ok {sealed with input={r.input with source=Panel p;context}}
         | Dialogue _ | Panel_delivery _ | Thought _ | Panel _ -> Error Invalid_transition)
      | Cancel -> step Stop
      | Worker_stopped -> step Stopped
      | Propose d -> step (Return d)
      | Begin_effect (d, grant) -> step (Dispatch (d, grant))
      | Applied proof -> step (Confirm proof)
      | Refused reason -> step (Reject reason)
      | Outcome_unknown reason -> step (Unknown reason)
      | Writer_exited reason -> step (Recover reason)
      | Acknowledge proof ->
        (match receipt r with
         | None -> Error Invalid_transition
         | Some expected_receipt ->
           let ack = Laws.replay_delivery String.equal expected_receipt (Some proof) in
           (match ack with
            | Not_confirmed -> Error Receipt_mismatch
            | Already_accepted | Accepted -> step (Join ack)))
      | Delivery_failed detail ->
        (match r.phase with
         | Ready _ ->
           Ok { r with revision = sequence; last_delivery_failure = Some (now, detail) }
         | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Joined _ -> Error Invalid_transition)
      | Destination_closed proof ->
        (* The station can prove its invitation is closed. No chat service
           can, and an unknown channel reply holds nothing. *)
        (match r.input.source with
         | Panel _ when held r -> Ok {r with revision=sequence;resolution=Some proof}
         | Dialogue _ | Thought _ | Panel_delivery _ | Panel _ -> Error Invalid_transition)
;;

module Sql = Sqlite3
module Data = Sqlite3.Data

let schema = {|
CREATE TABLE forks (
  ticket INTEGER PRIMARY KEY,
  keeper TEXT NOT NULL,
  id TEXT NOT NULL UNIQUE,
  input TEXT NOT NULL,
  digest TEXT NOT NULL,
  created REAL NOT NULL,
  revision INTEGER NOT NULL DEFAULT 0,
  pending INTEGER NOT NULL DEFAULT 1 CHECK (pending IN (0,1))
) STRICT;
CREATE INDEX outstanding_forks ON forks(keeper,ticket) WHERE pending=1;
CREATE INDEX fork_history ON forks(keeper,ticket);
CREATE TABLE fork_live (
  ticket INTEGER PRIMARY KEY REFERENCES forks(ticket),
  keeper TEXT NOT NULL,
  revision INTEGER NOT NULL
) STRICT;
CREATE INDEX live_per_keeper ON fork_live(keeper,ticket);
CREATE TABLE fork_events (
  sequence INTEGER PRIMARY KEY,
  ticket INTEGER NOT NULL REFERENCES forks(ticket),
  previous INTEGER NOT NULL,
  at REAL NOT NULL,
  event TEXT NOT NULL,
  UNIQUE(ticket,previous)
) STRICT;
PRAGMA user_version=1;
|}

let guard f =
  try f () with
  | Sql.Error s | Sql.SqliteError s | Sql.InternalError s | Sys_error s -> Error (Unavailable s)
  | Unix.Unix_error (e, op, _) -> Error (Unavailable (op ^ ": " ^ Unix.error_message e))
  | Sql.DataTypeError s | Yojson.Json_error s -> Error (Corrupt s)
;;

let check db rc =
  if Sql.Rc.is_success rc then Ok ()
  else Error (Unavailable (Sql.Rc.to_string rc ^ ": " ^ Sql.errmsg db))
;;

let exec db sql = check db (Sql.exec db sql)

let statement db sql params f =
  let stmt = Sql.prepare db sql in
  Fun.protect ~finally:(fun () -> ignore (Sql.finalize stmt : Sql.Rc.t)) (fun () ->
    let* () = check db (Sql.bind_values stmt params) in f stmt)
;;

let query db sql params =
  statement db sql params (fun stmt ->
    let rc, rows = Sql.fold stmt ~init:[] ~f:(fun acc data -> data :: acc) in
    let* () = check db rc in Ok (List.rev rows))
;;

let execute db sql params =
  statement db sql params (fun stmt ->
    let* () = check db (Sql.step stmt) in
    if Sql.changes db = 1 then Ok () else Error Stale_revision)
;;

let transact db ~write f =
  let* () = exec db (if write then "BEGIN IMMEDIATE" else "BEGIN") in
  match f db with
  | Ok value -> let* () = exec db "COMMIT" in Ok value
  | Error _ as error -> ignore (Sql.exec db "ROLLBACK" : Sql.Rc.t); error
;;

let private_file (stat : Unix.stats) =
  stat.st_kind = Unix.S_REG && stat.st_nlink = 1 && stat.st_uid = Unix.geteuid ()
  && stat.st_perm land 0o077 = 0
;;

let use t ~write f =
  guard (fun () ->
    let stat = Unix.lstat t.path in
    if not (private_file stat && stat.st_dev = t.device && stat.st_ino = t.inode)
    then Error (Unavailable "fork database replaced or not private")
    else
      let* db =
        if write then Ok (Sql.db_open ~mode:`NO_CREATE t.path)
        else Sqlite_file.open_reader (Owned Wal) t.path |> Result.map_error (fun s -> Unavailable s)
      in
      Fun.protect ~finally:(fun () -> ignore (Sql.db_close db : bool)) (fun () ->
        let* () =
          if write then
            let* () = Sqlite_file.configure_lock_wait db
                      |> Result.map_error (fun s -> Unavailable s) in
            exec db "PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL"
          else Ok () in
        f db))
;;

let store_path directory = Filename.concat directory "keeper-forks.sqlite3"

let exists ~directory =
  guard (fun () ->
    match Unix.lstat (store_path directory) with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
    | _ -> Ok true)
;;

let initialize staged =
  let db = Sql.db_open ~mode:`NO_CREATE staged in
  let journal mode =
    Sqlite_file.set_journal db mode
    |> Result.map_error (fun e -> Unavailable (Sqlite_file.journal_error_to_string e)) in
  let build () =
    let* () = journal Delete in
    let* () = exec db "PRAGMA synchronous=FULL" in
    let* () = transact db ~write:true (fun db -> exec db schema) in
    (* Only a closed main file can be published. Switch modes after
       committing the schema, with no writes destined for a sidecar. *)
    journal Wal in
  match build () with
  | result when Sql.db_close db -> result
  | _ -> Error (Unavailable "fork journal initialization did not close")
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    ignore (Sql.db_close db : bool);
    Printexc.raise_with_backtrace exn bt
;;

let publish ~directory path =
  (* SQLite owns the only lock on this file until close. A second
     descriptor holding a flock would block SQLite itself on macOS. *)
  let staged = Filename.temp_file ~temp_dir:directory ".keeper-forks-init-" ".sqlite3" in
  Fun.protect ~finally:(fun () ->
    try Unix.unlink staged with Unix.Unix_error (Unix.ENOENT, _, _) -> ())
    (fun () ->
       let* () = initialize staged in
       let fd = Unix.openfile staged [O_RDWR; O_CLOEXEC] 0 in
       Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd);
       (try Fs_compat.rename_noreplace staged path
        with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let parent = Unix.openfile directory [O_RDONLY;O_CLOEXEC] 0 in
       Fun.protect ~finally:(fun () -> Unix.close parent) (fun () -> Unix.fsync parent);
       Ok ())
;;

let check_schema db =
  let* versions = query db "PRAGMA user_version" [] in
  let* journal = query db "PRAGMA journal_mode" [] in
  if versions <> [[|Data.INT 1L|]] || journal <> [[|Data.TEXT "wal"|]]
  then Error (Corrupt "missing or unrecognized fork schema or journal mode")
  else
    (* Resolve all three row shapes even when the selected Keeper has no
       tickets. An empty page alone never opens the event table. *)
    let* _ = query db {|
      SELECT f.ticket,f.keeper,f.id,f.input,f.digest,f.created,f.revision,f.pending,
             l.ticket,l.keeper,l.revision,e.sequence,e.ticket,e.previous,e.at,e.event
        FROM forks f, fork_live l, fork_events e WHERE 0|} [] in
    Ok ()
;;

(* The v1 journal remains the only source of truth. Index the routing
   fields and clock, never a parallel copy of a proposal or its status. *)
let install_positions db =
  exec db {|
    CREATE INDEX IF NOT EXISTS fork_family_route ON forks
      (keeper,json_extract(input,'$[1]'),json_extract(input,'$[2]'),
       ticket,json_type(input,'$[9][4]'),json_extract(input,'$[9][4]'))
      WHERE json_valid(input) AND json_extract(input,'$[9][0]')='turn';
    CREATE INDEX IF NOT EXISTS fork_dialogues ON forks
      (keeper,json_extract(input,'$[1]'),json_extract(input,'$[2]'),ticket)
      WHERE json_valid(input) AND json_extract(input,'$[9][0]')='dialogue';
    CREATE INDEX IF NOT EXISTS fork_positions ON fork_events(ticket,sequence);
    CREATE INDEX IF NOT EXISTS fork_invalid_input ON forks(keeper) WHERE NOT json_valid(input);
    CREATE INDEX IF NOT EXISTS fork_misowned ON forks(json_extract(input,'$[0]'),ticket)
      WHERE json_valid(input) AND keeper IS NOT json_extract(input,'$[0]');
  |}
;;

let open_store ~directory =
  guard (fun () ->
    let path = store_path directory in
    let* present = exists ~directory in
    let* () = if present then Ok () else publish ~directory path in
    let stat = Unix.lstat path in
    let t = { path; device = stat.st_dev; inode = stat.st_ino } in
    use t ~write:true (fun db ->
      let* () = check_schema db in
      let* () = transact db ~write:true install_positions in
      Ok t))
;;

let read t f = use t ~write:false (fun db -> transact db ~write:false f)
let write t f = use t ~write:true (fun db -> transact db ~write:true f)

let malformed s = Corrupt s
let rec replay r = function
  | [] -> Ok r
  | cells :: rest ->
    if Array.length cells <> 4 then Error (Corrupt "bad event columns")
    else
       let sequence = Sql.Data.to_int64_exn cells.(0) in
       let previous = Sql.Data.to_int64_exn cells.(1) in
       let now = Sql.Data.to_float_exn cells.(2) in
       let json = Yojson.Safe.from_string (Sql.Data.to_string_exn cells.(3)) in
       let* event = event_of_json json |> Result.map_error malformed in
       let* r = evolve r ~expected:previous ~sequence ~now event
                |> Result.map_error (fun e -> Corrupt (describe e)) in
       replay r rest
;;

let row_of_columns database db cells =
  let ticket = Data.to_int64_exn cells.(0) in
  let keeper = Data.to_string_exn cells.(1) in
  let id = Data.to_string_exn cells.(2) in
  let json = Yojson.Safe.from_string (Data.to_string_exn cells.(3)) in
  let checksum = Data.to_string_exn cells.(4) in
  let created = Data.to_float_exn cells.(5) in
  let head = Data.to_int64_exn cells.(6) in
  let pending = Data.to_bool_exn cells.(7) in
  let indexed = match Data.to_string cells.(8), Data.to_int64 cells.(9) with
    | None, None -> not pending
    | Some name, Some rev -> pending && String.equal name keeper && Int64.equal rev head
    | Some _, None | None, Some _ -> false in
  let* input = Fork.input_of_json json |> Result.map_error malformed in
  if not (indexed && String.equal id (Fork.id input) && String.equal keeper input.keeper
          && String.equal checksum (Fork.digest json) && Float.is_finite created)
  then Error (Corrupt "fork source changed")
  else
    let phase : Fork.phase = match input.source with
      | Panel_delivery _ -> Awaiting_snapshot | Thought _ | Panel _ | Dialogue _ -> Waiting in
    let initial =
      { database; id; ticket; input; admission_digest=checksum; created; revision = 0L; phase; claims = None;
        settled = None; joined = None; last_delivery_failure = None; resolution = None } in
    let* events = query db
        "SELECT sequence,previous,at,event FROM fork_events WHERE ticket=? ORDER BY sequence"
        [Data.INT ticket] in
    let* r = replay initial events in
    if Int64.equal r.revision head && Bool.equal (outstanding r) pending then Ok r
    else Error (Corrupt "fork index and journal disagree")
;;

let select database db suffix params =
  let* records = query db
      ("SELECT f.ticket,f.keeper,f.id,f.input,f.digest,f.created,f.revision,f.pending, \
        l.keeper,l.revision FROM forks f LEFT JOIN fork_live l ON f.ticket=l.ticket "
       ^ suffix) params in
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | cells :: rest ->
      let* r = row_of_columns database db cells in loop (r :: acc) rest
  in
  loop [] records
;;

let lookup t db ~keeper ~id =
  let* rows = select t db "WHERE f.keeper=? AND f.id=?" Data.[TEXT keeper; TEXT id] in
  match rows with
  | [] -> Ok None
  | [r] -> Ok (Some r)
  | _ :: _ :: _ -> Error (Corrupt "multiple rows with one identity")
;;

let get t ~keeper ~id = read t (fun db -> lookup t db ~keeper ~id)

let inspect_if_present installed ~directory ~missing inspect =
  match installed with
  | Some store -> inspect store
  | None ->
    guard (fun () ->
      let path = store_path directory in
      match Unix.lstat path with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok missing
      | stat -> inspect {path;device=stat.st_dev;inode=stat.st_ino})
;;

(* This lookup also runs when admission is disabled. A retired route
   cannot transfer its receipt to the ordinary chat queue on a replay. *)
let dialogue_record installed ~directory ~keeper ~operation =
  let id = Fork.dialogue_id ~keeper ~operation in
  let verify store =
    let* candidate = get store ~keeper ~id in
    match candidate with
    | None -> Ok None
    | Some ({input={source=Dialogue d;_};_} as row)
      when String.equal operation (Keeper_fork_dialogue.operation d.address) -> Ok (Some row)
    | Some {input={source=(Dialogue _ | Thought _ | Panel _ | Panel_delivery _);_};_} ->
      Error (Corrupt "fork source does not match the connector event") in
  inspect_if_present installed ~directory ~missing:None verify
;;

(* A replay whose team was not resolved cannot compute a scoped id.
   Such a read can only refuse an ambiguous duplicate. It never recovers
   content or asserts that the caller owns a particular team. *)
let ambiguous_slack installed ~directory ~keeper ~channel ~message =
  let inspect store = read store (fun db ->
    let* rows = query db {|
      SELECT 1 FROM forks WHERE keeper=? AND json_valid(input)
        AND json_extract(input,'$[9][0]')='dialogue'
        AND json_extract(input,'$[9][1][0][0][0]')='slack'
        AND json_extract(input,'$[9][1][0][2]')=?
        AND json_extract(input,'$[9][1][1]')=? LIMIT 1|}
      Data.[TEXT keeper;TEXT channel;TEXT message] in
    Ok (rows<>[])) in
  inspect_if_present installed ~directory ~missing:false inspect
;;

(* A valid JSON edit can move a newer ticket out of a routing index.
   Verify the skipped interval before exposing the selected older answer.
   Reads use the same transaction. The digest covers the exact v1 bytes. *)
let verify_gap db ~keeper ~after ~before ~clock =
  let range = match clock with
    | `Admission -> "ticket > ? AND ticket < ?"
    | `Settlement -> "ticket IN (SELECT ticket FROM fork_events WHERE sequence > ? AND sequence < ?)" in
  let* moved = query db ({|
      SELECT 1 FROM forks WHERE json_valid(input)
       AND keeper IS NOT json_extract(input,'$[0]')
       AND json_extract(input,'$[0]')=? AND |} ^ range ^ " LIMIT 1")
      Data.[TEXT keeper;INT after;INT before] in
  if moved <> [] then Error (Corrupt "fork owner changed between snapshots") else
  statement db ("SELECT input,digest FROM forks WHERE keeper=? AND " ^ range)
    Data.[TEXT keeper;INT after;INT before] (fun stmt ->
      let rec check_next () =
        let rc = Sql.step stmt in
        if rc = Sql.Rc.DONE then Ok ()
        else if rc <> Sql.Rc.ROW then Error (Unavailable (Sql.Rc.to_string rc))
        else
          let raw = Data.to_string_exn (Sql.column stmt 0) in
          let digest = Agent_core_sha256.(to_hex (digest_string raw)) in
          if String.equal digest (Data.to_string_exn (Sql.column stmt 1))
          then check_next () else Error (Corrupt "fork history changed between snapshots") in
      check_next ())
;;

type exchange = { previous_id : string; question : string; answer : string }

let previous_exchange (row : row) =
  let module D = Keeper_fork_dialogue in
  let current = row.input in
  match current.source with
  | Thought _ | Panel _ | Panel_delivery _ -> Error (Invalid "not a conversation")
  | Dialogue d ->
    (* The last matching ticket is a barrier, including a failure or
       cancellation. Falling back past it could revive a superseded reply. *)
    read row.database (fun db ->
      let* invalid = query db
        "SELECT 1 FROM forks WHERE keeper=? AND NOT json_valid(input) LIMIT 1"
        Data.[TEXT current.keeper] in
      if invalid <> [] then Error (Corrupt "unreadable conversation history") else
      let* previous = select row.database db {|
         WHERE json_valid(f.input) AND json_extract(f.input,'$[9][0]')='dialogue'
           AND f.keeper=? AND json_extract(f.input,'$[1]')=? AND json_extract(f.input,'$[2]')=?
           AND f.ticket<? ORDER BY f.ticket DESC LIMIT 1|}
           Data.[TEXT current.keeper;TEXT current.trace;TEXT current.parent;INT row.ticket] in
      match previous with
      | [] -> Ok None
      | [{input={source=Dialogue origin;_} as input;phase;id;ticket;_}] ->
        (match Laws.settled phase with
         | Some (Applied (draft,_)) ->
           let same_lifetime = String.equal input.keeper current.keeper
             && String.equal input.trace current.trace && String.equal input.persona current.persona in
           let same a b = D.same_reader a b ~same_lifetime in
           if Laws.recallable same (fun x y -> Int64.compare x y < 0)
                (D.verified origin ~answer:draft.text) Scoped d origin row.ticket ticket phase
           then (
             let* () = verify_gap db ~keeper:current.keeper ~after:ticket ~before:row.ticket
               ~clock:`Admission in
             Ok (Some {previous_id=id;question=input.context;answer=draft.text}))
           else Ok None
         | None | Some (Proposed _ | Cancelled | Failed _ | Uncertain _) -> Ok None)
      | [{input={source=(Thought _ | Panel _ | Panel_delivery _);_};_}] | _ :: _ :: _ ->
        Error (Corrupt "unexpected conversation predecessor"))
;;

let panel_claimed installed ~directory ~keeper ~event =
  let id = Fork.panel_id ~keeper ~event in
  let inspect store =
    let* row = get store ~keeper ~id in
    match row with
    | None -> Ok false
    | Some { input = { source = Panel p; _ }; _ } when String.equal p.event event -> Ok true
    | Some { input = { source = Panel_delivery p; _ }; _ } when String.equal p.event event -> Ok true
    | Some { input = { source = (Panel _ | Panel_delivery _ | Thought _ | Dialogue _); _ }; _ } ->
      Error (Corrupt "fork source does not match the invitation")
  in
  inspect_if_present installed ~directory ~missing:false inspect
;;

(* Neither a lost entry in the working set nor an incorrect retirement bit
   may give a second writer the first one's slot. Both indexes cover only
   live rows. An unrelated Keeper with a malformed row remains independent. *)
let active db ?keeper () =
  let where = if Option.is_some keeper then " AND keeper=?1" else "" in
  let params = match keeper with None -> [] | Some k -> [Data.TEXT k] in
  let* primary = query db
      ("SELECT ticket,keeper,revision FROM forks WHERE pending=1" ^ where ^ " ORDER BY ticket") params in
  let* live = query db
      ("SELECT ticket,keeper,revision FROM fork_live WHERE 1=1" ^ where ^ " ORDER BY ticket") params in
  if primary = live then Ok () else Error (Corrupt "live fork indexes disagree")
;;

let owners t =
  read t (fun db ->
    let* names = query db "SELECT keeper FROM forks WHERE pending=1 UNION SELECT keeper FROM fork_live" [] in
    Ok (List.map (fun cells -> Data.to_string_exn cells.(0)) names))
;;

let partition t db ~keeper =
  let* () = active db ~keeper () in
  select t db "WHERE f.pending=1 AND f.keeper=? ORDER BY f.ticket" [Data.TEXT keeper]
;;

let previous_proposal (row:row) ~position ~same_route =
  (* A later acknowledgement may belong to an older proposal. Replay
     each ticket on this route at most once, including refusals, and stop
     only when no remaining event can outrank the best settlement. *)
  let seen = Hashtbl.create 8 in
  let choose db = function
    | None -> Ok None
    | Some (sequence,peer) ->
      let* () = verify_gap db ~keeper:row.input.keeper ~after:sequence ~before:position
          ~clock:`Settlement in
      Ok (Some peer) in
  let rec find best db stmt =
    let rc = Sql.step stmt in
    if rc = Sql.Rc.DONE then choose db best
    else if rc <> Sql.Rc.ROW then Error (Unavailable (Sql.Rc.to_string rc))
    else
      let sequence = Data.to_int64_exn (Sql.column stmt 1) in
      let ticket = Data.to_int64_exn (Sql.column stmt 0) in
      if Option.exists (fun (prior,_) -> sequence <= prior) best then choose db best
      else if Hashtbl.mem seen ticket then find best db stmt
      else (
        Hashtbl.add seen ticket ();
        let* route = match Data.to_string (Sql.column stmt 2) with
          | Some "null" -> Ok None
          | Some "object" ->
            Ok (Some (Yojson.Safe.from_string (Data.to_string_exn (Sql.column stmt 3))))
          | Some _ | None -> Error (Corrupt "invalid previous route") in
        let* matched = same_route route |> Result.map_error malformed in
        if not matched then find best db stmt
        else
          let* candidates = select row.database db "WHERE f.ticket=?" [Data.INT ticket] in
          match candidates with
          | [peer] ->
            let best = match peer.settled,Laws.settled peer.phase with
              | Some (prior,_),Some (Proposed _) when prior < position
                  && Option.for_all (fun (old,_) -> old < prior) best -> Some (prior,peer)
              | _, (None | Some (Proposed _ | Applied _ | Cancelled | Failed _ | Uncertain _)) -> best in
            find best db stmt
          | [] | _ :: _ :: _ -> Error (Corrupt "missing fork history"))
  in
  let i = row.input in
  read row.database (fun db ->
    (* An unparseable input has no trustworthy origin. It can suppress
       optional recall, never the independently verified current row. *)
    let* damaged = query db
        "SELECT 1 FROM forks WHERE keeper=? AND NOT json_valid(input) LIMIT 1" [Data.TEXT i.keeper] in
    if damaged <> [] then Error (Corrupt "cannot verify all fork origins")
    else statement db {|
      SELECT e.ticket,e.sequence,json_type(f.input,'$[9][4]'),json_extract(f.input,'$[9][4]')
        FROM forks f JOIN fork_events e ON e.ticket=f.ticket
       WHERE json_valid(f.input) AND json_extract(f.input,'$[9][0]')='turn'
         AND f.keeper=? AND json_extract(f.input,'$[1]')=? AND json_extract(f.input,'$[2]')=?
         AND f.ticket<>? AND e.sequence<?
       ORDER BY e.sequence DESC|}
      Data.[TEXT i.keeper; TEXT i.trace; TEXT i.parent; INT row.ticket; INT position] (find None db))
;;

let pending_for t ~keeper = read t (fun db -> partition t db ~keeper)

let pending t =
  read t (fun db ->
    let* () = active db () in
    select t db "WHERE f.pending=1 ORDER BY f.ticket" [])
;;

let page t db ~keeper ~before ~limit =
  let cursor = Data.opt_int64 before in
  select t db "WHERE f.keeper=? AND (? IS NULL OR f.ticket<?) ORDER BY f.ticket DESC LIMIT ?"
    Data.[TEXT keeper; cursor; cursor; INT (Int64.of_int limit)]
;;

let history t ~keeper ~before ~limit =
  if limit <= 0 then Error (Invalid "nonpositive page size")
  else read t (fun db -> page t db ~keeper ~before ~limit)
;;

type snapshot =
  { outstanding : row list
  ; recent : row list
  ; next_before : int64 option
  }

let inspect_with ~directory ~keeper history =
  guard (fun () ->
    let path = store_path directory in
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | stat ->
      let t = {path;device=stat.st_dev;inode=stat.st_ino} in
      read t (fun db ->
        let* () = check_schema db in
        let* outstanding = partition t db ~keeper in
        let* recent,next_before = history t db in
        Ok (Some {outstanding;recent;next_before})))
;;

let inspect_active ~directory ~keeper =
  inspect_with ~directory ~keeper (fun _ _ -> Ok ([],None))
;;

let inspect ~directory ~keeper ~before ~limit =
  if limit <= 0 || limit = max_int then Error (Invalid "invalid page size")
  else if Option.exists (fun n -> Int64.compare n 0L <= 0) before
  then Error (Invalid "invalid ticket cursor")
  else inspect_with ~directory ~keeper (fun t db ->
    let* rows = page t db ~keeper ~before ~limit:(limit+1) in
    if List.length rows <= limit then Ok (rows,None)
    else
      let recent = List.take limit rows in
      Ok (recent,Some (List.nth recent (limit-1)).ticket))
;;

let submit t ~now i =
  let json = Fork.input_to_json i in
  let* input = Fork.input_of_json json |> Result.map_error (fun s -> Invalid s) in
  let id = Fork.id input in
  let keeper = input.keeper in
  if not (Float.is_finite now) then Error (Invalid "nonfinite fork admission")
  else
    write t (fun db ->
      let* existing = lookup t db ~keeper ~id in
      match existing with
      | Some r ->
        if String.equal r.admission_digest (Fork.digest json)
        then Ok (Existing r) else Error Input_conflict
      | None ->
        let* () = execute db
          "INSERT INTO forks(keeper,id,input,digest,created) VALUES(?,?,?,?,?)"
          Data.[TEXT keeper; TEXT id; TEXT (Yojson.Safe.to_string json);
                TEXT (Fork.digest json); FLOAT now] in
        let* () = execute db "INSERT INTO fork_live(ticket,keeper,revision) VALUES(?,?,0)"
            Data.[INT (Sql.last_insert_rowid db); TEXT keeper] in
        let* row = lookup t db ~keeper ~id in
        match row with
        | Some fresh -> Ok (Created fresh)
        | None -> Error (Corrupt "fork not found after admission"))
;;

(* The journal sequence is the logical clock. A rejected action rolls
   its append back with the index, including CAS and chronology failures. *)
let append db ~now ~expected r event =
  let json = event_json event in
  if not (Int64.equal r.revision expected) then Error Stale_revision
  else if not (Float.is_finite now) then Error (Invalid "nonfinite fork event")
  else
    let* () = execute db
        "INSERT INTO fork_events(ticket,previous,at,event) VALUES(?,?,?,?)"
        Data.[INT r.ticket; INT r.revision; FLOAT now; TEXT (Yojson.Safe.to_string json)] in
    let sequence = Sql.last_insert_rowid db in
    let* next = evolve r ~expected ~sequence ~now event in
    let* _ = event_of_json json |> Result.map_error (fun detail -> Invalid detail) in
    let* () = execute db
        "UPDATE forks SET revision=?,pending=? WHERE ticket=? AND revision=?"
        Data.[INT sequence; INT (if outstanding next then 1L else 0L); INT r.ticket; INT expected]
    in
    let* () =
      if outstanding next then
        execute db "UPDATE fork_live SET revision=? WHERE ticket=? AND revision=?"
          Data.[INT sequence; INT r.ticket; INT expected]
      else
        execute db "DELETE FROM fork_live WHERE ticket=? AND revision=?"
          Data.[INT r.ticket; INT expected] in
    Ok next
;;

let with_current t observed ~same_input f =
  if observed.database.device <> t.device || observed.database.inode <> t.inode
     || not (String.equal observed.database.path t.path) then Error Stale_revision
  else write t (fun db ->
    let* current = lookup t db ~keeper:observed.input.keeper ~id:observed.id in
    match current with
    | Some r when Int64.equal observed.ticket r.ticket
                  && String.equal observed.admission_digest r.admission_digest
                  && (not same_input
                      || Yojson.Safe.equal (Fork.input_to_json observed.input) (Fork.input_to_json r.input)) ->
      f db r
    | None | Some _ -> Error Stale_revision)
;;

let change t ~now observed update =
  with_current t observed ~same_input:true (fun db r ->
    append db ~now ~expected:observed.revision r (Update update))
;;

let accept_receipt t ~now observed proof =
  let matches r = Option.equal String.equal (receipt r) (Some proof) in
  if not (matches observed) then Error Receipt_mismatch
  else with_current t observed ~same_input:true (fun db r ->
    if not (matches r) then Error Receipt_mismatch
    else if Option.is_some r.joined then Ok r
    else append db ~now ~expected:r.revision r (Update (Acknowledge proof)))
;;

let request_cancel t ~now observed =
  (* Cancellation targets the original admission even if a station
     supplied the question or a writer acquired a slot in the meantime. *)
  with_current t observed ~same_input:false (fun db r ->
    match r.phase with
    | Stopping | Ready Cancelled | Joined Cancelled -> Ok r
    | Awaiting_snapshot | Waiting | Running | Dispatching _
    | Ready (Proposed _ | Applied _ | Failed _ | Uncertain _)
    | Joined (Proposed _ | Applied _ | Failed _ | Uncertain _) ->
      append db ~now ~expected:r.revision r (Update Cancel))
;;

let confirm_closed t ~now observed proof =
  if not (held observed) then Error Invalid_transition
  else with_current t observed ~same_input:true (fun db r ->
    if not (Option.equal String.equal (receipt observed) (receipt r)) then Error Receipt_mismatch
    else if Option.is_some r.resolution then Ok r
    else append db ~now ~expected:r.revision r (Update (Destination_closed proof)))
;;

let authorized t (observed : row) allows =
  if observed.database <> t then Error Stale_revision
  else
    let* found = get t ~keeper:observed.input.keeper ~id:observed.id in
    match found with
    | Some actual when Int64.equal actual.ticket observed.ticket
                       && actual.input = observed.input && actual.phase = observed.phase ->
      Ok (allows actual)
    | Some _ | None -> Ok false
;;

let can_compute t observed =
  authorized t observed (fun current ->
    current.phase = Running
    && Laws.prepared Int64.equal current.revision (Some observed.revision))
;;

let can_issue t intent clearance =
  authorized t intent (fun actual ->
    Laws.issue_allowed Int64.equal (Fork.scope actual.input)
      actual.revision intent.revision actual.phase clearance)
;;

module Resources = Hashtbl.Make(struct
  type t = Fork.resource
  let equal = Fork.same_resource
  let hash = Hashtbl.hash
end)

let same_waiter a b =
  a.database = b.database && Int64.equal a.ticket b.ticket && String.equal a.id b.id
  && String.equal a.admission_digest b.admission_digest && String.equal a.input.trace b.input.trace
  && Int64.equal a.revision b.revision && a.phase = Waiting && b.phase = Waiting
;;

(* The next fork of a room reads the room from the transcript, and must
   not answer before a message that an earlier fork handed back. A settled
   channel reply of the present lifetime therefore holds its room until it
   joins: then its line is in the transcript, or its message is in the
   Keeper's queue. A retired lifetime never delivers, so its reply holds
   nothing. *)
let awaits_join r =
  match r.input.source with
  | Thought _ | Panel _ | Panel_delivery _ -> false
  | Dialogue _ ->
    (match r.phase with
     | Ready _ -> true
     | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Joined _ -> false)
;;

let holds_room ~trace ~uid r = held r || (awaits_join r && Fork.owned ~trace ~uid r.input)

let reserve t ~keeper ~trace ~uid ~slots ~now ~blocked ~limit ~eligible =
  if slots < 1 then Error (Invalid "fork capacity must be positive")
  else
    write t (fun db ->
      let* work = partition t db ~keeper in
      let seen = Resources.create 16 in
      let busy, holds, reverse =
        List.fold_left (fun (busy, holds, reverse) r ->
          let key = Fork.resource r.input in
          let busy = if Laws.occupied r.phase then key :: busy else busy in
          let holds = if holds_room ~trace ~uid r then key :: holds else holds in
          match r.phase with
          | Waiting when Fork.owned ~trace ~uid r.input && not (Resources.mem seen key) ->
            (* A later ticket cannot inherit a missing preflight. *)
            Resources.add seen key ();
            busy, holds, (if eligible r then (key,r) :: reverse else reverse)
          | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ | Ready _ | Joined _ ->
            busy, holds, reverse)
          ([], blocked, []) work in
      let rec commit acc = function
        | [] -> Ok (List.rev acc)
        | (_,r) :: more ->
          let* running = append db ~now ~expected:r.revision r Claim in
          commit (running :: acc) more
      in
      let occupied = Resources.create (List.length busy) in
      List.iter (fun key -> Resources.replace occupied key ()) busy;
      if Resources.length occupied <> List.length busy then
        Error (Corrupt "two active writers for one resource")
      else Laws.reserve Fork.same_resource limit slots busy holds (List.rev reverse) |> commit [])
;;

let claim_pass ?uid t ~keeper ~trace ~slots ~now ~blocked ~prepared =
  let by_id = Hashtbl.create (List.length prepared) in
  List.iter (fun row -> Hashtbl.replace by_id row.id row) prepared;
  let eligible row = Laws.prepared same_waiter row (Hashtbl.find_opt by_id row.id) in
  reserve t ~keeper ~trace ~uid ~slots ~now ~blocked ~limit:slots ~eligible
;;

let claim ?uid ?(blocked=[]) t ~keeper ~trace ~slots ~now =
  reserve t ~keeper ~trace ~uid ~slots ~now ~blocked ~limit:1 ~eligible:(fun _ -> true)
  |> Result.map (function [] -> None | row :: _ -> Some row)
;;
