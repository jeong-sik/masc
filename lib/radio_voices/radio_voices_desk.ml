module Config = Radio_station.Config
module Eleven = Radio_voices_eleven
module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Laws = Radio_voices_laws
module Machine = Radio_voices_machine
module Master = Radio_voices_master
module Reading = Radio_voices_reading
module Station = Radio_station.Desk
module Table = Radio_station.Table
module Text = Radio_station.Text
module Voice = Radio_sounds.Voice

open Result.Syntax

type heard = Pending | Ready of { sound : string; seconds : float } | Failed of string
type preview = { id : string; mutable heard : heard }

type source = {
  path : string;
  on_air : Config.t -> (Config.t, Station.problem) result;
  load_numbers : unit -> ((string * string) list, string) result;
  most_bytes : int;
}

type t = {
  env : Eio_unix.Stdenv.base;
  sw : Eio.Switch.t;
  studio : Reading.t;
  live : Laws.choice option;
  source : source;
  mutable preview : preview option;
}

let create env ~sw studio ~live ~station ~on_air ~most_bytes =
  let source = { path = station; on_air = (fun config -> Station.internal (on_air config));
                 load_numbers = (Reading.voices studio).numbers; most_bytes } in
  { env; sw; studio; live; source; preview = None }

(* -- What is asked. -- *)

type wanted = { route : Otoml.t; words : string; allow_paid : bool; short : bool }

type page_action =
  | Status
  | Save of { revision : string; speaker : string; profile : Otoml.t }

type request =
  | Page of page_action
  | Health
  | Preview of { revision : string; speaker : string; wanted : wanted }
  | Preview_result of string

let longest_preview = 80

let request asked =
  let* asked = Table.of_json asked in
  let* asked = Table.table "the request" asked in
  let only keys = Table.only ("action" :: keys) asked in
  let there key = Option.to_result ~none:("the request has no " ^ key) (Table.find asked key) in
  let about_a_speaker () =
    let* revision = Table.required Text.sha256 asked "revision" in
    let+ speaker = Table.required Text.handle asked "speaker" in
    revision, speaker in
  let* action = Table.required Result.ok asked "action" in
  match action with
  | "status" ->
    let+ () = only [] in
    Page Status
  | "health" ->
    let+ () = only [] in
    Health
  | "save" ->
    let* () = only [ "revision"; "speaker"; "profile" ] in
    let* revision, speaker = about_a_speaker () in
    let+ profile = there "profile" in
    Page (Save { revision; speaker; profile })
  | "preview" ->
    let* () = only [ "revision"; "speaker"; "route"; "text"; "allow_paid"; "backchannel" ] in
    let* revision, speaker = about_a_speaker () in
    let* route = there "route" in
    let* words = Table.required (Text.spoken ~most:longest_preview) asked "text" in
    let* allow_paid = Table.flag asked "allow_paid" in
    let+ short = Table.flag asked "backchannel" in
    Preview { revision; speaker; wanted = { route; words; allow_paid; short } }
  | "preview_result" ->
    let* () = only [ "preview_id" ] in
    let+ id = Table.required Text.sha256 asked "preview_id" in
    Preview_result id
  | _ -> Error "the action must be status, health, save, preview or preview_result"

let edit = function
  | Page Status | Health | Preview_result _ -> Radio_worker_laws.No_edit
  | Page (Save _) -> Radio_worker_laws.Save
  | Preview _ -> Radio_worker_laws.Preview

let reads_only request = Radio_worker_laws.after_edit (edit request) = Radio_worker_laws.Reads_only

(* -- Equipment facts, without the renderer or its private files. -- *)

type equipment = {
  default_model : Config.route option;
  local_running : string list;
  supertonic : bool;
  presets : string list;
  runtime : bool;
  elevenlabs_key : bool;
}

type page = { action : page_action; equipment : equipment }

let parse_equipment fields =
  let* () = Fields.only
      [ "default_model"; "local_running"; "supertonic"; "presets"; "runtime"; "elevenlabs_key" ] fields in
  let builtin name = Config.route [] "default_model" (Otoml.TomlString name) in
  let default key = function
    | `Null -> Ok None
    | value ->
      let* name = Fields.as_text key value in
      Result.map Option.some (builtin name) in
  let local name =
    let* name = Text.slug name in
    if Result.is_ok (builtin name) then Error "a built-in model cannot be a local engine" else Ok name in
  let names check key =
    let read key value = Result.bind (Fields.as_text key value) check in
    let* names = Fields.need (Fields.as_list read) key fields in
    match Json.repeated names with
    | Some _ -> Fields.refused key "a list of distinct names"
    | None -> Ok (List.sort String.compare names) in
  let* default_model = Fields.need default "default_model" fields in
  let* local_running = names local "local_running" in
  let* supertonic = Fields.need Fields.as_choice "supertonic" fields in
  let* presets = names Text.supertonic_voice "presets" in
  let* runtime = Fields.need Fields.as_choice "runtime" fields in
  let+ elevenlabs_key = Fields.need Fields.as_choice "elevenlabs_key" fields in
  { default_model; local_running; supertonic; presets; runtime; elevenlabs_key }

let page ~equipment:reported asked =
  let* request = request asked in
  match request with
  | Page action ->
    let+ equipment = Fields.as_object parse_equipment "equipment" reported
        |> Result.map_error (fun _ -> "invalid voice equipment") in
    { action; equipment }
  | Health | Preview _ | Preview_result _ -> Error "the voice page accepts only status and save"

let page_edit page = edit (Page page.action)

(* -- The station and the numbers at one moment. -- *)

type now = { text : string; station : Config.t; numbers : (string * string) list; revision : string }

let with_text source numbers text =
  let* config = Station.internal (Config.of_toml text) in
  let* station = source.on_air config in
  let numbered = List.map (fun (name, number) -> name, `String number) numbers in
  let values = [ `String "voice-desk-v1"; `String (Station.revision text); `Assoc numbered ] in
  let+ revision = Station.internal (Json.digest_of_values values) in
  { text; station; numbers; revision }

let aliases source =
  match source.load_numbers () with
  | Error _ -> Error (Station.Invalid "Check the format and permissions of voices.json before editing")
  | Ok entries ->
    match Json.repeated (List.map fst entries) with
    | Some _ -> Error (Station.Invalid "Choose distinct names for voice mappings in voices.json")
    | None -> Ok (List.sort (fun (a, _) (b, _) -> String.compare a b) entries)

let now source =
  let* text = Station.internal (Station.read source.path) in
  let* numbers = aliases source in
  with_text source numbers text

(* -- Who speaks. -- *)

let once names =
  List.rev (List.fold_left (fun seen name -> if List.mem name seen then seen else name :: seen) [] names)

let groups (station : Config.t) =
  [ "host", Config.all_hosts station;
    "panel", Config.all_panelists station;
    "standby", station.standby_hosts;
    "newsroom", station.newsroom ]

let speakers (station : Config.t) = once (List.concat_map snd (groups station) @ List.map fst station.speech)

let text value = `String value

let route_json route : Yojson.Safe.t =
  let voice = Option.map (fun voice -> "voice", text voice) (Config.route_voice route) in
  `Assoc (("model", text (Config.route_name route)) :: Option.to_list voice)

(* As the table in the file, so the page can send it back. *)
let profile (speech : Config.speech) : Yojson.Safe.t =
  let said key = Option.map (fun value -> key, text value) in
  let routes key = function [] -> None | routes -> Some (key, `List (List.map route_json routes)) in
  `Assoc (List.filter_map Fun.id
    [ said "dialect" speech.dialect; said "direction" speech.direction; routes "models" speech.models;
      routes "backchannel_models" speech.backchannel_models ])

let speaker_json (station : Config.t) name : Yojson.Safe.t =
  let roles = List.filter_map (fun (role, names) -> if List.mem name names then Some (text role) else None)
    (groups station) in
  `Assoc
    [ "speaker", text name; "label", text (Option.value (List.assoc_opt name station.credits) ~default:name);
      "roles", `List roles;
      "profile", Option.fold ~none:(`Assoc []) ~some:profile (List.assoc_opt name station.speech) ]

(* -- Which voices there are. -- *)

let may_charge : Config.route -> bool = function
  | Eleven_flash _ | Eleven_turbo _ | Runtime -> true
  | Supertonic _ | Local _ -> false

(* The presets are files of the model. *)
let presets (preset : Machine.preset) =
  let folder = Filename.concat preset.model "voice_styles" in
  let name file =
    let* name = Option.to_result ~none:"no preset" (Filename.chop_suffix_opt ~suffix:".json" file) in
    let* name = Text.supertonic_voice name in
    match Unix.lstat (Filename.concat folder file) with
    | { st_kind = S_REG; _ } -> Ok name
    | { st_kind = S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK; _ } -> Error "no file"
    | exception Unix.Unix_error (reason, _, _) -> Error (Unix.error_message reason) in
  match Sys.readdir folder with
  | files -> List.sort String.compare (List.filter_map (fun file -> Result.to_option (name file)) (Array.to_list files))
  | exception Sys_error _ -> []

let native_equipment t =
  let voices = Reading.voices t.studio in
  { default_model = Option.map Reading.route_of t.live;
    local_running = []; (* Reading does not run the station's local engines. *)
    supertonic = Option.is_some voices.ffmpeg && Option.is_some voices.preset;
    presets = Option.fold ~none:[] ~some:presets voices.preset;
    runtime = Option.is_some voices.masc;
    elevenlabs_key = Eleven.has_key voices.eleven }

let model_json model label ~available ~charge ~required ~by_speaker voices : Yojson.Safe.t =
  `Assoc
    [ "model", text model; "label", text label; "available", `Bool available;
      "may_charge", `Bool charge; "voice_required", `Bool required; "speaker_mapping", `Bool by_speaker;
      "voices", `List (List.map (fun (id, label) -> `Assoc [ "id", text id; "label", text label ]) voices) ]

let models equipment { station; numbers; _ } =
  let same names = List.map (fun name -> name, name) names in
  let named = same (List.filter_map (fun (name, _) -> Result.to_option (Text.handle name)) numbers) in
  let eleven = named <> [] && equipment.elevenlabs_key in
  let own (model, (engine : Config.voice_engine)) =
    model_json model engine.label ~available:(List.mem model equipment.local_running)
      ~charge:false ~required:true ~by_speaker:false engine.voices in
  let builtin (route : Config.route) label ~available voices =
    let by_speaker = match route with
      | Eleven_flash _ | Eleven_turbo _ -> true
      | Runtime | Supertonic _ | Local _ -> false in
    model_json (Config.route_name route) label ~available ~charge:(may_charge route) ~required:false ~by_speaker voices in
  List.map own station.local_voices
  @ [ builtin (Supertonic None) "Supertonic" ~available:(equipment.supertonic && equipment.presets <> [])
        (same equipment.presets);
      builtin Runtime "MASC Runtime" ~available:equipment.runtime [];
      builtin (Eleven_flash None) "ElevenLabs Flash" ~available:eleven named;
      builtin (Eleven_turbo None) "ElevenLabs Turbo" ~available:eleven named ]

let bounded source ~fits answer =
  let* written =
    Station.internal
      (Result.map_error Json.describe (Json.dumps ~sort_keys:false ~separators:Spaced ~allow_nan:false answer)) in
  if String.length written <= source.most_bytes && fits answer then Ok answer
  else Error (Station.Invalid "the voices of this station do not fit in one answer")

let status source equipment ~fits now =
  let* () =
    if List.for_all (fun model -> List.mem_assoc model now.station.local_voices) equipment.local_running
    then Ok () else Error (Station.Private "the running engines do not match the station's settings") in
  let live = Option.map (fun model -> text (Config.route_name model)) equipment.default_model in
  bounded source ~fits
    (`Assoc
      [ "revision", text now.revision; "language", text now.station.language;
        "default_model", Option.value live ~default:`Null;
        "speakers", `List (List.map (speaker_json now.station) (speakers now.station));
        "models", `List (models equipment now) ])

(* -- Changing how somebody speaks. -- *)

let still now revision = if String.equal now.revision revision then Ok () else Error Station.stale

let known now speaker =
  if List.mem speaker (speakers now.station) then Ok () else Error (speaker ^ " does not speak on this station")

(* The voice service would refuse a voice without a number, and every line with it. *)
let numbered now speaker (route : Config.route) = match route with
  | Eleven_flash voice | Eleven_turbo voice ->
    let name = Option.value voice ~default:speaker in
    if List.mem_assoc name now.numbers then Ok () else Error (name ^ " has no voice at ElevenLabs")
  | Runtime | Supertonic _ | Local _ -> Ok ()

let for_speaker source ~revision ~speaker =
  let* now = now source in
  let* () = Station.input (still now revision) in
  let+ () = Station.input (known now speaker) in
  now

let save source equipment writes ~fits ~revision ~speaker profile =
  let* now = for_speaker source ~revision ~speaker in
  let* speech = Station.input (Config.speech now.station.local_voices "the profile" profile) in
  let* () = Station.input (Masc_result_list.iter (numbered now speaker) (speech.models @ speech.backchannel_models)) in
  (* The general editor can extend an inline table. The voice desk only
     supports separate speaker tables, including on the first save. *)
  let separate text =
    if Radio_station.Edit.speaker_section text speaker then Ok ()
    else Error (Station.Invalid "Use a separate participants.speech table for this speaker before editing") in
  let* () = match List.assoc_opt speaker now.station.speech with
    | Some old when old <> speech -> separate now.text
    | Some _ | None -> Ok () in
  let* text = Station.internal (Radio_station.Edit.speaker now.text speaker speech) in
  let* () = if String.equal text now.text then Ok () else separate text in
  let* after = with_text source now.numbers text in
  (* An answer that is too large is refused before anything is written. *)
  let* answer = status source equipment ~fits after in
  let unchanged () =
    let* numbers = aliases source in
    if numbers = now.numbers then Ok () else Error (Station.Invalid Station.stale) in
  let* () = unchanged () in
  let+ () = Radio_station.Edit.save ~guard:unchanged (Some writes) source.path ~was:now.text text in
  answer

let run_page source ~fits writes { equipment; action } =
  match action with
  | Status ->
    let* before = now source in
    status source equipment ~fits before
  | Save { revision; speaker; profile } -> save source equipment writes ~fits ~revision ~speaker profile

let perform_page ~station ~on_air ~numbers ~most_bytes ~fits writes page =
  let source = { path = station; on_air; load_numbers = numbers; most_bytes } in
  run_page source ~fits writes page

(* -- Hearing a voice. -- *)

let kept_seconds = 300.

(* Its answer has the recording in base64, four characters for three bytes, and
   is itself a part of the worker's answer. *)
let largest_recording = 320 * 1024
let largest_heard t = min largest_recording (t.source.most_bytes / 4 * 3)

(* The numbers are those that the operator saw, whatever the file says by now. *)
let read_aloud t now route (line : Reading.line) =
  Master.in_a_folder (fun folder ->
    let reading = Reading.create t.env { (Reading.voices t.studio) with folder; numbers = (fun () -> Ok now.numbers) } in
    match Reading.read reading (Reading.limits now.station) (Own [ route ]) line ~wanted:(Fun.const true) with
    | (Withdrawn | Unvoiced), failures ->
      Error (String.concat "; " (List.map (fun (failure : Reading.failure) -> failure.why) failures))
    | Read { file; seconds }, _ ->
      (match Voice.read ~folder file ~most:(largest_heard t) with
       | Ok (Some { content; _ }) -> Ok (Ready { sound = content; seconds })
       | Ok None -> Error "the recording is gone"
       | Error reason -> Error reason))

(* A preview must not end the station, whatever happens to it. What an exception
   says can have a number or a key in it. *)
let hear t now route line = match read_aloud t now route line with
  | Ok heard -> heard
  | Error why -> Failed why
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> Failed ("unexpected " ^ Printexc.exn_slot_name error)

let preview t writes ~fits ~revision ~speaker { route; words; allow_paid; short } =
  let* now = for_speaker t.source ~revision ~speaker in
  let* route = Station.input (Config.route now.station.local_voices "the voice" route) in
  let* () = Station.input (numbered now speaker route) in
  let* () =
    if may_charge route && not allow_paid
    then Error (Station.Invalid "this voice can cost money, which nobody allowed") else Ok () in
  let* () = match t.preview with
    | Some { heard = Pending; _ } -> Error (Station.Invalid "another line is being read")
    | Some { heard = Ready _ | Failed _; _ } | None -> Ok () in
  let line : Reading.line =
    { speaker; words; about = ""; language = now.station.language; timing = if short then Backchannel else Reply } in
  let preview = { id = Random_id.hex ~bytes:32; heard = Pending } in
  let receipt = `Assoc [ "preview_id", text preview.id; "state", text "pending" ] in
  let* () = if fits receipt then Ok () else Error (Station.Invalid "the preview id does not fit in one answer") in
  Addon_records.Writes.perform (Some writes) (fun ~fsync:_ ->
    t.preview <- Some preview;
    Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
      preview.heard <- hear t now route line;
      Eio.Time.sleep (Eio.Stdenv.clock t.env) kept_seconds;
      (* Another one may have taken its place. *)
      if Option.fold ~none:false ~some:(( == ) preview) t.preview then t.preview <- None;
      `Stop_daemon);
    Ok receipt)

let preview_result t id = match t.preview with
  | Some preview when String.equal preview.id id ->
    Ok (`Assoc (match preview.heard with
      | Pending -> [ "state", text "pending" ]
      | Ready { sound; seconds } ->
        [ "state", text "ready"; "audio_base64", text (Base64.encode_string sound); "seconds", `Float seconds ]
      | Failed why -> [ "state", text "failed"; "message", text ("Nothing was read: " ^ why) ]))
  | Some _ | None -> Error "there is no such preview, or not any more"

let perform ~fits t writes = function
  | Health -> bounded t.source ~fits (Reading.health t.studio)
  | Page action -> run_page t.source ~fits writes { action; equipment = native_equipment t }
  | Preview { revision; speaker; wanted } -> preview t writes ~fits ~revision ~speaker wanted
  | Preview_result id -> Station.input (preview_result t id)

let answer ?(fits = Fun.const true) t writes request =
  Result.map_error Station.diagnostic (perform ~fits t writes request)
