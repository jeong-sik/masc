module Disk = Addon_records.Disk
module File = Process_output_capture.Checked_file
module Fs = Fs_compat
module Json = Addon_records.Json
module Options = Radio_install_options
module Paths = Radio_install_paths
module Process = Radio_install_process

open Result.Syntax

let protocol_value = Radio_worker.host_protocol
let protocol = Yojson.Safe.to_string protocol_value
let worker ~package = Filename.concat package Options.companion

(* The reader uses the compiled documents, even when started in a
   directory containing other files with the same names. *)
let weather_files = [
  "weather-bulletin.toml", Radio_data.Weather_bulletin.text;
  "weather-points.toml", Radio_data.Weather_points.text;
]

let weather_reply hashes : Yojson.Safe.t =
  `Assoc [ "radio_weather", `Int 1; "sha256", `Assoc hashes ]

let weather_protocol =
  let embedded (name, text) = name, `String Digestif.SHA256.(to_hex (digest_string text)) in
  Yojson.Safe.to_string (weather_reply (List.map embedded weather_files))

let packaged_weather ~package =
  let digest (name, _) =
    let path = Filename.concat package name in
    match Fs.sha256_owned_regular_file ~ownership_root:package path with
    | Ok (Some hash) -> Ok (name, `String hash)
    | Ok None -> Error ("Missing radio weather document: " ^ name)
    | Error reason -> Error (Fs.owned_regular_file_read_error_to_string reason) in
  let+ hashes = Masc_result_list.map digest weather_files in
  weather_reply hashes

type program = Clock | Recording | Companion

let name = function
  | Clock -> Options.clock
  | Recording -> Options.recordings
  | Companion -> Options.companion

let programs (options : Options.t) =
  let decider (key, path) =
    if String.equal key Options.clock then Ok (Clock, path)
    else if String.equal key Options.recordings then Ok (Recording, path)
    else Error ("Unknown radio program " ^ key) in
  let* deciders = Masc_result_list.map decider options.programs in
  match Json.repeated (List.map fst options.programs) with
  | Some key -> Error ("Duplicate radio program " ^ key)
  | None -> Ok (deciders @ [ Companion, options.patchbay_worker ])

let protect key work =
  match work () with
  | result -> result
  | exception Sys_error why -> Error (key ^ ": " ^ why)
  | exception Unix.Unix_error (error, operation, path) ->
    Error (Printf.sprintf "%s: %s %s: %s" key operation path (Unix.error_message error))

let same = Paths.same_version

(* The source may be a stable executable symlink. Copy the file it opens
   in bounded chunks, require its original extent, and give the copy
   execute permission only after the last write. *)
let copy ~package ~key path =
  let destination = Filename.concat package key in
  Fs.Systhread_host.run ~label:"copy-radio-program" (fun () ->
    let parent = Unix.lstat package in
    if parent.st_kind <> Unix.S_DIR || parent.st_uid <> Unix.geteuid () || parent.st_perm land 0o077 <> 0
    then Error "The radio staging directory must be private"
    else
      let before = Unix.stat path in
      if before.st_kind <> Unix.S_REG then Error (key ^ " must be an executable regular file")
      else (
        Unix.access path [ Unix.X_OK ];
        let fd = Unix.openfile destination [ Unix.O_CREAT; O_EXCL; O_WRONLY; O_CLOEXEC ] 0o600 in
        let written = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
          File.with_open ~expected_bytes:before.st_size path (fun input -> File.copy input (Disk.write_all fd));
          Unix.fchmod fd 0o700;
          Unix.fstat fd) in
        if not (same before (Unix.stat path)) then Error (key ^ " changed during copying")
        else Ok written))

let executable ~package program =
  let key = name program in
  Paths.generator key (Filename.concat package key)

type checked = { package : string; files : (program * Unix.stats) list; weather : Yojson.Safe.t }

let names checked = List.map (fun (program, _) -> name program) checked.files

let check ~package ~options =
  let* expected = programs options in
  let* files = Masc_result_list.map (fun (program, _) ->
    let+ path = executable ~package program in
    program, Unix.lstat path) expected in
  let+ weather = packaged_weather ~package in
  { package; files; weather }

let unchanged checked =
  let* () = Masc_result_list.iter (fun (program, written) ->
    let key = name program in
    protect key (fun () ->
      let* path = executable ~package:checked.package program in
      if same written (Unix.lstat path) then Ok () else Error (key ^ " changed during staging"))) checked.files in
  let* weather = packaged_weather ~package:checked.package in
  if Yojson.Safe.equal weather checked.weather then Ok ()
  else Error "Radio weather documents changed while checking the companion"

let with_checked checked work =
  let* () = unchanged checked in
  let reply = work () in
  let* () = unchanged checked in
  reply

let agrees expected bytes =
  match Json.of_string bytes with
  | Error _ -> false
  | Ok value ->
    Result.is_ok (Json.writable value) &&
    Yojson.Safe.equal (Yojson.Safe.sort expected) (Yojson.Safe.sort value)

let probe ~package program written args =
  let key = name program in
  let* path = executable ~package program in
  if not (same written (Unix.lstat path)) then Error (key ^ " changed before its protocol check")
  else
    let* status, answer, _ = Process.run ~cwd:package (path :: args)
      |> Result.map_error (fun why -> key ^ ": " ^ why) in
    if not (same written (Unix.lstat path)) then Error (key ^ " changed during its protocol check")
    else Ok (status, answer)

let decider ~source ~key ~path ~names run =
  let* expected = Json.of_string names in
  let* status, greeting = run [] in
  if status <> Unix.WEXITED 0 || not (agrees expected greeting) then
    Error (Printf.sprintf "%s names other keys than this package. Pass the one built from this commit: %s" key path)
  else
    let* status, reported = run [ "--source-id" ] in
    match status, Radio_install_source.reported_source (String.trim reported) with
    | Unix.WEXITED 0, Some (id, _) when String.equal source id -> Ok ()
    | WEXITED 0, Some (id, _) ->
      Error (Printf.sprintf "%s was built from radio source %s. Expected %s for %s" key id source path)
    | (WEXITED _ | WSIGNALED _ | WSTOPPED _), (None | Some _) ->
      Error (Printf.sprintf "%s does not report a valid radio source ID. Pass the one built from this commit: %s" key path)

let require ~key ~path run command protocol =
  let* status, answer = run [ command; "--protocol" ] in
  if status = Unix.WEXITED 0 && agrees protocol answer then Ok ()
  else Error (Printf.sprintf "Use a %s with the %s protocol: %s" key command path)

let stage ~source ~staging ~options =
  let* wanted = programs options in
  let* weather = packaged_weather ~package:staging in
  let carry (program, path) =
    let key = name program in
    protect key (fun () ->
      let* written = copy ~package:staging ~key path in
      let run = probe ~package:staging program written in
      let* () = match program with
        | Clock -> decider ~source ~key ~path ~names:Radio_clock_wire.names_line run
        | Recording -> decider ~source ~key ~path ~names:Radio_recording_wire.names_line run
        | Companion ->
          let need = require ~key ~path run in
          let* () = need "radio-patchbay" protocol_value in
          let* () = need "radio-daily" Radio_daily.protocol in
          let* () = need "radio-weather" weather in
          let* () = need "radio-receipts" Radio_web.Receipts.protocol in
          match options.station_socket with
          | None -> Ok ()
          | Some _ -> need "radio-controller" Radio_install_link.protocol in
      Ok (program, written)) in
  let* files = Masc_result_list.map carry wanted in
  let checked = { package = staging; files; weather } in
  (* A later program has also run in the package since the first probe. *)
  let+ () = unchanged checked in
  checked
