module Clip = Radio_bulletins_clip
module Laws = Radio_bulletins_laws
module Mp3 = Radio_sounds.Mp3
module Program = Radio_outside.Program
module Reading = Radio_voices.Reading
module Spoken = Radio_reports.Spoken
module Voice = Radio_sounds.Voice
module Weather = Radio_reports.Weather

open Result.Syntax

type ending = { place : int; words : string; file : Voice.t; sound : string }

type t = { report : Weather.t; clip : Clip.t; lead : string; intro : string; endings : ending list }

type pace = { first : float; again : float }

let usual = { first = 60.; again = 15. }

(* -- Sounds. -- *)

(* 96 kbit/s. Every frame can be played without the one before it, so two files
   that are written one after the other are a file. *)
let bytes_in_a_second = 12_000
let intro_seconds = 30.

let in_frames =
  [ "-nostdin"; "-v"; "error"; "-i"; "-"; "-vn"; "-ar"; "44100"; "-ac"; "1"; "-b:a"; "96k"; "-reservoir"; "0";
    "-write_xing"; "0"; "-id3v2_version"; "0"; "-map_metadata"; "-1"; "-f"; "mp3"; "-" ]

let intro env ({ folder; ffmpeg; _ } : Reading.voices) file =
  let* ffmpeg = Option.to_result ~none:"there is no ffmpeg" ffmpeg in
  match Voice.read ~folder file ~most:Voice.most_bytes with
  | Error reason -> Error reason
  | Ok None -> Error "the recording is gone"
  | Ok (Some { content; _ }) ->
    let* made = Program.feed env ~words:content ffmpeg in_frames ~seconds:intro_seconds in
    if made = "" then Error "ffmpeg made an empty recording" else Ok made

let named digest =
  Option.to_result ~none:"a recording has no such name"
    (Voice.of_string ("weather-" ^ Digestif.SHA256.to_hex digest ^ ".mp3"))

let begun intro = Digestif.SHA256.(feed_string empty intro)
let whole intro ending = Digestif.SHA256.(get (feed_string intro ending))

(* -- What the program has written so far. -- *)

let shortest_ending = 7 * bytes_in_a_second
let longest_ending = 8 * bytes_in_a_second

let everybody = "0"

(* The program gives a file its name when it is whole. *)
let sound_of folder name =
  match In_channel.with_open_bin (Filename.concat folder (name ^ ".mp3")) In_channel.input_all with
  | sound -> Some sound
  | exception Sys_error _ -> None

(* The ending for everybody and those of the places, all of the same length. *)
let written folder ~intro places =
  match sound_of folder everybody with
  | Some closing when shortest_ending <= String.length closing && String.length closing < longest_ending ->
    let begun = begun intro in
    let ending ((reading : Weather.reading), words) =
      let place = reading.point.number in
      match sound_of folder (string_of_int place) with
      | Some sound when Int.equal (String.length sound) (String.length closing) ->
        Option.map (fun file -> { place; words; file; sound }) (Result.to_option (named (whole begun sound)))
      | Some _ | None -> None in
    Some (closing, List.filter_map ending places)
  | Some _ | None -> None

(* -- The recording for everybody. -- *)

let off_by = 0.1

let national ~folder report ~lead ~intro closing =
  let sound = intro ^ Option.value closing ~default:"" in
  let* file = named (Digestif.SHA256.digest_string sound) in
  let* seconds = Mp3.seconds ~live:false sound in
  if Float.abs (seconds -. (Float.of_int (String.length sound) /. Float.of_int bytes_in_a_second)) > off_by then
    Error "the weather is not as long as its file says"
  else
    let+ () = Voice.save ~folder file sound in
    let hour = Spoken.hour (Spoken.time report.Weather.observed) in
    { Clip.title = Printf.sprintf "전국 날씨 · 기상청 %s 관측" hour; file; seconds;
      words = (if Option.is_none closing then lead else lead ^ " " ^ Weather.closing report);
      from = Float.of_int report.observed; until = Float.of_int (Weather.expires report) }

(* -- From the first word to the last ending. -- *)

type news = Written of string | Over of (unit, string) result

let jobs report places =
  let of_place ((reading : Weather.reading), words) = string_of_int reading.point.number, `String words in
  Yojson.Safe.to_string (`Assoc ((everybody, `String (Weather.closing report)) :: List.map of_place places))

let milliseconds seconds = int_of_float (Float.max 0. seconds *. 1000.)

(* News can come in the moment in which the time is up. Then it counts, or it would be lost. *)
let within clock seconds wait =
  Eio.Fiber.first ~combine:(fun first later -> if Option.is_some first then first else later)
    (fun () -> Some (wait ()))
    (fun () -> Eio.Time.sleep clock seconds; None)

(* Says when to publish, and is done with the program or with those who want it. *)
let follow env ({ python; script; model } : Radio_voices.Machine.preset) ~ffmpeg ~folder ~words pace ~round ~seconds
    ~wanted ~warn share =
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
    let news = Eio.Stream.create max_int in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      let over =
        Program.follow env ~words python
          [ "-B"; script; "--model"; model; "--ffmpeg"; ffmpeg; "--output"; folder ] ~seconds
          (fun line -> Eio.Stream.add news (Written line)) in
      Eio.Stream.add news (Over over);
      `Stop_daemon);
    let began = Eio.Time.now clock in
    let waited () = Eio.Time.now clock -. began in
    let rec next ~shared ~more =
      if not (wanted ()) then Ok ()
      else
        let patience = if shared then pace.again else Float.min pace.again (Float.max 0. (pace.first -. waited ())) in
        match within clock patience (fun () -> Eio.Stream.take news) with
        | Some (Over (Ok ())) -> Ok ()
        | Some (Over (Error why)) -> warn why; Ok ()
        | Some (Written name) -> consider ~shared ~more:(if String.trim name = everybody then more else more + 1)
        | None -> consider ~shared ~more
    and consider ~shared ~more =
      if Laws.shares round (milliseconds pace.first) shared (milliseconds (waited ())) more then
        let* () = share () in
        next ~shared:true ~more:0
      else next ~shared ~more in
    next ~shared:false ~more:0)

let hour = 3600.

let record env reading limits ~endings pace report ~now ~wanted ~warn ~publish =
  let voices = Reading.voices reading in
  let lead = Weather.national report in
  let line : Reading.line =
    { speaker = "station"; words = lead; about = Printf.sprintf "kma-%d" report.Weather.observed; language = "ko";
      timing = Normal } in
  match Reading.read reading limits Recorded line ~wanted with
  | Withdrawn, _ -> Ok ()
  | Read _, _ when not (wanted ()) -> Ok ()
  | Unvoiced, failures ->
    Error (String.concat "; " (List.map (fun (failure : Reading.failure) -> failure.why) failures))
  | Read { file; seconds = _ }, _ ->
    let* intro = intro env voices file in
    let places = List.map (fun reading -> reading, Weather.local reading) (Weather.local_order report) in
    let made = ref None in
    (* With an ending as soon as there is one. After that only the places change. *)
    let clip closing = match !made, closing with
      | Some (_, clip), None | Some (true, clip), Some _ -> Ok clip
      | None, _ | Some (false, _), Some _ ->
        let+ clip = national ~folder:voices.folder report ~lead ~intro closing in
        made := Some (Option.is_some closing, clip);
        clip in
    let share find =
      if not (wanted ()) then Ok ()
      else
        let closing, endings = match find () with
          | Some (closing, endings) -> Some closing, endings
          | None -> None, [] in
        let+ clip = clip closing in
        if wanted () then publish { report; clip; lead; intro; endings } in
    let with_endings program ~ffmpeg ~seconds =
      Radio_voices.Master.in_a_folder (fun folder ->
        let written () =
          Fs_compat.Systhread_host.run ~label:"radio-weather-endings" (fun () -> written folder ~intro places) in
        let share () = share written in
        let* () =
          follow env program ~ffmpeg ~folder ~words:(jobs report places) pace ~round:(List.length report.cities)
            ~seconds ~wanted ~warn share in
        share ()) in
    let for_the_country () = share (Fun.const None) in
    let left = Float.of_int report.observed +. hour -. now () in
    match endings, voices.ffmpeg with
    | Some program, Some ffmpeg when left > 0. ->
      (match with_endings program ~ffmpeg ~seconds:left with
       | Ok () -> Ok ()
       | Error why -> warn why; for_the_country ())
    | (Some _ | None), (Some _ | None) -> for_the_country ()
