module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Files = Radio_store_files
module Instant = Radio_store_instant
module Hub = Radio_store_hub
module Text = Radio_station.Text

open Result.Syntax

(* A COMMIT touching two WAL files is not crash-atomic. First write the
   exact cue identities with the station change. Then end those cues in
   the hub. Only a third commit may acknowledge the completed stops. *)
let prefix = "stage_clear_v1:"
let pending = prefix ^ "*"

type access = Playout | Archive of Files.copies
type t = { db : Database.t; hub : Hub.t; access : access }
type pending_stop = { key : string; value : string; cue : Hub.stop }

let database t = t.db
let close t = Fun.protect ~finally:(fun () -> Database.close t.db) (fun () -> Hub.close t.hub)

let unchanged t = match t.access with
  | Playout -> Ok ()
  | Archive copies -> Files.unchanged copies

let writable t = match t.access with
  | Playout -> Ok ()
  | Archive _ -> Error "An offline radio archive cannot change the stage"

let after_recovery t read =
  let* () = unchanged t in
  let* stops = Database.rows t.db "SELECT 1 FROM meta WHERE key GLOB ? LIMIT 1"
      [ Db.text pending ] (fun _ -> Ok ()) in
  match stops with
  | [] ->
    let* value = read t.hub in
    let+ () = unchanged t in
    value
  | _ -> Error "the previous stage stop is still pending"

let has_audio t ~channel ~at =
  after_recovery t (fun hub -> Hub.has_audio hub ~channel ~at)

type view = { cue : Yojson.Safe.t; audible : bool; media : Yojson.Safe.t }

let observe t ~channel ~at =
  let+ selected, media = after_recovery t (fun hub -> Hub.observe hub ~channel ~at) in
  let cue, audible = Option.value selected ~default:(`Null, false) in
  { cue; audible; media }

let clear t writer ~channel ~at =
  let* () = writable t in
  let* _ = Instant.exact "stage stop" at in
  let* channel = Text.slug channel in
  let* () =
    if Database.reading writer == t.db then Ok ()
    else Error "a stage stop belongs to another station" in
  let* ids = Hub.remaining t.hub ~channel ~at in
  let* value = Column.texts [ channel; Printf.sprintf "%.17g" at ] in
  let remember id =
    let+ (_ : int) =
      Database.change writer "INSERT INTO meta(key, value) VALUES(?, ?)"
        [ Db.text (prefix ^ id); value ] in
    () in
  let+ () = Masc_result_list.iter remember ids in
  List.length ids

let read row =
  let* key = Db.text_at row 0 in
  let* value = Db.text_at row 1 in
  let* id = Option.to_result ~none:"invalid stage stop key" (Text.after prefix key) in
  let* id = Text.sha256 id in
  let* fields = Column.texts_at row 1 in
  match fields with
  | [ channel; instant ] ->
    let* channel = Text.slug channel in
    let* at = Option.to_result ~none:"invalid stage stop instant" (float_of_string_opt instant) in
    let+ _ = Instant.exact "stage stop" at in
    { key; value; cue = { Hub.id; channel; at } }
  | _ -> Error "invalid pending stage stop"

let acknowledge writer stop =
  Result.map ignore
    (Database.change writer "DELETE FROM meta WHERE key = ? AND value = ?"
       [ Db.text stop.key; Db.text stop.value ])

let settle t =
  let* () = writable t in
  let db = t.db in
  let* stops = Database.rows db "SELECT key, value FROM meta WHERE key GLOB ?" [ Db.text pending ] read in
  match stops with
  | [] -> Ok ()
  | stops ->
    let* () = Hub.end_cues t.hub (List.map (fun (stop : pending_stop) -> stop.cue) stops) in
    Database.transaction db (fun writer -> Masc_result_list.iter (acknowledge writer) stops)

let connect db access open_hub =
  match open_hub () with
  | Error _ as error -> Database.close db; error
  | exception exn -> Database.close db; raise exn
  | Ok hub ->
    let t = { db; hub; access } in
    let ready () = match access with
      | Playout -> settle t
      | Archive copies -> Files.unchanged copies in
    match ready () with
    | Ok () -> Ok t
    | Error _ as error -> close t; error
    | exception exn -> close t; raise exn

let open_ ~state =
  let* db = Database.open_for_playout ~state in
  connect db Playout (fun () -> Hub.open_ ~state)

let archive ~state =
  let* copies = Files.copies ~state in
  let* db = Database.archive ~state:(Files.directory copies) in
  connect db (Archive copies) (fun () ->
    let* () = Files.unchanged copies in
    (* The connection is already READONLY. These settings are local to
       this comparison and do not affect a reader of a live station. *)
    let configure sql = Result.map ignore (Database.rows db sql [] (fun _ -> Ok ())) in
    let* () = configure "PRAGMA temp_store=MEMORY" in
    let* () = configure "PRAGMA query_only=ON" in
    Hub.archive copies)
