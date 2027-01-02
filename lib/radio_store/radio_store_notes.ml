module Db = Addon_database
module Fields = Radio_store_fields
module Files = Radio_store_files
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Text = Radio_station.Text

open Result.Syntax

type t = {
  serial : Cross_context_mutex.t;
  mutable file : Db.db option;
}

let connection db = { serial = Cross_context_mutex.create (); file = Some db }

let open_ ~directory = Result.map connection (Files.notes ~directory)
let archive ~directory = Result.map (Option.map connection) (Files.notes_archive ~directory)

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

let max_picture_bytes = 400 * 1024

let read_assets t ~now f =
  let* since = cutoff now in
  using t (fun db ->
    Db.within db "BEGIN" (fun db ->
      let active = ref true in
      let within_snapshot read value =
        if !active then read value else Error "The song notes snapshot is over" in
      let present key =
        let* key = Text.sha256 key in
        let+ rows = Db.rows db
            "SELECT 1 FROM pictures WHERE key=? AND kept_at>? AND length(body) BETWEEN 1 AND ?"
            [ Db.text key; Db.real since; Db.number max_picture_bytes ] (fun _ -> Ok ()) in
        not (List.is_empty rows) in
      Fun.protect ~finally:(fun () -> active := false) (fun () ->
        f (within_snapshot (consult db ~since)) ~present:(within_snapshot present))))

let read t ~now f = read_assets t ~now (fun ask ~present:_ -> f ask)

type picture = { key : string; mime : string; data : string }

let kind data =
  let starts prefix = String.starts_with ~prefix data in
  if String.length data > max_picture_bytes then None
  else if starts "\xff\xd8\xff" then Some "image/jpeg"
  else if starts "\x89PNG\r\n\x1a\n" then Some "image/png"
  else if starts "GIF87a" || starts "GIF89a" then Some "image/gif"
  else if starts "RIFF" && String.length data >= 12 && String.sub data 8 4 = "WEBP" then Some "image/webp"
  else None

let cover_url video =
  let+ id = Text.video_id video in
  "https://i.ytimg.com/vi/" ^ id ^ "/mqdefault.jpg"

let picture_key url = Digestif.SHA256.(to_hex (digest_string url))

let image ~url data =
  let+ url = Text.https_url url in
  Option.map (fun mime ->
    let key = picture_key url in
    { key; mime; data }) (kind data)

let picture t ~now key =
  let* key = Text.sha256 key in
  let* since = cutoff now in
  using t (fun db ->
    let* rows = Db.rows db
        "SELECT kind,body,kept_at FROM pictures WHERE key=? AND kept_at>? AND length(body)<=?"
        [ Db.text key; Db.real since; Db.number max_picture_bytes ] (fun row ->
          let* mime = Db.text_at row 0 in
          let* data = Db.bytes_at row 1 in
          let* kept_at = Db.real_at row 2 in
          let* _ = Instant.exact "age of song picture" kept_at in
          match kind data with
          | Some expected when String.equal mime expected ->
            Ok ({ key; mime; data }, kept_at +. lifetime)
          | Some _ | None -> Error "The stored song picture does not match its media type") in
    match rows with
    | [] -> Ok None
    | _ :: _ -> Result.map Option.some (Db.only rows))

let reference address value =
  let key fields = Fields.need Fields.as_text "key" fields in
  let photo fields = Fields.need (Fields.as_object key) "photo" fields in
  let about fields = Fields.need (Fields.as_object photo) "about" fields in
  match address with
  | Cover video ->
    let* url = cover_url video in
    let* stored = Fields.as_text "cover" value in
    if String.equal stored (picture_key url) then Ok stored
    else Error "The cover does not belong to this video"
  | Performer _ -> Fields.as_object about "performer" value
  | Recording _ | Work _ -> Error "This answer cannot carry a song picture"

let cover ask video =
  let address = Cover video in
  let* entry = ask address in
  match entry with
  | None | Some { body = `Null; _ } -> Ok None
  | Some entry -> Result.map Option.some (reference address entry.body)

let store_image db address value at = function
  | None -> Ok ()
  | Some picture ->
    let* wanted = reference address value in
    if not (String.equal wanted picture.key) then Error "The picture belongs to a different answer"
    else
      let+ _ = Db.change db
          "INSERT INTO pictures(key,kind,body,kept_at) VALUES(?,?,?,?) \
           ON CONFLICT(key) DO UPDATE SET kind=excluded.kind,body=excluded.body,kept_at=excluded.kept_at"
          [ Db.text picture.key; Db.text picture.mime; Db.bytes picture.data; Db.real at ] in
      ()

let keep ?picture t address value ~at =
  let* _ = Instant.exact "song notes update" at in
  let* label = key address in
  let* encoded = Json.dumps ~ensure_ascii:false ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false value
      |> Result.map_error Json.describe in
  using t (fun db ->
    Db.within db "BEGIN IMMEDIATE" (fun db ->
      let* () = store_image db address value at picture in
      let+ _ = Db.change db
          "INSERT INTO answers(key,body,kept_at) VALUES(?,?,?) \
           ON CONFLICT(key) DO UPDATE SET body=excluded.body,kept_at=excluded.kept_at"
          [ Db.text label; Db.text encoded; Db.real at ] in
      ()))

let forget t ~now =
  let* since = cutoff now in
  using t (fun db ->
    Db.within db "BEGIN IMMEDIATE" (fun db ->
      let when_ = [ Db.real since ] in
      let* _ = Db.change db "DELETE FROM answers WHERE kept_at<=?" when_ in
      let+ _ = Db.change db "DELETE FROM pictures WHERE kept_at<=?" when_ in
      ()))
