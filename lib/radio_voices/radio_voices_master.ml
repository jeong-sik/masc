module Program = Radio_outside.Program

type timing = Radio_voices_laws.timing = Normal | Question | Reply | Backchannel | Pickup | Closing

let filter = function
  | Normal -> "adelay=1000:all=1,apad=pad_dur=0.9"
  | Question -> "adelay=1000:all=1,apad=pad_dur=0.12"
  | Reply -> "adelay=300:all=1,apad=pad_dur=0.9"
  | Backchannel -> "volume=0.45"
  | Pickup -> "adelay=80:all=1,apad=pad_dur=0.16"
  | Closing -> "adelay=80:all=1,apad=pad_dur=0.9"

type sound = Mp3 of string | Wav of string | Aiff of string
type care = Refuse | Convert | Play_as_it_is

(* Smaller files have no sound in them. *)
let smallest_sound = 64
let smallest_recording = 129

let forget folder = try Fs_compat.remove_tree folder with Sys_error _ | Unix.Unix_error _ -> ()

(* What a switch does at its end is done for a cancelled fiber too, where
   [Fun.protect] would not get a thread to delete the folder. *)
let in_a_folder act =
  Eio.Switch.run (fun sw ->
    match Filename.temp_dir "masc-voice-" "" with
    | exception Sys_error reason -> Error reason
    | folder ->
      Eio.Switch.on_release sw (fun () -> forget folder);
      act folder)

let ffmpeg_makes env ffmpeg ~seconds timing care ~ending bytes =
  in_a_folder (fun folder ->
    let from = Filename.concat folder ("in" ^ ending) and into = Filename.concat folder "out.mp3" in
    let strictly = match care with Refuse -> [ "-xerror" ] | Convert | Play_as_it_is -> [] in
    let ( let* ) = Result.bind in
    let* () = Fs_compat.save_file_atomic_rename_only from bytes in
    let* (_ : string) =
      Program.feed env ~words:"" ffmpeg ~seconds
        ([ "-y"; "-v"; "error"; "-nostdin" ] @ strictly
         @ [ "-i"; from; "-af"; filter timing; "-ar"; "44100"; "-codec:a"; "libmp3lame"; "-b:a"; "128k"; into ]) in
    match In_channel.with_open_bin into In_channel.input_all with
    | exception Sys_error reason -> Error reason
    | made when String.length made < smallest_recording -> Error "ffmpeg made an empty recording"
    | made -> Ok made)

let make env ~ffmpeg ~seconds timing care sound =
  let ending, bytes = match sound with
    | Mp3 bytes -> ".mp3", bytes
    | Wav bytes -> ".wav", bytes
    | Aiff bytes -> ".aiff", bytes in
  let empty = String.length bytes < smallest_sound in
  let made = match ffmpeg with
    | _ when empty -> Error "there is no sound in it"
    | None -> Error "there is no ffmpeg"
    | Some ffmpeg -> ffmpeg_makes env ffmpeg ~seconds timing care ~ending bytes in
  let good_as_it_is = match sound, care with
    | Mp3 _, Play_as_it_is -> true
    | Mp3 _, Refuse -> Option.is_none ffmpeg && timing <> Backchannel && not empty
    | Mp3 _, Convert | (Wav _ | Aiff _), (Refuse | Convert | Play_as_it_is) -> false in
  if Result.is_error made && good_as_it_is then Ok bytes else made
