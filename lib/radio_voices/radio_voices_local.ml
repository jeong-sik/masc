(* The station owns the route. The already running model receives a single
   line over its private Unix socket. No words travel in command arguments. *)
module Config = Radio_station.Config
module Flow = Eio.Flow
module Json = Addon_records.Json
module Table = Radio_station.Table
module Text = Radio_station.Text
module Time = Eio.Time

open Result.Syntax

let protocol = `Assoc [ "radio_local_voice", `Int 1 ]

(* local_voice.serve_request reads one bounded JSON request, and sends
   two big-endian unsigned words followed by little-endian mono samples. *)
let maximum_request = 16 * 1024
let maximum_seconds = 120

let socket directory model =
  let root = Filename.concat "/tmp" ("masc-radio-" ^ string_of_int (Unix.geteuid ())) in
  let* directory =
    try Ok (Unix.realpath directory)
    with Unix.Unix_error _ -> Error "Cannot open the station directory" in
  let+ digest = Json.digest_of_values [ `String "radio-tts-v1"; `String directory; `String model ] in
  Filename.concat root (String.sub digest 0 32 ^ ".sock")

let private_entry kind path =
  let info = Unix.lstat path in
  if info.st_kind = kind && info.st_uid = Unix.geteuid () && info.st_perm land 0o077 = 0
  then Ok (info.st_dev, info.st_ino)
  else Error "Expected a private local voice endpoint"

let endpoint path =
  let* parent = private_entry Unix.S_DIR (Filename.dirname path) in
  let+ socket = private_entry Unix.S_SOCK path in
  parent, socket

let running ~directory ~model (engine : Config.voice_engine) =
  let probe () =
    let* path = socket directory model in
    let* before = endpoint path in
    let lock = Filename.chop_extension path ^ ".lock" in
    let* initial = private_entry Unix.S_REG lock in
    let voices = List.map (fun name -> `String name) (List.sort String.compare (List.map fst engine.voices)) in
    let* stamp = Json.digest_of_values [ `String engine.version; `List voices ] in
    let root = Filename.dirname lock in
    match Fs_compat.load_owned_regular_file_prefix ~ownership_root:root ~max_bytes:(String.length stamp) lock with
    | Ok (Some read) when not read.truncated && String.equal read.content stamp ->
      let held = Fs_compat_internal.Stage_flock.is_path_exclusively_flocked lock in
      let* final = private_entry Unix.S_REG lock in
      let+ after = endpoint path in
      held && initial = final && before = after
    | Ok _ | Error _ -> Ok false in
  try Result.value ~default:false (probe ())
  with Unix.Unix_error _ -> false

let receive socket size =
  let buffer = Cstruct.create size in
  Flow.read_exact socket buffer;
  Cstruct.to_string buffer

let wave rate pcm =
  let size = String.length pcm in
  let header = Bytes.create 44 in
  let token at name = Bytes.blit_string name 0 header at 4 in
  let number at value = Bytes.set_int32_le header at (Int32.of_int value) in
  let short at value = Bytes.set_uint16_le header at value in
  token 0 "RIFF"; number 4 (36 + size); token 8 "WAVE";
  token 12 "fmt "; number 16 16; short 20 1; short 22 1;
  number 24 rate; number 28 (rate * 2); short 32 2; short 34 16;
  token 36 "data"; number 40 size;
  Bytes.to_string header ^ pcm

let response socket =
  let header = receive socket 8 in
  let number offset = Int32.to_int (String.get_int32_be header offset) in
  let rate = number 0 and size = number 4 in
  if rate < 8000 || rate > 48000 || size <= 0 || size mod 2 <> 0 || size > rate * 2 * maximum_seconds
  then Error "Invalid local voice response size or sample rate"
  else
    let pcm = receive socket size in
    match Flow.single_read socket (Cstruct.create 1) with
    | exception End_of_file -> Ok (wave rate pcm)
    | _ -> Error "Unexpected data after local voice response"

let exchange env path request sw =
  let* before = endpoint path in
  let socket = Eio.Net.connect ~sw (Eio.Stdenv.net env) (`Unix path) in
  let* after = endpoint path in
  if before <> after then Error "The local voice endpoint changed while connecting"
  else (
    let size = Bytes.create 4 in
    Bytes.set_int32_be size 0 (Int32.of_int (String.length request));
    Flow.copy_string (Bytes.to_string size ^ request) socket;
    response socket)

let render env ~directory ~route ~language ~words =
  match (route : Config.route) with
  | Runtime | Eleven_turbo _ | Eleven_flash _ | Supertonic _ -> Error "Expected a registered local model"
  | Local { model; voice; version; timeout_seconds } ->
    let* path = socket directory model in
    let* language = Text.plain ~most:32 language in
    let* words = Text.spoken ~most:maximum_request words in
    let clock = Eio.Stdenv.mono_clock env in
    (* Like time.monotonic on the model host, count seconds from the
       system monotonic origin. A queued line must expire at the server too. *)
    let now () = Int64.to_float (Mtime.to_uint64_ns (Time.Mono.now clock)) /. 1e9 in
    let seconds = Float.of_int timeout_seconds in
    let deadline = now () +. seconds in
    let request = Yojson.Safe.to_string
        (`Assoc [ "model", `String model; "voice", `String voice; "version", `String version;
                  "text", `String words; "language", `String language; "deadline", `Float deadline ]) in
    if String.length request > maximum_request then Error "Local voice request too long"
    else
      let expired = Error "Local voice request timed out" in
      let remaining = deadline -. now () in
      if remaining <= 0. then expired
      else
        let allowance = Time.Timeout.seconds clock remaining in
        match Time.Timeout.run_exn allowance (fun () -> Eio.Switch.run (exchange env path request)) with
        | exception Time.Timeout -> expired
        | exception End_of_file -> Error "Incomplete local voice response"
        | exception (Eio.Io _ | Unix.Unix_error _) -> Error "Local voice endpoint unavailable"
        | result -> if now () >= deadline then expired else result

let command env ~directory input =
  let* json = Json.of_string input in
  let* document = Table.of_json json in
  let* fields = Table.table "local voice" document in
  let* () = Table.only [ "route"; "version"; "text"; "language" ] fields in
  let* route = Option.to_result ~none:"Missing local voice" (Table.find fields "route") in
  let* expected = Table.required Text.handle fields "version" in
  let* words = Table.required Result.ok fields "text" in
  let* language = Table.required Result.ok fields "language" in
  let* station = Config.load (Filename.concat directory "station.toml") in
  let* route = Config.route station.local_voices "local voice" route in
  match route with
  | Local { version; _ } when String.equal expected version ->
    render env ~directory ~route ~language ~words
  | Local _ | Runtime | Eleven_turbo _ | Eleven_flash _ | Supertonic _ ->
    Error "Local voice registration changed"
