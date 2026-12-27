module Exit = Voice_transcription_exit
module Hints = Voice_transcription_hints
module Text = Radio_station.Text

open Result.Syntax

let of_unix = Eio_unix.Fd.of_unix ~close_unix:true

let nameless_file ~sw folder content =
  let path = Filename.temp_file ~temp_dir:folder "heard" "" in
  let file = of_unix ~sw (Unix.openfile path [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0) in
  Sys.remove path;
  Eio_unix.Fd.use_exn "write a recording" file (fun file ->
    let written = Unix.write_substring file content 0 (String.length content) in
    assert (written = String.length content);
    ignore (Unix.lseek file 0 Unix.SEEK_SET : int));
  file

let nameless ~sw folder content = match nameless_file ~sw folder content with
  | file -> Ok file
  | exception Unix.Unix_error (error, _, _) -> Error (`Not_begun (Unix.error_message error))
  | exception Sys_error reason -> Error (`Not_begun reason)

let piece_bytes = 64 * 1024

(* It reads to the end, so that the program is not held up. *)
let first most flow =
  let kept = Buffer.create piece_bytes and piece = Cstruct.create piece_bytes in
  let rec more () = match Eio.Flow.single_read flow piece with
    | got ->
      Buffer.add_string kept (Cstruct.to_string piece ~len:(Int.min got (most - Buffer.length kept)));
      more ()
    | exception End_of_file -> Buffer.contents kept in
  more ()

type ended = { status : Eio.Process.exit_status; said : string; why : string }

let longest_why = 200

(* The descriptors of a program: the recording, its answer, and where it says
   what went wrong. *)
let recording = 0
let answer = 1
let trouble = 2

(* [`Not_begun] is certain: the program has not seen the recording. *)
let run env ~folder ~seconds ~most ~why command content =
  let run () =
    Eio.Switch.run (fun sw ->
      let* content = nameless ~sw folder content in
      let said, into_said = Eio_unix.pipe sw and reason, into_reason = Eio_unix.pipe sw in
      let nowhere = of_unix ~sw (Unix.openfile "/dev/null" [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0) in
      let silent = if why = trouble then [] else [ trouble, nowhere, `Blocking ] in
      let fds =
        [ recording, content, `Blocking;
          answer, Eio_unix.Resource.fd into_said, `Blocking;
          why, Eio_unix.Resource.fd into_reason, `Blocking ]
        @ silent in
      match Eio_unix.Process.spawn_unix ~sw (Eio.Stdenv.process_mgr env) ~fds command with
      | exception Eio.Io (Eio.Process.E (Eio.Process.Executable_not_found _), _) ->
        Error (`Not_begun (List.hd command ^ " is not on this computer"))
      (* A file that is there and cannot be run. Eio fails with what the new
         process said when it could not become the program. *)
      | exception Failure reason ->
        Error (`Not_begun (Printf.sprintf "%s cannot be run (%s)" (List.hd command) reason))
      | program ->
        Eio.Resource.close into_said;
        Eio.Resource.close into_reason;
        let said, why = Eio.Fiber.pair (fun () -> first most said) (fun () -> first longest_why reason) in
        Ok { status = Eio.Process.await program; said; why }) in
  Eio.Time.with_timeout (Eio.Stdenv.clock env) seconds run

(* The first line of what a program said, when it can be shown. *)
let because program why =
  let line = List.hd (String.split_on_char '\n' why) in
  match Text.plain ~most:longest_why line with
  | Ok "" | Error _ -> program ^ " could not do it"
  | Ok line -> program ^ ": " ^ line

let too_long program seconds = Printf.sprintf "%s did not end within %.0f seconds" program seconds

(* Nobody waits for either program, and one that is stopped too early costs the
   episode. On a busy computer ffmpeg took some fifty times as long as its work
   (26 December 2026). *)
let patience = 600.
let seconds_in_a_minute = 60
let bytes_a_second = 6_000

let cut env ~folder ~ffmpeg ~minutes sound =
  let seconds = minutes * seconds_in_a_minute in
  let bits = string_of_int (bytes_a_second * 8) in
  let command =
    [ ffmpeg; "-nostdin"; "-hide_banner"; "-loglevel"; "error";
      "-protocol_whitelist"; "fd"; "-fd"; string_of_int recording; "-i"; "fd:";
      "-map"; "0:a:0"; "-t"; string_of_int seconds; "-ac"; "1"; "-ar"; "16000"; "-b:a"; bits;
      "-write_xing"; "0"; "-f"; "mp3"; "pipe:" ^ string_of_int answer ] in
  match run env ~folder ~seconds:patience ~most:(2 * seconds * bytes_a_second) ~why:trouble command sound with
  | Error `Timeout -> Error (too_long "ffmpeg" patience)
  | Error (`Not_begun reason) -> Error reason
  | Ok { status = `Exited 0; said = ""; _ } -> Error "there is no sound in the recording"
  | Ok { status = `Exited 0; said; _ } -> Ok said
  | Ok { status = `Exited _ | `Signaled _; why; _ } -> Error (because "ffmpeg" why)

type masc = { program : string; base_path : string; port : int option }

let status = 3
let most_transcript = 1024 * 1024

let text_of said =
  match Addon_records.Json.of_string said with
  | Error _ -> Error "masc voice-transcribe gave an answer that cannot be read"
  | Ok answer -> Json_decode_fields.required_string_field answer "text"

let transcribe env ~folder ~masc hints sound =
  let name = "masc voice-transcribe" in
  let each option = List.map (fun value -> Printf.sprintf "--%s=%s" option value) in
  let command =
    [ masc.program; "voice-transcribe" ]
    @ each "base-path" [ masc.base_path ]
    @ each "port" (List.map string_of_int (Option.to_list masc.port))
    @ each "language" (Hints.languages hints)
    @ each "name" (Hints.names hints)
    @ each "status-fd" [ string_of_int status ]
    @ [ "/dev/stdin" ] in
  match run env ~folder ~seconds:patience ~most:most_transcript ~why:status command sound with
  | Error (`Not_begun reason) -> Error (Exit.Not_sent, reason)
  | Error `Timeout -> Error (Exit.May_have_been_sent, too_long name patience)
  | Ok { status = `Exited 0; said; _ } -> Result.map_error (fun why -> Exit.May_have_been_sent, why) (text_of said)
  | Ok { status = `Exited status; why; _ } -> Error (Exit.of_status status, because name why)
  | Ok { status = `Signaled _; why; _ } -> Error (Exit.May_have_been_sent, because name why)
