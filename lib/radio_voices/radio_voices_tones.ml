module Json = Addon_records.Json
module Mp3 = Radio_sounds.Mp3
module Program = Radio_outside.Program
module Voice = Radio_sounds.Voice

open Result.Syntax

type t = { sound : string; seconds : float }

(* -- Notes, as ffmpeg calculates them. -- *)

(** A bell: a tone with a little of its second and third overtone. *)
type note = { at : float; hertz : float; loud : float; fades : float }

let bell { at; hertz; loud; fades } =
  let since = Printf.sprintf "(t-%.3f)" at in
  let wave turns = Printf.sprintf "sin(%d*PI*%.2f*%s)" turns hertz since in
  Printf.sprintf "if(gte(t,%.3f),%.3f*exp(-%.2f*%s)*(%s+0.28*%s+0.08*%s),0)" at loud fades since (wave 2) (wave 4)
    (wave 6)

let together notes = String.concat "+" notes

let g3, b3, d4, a3 = 196.00, 246.94, 293.66, 220.00
let f_sharp4, g4, a4, b4, d5 = 369.99, 392.00, 440.00, 493.88, 587.33

let render env ffmpeg ~within notes ~lasts ~filters ~container =
  let* sound =
    Program.run env ffmpeg ~seconds:within
      ([ "-nostdin"; "-v"; "error"; "-f"; "lavfi"; "-i"; Printf.sprintf "aevalsrc='%s':s=44100:d=%d" notes lasts ]
       @ filters @ [ "-c:a"; "libmp3lame"; "-b:a"; "128k" ] @ container @ [ "-f"; "mp3"; "pipe:1" ]) in
  let+ seconds = Mp3.seconds ~live:true sound in
  { sound; seconds }

(* -- Before an answer. -- *)

let chime_seconds = 3
let chime_limit = 5.

let chime_notes =
  [ { at = 0.36; hertz = g4; loud = 0.18; fades = 3.5 };
    { at = 0.72; hertz = b4; loud = 0.19; fades = 3.25 };
    { at = 1.08; hertz = d5; loud = 0.22; fades = 2.25 } ]

let chime env ~ffmpeg =
  render env ffmpeg ~within:chime_limit (together (List.map bell chime_notes)) ~lasts:chime_seconds
    ~filters:[ "-af"; "afade=t=out:st=2.7:d=0.3" ] ~container:[]

let chime_id ~question = Json.digest_of_values [ `String "radio-dialogue-chime-v1"; `String question ]

let named name = Option.to_result ~none:"a recording has no such name" (Voice.of_string (name ^ ".mp3"))
let chime_file ~question = Result.bind (chime_id ~question) named

(* -- Before a handover. -- *)

let handover_seconds = 12
let handover_limit = 30.

let handover_notes =
  [ { at = 0.02; hertz = g4; loud = 0.17; fades = 3.0 };
    { at = 0.20; hertz = b4; loud = 0.16; fades = 3.0 };
    { at = 0.38; hertz = d5; loud = 0.15; fades = 2.2 };
    { at = 0.86; hertz = g3; loud = 0.10; fades = 1.4 };
    { at = 1.25; hertz = a4; loud = 0.11; fades = 1.6 };
    { at = 1.72; hertz = g4; loud = 0.12; fades = 1.7 };
    { at = 2.52; hertz = b3; loud = 0.10; fades = 1.0 };
    { at = 3.02; hertz = f_sharp4; loud = 0.09; fades = 1.4 };
    { at = 3.44; hertz = a4; loud = 0.09; fades = 1.4 };
    { at = 4.20; hertz = b4; loud = 0.11; fades = 1.2 };
    { at = 5.04; hertz = a3; loud = 0.08; fades = 1.2 };
    { at = 5.44; hertz = g4; loud = 0.10; fades = 1.2 };
    { at = 6.24; hertz = d4; loud = 0.11; fades = 1.2 };
    { at = 7.10; hertz = f_sharp4; loud = 0.09; fades = 1.3 };
    { at = 7.52; hertz = a4; loud = 0.10; fades = 1.5 };
    { at = 8.34; hertz = d5; loud = 0.09; fades = 1.3 };
    { at = 9.18; hertz = b4; loud = 0.09; fades = 1.3 };
    { at = 9.60; hertz = g3; loud = 0.08; fades = 1.2 };
    { at = 10.0; hertz = g4; loud = 0.12; fades = 1.5 } ]

(* A note that nobody hears any more costs ffmpeg as much as a loud one. *)
let silent_after = 5.

let while_heard note =
  Printf.sprintf "if(between(t,%s,%.3f),%s,0)" (Json.float_repr note.at) (note.at +. (silent_after /. note.fades))
    (bell note)

let handover env ~ffmpeg =
  let* { sound; seconds = _ } =
    render env ffmpeg ~within:handover_limit (together (List.map while_heard handover_notes)) ~lasts:handover_seconds
      ~filters:[ "-filter_threads"; "1"; "-af"; "afade=t=out:st=11:d=1" ]
      ~container:[ "-id3v2_version"; "0"; "-write_xing"; "0" ] in
  (* It has to begin with a frame, or nobody could cut it later. *)
  Result.map (fun (_ : string * float) -> sound) (Mp3.beginning sound ~seconds:0.)

let handover_file sound = named ("handover-" ^ Digestif.SHA256.(to_hex (digest_string sound)))

let is_handover ~folder file = match Voice.read ~folder file ~most:Voice.most_bytes with
  | Ok (Some { content; _ }) -> handover_file content = Ok file
  | Ok None | Error _ -> false

let keep_handover ~folder sound =
  let* file = handover_file sound in
  if is_handover ~folder file then Ok file
  else
    let* () = Voice.save ~folder file sound in
    if is_handover ~folder file then Ok file else Error "nobody can read the music that was just saved"
