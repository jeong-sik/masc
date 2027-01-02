(* The part of radio-store-driver that addons/tests/test_radio_voices_in_ocaml.py
   asks. A server and programs of the test stand in for the voices. *)

module Config = Radio_station.Config
module Laws = Radio_voices_laws
module Master = Radio_voices.Master
module Mp3 = Radio_sounds.Mp3
module Reading = Radio_voices.Reading
module Tones = Radio_voices.Tones
module Voice = Radio_sounds.Voice

open Result.Syntax

let file path = In_channel.with_open_bin path In_channel.input_all

let field name = function
  | `Assoc fields -> Option.to_result ~none:("no " ^ name) (List.assoc_opt name fields)
  | _ -> Error "not an object"

let text name value =
  let* found = field name value in
  match found with `String text -> Ok text | _ -> Error (name ^ " is no text")

let maybe name value =
  let* found = field name value in
  match found with `Null -> Ok None | `String text -> Ok (Some text) | _ -> Error (name ^ " is no text")

let number name value =
  let* found = field name value in
  match found with
  | `Int number -> Ok (Float.of_int number)
  | `Float number -> Ok number
  | _ -> Error (name ^ " is no number")

(* -- What a line is. -- *)

let route = function
  | `List [ `String "eleven_flash_v2_5"; voice ] -> Ok (Config.Eleven_flash (Yojson.Safe.Util.to_string_option voice))
  | `List [ `String "eleven_v4_turbo"; voice ] -> Ok (Config.Eleven_turbo (Yojson.Safe.Util.to_string_option voice))
  | `List [ `String "runtime"; `Null ] -> Ok Config.Runtime
  | `List [ `String "supertonic"; voice ] -> Ok (Config.Supertonic (Yojson.Safe.Util.to_string_option voice))
  | _ -> Error "not a route"

let routes name value =
  let* found = field name value in
  match found with `List routes -> Masc_result_list.map route routes | _ -> Error (name ^ " are no routes")

let live = function
  | None -> Ok None
  | Some "eleven_flash_v2_5" -> Ok (Some Laws.C_flash)
  | Some "eleven_v4_turbo" -> Ok (Some Laws.C_turbo)
  | Some "runtime" -> Ok (Some Laws.C_masc)
  | Some "supertonic" -> Ok (Some Laws.C_preset)
  | Some _ -> Error "no such model"

let timing : string -> (Master.timing, string) result = function
  | "NORMAL" -> Ok Normal
  | "QUESTION" -> Ok Question
  | "REPLY" -> Ok Reply
  | "BACKCHANNEL" -> Ok Backchannel
  | "PICKUP" -> Ok Pickup
  | "CLOSING" -> Ok Closing
  | _ -> Error "no such timing"

let line value : (Reading.line, string) result =
  let* speaker = text "speaker" value in
  let* words = text "words" value in
  let* about = text "about" value in
  let* language = text "language" value in
  let* timing = Result.bind (text "timing" value) timing in
  Ok { Reading.speaker; words; about; language; timing }

let plan (voices : Reading.voices) (line : Reading.line) value =
  let* speech = field "speech" value in
  let* live = Result.bind (maybe "live" value) live in
  match speech with
  | `String "recorded" -> Ok Reading.Recorded
  | `String "station" ->
    let* directory = Option.to_result ~none:"missing local station" voices.local_directory in
    let+ station = Config.load (Filename.concat directory "station.toml") in
    Reading.plan (List.assoc_opt line.speaker station.speech) ~live line.timing
  | `Null -> Ok (Reading.plan None ~live line.timing)
  | speech ->
    let* models = routes "models" speech in
    let* backchannel_models = routes "short" speech in
    Ok (Reading.plan (Some { dialect = None; direction = None; models; backchannel_models }) ~live line.timing)

let limits value : (Reading.limits, string) result =
  let* first = number "first" value in
  let* whole = number "whole" value in
  Ok { Reading.service = { whole; first }; preset = whole; ffmpeg = whole }

(* -- Who stands in. -- *)

let write log line = Out_channel.with_open_gen [ Open_append; Open_creat ] 0o600 log (fun to_ ->
  output_string to_ (line ^ "\n"))

let written log = if Sys.file_exists log then List.length (String.split_on_char '\n' (file log)) - 1 else 0

(* The conversation of one line. A [null] is where the service says nothing more
   and does not hang up. *)
let connection log frames : Radio_voices.Dialogue.connect = fun ~url ~closed:_ talk ->
  match !frames with
  | `List said ->
    let left = ref said in
    let send message = match Yojson.Safe.from_string message with
      | `Assoc (("voices", voices) :: [ ("xi_api_key", `String key) ]) ->
        write log (Printf.sprintf "turbo %s %s" url key);
        write log ("says " ^ Yojson.Safe.to_string (`Assoc [ "voices", voices ]))
      | message -> write log ("says " ^ Yojson.Safe.to_string (Yojson.Safe.sort message)) in
    let hear () = match !left with
      | [] -> None
      | `String frame :: later -> left := later; Some frame
      | _ :: _ -> Eio.Fiber.await_cancel () in
    talk { send; hear }
  | _ -> Error "the service is closed"

let reader : Laws.reader -> string = function
  | R_paid -> "paid"
  | R_flash -> "flash"
  | R_turbo -> "turbo"
  | R_masc -> "masc"
  | R_preset -> "preset"
  | R_engine -> "engine"
  | R_system -> "system"

let failure ({ by; why; rest } : Reading.failure) =
  `Assoc
    [ "by", (match by with Some by -> `String (reader by) | None -> `Null); "why", `String why;
      "rest", (match rest with Some seconds -> `Int seconds | None -> `Null) ]

let outcome : Reading.outcome -> Yojson.Safe.t = function
  | Read { file; seconds } -> `List [ `String (file :> string); `Float seconds ]
  | Withdrawn -> `String "withdrawn"
  | Unvoiced -> `String "unvoiced"

(* Everybody whom the settings name. The service says these frames in a conversation. *)
let voices settings frames : (Reading.voices, string) result =
  let* folder = text "folder" settings in
  let* log = text "log" settings in
  let* names = maybe "names" settings in
  let* key_file = maybe "key" settings in
  let* address = text "address" settings in
  let* workspace = text "workspace" settings in
  let* model = text "model" settings in
  let* script = text "script" settings in
  let* masc = maybe "masc" settings in
  let* python = maybe "python" settings in
  let* say = maybe "say" settings in
  let+ ffmpeg = maybe "ffmpeg" settings in
  let local_directory = Yojson.Safe.Util.(to_string_option (member "local_directory" settings)) in
  { Reading.folder; say; ffmpeg; local_directory;
    numbers = (fun () -> Option.fold ~none:(Ok []) ~some:Reading.numbers names);
    eleven = {
      address; key_file; model = "eleven_multilingual_v2"; connect = connection log frames;
      dialogue_address = Radio_voices.Dialogue.address };
    masc = Option.map (fun program : Radio_voices.Machine.masc -> { program; workspace; port = 8935 }) masc;
    preset = Option.map (fun python : Radio_voices.Machine.preset -> { python; script; model }) python }

let read_line ~log ~frames reading value =
  let* line = line value in
  let* plan = plan (Reading.voices reading) line value in
  let* limits = limits value in
  let* most = number "until" value in
  let* said = field "frames" value in
  frames := said;
  let wanted () = Float.of_int (written log) < most in
  let read, failures = Reading.read reading limits plan line ~wanted in
  Ok (`List [ outcome read; `List (List.map failure failures) ])

let read_aloud env settings lines =
  let frames = ref `Null in
  let* log = text "log" settings in
  let* reading = Result.map (Reading.create env) (voices settings frames) in
  Result.map (fun all -> `List all) (Masc_result_list.map (read_line ~log ~frames reading) lines)

(* Whoever asked for a recording goes away while ffmpeg works on it. The folders
   of recordings are made in [folder], and deleted as in the server. *)
let cut_short env ~folder ~log ~ffmpeg =
  Filename.set_temp_dir_name folder;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
    let ended = ref "it did not end" in
    let make () =
      match Master.make env ~ffmpeg:(Some ffmpeg) ~seconds:60. Normal Refuse (Master.Mp3 (String.make 200 'x')) with
      | Ok (_ : string) -> ended := "made"
      | Error why -> ended := why
      | exception Eio.Cancel.Cancelled _ -> ended := "cancelled"
      | exception other -> ended := Printexc.to_string other in
    let rec goes_away () =
      if written log = 0 then (Eio.Time.sleep (Eio.Stdenv.clock env) 0.01; goes_away ()) in
    Eio.Fiber.first make goes_away;
    !ended)

(* -- Sounds without words. -- *)

let reply value = match value with
  | Ok value -> `Assoc [ "ok", value ]
  | Error reason -> `Assoc [ "refused", `String reason ]

let chime env ~folder ~ffmpeg question =
  let* { sound; seconds } = Tones.chime env ~ffmpeg in
  let* id = Tones.chime_id ~question in
  let* file = Tones.chime_file ~question in
  let+ () = Voice.save ~folder file sound in
  `List [ `String id; `String (file :> string); `Float seconds ]

let handover env ~folder ~ffmpeg lengths =
  let* sound = Tones.handover env ~ffmpeg in
  let cut length =
    let* seconds = match length with `Float seconds -> Ok seconds | _ -> Error "not a length" in
    let* sound, seconds = Mp3.beginning sound ~seconds in
    let+ file = Tones.keep_handover ~folder sound in
    `List [ `String (file :> string); `Float seconds ] in
  Result.map (fun all -> `List all) (Masc_result_list.map cut lengths)

let act db = function
  | `List [ `String "how long"; `Bool live; `String path ] ->
    Result.map (fun seconds -> `Float seconds) (Mp3.seconds ~live (file path))
  | `List [ `String "read aloud"; settings; `List lines ] ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          read_aloud env settings lines)))
  | `List [ `String "cut short"; `String folder; `String log; `String ffmpeg ] ->
    Ok (`String (Eio_main.run (fun env -> cut_short env ~folder ~log ~ffmpeg)))
  | `List [ `String "tones"; `String folder; `String ffmpeg; `String question; `List lengths ] ->
    Eio_main.run (fun env ->
      (* The parts of a list are not made in their order. *)
      let chime = chime env ~folder ~ffmpeg question in
      let handover = handover env ~folder ~ffmpeg lengths in
      Ok (`List [ reply chime; reply handover ]))
  | `List [ `String "is a handover"; `String folder; `String name ] ->
    let+ file = Option.to_result ~none:"no such name" (Voice.of_string name) in
    `Bool (Tones.is_handover ~folder file)
  | request -> Radio_call_requests.act db request
