module Folder = Radio_sounds_folder
module Seed = Radio_store.Seed
module Tracks = Radio_store.Tracks

open Result.Syntax

let protocol : Yojson.Safe.t = `Assoc [ "radio_library", `Int 1 ]

type inputs = {
  seed_file : string option;
  music_dir : string option;
  ffprobe : Radio_search.Yt_dlp.run;
}

type t = { seeds : Seed.batch; files : Tracks.song list; omitted : int }
let seeded t = Seed.count t.seeds
let local t = List.length t.files
let skipped t = Seed.skipped t.seeds + t.omitted

let files inputs =
  match inputs.music_dir with
  | None -> Ok ([], 0)
  | Some folder ->
    match Fs_compat.exact_path_kind ~follow:false folder with
    | Exact_missing -> Ok ([], 0)
    | Exact_kind (Unix.S_DIR | Unix.S_LNK) ->
      (* [scan] resolves the operator's root exactly once and uses
         lstat for entries below it. A broken root link must fail. *)
      let* found = Folder.scan inputs.ffprobe folder in
      (match List.assoc_opt "" found.left_out with
       | Some why -> Error why
       | None -> Ok (found.songs, List.length found.left_out))
    | Exact_unknown | Exact_kind (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK) ->
      Error "the music folder is not a readable directory"

let prepare inputs =
  let at_input kind path reason =
    match path with
    | None -> Printf.sprintf "%s (%S)" kind reason
    | Some path -> Printf.sprintf "%s %S (%S)" kind path reason in
  let* seeds = Result.map_error (at_input "Station song list" inputs.seed_file) (Seed.read inputs.seed_file) in
  let+ files, omitted = Result.map_error (at_input "Station music folder" inputs.music_dir) (files inputs) in
  { seeds; files; omitted }

let install writer t ~at =
  let* () = Seed.install writer t.seeds ~at in
  let store song = Result.map ignore (Tracks.add writer song ~by:(Some "local-scan") ~at) in
  Masc_result_list.iter store t.files
