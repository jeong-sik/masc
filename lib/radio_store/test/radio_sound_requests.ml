(* The part of radio-store-driver that addons/tests/test_radio_sounds_in_ocaml.py
   asks. *)

module Database = Radio_store.Database
module Folder = Radio_sounds.Folder
module Song = Radio_sounds.Song
module Tracks = Radio_store.Tracks
module Voice = Radio_sounds.Voice

let ( let* ) = Result.bind
let text value = `String value
let or_nothing = Radio_shift_requests.or_nothing

(* -- What the station has read, by the path. -- *)

let voices : (string, Fs_compat.owned_regular_file_snapshot) Hashtbl.t = Hashtbl.create 16
let songs : (string, Song.t) Hashtbl.t = Hashtbl.create 16

let voice name = Option.to_result (Voice.of_string name) ~none:"not the name of a voice file"
let there found = Option.to_result found ~none:"no such file"

let same_voice ~folder name =
  let* now = Voice.look ~folder name in
  let read = Hashtbl.find_opt voices (Filename.concat folder (name :> string)) in
  Ok (Option.equal Fs_compat.equal_owned_regular_file_snapshot now read)

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "voice"; `String folder; `String name; `Int most ] ->
    let* name = voice name in
    let* (file : Fs_compat.owned_regular_file_contents) = Result.bind (Voice.read ~folder name ~most) there in
    Hashtbl.replace voices (Filename.concat folder (name :> string)) file.snapshot;
    Ok (text file.content)
  | `List [ `String "look at voice"; `String folder; `String name ] ->
    let* name = voice name in
    let* (seen : Fs_compat.owned_regular_file_snapshot) = Result.bind (Voice.look ~folder name) there in
    Ok (`Int seen.file_size)
  | `List [ `String "same voice"; `String folder; `String name ] ->
    let* name = voice name in
    Result.map (fun same -> `Bool same) (same_voice ~folder name)
  | `List [ `String "song"; `String folder; `String path; sha256 ] ->
    let* sha256 = or_nothing sha256 in
    let* (song : Song.t) = Song.look ~folder path ~sha256 in
    Hashtbl.replace songs path song;
    Ok (`List [ `Int song.seen.file_size; text song.kind ])
  | `List [ `String "part"; `String path; `Int first; `Int past ] ->
    let* song = there (Hashtbl.find_opt songs path) in
    Result.map text (Song.read song ~first ~past)
  | `List [ `String "scan"; `String folder; `String ffprobe; `Float at ] ->
    let* ({ songs; left_out } : Folder.t) =
      Eio_main.run (fun env -> Folder.scan (Radio_outside.Program.run env ffprobe) folder) in
    let add db song = Tracks.add db song ~by:(Some "local-scan") ~at in
    let* _ = Database.transaction db (fun db -> Masc_result_list.map (add db) songs) in
    Ok (`List (List.map (fun (way, _) -> text way) left_out))
  | request -> Radio_brief_requests.act db request
