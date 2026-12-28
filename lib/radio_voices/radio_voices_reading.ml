module Config = Radio_station.Config
module Eleven = Radio_voices_eleven
module Json = Addon_records.Json
module Laws = Radio_voices_laws
module Machine = Radio_voices_machine
module Master = Radio_voices_master
module Voice = Radio_sounds.Voice

open Result.Syntax

type voices = {
  folder : string;
  numbers : unit -> ((string * string) list, string) result;
  eleven : Eleven.t;
  masc : Machine.masc option;
  preset : Machine.preset option;
  say : string option;
  ffmpeg : string option;
}

type plan = Recorded | Live of Laws.choice | Own of Config.route list

type line = { speaker : string; words : string; about : string; language : string; timing : Master.timing }
type limits = { service : Eleven.patience; preset : float; ffmpeg : float }

type outcome = Read of { file : Voice.t; seconds : float } | Withdrawn | Unvoiced
type failure = { by : Laws.reader option; why : string; rest : int option }

(* The speaker, the service and the voice's name in the station's settings. One
   speaker can have several voices of a service, and one of them can be in trouble
   by itself. *)
type resting = string * Laws.reader * string option

type t = { env : Eio_unix.Stdenv.base; voices : voices; rests : (resting, float) Hashtbl.t }

let create env voices = { env; voices; rests = Hashtbl.create 16 }
let voices t = t.voices

let limits (station : Config.t) = {
  service = {
    whole = Float.of_int station.tts_http_timeout_seconds;
    first = Float.of_int station.dialogue_first_audio_timeout_seconds };
  preset = Float.of_int station.local_tts_timeout_seconds;
  ffmpeg = Float.of_int station.ffmpeg_encode_timeout_seconds }

let plan (speech : Config.speech option) ~live timing =
  let own, short = match speech with
    | Some { models; backchannel_models; _ } -> models, backchannel_models
    | None -> [], [] in
  match own, live with
  | _ :: _, _ when timing = Master.Backchannel && short <> [] -> Own short
  | _ :: _, _ -> Own own
  | [], Some live -> Live live
  | [], None -> Own []

(* -- The voice service's numbers. -- *)

let largest_names = 256 * 1024
let shortest_number = 10
let longest_number = 48

let is_number text =
  shortest_number <= String.length text && String.length text <= longest_number
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' -> true | _ -> false) text

let numbers path =
  let* text = Radio_station.File.read path ~most:largest_names in
  match Option.map Json.of_string text with
  | None -> Ok []
  | Some (Ok (`Assoc named)) ->
    let number = function
      | name, `String text when is_number (String.trim text) -> Some (String.trim name, String.trim text)
      | _, (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) -> None in
    Ok (List.filter_map number named)
  | Some (Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _)) -> Error (path ^ " has no names")
  | Some (Error reason) -> Error reason

(* -- One voice for one line. -- *)

type candidate = {
  reader : Laws.reader;
  voice : string option;  (** Its name in the station's settings. *)
  number : (string, string) result;  (** Its number at the voice service. *)
  threads : int option;
  care : Master.care;
  timing : Master.timing;
  file : Voice.t;
}

let or_null = function Some text -> `String text | None -> `Null

let file digest =
  let* digest = digest in
  Option.to_result ~none:"a recording has no such name" (Voice.of_string (digest ^ ".mp3"))

let recorded_file (line : line) =
  file (Json.digest_of_values
    [ `String "radio-voice-v3"; `String line.speaker; `String line.about; `String line.language; `String line.words ])

let live_file route (line : line) ~about =
  file (Json.digest_of_values
    [ `String "radio-dialogue-v1"; `String (Config.route_name route); `String (Master.filter line.timing);
      `String line.speaker; `String about; `String line.words; `String line.language ])

(* Two voices of one speaker must not share a recording. *)
let own_about ~preset ~voice ~version (line : line) =
  Json.digest_of_values
    [ `String "radio-speaker-plan"; or_null preset; voice; or_null version; `String line.about ]

(* The number that the first of these names has. *)
let number numbers names =
  let* numbers = numbers in
  Option.to_result ~none:"there is no number for this voice"
    (List.find_map (fun name -> List.assoc_opt name numbers) names)

(* A model on this machine competes with the station itself for its processors. *)
let few_threads = 2

let shared numbers (line : line) ~care ~timing ~threads file reader =
  let number = number numbers [ line.speaker; "default"; "station" ] in
  { reader; voice = None; number; threads; care; timing; file }

let route_of : Laws.choice -> Config.route = function
  | C_flash -> Eleven_flash None
  | C_turbo -> Eleven_turbo None
  | C_masc -> Runtime
  | C_preset -> Supertonic None

let own numbers (line : line) route =
  let candidate reader ?voice ?(number = Error "this is no voice of the service") ?threads about =
    let* about = about in
    let+ file = live_file route line ~about in
    { reader; voice; number; threads; care = Master.Refuse; timing = line.timing; file } in
  let paid reader voice =
    let number = number numbers [ Option.value voice ~default:line.speaker ] in
    let voices = `List [ or_null voice; or_null (Result.to_option number) ] in
    candidate reader ?voice ~number (own_about line ~preset:None ~voice:voices ~version:None) in
  match (route : Config.route) with
  | Eleven_flash voice -> paid Laws.R_flash voice
  | Eleven_turbo voice -> paid Laws.R_turbo voice
  | Runtime -> candidate R_masc (own_about line ~preset:None ~voice:`Null ~version:None)
  | Supertonic voice ->
    candidate R_preset ?voice ~threads:few_threads
      (own_about line ~preset:voice ~voice:(or_null voice) ~version:None)
  | Local { voice; version; _ } ->
    candidate R_engine ~voice (own_about line ~preset:None ~voice:(`String voice) ~version:(Some version))

let candidates numbers plan (line : line) =
  match plan with
  | Recorded ->
    let+ file = recorded_file line in
    List.map (shared numbers line ~care:Master.Play_as_it_is ~timing:Master.Normal ~threads:None file)
      (Laws.by_default None)
  | Own routes -> Masc_result_list.map (own numbers line) routes
  | Live choice ->
    let* about, threads = match choice with
      | C_preset ->
        let+ about = own_about line ~preset:None ~voice:`Null ~version:None in
        about, Some few_threads
      | C_flash | C_turbo | C_masc -> Ok (line.about, None) in
    let+ file = live_file (route_of choice) line ~about in
    List.map (shared numbers line ~care:Master.Refuse ~timing:line.timing ~threads file)
      (Laws.by_default (Some choice))

(* -- Asking it. -- *)

let missing what = Error (Laws.N_line, what)

let with_number candidate act = match candidate.number with
  | Ok number -> act number
  | Error why -> missing why

(* Without ffmpeg a sound of another kind is of no use. *)
let with_ffmpeg t act = match t.voices.ffmpeg with
  | Some (_ : string) -> act ()
  | None -> missing "there is no ffmpeg"

let here result = Result.map_error (fun reason -> Laws.N_here, reason) result

(* What MASC gives to a listener who waits is checked like what a service gives. *)
let whole care sound = match (care : Master.care) with
  | Play_as_it_is | Convert -> Ok sound
  | Refuse -> Result.map (fun (_ : float) -> sound) (Radio_sounds.Mp3.seconds ~live:false sound)

let ask t limits (line : line) candidate =
  let clock = Eio.Stdenv.clock t.env and eleven = t.voices.eleven in
  let master care sound =
    here (Master.make t.env ~ffmpeg:t.voices.ffmpeg ~seconds:limits.ffmpeg candidate.timing care sound) in
  let heard sound = let* sound = sound in master candidate.care (Mp3 sound) in
  let { speaker; words; language; _ } : line = line in
  match candidate.reader with
  | R_paid ->
    heard (with_number candidate (fun voice -> Eleven.recorded eleven clock limits.service ~voice ~language words))
  | R_flash ->
    heard (with_number candidate (fun voice -> Eleven.flash eleven clock limits.service ~voice ~language words))
  | R_turbo -> heard (with_number candidate (fun voice -> Eleven.turbo eleven clock limits.service ~voice words))
  | R_masc ->
    (match t.voices.masc with
     | None -> missing "there is no masc"
     | Some masc ->
       let sound = Result.bind (Machine.masc t.env masc ~speaker words) (whole candidate.care) in
       heard (Result.map_error (fun reason -> Laws.N_program, reason) sound))
  | R_preset ->
    (match t.voices.preset with
     | None -> missing "there is no preset voice"
     | Some preset ->
       with_ffmpeg t (fun () ->
         let* style = match candidate.voice with
           | Some style -> Ok style
           | None -> here (Machine.style speaker) in
         let seconds = limits.preset and threads = candidate.threads in
         let* sound = here (Machine.preset t.env preset ~seconds ~threads ~style ~language words) in
         master Convert (Wav sound)))
  | R_engine -> missing "this station has no speech model of its own"
  | R_system ->
    (match t.voices.say with
     | None -> missing "this is no Mac"
     | Some say ->
       with_ffmpeg t (fun () ->
         let* sound = here (Machine.system t.env ~say ~language words) in
         master Convert (Aiff sound)))

(* -- The recording. -- *)

let bytes_per_second = 12_000.
let shortest_guess = 2.
let longest_guess = 180.

(* An MP3 file that the station cannot read still has about 96 kbit/s. *)
let seconds sound = match Radio_sounds.Mp3.seconds ~live:false sound with
  | Ok seconds -> seconds
  | Error (_ : string) ->
    Float.max shortest_guess (Float.min longest_guess (Float.of_int (String.length sound) /. bytes_per_second))

let kept t file = match Voice.look ~folder:t.voices.folder file with
  | Ok (Some _) -> true
  | Ok None | Error _ -> false

(* Old recordings are deleted by their time, and this one is in use again. *)
let use_again t file =
  (try Unix.utimes (Filename.concat t.voices.folder (file : Voice.t :> string)) 0. 0. with Unix.Unix_error _ -> ());
  match Voice.read ~folder:t.voices.folder file ~most:Voice.most_bytes with
  | Ok (Some { content; _ }) -> Ok content
  | Ok None -> Error (Laws.N_here, "the recording is gone")
  | Error reason -> Error (Laws.N_here, reason)

(* -- Whose turn it is. -- *)

let shortest_rest = 10
let longest_rest = 600
let usual_rest = 120
let rest_of_a_program = 60

let resting (line : line) { reader; voice; _ } : resting = line.speaker, reader, voice

let rests t line candidate =
  match Hashtbl.find_opt t.rests (resting line candidate) with
  | Some until -> Eio.Time.now (Eio.Stdenv.clock t.env) < until
  | None -> false

let give_rest t line candidate trouble =
  let rest = Laws.rest shortest_rest longest_rest usual_rest rest_of_a_program trouble in
  Option.iter (fun seconds ->
    Hashtbl.replace t.rests (resting line candidate)
      (Eio.Time.now (Eio.Stdenv.clock t.env) +. Float.of_int seconds)) rest;
  rest

(* Decide once, after permission, whether an attempt needs the reader.
   A damaged copy can require a new call even though the file exists. *)
type 'a source = Disk_result of 'a | Needs_reader of (unit -> 'a)

let try_voices t line ~wanted ~withdrawn ~unvoiced source all =
  let waiting (candidate, choice) = match Lazy.force choice with
    | Disk_result _ -> false
    | Needs_reader _ -> rests t line candidate in
  let rec go failures left =
    let* permitted = wanted () in
    match Laws.next permitted waiting left with
    | T_withdrawn -> Ok (withdrawn, List.rev failures)
    | T_nobody -> Ok (unvoiced, List.rev failures)
    | T_reads ((candidate, choice), later) ->
      let result = match Lazy.force choice with
        | Disk_result result -> result
        | Needs_reader read -> read () in
      (match result with
       | Ok result -> Ok (result, List.rev failures)
       | Error (trouble, why) ->
         let rest = give_rest t line candidate trouble in
         go ({ by = Some candidate.reader; why; rest } :: failures) later) in
  go [] (List.map (fun candidate -> candidate, lazy (source candidate)) all)

let read_checked t limits plan line ~wanted =
  let read candidate =
    let heard sound = Read { file = candidate.file; seconds = seconds sound } in
    if kept t candidate.file then Disk_result (Result.map heard (use_again t candidate.file))
    else Needs_reader (fun () ->
        let* sound = ask t limits line candidate in
        let+ () = here (Voice.save ~folder:t.voices.folder candidate.file sound) in
        heard sound) in
  match candidates (t.voices.numbers ()) plan line with
  | Ok all -> try_voices t line ~wanted ~withdrawn:Withdrawn ~unvoiced:Unvoiced read all
  | Error why -> Ok (Unvoiced, [ { by = None; why; rest = None } ])

type never = |

let read t limits plan line ~wanted =
  let check () : (bool, never) result = Ok (wanted ()) in
  match read_checked t limits plan line ~wanted:check with
  | Ok answer -> answer
  | Error _ -> .

(* -- A script that must survive a wait for a voice. -- *)

type role = Laws.role = Announcer | Solo | Dialogue

type preparation = {
  studio : t;
  role : role;
  line : line;
  profile : Config.speech option;
  routing : plan;
  bindings : string option list;
  choices : candidate list;
  budget : limits;
}

type take = {
  preparation : preparation;
  name : Voice.t;
  duration : float;
  measured : Fs_compat.owned_regular_file_snapshot;
}

type capture = Captured of take | Abandoned | No_voice

let profile (station : Config.t) role speaker =
  match role with
  | Announcer -> None
  | Solo | Dialogue -> List.assoc_opt speaker station.speech

(* Resolve the exact candidates once. A name that no reader uses
   cannot invalidate a recording. The selected names must still be
   readable for the final check, even when the TOML did not change. *)
let resolve t routing line =
  let numbers = t.voices.numbers () in
  let* readers = candidates numbers routing line in
  let paid = List.filter (fun c -> Laws.numbered c.reader) readers in
  let* () = if List.is_empty paid then Ok () else Result.map ignore numbers in
  let bindings = List.map (fun c -> Result.to_option c.number) paid in
  Ok (bindings, readers)

let prepare studio (station : Config.t) ~role ~live ~speaker ~words ~about ~timing =
  let profile = profile station role speaker in
  let personal = Option.fold ~none:false ~some:(fun (p : Config.speech) -> p.models <> []) profile in
  let routing = match Laws.route personal (role = Dialogue) live with
    | Personal -> plan profile ~live:None timing
    | Conversation model -> Live model
    | Ordinary -> Recorded in
  let line = { speaker; words; about; timing; language = station.language } in
  let* bindings, readers = resolve studio routing line in
  let name candidate =
    (* Even the shared voice plan must not reuse a previous number's
       audio. Keep the actual numbers out of the file name. *)
    let+ file = file (Json.digest_of_values [
        `String "radio-approved-voice-v1"; `String (candidate.file : Voice.t :> string);
        `List (List.map or_null bindings) ]) in
    { candidate with file } in
  let+ choices = Masc_result_list.map name readers in
  { studio; role; line; profile; routing; bindings; choices; budget = limits station }

let selected p (station : Config.t) =
  let language = String.equal p.line.language station.language in
  let same = p.profile = profile station p.role p.line.speaker in
  let+ bindings, _ = resolve p.studio p.routing p.line in
  Laws.selected language same (bindings = p.bindings)

let valid take station =
  let p = take.preparation in
  let* current = selected p station in
  let+ present = Voice.look ~folder:p.studio.voices.folder take.name in
  Laws.audible current (present = Some take.measured)

let line_of take = take.preparation.line
let sound take = take.name, take.duration

(* A queued voice needs a measured end. Nothing is saved on the
   strength of a provider's success status or its byte count. *)
let measure audio = Radio_sounds.Mp3.seconds ~live:false audio

let sample p candidate =
  let folder = p.studio.voices.folder in
  let fresh () =
    let* audio = ask p.studio p.budget p.line candidate in
    let+ duration = here (measure audio) in
    `Heard (candidate.file, audio, duration) in
  match Voice.read ~folder candidate.file ~most:Voice.most_bytes with
  | Error reason -> Disk_result (Error (Laws.N_here, reason))
  | Ok None -> Needs_reader fresh
  | Ok (Some { content; _ }) ->
    match measure content with
    | Ok duration -> Disk_result (Ok (`Heard (candidate.file, content, duration)))
    | Error _ -> Needs_reader fresh

let capture p ~current =
  let wanted () =
    let* now = current () in
    match now with None -> Ok false | Some station -> selected p station in
  let* result, errors =
    try_voices p.studio p.line ~wanted ~withdrawn:`Gone ~unvoiced:`Silent (sample p) p.choices in
  match result with
  | `Gone -> Ok (Abandoned, errors)
  | `Silent -> Ok (No_voice, errors)
  | `Heard (name, audio, duration) ->
    let* keep = wanted () in
    if not keep then Ok (Abandoned, errors)
    else
      let+ measured = Voice.install ~folder:p.studio.voices.folder name audio in
      Captured { preparation = p; name; duration; measured }, errors
