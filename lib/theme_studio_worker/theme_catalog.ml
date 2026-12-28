module Db = Addon_database
module File = Sqlite_database_file
module Palette = Theme_palette
module Request = Theme_request
open Result.Syntax

type t = { db : Db.db; package : Request.package }

(* The indexes take their keys from the same validated JSON that is read
   back. Hex digits are ASCII, so NOCASE covers both spellings of a colour.
   The SQL argument here is a column name or a bound parameter, never data. *)
let appearance column =
  "json_extract(" ^ column ^
  ", '$.base', '$.background', '$.panel', '$.text', '$.accent', '$.action')"

(* Revisions order both admissions and settlements under the write lock.
   A pending revision doubles as the request's stable design variation.
   Only pending rows can change, so a published revision is a stable cursor. *)
let tables = {|
  CREATE TABLE IF NOT EXISTS requests (
    revision INTEGER PRIMARY KEY,
    request_id TEXT NOT NULL UNIQUE,
    input_hash TEXT NOT NULL,
    changed_at REAL NOT NULL,
    brief TEXT,
    instructions TEXT,
    delivery_hash TEXT,
    rejection TEXT,
    palette TEXT,
    palette_id TEXT AS (json_extract(palette, '$.id')) UNIQUE,
    appearance TEXT COLLATE NOCASE AS (|} ^ appearance "palette" ^ {|) UNIQUE,
    CHECK (
      (delivery_hash IS NULL AND brief IS NOT NULL AND instructions IS NOT NULL
        AND rejection IS NULL AND palette IS NULL)
      OR
      (delivery_hash IS NOT NULL AND brief IS NULL AND instructions IS NULL
        AND ((rejection IS NULL) <> (palette IS NULL)))
    )
  ) STRICT;
  CREATE INDEX IF NOT EXISTS pending ON requests(request_id) WHERE delivery_hash IS NULL;
  CREATE INDEX IF NOT EXISTS published ON requests(revision) WHERE palette IS NOT NULL;
|}

let with_open ~state package use =
  Db.caught @@ fun () ->
  let path = Filename.concat state "theme-studio.sqlite3" in
  let* expected = File.inspect ~follow:false path in
  let* opened_as = File.path_for_open ~path expected in
  (match expected with
   | Some _ -> ()
   | None ->
       Unix.close (Unix.openfile opened_as [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC] 0o600));
  Db.using (Sqlite3.db_open ~mode:`NO_CREATE opened_as) @@ fun db ->
  let* _ = File.verify ~path ~opened_as ~expected in
  let* () = Sqlite_file.configure_lock_wait db in
  let* () = Sqlite_file.set_journal db Sqlite_file.Wal
      |> Result.map_error Sqlite_file.journal_error_to_string in
  let* () = Db.run db "PRAGMA synchronous=FULL" in
  let* () = Db.within db "BEGIN IMMEDIATE" (fun db -> Db.run db tables) in
  Ok (use { db; package })

let read t f = Db.caught (fun () -> Db.within t.db "BEGIN" f)
let write t f = Db.caught (fun () -> Db.within t.db "BEGIN IMMEDIATE" f)

let one db sql values decode =
  let* rows = Db.rows db sql values decode in
  match rows with
  | [] -> Ok None
  | [row] -> Ok (Some row)
  | _ :: _ :: _ -> Error "a unique request matched more than one row"

let change db sql values =
  let* changed = Db.change db sql values in
  if changed = 1 then Ok () else Error "the pending palette request changed during the write"

type page = {
  palettes : (float * Palette.t) list;
  more : bool;
}

type state = Idle | Pending | Published | Rejected of Request.rejection

type observation = {
  latest : state;
  at : float;
  pending : int;
  total : int;
  page : page;
}

(* A database read fetches one page at a time. The wire may carry a shorter
   prefix when the encoded rows, including the host's prefixes, need it. *)
let page_size = 64

let page t db before =
  let* clause, bounds = match before with
    | None -> Ok ("", [])
    | Some id ->
        let* revision = one db "SELECT revision FROM requests WHERE palette_id = ?"
            [Db.text id] (fun row -> Db.number_at row 0) in
        let* revision = Option.to_result ~none:"unknown palette cursor" revision in
        Ok (" AND revision < ?", [Db.number revision]) in
  let item row =
    let* at = Db.real_at row 0 in
    let* data = Db.text_at row 1 in
    let* json = Addon_records.Json.of_string data in
    let* palette = Palette.of_json t.package.bases json in
    Ok (at, palette) in
  let* rows = Db.rows db
      ("SELECT changed_at, palette FROM requests WHERE palette IS NOT NULL" ^ clause
       ^ " ORDER BY revision DESC LIMIT ?")
      (bounds @ [Db.number (page_size + 1)]) item in
  Ok { palettes = List.take page_size rows; more = List.length rows > page_size }

let older t ~before = read t (fun db -> page t db (Some before))

let snapshot t db now =
  let status row =
    let* at = Db.real_at row 0 in
    let* delivery = Db.text_or_null_at row 1 in
    let* rejection = Db.text_or_null_at row 2 in
    match delivery, rejection with
    | None, None -> Ok (Pending, at)
    | Some _, None -> Ok (Published, at)
    | Some _, Some name ->
        let* reason = Request.of_reason name in
        Ok (Rejected reason, at)
    | None, Some _ -> Error "a pending request already has a rejection" in
  let* last = one db
      "SELECT changed_at, delivery_hash, rejection FROM requests ORDER BY revision DESC LIMIT 1"
      [] status in
  let latest, at = Option.value last ~default:(Idle, now) in
  let* counts = Db.rows db
      "SELECT (SELECT count(*) FROM requests WHERE delivery_hash IS NULL), \
              (SELECT count(*) FROM requests WHERE palette IS NOT NULL)" []
      (fun row ->
         let* pending = Db.number_at row 0 in
         let* total = Db.number_at row 1 in
         Ok (pending, total)) in
  let* pending, total = Db.only counts in
  let* page = page t db None in
  Ok { latest; at; pending; total; page }

let observe t ~now = read t (fun db -> snapshot t db now)

type submission = Submitted of string * observation | Input_conflict

let compose t ~now ~action_id ~brief =
  let request_id = Request.request_id action_id in
  let hash = Request.digest brief in
  let attempted = ref false in
  let result = write t (fun db ->
      let* seen = one db "SELECT input_hash FROM requests WHERE request_id = ?"
          [Db.text request_id] (fun row -> Db.text_at row 0) in
      let submitted () =
        let* observation = snapshot t db now in
        Ok (Submitted (request_id, observation)) in
      match seen with
      | Some kept when String.equal hash kept -> submitted ()
      | Some _ -> Ok Input_conflict
      | None ->
          attempted := true;
          let* () = change db
              "INSERT INTO requests (request_id, input_hash, changed_at, brief, instructions) \
               VALUES (?, ?, ?, ?, ?)"
              [Db.text request_id; Db.text hash; Db.real now; Db.text brief; Db.text t.package.system] in
          submitted ()) in
  let transfer = match !attempted, result with
    | false, (Ok _ | Error _) -> Lane_action_wire.Not_attempted
    | true, Ok _ -> Completed
    | true, Error _ -> Started in
  transfer, result

let requests t ~after =
  read t @@ fun db ->
  let request row =
    let* id = Db.text_at row 0 in
    let* brief = Db.text_at row 1 in
    let* hash = Db.text_at row 2 in
    let* system = Db.text_at row 3 in
    let* variation = Db.number_at row 4 in
    let* brief = Argument_shape.read Request.brief "stored brief" (`String brief) in
    if String.equal hash (Request.digest brief) then Ok (Request.exact ~id ~brief ~system ~variation)
    else Error "stored palette input differs from the request" in
  let clause, bounds = match after with
    | Some id -> " AND request_id > ?", [Db.text id]
    | None -> "", [] in
  Db.rows db
    ("SELECT request_id, brief, input_hash, instructions, revision FROM requests \
      WHERE delivery_hash IS NULL" ^ clause ^ " ORDER BY request_id LIMIT ?")
    (bounds @ [Db.number page_size]) request

let unique db (palette : Palette.t) =
  let encoded = Yojson.Safe.to_string (Palette.to_json palette) in
  let* matches = Db.rows db
      ("SELECT palette_id FROM requests WHERE palette_id = ? OR appearance = " ^ appearance "?")
      [Db.text palette.id; Db.text encoded] (fun row -> Db.text_at row 0) in
  match matches with
  | [] -> Ok (Ok encoded)
  | _ :: _ when List.mem palette.id matches -> Ok (Error Request.Duplicate_id)
  | _ :: _ -> Ok (Error Request.Duplicate_palette)

let deliver t ~now ~request_id result =
  let hash = Request.digest (Yojson.Safe.to_string (Yojson.Safe.sort result)) in
  write t @@ fun db ->
  let* seen = one db "SELECT delivery_hash FROM requests WHERE request_id = ?"
      [Db.text request_id] (fun row -> Db.text_or_null_at row 0) in
  match seen with
  | None -> Ok false
  | Some (Some previous) -> Ok (String.equal previous hash)
  | Some None ->
      let* outcome = match Request.answer t.package.bases result with
        | Error rejection -> Ok (Error rejection)
        | Ok palette -> unique db palette in
      let rejection, palette = match outcome with
        | Error rejection -> Some (Request.reason rejection), None
        | Ok palette -> None, Some palette in
      let* () = change db
          "UPDATE requests SET revision = (SELECT max(revision) + 1 FROM requests), \
             changed_at = ?, brief = NULL, instructions = NULL, delivery_hash = ?, \
             rejection = ?, palette = ? WHERE request_id = ? AND delivery_hash IS NULL"
          [Db.real now; Db.text hash; Db.text_or_null rejection; Db.text_or_null palette;
           Db.text request_id] in
      Ok true
