module Db = Addon_database
module Files = Radio_store_files
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Text = Radio_station.Text

open Result.Syntax

type t = {
  serial : Cross_context_mutex.t;
  mutable file : Db.db option;
}

let open_ ~directory =
  let+ db = Files.notes ~directory in
  { serial = Cross_context_mutex.create (); file = Some db }

let close t =
  Cross_context_mutex.with_lock t.serial (fun () ->
    match t.file with
    | None -> ()
    | Some db ->
      t.file <- None;
      ignore (Sqlite3.db_close db : bool))

let using t f =
  Cross_context_mutex.with_lock t.serial (fun () ->
    match t.file with
    | None -> Error "The song notes are closed"
    | Some db -> Db.caught (fun () -> f db))

let lifetime = 30. *. 86400.

let cutoff now =
  let+ _ = Instant.exact "song notes clock" now in
  now -. lifetime

type entity = string

let entity id =
  match String.split_on_char '-' id with
  | [ a; b; c; d; e ] when Text.exactly 8 Text.hexadecimal a &&
      List.for_all (Text.exactly 4 Text.hexadecimal) [ b; c; d ] && Text.exactly 12 Text.hexadecimal e ->
    Ok id
  | _ -> Error "Invalid MusicBrainz identifier"

let name (id : entity) = id

type key =
  | Recording of Radio_recording.isrc
  | Work of entity
  | Performer of entity
  | Cover of string

let key = function
  | Recording code -> Ok ("recording:" ^ Radio_recording.isrc_to_string code)
  | Work id -> Ok ("work:" ^ id)
  | Performer id -> Ok ("performer:" ^ id)
  | Cover video ->
    let+ id = Text.video_id video in
    "cover:" ^ id

type entry = { body : Yojson.Safe.t; kept_at : float }
type reader = key -> (entry option, string) result

let consult db ~since address =
  let* label = key address in
  let* answers = Db.rows db "SELECT body,kept_at FROM answers WHERE key=? AND kept_at>?"
      [ Db.text label; Db.real since ] (fun row ->
        let* encoded = Db.text_at row 0 in
        let* body = Json.of_string encoded in
        let* kept_at = Db.real_at row 1 in
        let+ _ = Instant.exact "age of song notes" kept_at in
        { body; kept_at }) in
  match answers with [] -> Ok None | _ :: _ -> Result.map Option.some (Db.only answers)

let read t ~now f =
  let* since = cutoff now in
  using t (fun db ->
    Db.within db "BEGIN" (fun db ->
      let active = ref true in
      let ask key =
        if !active then consult db ~since key else Error "The song notes snapshot is over" in
      Fun.protect ~finally:(fun () -> active := false) (fun () -> f ask)))

let keep t address value ~at =
  let* _ = Instant.exact "song notes update" at in
  let* label = key address in
  let* encoded = Json.dumps ~ensure_ascii:false ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false value
      |> Result.map_error Json.describe in
  using t (fun db ->
    let+ _ = Db.change db
        "INSERT INTO answers(key,body,kept_at) VALUES(?,?,?) \
         ON CONFLICT(key) DO UPDATE SET body=excluded.body,kept_at=excluded.kept_at"
        [ Db.text label; Db.text encoded; Db.real at ] in
    ())

let forget t ~now =
  let* since = cutoff now in
  using t (fun db ->
    Db.within db "BEGIN IMMEDIATE" (fun db ->
      let when_ = [ Db.real since ] in
      let* _ = Db.change db "DELETE FROM answers WHERE kept_at<=?" when_ in
      let+ _ = Db.change db "DELETE FROM pictures WHERE kept_at<=?" when_ in
      ()))
