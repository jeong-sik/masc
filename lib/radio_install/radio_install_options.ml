open Cmdliner
open Result.Syntax

module Paths = Radio_install_paths

type location = {
  base_path : string;
  workspace : string;
  config_dir : string;
  installation : string;
}

type mode = Install | Dry_run | Publish of string
type presenter_review = Invitation | Patch

(* Only an upgrade can reproduce a pre-existing command without a review
   argument. All new commands name the output, including the default. *)
type review_argument = Legacy_invitation | Explicit of presenter_review

type runtime = {
  review : review_argument;
  python : string;
  masc_port : int;
  sources : string list;
  voices : string list;
  playback : string list;
  no_youtube : bool;
  installed : string list option;
}

type t = {
  location : location;
  mode : mode;
  keep_releases : int;
  patchbay_worker : string;
  programs : (string * string) list;
  station : string;
  data_dir : string option;
  station_socket : string option;
  embedded_clock : bool;
  local_channel : string option;
  steer : bool;
  review_to : string list;
  connect_guest : string list;
  replace_patch : bool;
  runtime : runtime;
}

type upgrade = {
  location : location;
  dry_run : bool;
  patchbay_worker : string;
  decide : string option;
  recording : string option;
}

type command = Print_preset | Help | Manual of t | Upgrade of upgrade

let companion = "masc-addon-worker"
let clock = "masc-radio-decide"
let recordings = "masc-radio-recording"
let default_retention = 3

let review_name = function
  | Invitation -> Radio_station.Wiring.review_output
  | Patch -> Radio_store.Script_verdict.output

let selected = function Legacy_invitation -> Invitation | Explicit mode -> mode
let presenter_review (options : t) = selected options.runtime.review

let optional check = function None -> Ok None | Some raw -> Result.map Option.some (check raw)
let argument name = function None -> [] | Some value -> ["--" ^ name; value]
let switch name enabled = if enabled then ["--" ^ name] else []

let slug name value =
  Result.map_error (fun reason -> name ^ " " ^ reason) (Radio_station.Text.slug value)

let port name n =
  if n < 1 || n > 65535 then Error (name ^ " must be an integer between 1 and 65535")
  else Ok n

let origin address =
  let raw = String.trim address in
  let invalid = Error "origin must be a bare https://host[:port] or loopback http://host[:port]" in
  if String.exists (function '\000' .. ' ' | '\127' | '\\' | '?' | '#' | '@' | '%' -> true | _ -> false) raw
  then invalid
  else
    let uri = Uri.of_string raw in
    let path = Uri.path uri in
    let authority = match Uri.scheme uri, Uri.host uri with
      | Some "https", Some host -> host <> ""
      | Some "http", Some host -> List.mem (String.lowercase_ascii host) ["localhost"; "127.0.0.1"; "::1"]
      | _ -> false in
    let valid_port = Option.fold ~none:true ~some:(fun n -> Result.is_ok (port "origin" n)) (Uri.port uri) in
    (* Uri.of_string accepts a valid prefix and discards an overflowing
       port. Require the whole origin to survive a round trip. *)
    let complete = String.equal (String.lowercase_ascii raw) (String.lowercase_ascii (Uri.to_string uri)) in
    if not (authority && valid_port && complete && Option.is_none (Uri.userinfo uri)) then invalid
    else match path with
      | "" -> Ok raw
      | "/" -> Ok (String.sub raw 0 (String.length raw - 1))
      | _ -> invalid

let location ~base ~name ~config =
  let* installation = slug "installation" name in
  let* base_path = Paths.base base in
  let* workspace = Paths.workspace ~base_path in
  let+ config_dir = Paths.config_dir ~workspace config in
  { base_path; workspace; config_dir; installation }

let station_text (options : t) = Paths.station options.data_dir

let option_arg name converter doc =
  Arg.(value & opt (some converter) None & info [name] ~doc)

let text_arg name doc = option_arg name Arg.string doc
let required_arg name converter doc =
  Arg.(required & opt (some converter) None & info [name] ~doc)

let toggle name doc = Arg.(value & flag & info [name] ~doc)
let strings name doc = Arg.(value & opt_all string [] & info [name] ~doc)
let default name converter initial doc =
  Arg.(value & opt converter initial & info [name] ~doc)

let base_path = required_arg "base-path" Arg.string "MASC workspace base path."
let installation = default "installation" Arg.string "radio" "Lane Add-on installation slug."
let patchbay_worker = default "patchbay-worker" Arg.string companion "MASC companion to copy into the package."
let decide = text_arg "decide" "Clock comparison executable built from this checkout."
let recording = text_arg "recording" "Recording selection executable built from this checkout."
let dry_run = toggle "dry-run" "Preview the publication without changing the installed station."

(* Each forwarded argument owns its spelling and validation. Defer file
   access until the installed station's identity and clock have been checked. *)
type setting = data_dir:string option -> (string list, string) result

let value_arg name converter doc validate =
  let emit raw ~data_dir:_ =
    let+ checked = optional validate raw in
    argument name checked in
  Term.(const emit $ option_arg name converter doc)

let path_arg name doc check = value_arg name Arg.string doc (check name)
let data_arg name doc = path_arg name doc Paths.data
let generator name doc = path_arg name doc Paths.generator
let port_arg name doc = value_arg name Arg.int doc (fun n -> Result.map string_of_int (port name n))
let flag_arg name doc =
  let emit enabled ~data_dir:_ = Ok (switch name enabled) in
  Term.(const emit $ toggle name doc)

let group (terms : setting Term.t list) =
  List.fold_right (fun term rest -> Term.(const List.cons $ term $ rest)) terms (Term.const [])

let expand ~data_dir settings =
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | check :: rest ->
      let* flags = check ~data_dir in
      collect (List.rev_append flags acc) rest in
  collect [] settings

let sources = group [
  data_arg "music-dir" "Local audio files.";
  data_arg "media-dir" "Media available for registration in the Keeper vault.";
  port_arg "web-port" "Embedded web receiver port.";
  port_arg "local-port" "Secondary loopback receiver port.";
  value_arg "origin" Arg.string "Public web origin." origin;
  path_arg "ffmpeg" "Media processing executable." (Paths.executable ~search:true);
]

let dialogue model =
  let+ route = Radio_station.Config.route [] "dialogue-model" (Otoml.TomlString model) in
  Radio_station.Config.route_name route

let voices = group [
  path_arg "elevenlabs-key-file" "Private ElevenLabs key file." (Paths.secret ~most:4096);
  value_arg "dialogue-model" Arg.string "Default runtime, ElevenLabs or Supertonic dialogue model." dialogue;
  flag_arg "dialogue-chime" "Play station chimes for late guest replies and long notices.";
  flag_arg "prepare-panel" "Invite a directly connected guest to prepare a recorded answer.";
  flag_arg "runtime-tts" "Enable MASC runtime speech fallback.";
  path_arg "voice-python" "Python executable for local Supertonic synthesis." (Paths.executable ~search:false);
  data_arg "voice-model-dir" "Local Supertonic model directory.";
]

let spotify =
  let name = "spotify-toml" in
  let emit path ~data_dir =
    let+ explicit = Paths.spotify ~data_dir path in
    argument name explicit in
  Term.(const emit $ text_arg name "Private Spotify client settings. Defaults to spotify.toml in the data directory.")

let playback = group [
  path_arg "apple-music-token-file" "Private MusicKit developer token file." (Paths.secret ~most:8192);
  spotify;
  value_arg "spotify-soloist" Arg.string "Private Spotify Soloist pairing directory." Paths.soloist;
  generator "image-gen" "Executable image generator.";
  generator "video-gen" "Executable video generator.";
  generator "music-gen" "Executable music generator.";
  flag_arg "local-audio" "Play the monitored channel on the host.";
]

type worker = {
  base : string;
  name : string;
  port : int;
  socket : string option;
  review : string option;
  data : string option;
  channel : string option;
  recording_binary : string option;
  clock_binary : string option;
  source_flags : setting list;
  voice_flags : setting list;
  playback_flags : setting list;
  disable_youtube : bool;
}

let worker =
  let make base name port socket review data channel recording_binary clock_binary source_flags voice_flags playback_flags
      disable_youtube =
    { base; name; port; socket; review; data; channel; recording_binary; clock_binary; source_flags; voice_flags; playback_flags;
      disable_youtube } in
  let server = required_arg "masc-port" Arg.int "Local MASC server port." in
  let socket = text_arg "station-socket" "Connect to an independently supervised station." in
  let review = text_arg "presenter-review"
      (Printf.sprintf "Use %s (default) or %s." (review_name Invitation) (review_name Patch)) in
  let data = text_arg "data-dir" "External station settings directory." in
  let channel = text_arg "local-channel" "Channel slug played on the local speaker." in
  let youtube = toggle "no-youtube" "Disable live YouTube search." in
  Term.(const make $ base_path $ installation $ server $ socket $ review $ data $ channel $ recording $ decide
        $ sources $ voices $ playback $ youtube)

let program name path =
  let check value =
    Paths.executable ~search:true name value
    |> Result.map_error (fun why -> why ^ ". Pass the one built from the commit you publish.") in
  let+ checked = optional check path in
  Option.map (fun source -> name, source) checked

let prepare (settings : worker) ~location ~mode ~keep_releases ~patchbay_worker ~python ~embedded_clock
    ~steer ~review_to ~connect_guest ~replace_patch ~installed =
  let* masc_port = port "masc-port" settings.port in
  let* local_channel = optional (slug "local-channel") settings.channel in
  let* review = match settings.review, installed with
    | None, Some _ -> Ok Legacy_invitation
    | None, None -> Ok (Explicit Invitation)
    | Some name, _ when String.equal name (review_name Invitation) -> Ok (Explicit Invitation)
    | Some name, _ when String.equal name (review_name Patch) -> Ok (Explicit Patch)
    | Some _, _ ->
      Radio_station.Table.error "presenter-review must be %s or %s" (review_name Invitation) (review_name Patch) in
  let* station_socket = optional Paths.socket settings.socket in
  let* data_dir = optional (Paths.data "data-dir") settings.data in
  let* () = match selected review, data_dir with
    | Patch, None -> Error (review_name Patch ^ " needs --data-dir with station.toml")
    | Patch, Some _ | Invitation, _ -> Ok () in
  let* station = Paths.station data_dir in
  let* python = match python with
    | Some path -> Paths.executable ~search:false "python" path
    | None -> Paths.executable ~search:true "python" "python3" in
  let* sources = expand ~data_dir settings.source_flags in
  let* voices = expand ~data_dir settings.voice_flags in
  let* playback = expand ~data_dir settings.playback_flags in
  let* decision = program clock settings.clock_binary in
  let* recording = program recordings settings.recording_binary in
  let programs = List.filter_map Fun.id [decision; recording] in
  let+ patchbay_worker = Paths.executable ~search:true companion patchbay_worker in
  let runtime = { review; python; masc_port; sources; voices; playback; no_youtube = settings.disable_youtube; installed } in
  { location; mode; keep_releases; patchbay_worker; programs; station; data_dir; station_socket;
    embedded_clock; local_channel; steer; review_to; connect_guest; replace_patch; runtime }

let manual =
  let make settings config python patchbay_worker embedded_clock steer review_to connect_guest
      replace_patch keep_releases publish dry_run =
    let* mode = match dry_run, publish with
      | true, Some _ -> Error "--publish and --dry-run are mutually exclusive"
      | true, None -> Ok Dry_run
      | false, None -> Ok Install
      | false, Some id -> Ok (Publish id) in
    if keep_releases < 1 then Error "keep-releases must be an integer >= 1"
    else if embedded_clock && Option.is_some settings.socket then
      Error "--station-socket and --embedded-clock are mutually exclusive"
    else if replace_patch && connect_guest <> [] then
      Error "--connect-guest needs the existing declaration and patch"
    else
      let* location = location ~base:settings.base ~name:settings.name ~config in
      let+ options = prepare settings ~location ~mode ~keep_releases ~patchbay_worker ~python
          ~embedded_clock ~steer ~review_to ~connect_guest ~replace_patch ~installed:None in
      Manual options in
  let config = text_arg "config-dir" "MASC config directory. Defaults to the workspace's config directory." in
  let python = text_arg "python" "Worker interpreter. Defaults to python3 on PATH." in
  let embedded = toggle "embedded-clock" "Return the clock from a stopped station service to MASC." in
  let steer = toggle "steer" "Route handovers and panel calls to active turns." in
  let reviews = strings "review-to" "Initial script review input. Repeat for another destination." in
  let guests = strings "connect-guest" "Attach a panelist to the existing patch. Repeat for another guest." in
  let replace = toggle "replace-patch" "Replace the existing station wiring." in
  let keep = default "keep-releases" Arg.int default_retention "Newest releases to retain per release folder." in
  let publish = text_arg "publish" "Publish the exact ID previewed by --dry-run." in
  Term.(const make $ worker $ config $ python $ patchbay_worker $ embedded $ steer $ reviews $ guests
        $ replace $ keep $ publish $ dry_run)

let upgrade_term =
  let make base name decide recording dry_run patchbay_worker =
    let+ location = location ~base ~name ~config:None in
    Upgrade { location; decide; recording; dry_run; patchbay_worker } in
  Term.(const make $ base_path $ installation $ decide $ recording $ dry_run $ patchbay_worker)

let installed_error = "The installed radio runs with an option that this installer does not know."

let evaluate ~installed ~name term args =
  let buf = Buffer.create 128 in
  let err = Format.formatter_of_buffer buf in
  let help = if installed then err else Format.std_formatter in
  let info = Cmd.info name ~doc:"Install the radio package or use --print-preset to display the station patch." in
  let argv = Array.of_list (name :: args) in
  match Cmd.eval_value ~help ~err ~catch:false ~argv (Cmd.v info term) with
  | Ok (`Ok value) -> Ok (Some value)
  | Ok (`Help | `Version) -> Ok None
  | Error _ when installed -> Error installed_error
  | Error _ ->
    Format.pp_print_flush err ();
    Error (String.trim (Buffer.contents buf))

let parse ~upgrade args =
  if List.mem "--print-preset" args then Ok Print_preset
  else
    let name, term = if upgrade then "radio-install upgrade", upgrade_term else "radio-install", manual in
    let* parsed = evaluate ~installed:false ~name term args in
    Option.value ~default:(Ok Help) parsed

let split_option word =
  match String.index_opt word '=' with
  | None -> word, None
  | Some at ->
    String.sub word 0 at, Some (String.sub word (at + 1) (String.length word - at - 1))

let installed_socket command =
  let invalid = Error "The live manifest names no unique absolute station socket." in
  let rec find found = function
    | [] -> Ok found
    | word :: tail ->
      match split_option word, tail with
      | ("--station-socket", Some address), rest
      | ("--station-socket", None), address :: rest ->
        if Option.is_some found || Filename.is_relative address || String.contains address '\000'
        then invalid
        else find (Some address) rest
      | ("--station-socket", None), [] -> invalid
      | _ -> find found tail in
  find None command

(* The launcher and package-relative companion are supplied by the checkout.
   The interpreter and every argument after the station boundary belong to
   the installation. Only complete option names can designate that boundary. *)
let station_arguments = function
  | [] -> Error "The installed radio has no worker command."
  | interpreter :: rest ->
    let rec find = function
      | [] -> Error "The installed radio command has no station options."
      | (key :: tail as args) ->
        let name, _ = split_option key in
        match name with
        | "--station-socket" | "--base-path" -> Ok (interpreter, args)
        | _ -> find tail in
    find rest

let check_upgrade ~installed ~planned =
  let* before = station_arguments installed in
  let* after = station_arguments planned in
  if before = after then Ok ()
  else Error "The upgrade would change the options of the installed radio."

let replacement name previous next =
  match previous, next with
  | None, _ -> Ok None
  | Some _, Some path -> Ok (Some path)
  | Some _, None ->
    Error (Printf.sprintf "The installed radio runs masc-radio-%s. Pass this build's with --%s." name name)

let for_upgrade (upgrade : upgrade) ~installed =
  let* socket = installed_socket installed in
  let* () = match socket with
    | None -> Ok ()
    | Some _ -> Error "Its station runs as a separate service, which MASC cannot move to a new package with it." in
  let* python, args = station_arguments installed in
  let* parsed = evaluate ~installed:true ~name:"radio-install" worker args in
  let* settings = Option.to_result ~none:installed_error parsed in
  let* actual = Paths.base settings.base in
  if not (String.equal actual upgrade.location.base_path && String.equal settings.name upgrade.location.installation)
  then Error "The installed radio names a different workspace or installation."
  else if Option.is_some settings.socket then
    Error "Its station runs as a separate service, which MASC cannot move to a new package with it."
  else
    let* clock_binary = replacement "decide" settings.clock_binary upgrade.decide in
    let* recording_binary = replacement "recording" settings.recording_binary upgrade.recording in
    prepare { settings with clock_binary; recording_binary }
      ~location:upgrade.location ~mode:Dry_run ~keep_releases:default_retention
      ~patchbay_worker:upgrade.patchbay_worker ~python:(Some python)
      ~embedded_clock:false ~steer:false ~review_to:[] ~connect_guest:[] ~replace_patch:false
      ~installed:(Some installed)

let worker_command (options : t) ~template =
  match template with
  | [] -> Error "The package template has no worker command."
  | _ :: launcher ->
    let { review; python; masc_port; sources; voices; playback; no_youtube; installed } = options.runtime in
    let home = options.location in
    let packaged name executable =
      if List.mem_assoc executable options.programs then argument name (Some ("./" ^ executable)) else [] in
    let review = match review with
      | Legacy_invitation -> []
      | Explicit mode -> ["--presenter-review"; review_name mode] in
    let planned = python :: launcher
      @ ["--patchbay-worker"; "./" ^ companion]
      @ argument "station-socket" options.station_socket
      @ ["--base-path"; home.base_path; "--masc-port"; string_of_int masc_port; "--installation"; home.installation]
      @ review @ argument "data-dir" options.data_dir @ sources
      @ packaged "decide" clock @ packaged "recording" recordings
      @ voices @ playback @ argument "local-channel" options.local_channel @ switch "no-youtube" no_youtube in
    let+ () = match installed with
      | None -> Ok ()
      | Some installed -> check_upgrade ~installed ~planned in
    planned
