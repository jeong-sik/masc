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

(* A reader identifies the documents compiled into its executable. The
   publisher independently hashes the files in the target package. *)
type bulletin = {
  command : string;
  field : string;
  version : int;
  documents : (string * string) list;
}

let weather = {
  command = "radio-weather"; field = "radio_weather"; version = 2;
  documents = [
    "weather-bulletin.toml", Radio_data.Weather_bulletin.text;
    "weather-points.toml", Radio_data.Weather_points.text;
  ];
}

let traffic = {
  command = "radio-traffic"; field = "radio_traffic"; version = 1;
  documents = [ "traffic-bulletin.toml", Radio_data.Traffic_bulletin.text ];
}

let news = {
  command = "radio-news"; field = "radio_news"; version = 2;
  documents = [ "news-sources.toml", Radio_data.News_sources.text ];
}

let discovery = {
  command = "radio-discover"; field = "radio_discover"; version = Radio_web.Discovery.version;
  documents = [ "public-search.toml", Radio_data.Public_search.text;
                "catalogue-search.toml", Radio_data.Catalogue_search.text ];
}

let bulletin_reply bulletin hashes : Yojson.Safe.t =
  `Assoc [ bulletin.field, `Int bulletin.version; "sha256", `Assoc hashes ]

let embedded_protocol bulletin =
  let embedded (name, text) = name, `String Digestif.SHA256.(to_hex (digest_string text)) in
  Yojson.Safe.to_string (bulletin_reply bulletin (List.map embedded bulletin.documents))

let weather_protocol = embedded_protocol weather
let traffic_protocol = embedded_protocol traffic
let news_protocol = embedded_protocol news
let discovery_protocol = embedded_protocol discovery

let packaged_reply ~package bulletin =
  let digest (name, _) =
    let path = Filename.concat package name in
    match Fs.sha256_owned_regular_file ~ownership_root:package path with
    | Ok (Some hash) -> Ok (name, `String hash)
    | Ok None -> Error ("Missing " ^ bulletin.command ^ " document: " ^ name)
    | Error reason -> Error (Fs.owned_regular_file_read_error_to_string reason) in
  let+ hashes = Masc_result_list.map digest bulletin.documents in
  bulletin_reply bulletin hashes

let packaged_bulletins ~package =
  Masc_result_list.map (fun bulletin ->
    let+ expected = packaged_reply ~package bulletin in
    bulletin, expected) [ weather; traffic; news; discovery ]

let check_documents ~package bulletins =
  Masc_result_list.iter (fun (bulletin, expected) ->
    let* actual = packaged_reply ~package bulletin in
    if Yojson.Safe.equal actual expected then Ok ()
    else Error (bulletin.command ^ " documents changed while checking the companion")) bulletins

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

type checked = {
  package : string;
  files : (program * Unix.stats) list;
  bulletins : (bulletin * Yojson.Safe.t) list;
}

let names checked = List.map (fun (program, _) -> name program) checked.files

let check ~package ~options =
  let* expected = programs options in
  let* files = Masc_result_list.map (fun (program, _) ->
    let+ path = executable ~package program in
    program, Unix.lstat path) expected in
  let+ bulletins = packaged_bulletins ~package in
  { package; files; bulletins }

let unchanged checked =
  let* () = Masc_result_list.iter (fun (program, written) ->
    let key = name program in
    protect key (fun () ->
      let* path = executable ~package:checked.package program in
      if same written (Unix.lstat path) then Ok () else Error (key ^ " changed during staging"))) checked.files in
  check_documents ~package:checked.package checked.bulletins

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

let decider ~source ~key ~path ~names ~arguments run =
  let* expected = Json.of_string names in
  let* status, greeting = run arguments in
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

let require ~key ~path ~package ~bulletins run command protocol =
  let* status, answer = run [ command; "--protocol" ] in
  (* A later probe cannot conceal a document swap by an earlier one. *)
  if status = Unix.WEXITED 0 && agrees protocol answer then check_documents ~package bulletins
  else Error (Printf.sprintf "Use a %s with the %s protocol: %s" key command path)

let stage ~source ~staging ~options =
  let* wanted = programs options in
  let* bulletins = packaged_bulletins ~package:staging in
  let carry (program, path) =
    let key = name program in
    protect key (fun () ->
      let* written = copy ~package:staging ~key path in
      let run = probe ~package:staging program written in
      let* () = match program with
        | Clock -> decider ~source ~key ~path ~names:Radio_clock_wire.song_names_line ~arguments:[ "--songs" ] run
        | Recording -> decider ~source ~key ~path ~names:Radio_recording_wire.names_line ~arguments:[] run
        | Companion ->
          let need = require ~key ~path ~package:staging ~bulletins run in
          let* () = need "radio-patchbay" protocol_value in
          let* () = need "radio-settings" Radio_station.Inspect.protocol in
          let* () = need "radio-daily" Radio_daily.protocol in
          let* () = need "radio-local-voice" Radio_voices.Local.protocol in
          let* () = need "radio-audience" Radio_web.Audience.protocol in
          let* () = Masc_result_list.iter (fun (bulletin, expected) ->
            need bulletin.command expected) bulletins in
          let* () = need "radio-archive" Radio_web.Archive.protocol in
          let* () = need "radio-research" Radio_search.Desk.protocol in
          let* () = need "radio-library" Radio_sounds.Library.protocol in
          match options.station_socket with
          | None -> Ok ()
          | Some _ -> need "radio-controller" Radio_install_link.protocol in
      Ok (program, written)) in
  let* files = Masc_result_list.map carry wanted in
  let checked = { package = staging; files; bulletins } in
  (* A later program has also run in the package since the first probe. *)
  let+ () = unchanged checked in
  checked
