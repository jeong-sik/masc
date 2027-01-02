(* A single private exchange at startup or on an operator reload. The station
   supplies the paths. A tool call cannot name files or a probe program. *)
open Cmdliner
open Result.Syntax

module Database = Radio_store.Database
module Library = Radio_sounds.Library

let install ~state library =
  let* db = Database.resume ~state in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
      Database.transaction db (fun writer ->
          Library.install writer library ~at:(Unix.gettimeofday ())))

let report (inputs : Library.inputs) failure =
  let source, path, reason = match failure with
    | Library.Song_list why -> "song_list", inputs.seed_file, why
    | Library.Music_folder why -> "music_folder", inputs.music_dir, why in
  (* A path can contain line breaks or non-UTF-8 bytes. Keep the report
     on one priority-tagged line without obscuring ordinary Unicode. *)
  let string text = `String (if String.is_valid_utf_8 text then text else String.escaped text) in
  let file = Option.fold ~none:`Null ~some:string path in
  let notice = `Assoc [ "input", `String source; "path", file; "reason", string reason ] in
  prerr_endline ("<3>" ^ Yojson.Safe.to_string notice)

let exchange env ~state inputs =
  let output = Eio.Stdenv.stdout env in
  let send name value =
    let line = Yojson.Safe.to_string (`Assoc [ name, value ]) in
    Eio.Flow.copy_string (line ^ "\n") output in
  (* Measure before taking any database lock. The owner checks the other
     settings before it commits this exact batch. EOF discards the batch. *)
  match Library.prepare inputs with
  | Error failure ->
    report inputs failure;
    send "refused" (`String "library");
    1
  | Ok library ->
    let input = Eio.Buf_read.of_flow ~max_size:4096 (Eio.Stdenv.stdin env) in
    send "prepared" (`Assoc [ "seeded_tracks", `Int (Library.seeded library);
                              "local_tracks", `Int (Library.local library);
                              "skipped", `Int (Library.skipped library) ]);
    match Eio.Buf_read.line input with
    | exception (End_of_file | Eio.Buf_read.Buffer_limit_exceeded) -> 1
    | line ->
      match Addon_records.Json.of_string line with
      | Ok (`Assoc [ "install", `Bool true ]) ->
        (match install ~state library with
         | Ok () -> send "installed" (`Bool true); 0
         | Error _ -> prerr_endline "<3>Could not install the station catalogue"; 1)
      | Ok _ | Error _ -> 1

let run state seed_file music_dir probe =
  Eio_main.run (fun env ->
      let ffprobe = match probe with
        | None -> (fun _ ~seconds:_ -> Error "No file probe is available")
        | Some path -> Radio_outside.Program.run env path in
      exchange env ~state { Library.seed_file; music_dir; ffprobe })

let command =
  let state = Arg.(required & opt (some dir) None & info [ "state" ] ~doc:"Existing station state directory.") in
  let path name doc = Arg.(value & opt (some string) None & info [ name ] ~docv:"PATH" ~doc) in
  let library = path "seed-file" "Optional list of operator-supplied songs." in
  let music = path "music-dir" "Station music directory." in
  let probe = path "ffprobe" "The station's file probe." in
  Cmd.v (Cmd.info "radio-library" ~doc:"Prepare the station catalogue and install it on confirmation.")
    Term.(const run $ state $ library $ music $ probe)

let main = function
  | [ "--protocol" ] -> print_endline (Yojson.Safe.to_string Library.protocol); 0
  | arguments -> Cmd.eval' ~argv:(Array.of_list ("radio-library" :: arguments)) command
