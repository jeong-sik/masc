module Json = Addon_records.Json
module Song = Radio_sounds_song
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

let ( let* ) = Result.bind

type t = { songs : Tracks.song list; left_out : (string * string) list }

(* -- What a file is called. -- *)

let between = " - "

let parted name =
  let length = String.length between in
  let rec from at =
    if at + length > String.length name then None
    else if String.equal (String.sub name at length) between then
      Some (String.sub name 0 at, String.sub name (at + length) (String.length name - at - length))
    else from (at + 1) in
  from 0

let nobody = "Local Library"
let named name ~otherwise = if Json.is_blank name then otherwise else Json.stripped name

(* [way] leads from the folder to the file. *)
let artist_and_title way =
  let name = Filename.remove_extension (Filename.basename way) in
  let artist, title = match parted name, Filename.dirname way with
    | Some parts, _ -> parts
    | None, "." -> nobody, name
    | None, folder -> Filename.basename folder, name in
  named artist ~otherwise:nobody, named title ~otherwise:name

(* -- How long it is. -- *)

let patience = 6.0
let longest = 4.0 *. 60.0 *. 60.0

let seconds (run : Radio_search.Yt_dlp.run) path =
  let* said =
    run [ "-v"; "error"; "-show_entries"; "format=duration"; "-of"; "default=noprint_wrappers=1:nokey=1"; "--"; path ]
      ~seconds:patience in
  match float_of_string_opt (String.trim said) with
  | Some length when 0.0 < length && length < longest +. 1.0 -> Ok (Radio_search.Answers.rounded length)
  | Some _ | None -> Error "nobody can say how long it is"

(* -- The folder. -- *)

let song run root way =
  let path = Filename.concat root way in
  let* id = Radio_store.Signal.digest [ `String "radio-local-track-v1"; `String way ] in
  let* place = Result.bind (Track.of_string ("local:" ^ id)) Track.place in
  let* seconds = seconds run path in
  let artist, title = artist_and_title way in
  Tracks.song place
    { de_artist = artist; de_title = title; de_seconds = seconds; de_channel = None; de_tags = [ "local" ];
      de_isrc = None; de_album = None; de_year = None; de_file = Some path }

type found =
  | File of string
  | Unread of string * string

let rec files root folder =
  let entry name =
    let way = Filename.concat folder name in
    match (Unix.lstat (Filename.concat root way)).st_kind with
    | Unix.S_DIR -> files root way
    | Unix.S_REG -> if Option.is_some (Song.kind way) then [ File way ] else []
    | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> []
    | exception Unix.Unix_error (error, _, _) -> [ Unread (way, Unix.error_message error) ] in
  match Fs_compat.read_dir (Filename.concat root folder) with
  | names -> List.concat_map entry names
  | exception Sys_error reason -> [ Unread (folder, reason) ]

let scan run folder =
  match Unix.realpath folder with
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | root ->
    let add found = function
      | Unread (way, reason) -> { found with left_out = (way, reason) :: found.left_out }
      | File way ->
        (match song run root way with
         | Ok song -> { found with songs = song :: found.songs }
         | Error reason -> { found with left_out = (way, reason) :: found.left_out }) in
    let found = List.fold_left add { songs = []; left_out = [] } (files root "") in
    Ok { songs = List.rev found.songs; left_out = List.rev found.left_out }
