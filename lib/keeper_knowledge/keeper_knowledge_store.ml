module Sql = Sqlite3
module Data = Sqlite3.Data
module K = Keeper_knowledge
module By_id = Map.Make (Int)

type t = { path : string }

type error =
  | Unavailable of string
  | Refused of string

let error_to_string = function
  | Unavailable detail -> "the knowledge store cannot be used now: " ^ detail
  | Refused detail -> "the knowledge store is refused: " ^ detail
;;

let ( let* ) = Result.bind

(* What a return code says about the file. The statements are constant, so
   one that does not compile ([ERROR]) names a table or column the file does
   not have, and a row it will not take ([CONSTRAINT]) contradicts the rows
   it holds. *)
let failure (rc : Sql.Rc.t) detail =
  match rc with
  | NOTADB | CORRUPT | ERROR | CONSTRAINT -> Refused detail
  | OK | INTERNAL | PERM | ABORT | BUSY | LOCKED | NOMEM | READONLY | INTERRUPT | IOERR
  | NOTFOUND | FULL | CANTOPEN | PROTOCOL | EMPTY | SCHEMA | TOOBIG | MISMATCH | MISUSE
  | NOFLS | AUTH | FORMAT | RANGE | ROW | DONE | UNKNOWN _ -> Unavailable detail
;;

let guard f =
  try f () with
  | Sql.Error detail | Sql.SqliteError detail | Sql.InternalError detail | Sys_error detail ->
    Error (Unavailable detail)
  | Unix.Unix_error (code, call, _) ->
    Error (Unavailable (call ^ ": " ^ Unix.error_message code))
;;

let check db rc =
  if Sql.Rc.is_success rc
  then Ok ()
  else Error (failure rc (Sql.Rc.to_string rc ^ ": " ^ Sql.errmsg db))
;;

let exec db sql = check db (Sql.exec db sql)

let statement db sql values f =
  match Sql.prepare db sql with
  | exception (Sql.Error detail | Sql.SqliteError detail) ->
    Error (failure (Sql.errcode db) detail)
  | stmt ->
    Fun.protect
      ~finally:(fun () -> ignore (Sql.finalize stmt : Sql.Rc.t))
      (fun () ->
         let* () = check db (Sql.bind_values stmt values) in
         f stmt)
;;

let run db sql values = statement db sql values (fun stmt -> check db (Sql.step stmt))

let select db sql values decode =
  statement db sql values (fun stmt ->
    let rc, rows =
      Sql.fold stmt ~init:(Ok []) ~f:(fun rows row ->
        let* rows = rows in
        let* row = decode row in
        Ok (row :: rows))
    in
    let* () = check db rc in
    Result.map List.rev rows)
;;

let each f values =
  List.fold_left (fun sofar value -> Result.bind sofar (fun () -> f value)) (Ok ()) values
;;

let transaction db ~start f =
  let* () = exec db start in
  match f () with
  | Ok value ->
    let* () = exec db "COMMIT" in
    Ok value
  | Error _ as error ->
    ignore (Sql.exec db "ROLLBACK" : Sql.Rc.t);
    error
;;

let version = 1
let new_position = "lower(hex(randomblob(16)))"

(* [position] holds one random value that every answer replaces. An item is
   active while [ended_in], the answer that ended it, is NULL.
   [superseded_by] tells one that another took over from one that was
   retracted. The next item's id, the number of answers and the place in the
   turn log follow from the last rows, so no column repeats them. *)
let schema =
  Printf.sprintf
    {|
CREATE TABLE position (
  value TEXT NOT NULL
) STRICT;
INSERT INTO position VALUES (%s);
CREATE TABLE answers (
  number INTEGER PRIMARY KEY CHECK (number >= 0),
  at REAL NOT NULL,
  read_to INTEGER NOT NULL CHECK (read_to >= 0)
) STRICT;
CREATE TABLE operations (
  answer INTEGER NOT NULL REFERENCES answers (number),
  place INTEGER NOT NULL CHECK (place >= 0),
  operation TEXT NOT NULL,
  PRIMARY KEY (answer, place)
) STRICT, WITHOUT ROWID;
CREATE TABLE items (
  id INTEGER PRIMARY KEY CHECK (id >= 0),
  kind TEXT NOT NULL,
  actor TEXT,
  task TEXT,
  goal TEXT,
  words TEXT NOT NULL,
  superseded_by INTEGER REFERENCES items (id) DEFERRABLE INITIALLY DEFERRED,
  ended_in INTEGER REFERENCES answers (number),
  CHECK (task IS NULL OR goal IS NULL),
  CHECK (superseded_by IS NULL OR ended_in IS NOT NULL)
) STRICT;
CREATE TABLE evidence (
  item INTEGER NOT NULL REFERENCES items (id),
  place INTEGER NOT NULL CHECK (place >= 0),
  row TEXT NOT NULL,
  private_to TEXT,
  PRIMARY KEY (item, place)
) STRICT, WITHOUT ROWID;
PRAGMA user_version = %d;
|}
    new_position
    version
;;

let mistyped = Error (Refused "a column holds another type")

let number = function
  | Data.INT n when Int64.compare n 0L >= 0 && Int64.compare n (Int64.of_int max_int) <= 0 ->
    Ok (Int64.to_int n)
  | Data.INT n -> Error (Refused (Printf.sprintf "%Ld is not a number it holds" n))
  | Data.(NONE | NULL | FLOAT _ | TEXT _ | BLOB _) -> mistyped
;;

let words = function
  | Data.TEXT words -> Ok words
  | Data.(NONE | NULL | INT _ | FLOAT _ | BLOB _) -> mistyped
;;

let time = function
  | Data.FLOAT at -> Ok at
  | Data.(NONE | NULL | INT _ | TEXT _ | BLOB _) -> mistyped
;;

let optional column = function
  | Data.NULL -> Ok None
  | Data.(NONE | INT _ | FLOAT _ | TEXT _ | BLOB _) as value ->
    Result.map Option.some (column value)
;;

let refused result = Result.map_error (fun detail -> Refused detail) result

let kind_name : K.kind -> string = function
  | Constraint -> "constraint"
  | Preference -> "preference"
  | Decision -> "decision"
  | Lesson -> "lesson"
  | Commitment -> "commitment"
;;

let kind_of_name : string -> (K.kind, error) result = function
  | "constraint" -> Ok Constraint
  | "preference" -> Ok Preference
  | "decision" -> Ok Decision
  | "lesson" -> Ok Lesson
  | "commitment" -> Ok Commitment
  | name -> Error (Refused ("unknown kind " ^ name))
;;

let actor_of_scope : K.scope -> string option = function
  | Keeper_wide -> None
  | Actor person -> Some person
;;

let scope_of_actor : string option -> K.scope = function
  | None -> Keeper_wide
  | Some person -> Actor person
;;

(* The Task and the Goal of a binding. *)
let columns_of_binding : K.binding -> string option * string option = function
  | Standing -> None, None
  | Until_ends (Task id) -> Some id, None
  | Until_ends (Goal id) -> None, Some id
;;

let binding_of_columns : string option * string option -> (K.binding, error) result = function
  | None, None -> Ok Standing
  | Some id, None -> Ok (Until_ends (Task id))
  | None, Some id -> Ok (Until_ends (Goal id))
  | Some _, Some _ -> Error (Refused "an item is bound to a Task and a Goal")
;;

(* The successor and the ending answer of a status. *)
let columns_of_status : K.status -> int option * int option = function
  | Active -> None, None
  | Superseded (successor, answer) -> Some successor, Some answer
  | Retracted answer -> None, Some answer
;;

let status_of_columns : int option * int option -> (K.status, error) result = function
  | None, None -> Ok Active
  | Some successor, Some answer -> Ok (Superseded (successor, answer))
  | None, Some answer -> Ok (Retracted answer)
  | Some _, None -> Error (Refused "an item has a successor but did not end")
;;

(* The values of each owner, in the order of the rows. *)
let by_owner rows =
  let owners =
    List.fold_right
      (fun (owner, value) owners -> By_id.add_to_list owner value owners)
      rows
      By_id.empty
  in
  fun owner -> Option.value (By_id.find_opt owner owners) ~default:[]
;;

let every_item = "SELECT id FROM items"

(* The items an answer can depend on: those its question showed, the only
   ones an operation may name, and those that count toward a capacity. The
   laws decide the same from these as from the whole store, as
   [answer_needs_part] in the proof says. They get no others, because the
   time they take for one operation grows with the square of the items they
   get. *)
let items_of_an_answer =
  Printf.sprintf
    {|SELECT value FROM json_each(?)
UNION
SELECT id FROM items
WHERE ended_in IS NULL AND task IS NULL AND goal IS NULL AND kind IN ('%s', '%s')|}
    (kind_name Constraint)
    (kind_name Preference)
;;

(* The store with the items whose ids the query [among] gives. *)
let read_store db ~among values =
  let* evidence =
    select
      db
      ("SELECT item, row, private_to FROM evidence WHERE item IN (" ^ among ^ ") ORDER BY item, place")
      values
      (fun row ->
         let* item = number row.(0) in
         let* name = words row.(1) in
         let* private_to = optional words row.(2) in
         Ok (item, { K.row = name; private_to }))
  in
  let evidence = by_owner evidence in
  let* items =
    select
      db
      ("SELECT id, kind, actor, task, goal, words, superseded_by, ended_in FROM items WHERE id IN ("
       ^ among
       ^ ") ORDER BY id")
      values
      (fun row ->
         let* id = number row.(0) in
         let* kind = Result.bind (words row.(1)) kind_of_name in
         let* actor = optional words row.(2) in
         let* task = optional words row.(3) in
         let* goal = optional words row.(4) in
         let* binding = binding_of_columns (task, goal) in
         let* text = Result.bind (words row.(5)) (fun words -> refused (K.text words)) in
         let* superseded_by = optional number row.(6) in
         let* ended_in = optional number row.(7) in
         let* status = status_of_columns (superseded_by, ended_in) in
         Ok
           { K.id; kind; scope = scope_of_actor actor; binding; text; evidence = evidence id; status })
  in
  let* last_item =
    select db "SELECT id FROM items ORDER BY id DESC LIMIT 1" [] (fun row -> number row.(0))
  in
  let* last_answer =
    select db "SELECT number, read_to FROM answers ORDER BY number DESC LIMIT 1" [] (fun row ->
      let* answer = number row.(0) in
      let* read_to = number row.(1) in
      Ok (answer, read_to))
  in
  let next_id =
    match last_item with
    | [] -> 0
    | id :: _ -> id + 1
  in
  let answers, read_to =
    match last_answer with
    | [] -> 0, 0
    | (answer, read_to) :: _ -> answer + 1, read_to
  in
  Ok { K.next_id; answers; read_to; items }
;;

type position = string

let position_of db =
  let* values = select db "SELECT value FROM position" [] (fun row -> words row.(0)) in
  match values with
  | [ position ] -> Ok position
  | [] | _ :: _ :: _ -> Error (Refused "it does not have one position")
;;

let move db = exec db ("UPDATE position SET value = " ^ new_position)

let read_whole db =
  let* position = position_of db in
  let* store = read_store db ~among:every_item [] in
  Ok (position, store)
;;

let int n = Data.INT (Int64.of_int n)
let optional_int = Option.fold ~none:Data.NULL ~some:int
let optional_text = Option.fold ~none:Data.NULL ~some:(fun text -> Data.TEXT text)

let add_evidence db id evidence =
  each
    (fun { K.row; private_to } ->
       run
         db
         {|INSERT INTO evidence
SELECT ?1, ifnull(max(place) + 1, 0), ?2, ?3 FROM evidence WHERE item = ?1|}
         [ int id; Data.TEXT row; optional_text private_to ])
    evidence
;;

let add_item db ({ id; kind; scope; binding; text; evidence; status } : K.item) =
  let task, goal = columns_of_binding binding in
  let superseded_by, ended_in = columns_of_status status in
  let* () =
    run
      db
      "INSERT INTO items VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
      [ int id
      ; Data.TEXT (kind_name kind)
      ; optional_text (actor_of_scope scope)
      ; optional_text task
      ; optional_text goal
      ; Data.TEXT (text :> string)
      ; optional_int superseded_by
      ; optional_int ended_in
      ]
  in
  add_evidence db id evidence
;;

(* The laws keep an item's kind, scope and binding, and add evidence only at
   its end. *)
let change_item db (before : K.item) (after : K.item) =
  let superseded_by, ended_in = columns_of_status after.status in
  let* () =
    run
      db
      "UPDATE items SET words = ?, superseded_by = ?, ended_in = ? WHERE id = ?"
      [ Data.TEXT (after.text :> string)
      ; optional_int superseded_by
      ; optional_int ended_in
      ; int after.id
      ]
  in
  add_evidence db after.id (List.drop (List.length before.evidence) after.evidence)
;;

let write_items db (before : K.store) (after : K.store) =
  let old = By_id.of_list (List.map (fun (item : K.item) -> item.id, item) before.items) in
  each
    (fun (item : K.item) ->
       match By_id.find_opt item.id old with
       | None -> add_item db item
       | Some old -> if old = item then Ok () else change_item db old item)
    after.items
;;

let write_answer db ~number ~at ~read_to operations =
  let* () = run db "INSERT INTO answers VALUES (?, ?, ?)" [ int number; Data.FLOAT at; int read_to ] in
  each
    (fun (place, operation) ->
       run
         db
         "INSERT INTO operations VALUES (?, ?, ?)"
         [ int number
         ; int place
         ; Data.TEXT (Yojson.Safe.to_string (K.operation_to_yojson operation))
         ])
    (List.mapi (fun place operation -> place, operation) operations)
;;

let close db = ignore (Sql.db_close db : bool)
let unavailable result = Result.map_error (fun detail -> Unavailable detail) result

(* SQLite can apply a log or a journal that lies beside the file to whatever
   file is there, unless that file is empty, so a copy that is put back can
   take up other rows. A write-ahead log can stay after any answer. A
   rollback journal stays only after an answer that was cut off, at most
   until the next one is written. *)
let journal = Sqlite_file.Delete

let reading t f =
  guard (fun () ->
    let* db = unavailable (Sqlite_file.open_reader (Owned journal) t.path) in
    Fun.protect
      ~finally:(fun () -> close db)
      (fun () -> transaction db ~start:"BEGIN" (fun () -> f db)))
;;

let writing ?mode path f =
  guard (fun () ->
    let db = Sql.db_open ?mode path in
    Fun.protect
      ~finally:(fun () -> close db)
      (fun () ->
         let* () = unavailable (Sqlite_file.configure_lock_wait db) in
         (* Deleting the journal is the commit. EXTRA syncs that too. *)
         let* () = exec db "PRAGMA foreign_keys = ON; PRAGMA synchronous = EXTRA" in
         let* () =
           Sqlite_file.set_journal db journal
           |> Result.map_error Sqlite_file.journal_error_to_string
           |> unavailable
         in
         transaction db ~start:"BEGIN IMMEDIATE" (fun () -> f db)))
;;

let read t = reading t read_whole

type outcome =
  | Committed
  | Rejected of (int * K.refusal) list
  | Moved

let commit t ~at position ~capacity ~source_state question operations =
  writing ~mode:`NO_CREATE t.path (fun db ->
    let* now = position_of db in
    if not (String.equal now position)
    then Ok Moved
    else (
      let shown = `List (List.map (fun id -> `Int id) question.K.shown) in
      let* before =
        read_store db ~among:items_of_an_answer [ Data.TEXT (Yojson.Safe.to_string shown) ]
      in
      match K.commit ~capacity ~source_state question before operations with
      | Error refusals -> Ok (Rejected refusals)
      | Ok after ->
        let* () = move db in
        let* () =
          write_answer db ~number:before.answers ~at ~read_to:after.read_to operations
        in
        let* () = write_items db before after in
        Ok Committed))
;;

type answer =
  { number : int
  ; at : float
  ; read_to : int
  ; operations : K.operation list
  }

let operation_of_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error (Refused detail)
  | json -> refused (K.operation_of_yojson json)
;;

let answers t =
  reading t (fun db ->
    let* operations =
      select db "SELECT answer, operation FROM operations ORDER BY answer, place" [] (fun row ->
        let* answer = number row.(0) in
        let* operation = Result.bind (words row.(1)) operation_of_text in
        Ok (answer, operation))
    in
    let operations = by_owner operations in
    select db "SELECT number, at, read_to FROM answers ORDER BY number" [] (fun row ->
      let* answer = number row.(0) in
      let* at = time row.(1) in
      let* read_to = number row.(2) in
      Ok { number = answer; at; read_to; operations = operations answer }))
;;

(* SQLite has just made a file that was missing, and a crash can leave one
   empty. Beside an empty file SQLite deletes the journal of an earlier one
   instead of applying it. The mode is set before the file holds a row, and
   on every opening, because a copy that is put back has a mode of its own. *)
let make_if_empty db path =
  let* found = select db "PRAGMA user_version" [] (fun row -> number row.(0)) in
  let* tables = select db "SELECT count(*) FROM sqlite_schema" [] (fun row -> number row.(0)) in
  let made = found = [ version ] in
  if made || (found = [ 0 ] && tables = [ 0 ])
  then (
    Unix.chmod path 0o600;
    if made then Ok () else exec db schema)
  else Error (Refused (Printf.sprintf "it is not version %d" version))
;;

let check_references db =
  let* tables = select db "PRAGMA foreign_key_check" [] (fun row -> words row.(0)) in
  match tables with
  | [] -> Ok ()
  | table :: _ -> Error (Refused ("a row of " ^ table ^ " refers to one that is not there"))
;;

let open_ ~path =
  let* (_ : position), store =
    writing path (fun db ->
      let* () = make_if_empty db path in
      let* () = check_references db in
      read_whole db)
  in
  if K.valid store then Ok { path } else Error (Refused "its items do not hold together")
;;
