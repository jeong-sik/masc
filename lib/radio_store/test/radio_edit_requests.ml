(* The part of radio-store-driver that addons/tests/test_radio_edits_in_ocaml.py
   asks. It has nothing to do with the records. *)

module Config = Radio_station.Config
module Edit = Radio_station.Edit
module Table = Radio_station.Table

open Result.Syntax
let words text = `String text

let value : Yojson.Safe.t -> (Edit.value, string) result = function
  | `Bool flag -> Ok (Flag flag)
  | `Int number -> Ok (Number number)
  | `String text -> Ok (Text text)
  | _ -> Error "not a value"

let shown : Edit.value -> Yojson.Safe.t = function
  | Flag flag -> `Bool flag
  | Number number -> `Int number
  | Text text -> `String text

(* [profile] holds the table under the key "speech". *)
let speech text profile =
  let* station = Config.of_toml text in
  let* document = Otoml_strings.parse profile in
  let* document = Table.table "the request" document in
  let* table = Option.to_result ~none:"no speech" (Table.find document "speech") in
  Config.speech station.local_voices "speech" table

(* Place a second editor or a sync failure at an actual durability boundary.
   No scheduling, timeout or polling determines which edit wins. *)
type event = Another of string | After_rename of string | File_sync | Directory_sync | Observe

let observed path ~was text event =
  let* event = match event with
    | `List [ `String "another"; `String text ] -> Ok (Another text)
    | `List [ `String "after rename"; `String text ] -> Ok (After_rename text)
    | `String "file" -> Ok File_sync
    | `String "directory" -> Ok Directory_sync
    | `Null -> Ok Observe
    | _ -> Error "unknown sync event" in
  let intervention = ref (Ok ()) in
  let directory = Unix.stat (Filename.dirname path) in
  (* Model an external editor that does not participate in the dashboard
     lock. Check the expected file before intervening at either boundary. *)
  let intervene expected replacement =
    let check () =
      match Radio_station.Desk.read path with
      | Ok current when String.equal current expected -> Ok ()
      | Ok _ | Error _ -> Error (`Changed "unexpected station during intervention") in
    Addon_records.Disk.replace_checked ~fsync:Unix.fsync ~check path replacement
    |> Result.map_error (function `Io_error why | `Changed why -> why) in
  let fsync descriptor =
    let target = Unix.fstat descriptor in
    let kind = target.st_kind in
    let fail () = raise (Unix.Unix_error (Unix.EIO, "fsync", path)) in
    match event with
    | File_sync when kind = Unix.S_REG -> fail ()
    | Directory_sync when kind = Unix.S_DIR -> fail ()
    | Another other when kind = Unix.S_REG ->
      Unix.fsync descriptor;
      intervention := intervene was other
    | After_rename other when target.st_dev = directory.st_dev && target.st_ino = directory.st_ino ->
      Unix.fsync descriptor;
      intervention := intervene text other
    | File_sync | Directory_sync | Observe | Another _ | After_rename _ -> Unix.fsync descriptor in
  let transfer, answer = Addon_records.Writes.observe ~fsync (fun writes -> Edit.save (Some writes) path ~was text) in
  let* () = !intervention in
  let changed = match transfer with
    | Lane_action_laws.Not_attempted -> "nothing"
    | Started -> "started"
    | Completed -> "done" in
  Ok (`Assoc [ "changed", `String changed; "saved", `Bool (Result.is_ok answer) ])

let act db = function
  | `List [ `String "settings"; `String text ] ->
    Result.map (fun settings -> `Assoc (List.map (fun (key, value) -> key, shown value) settings)) (Edit.settings text)
  | `List [ `String "change settings"; `String text; `Assoc values ] ->
    let one (key, item) = Result.map (fun value -> key, value) (value item) in
    let* values = Masc_result_list.map one values in
    Result.map words (Edit.change text values)
  | `List [ `String "change speaker"; `String text; `String name; `String profile ] ->
    let* speech = speech text profile in
    Result.map words (Edit.speaker text name speech)
  | `List [ `String "save settings"; `String path; `String was; `String text ] ->
    Result.map (fun () -> `Null) (Edit.save None path ~was text)
  | `List [ `String "observe save"; `String path; `String was; `String text; event ] ->
    observed path ~was text event
  | request -> Radio_outside_requests.act db request
