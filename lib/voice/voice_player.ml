(* Voice_player — local playback side effects and audio-file housekeeping.
   Extracted from Voice_bridge (E09 Phase 2b, task-2526): the tone the test
   command plays and the audio-directory cleanup move behind an
   explicit outcome so a cleanup that removes nothing is told, not guessed.

   Design: reports/e09-voice-addon-boundary-design-20261023.md *)

include Voice_bridge_core

let run_voice_status = Voice_bridge_transport.run_voice_status

type audio_file =
  { path : string
  ; mtime : float
  ; size : int
  }

(* The audio directory may hold this much before the oldest clips go. *)
let audio_dir_cap_bytes = 500 * 1024 * 1024

(** [sweep_audio_files ~cutoff ~max_size_bytes ~remove files] removes every
    file older than [cutoff], then the oldest of the rest until their total is
    within [max_size_bytes], and returns how many [remove] took. [remove path]
    is [true] only when the file is gone. A file it could not remove still
    holds its bytes, so the total keeps them and younger files go in their
    place. When the old files that stayed already hold more than the cap, no
    removal brings the total within it, and the young files stay: they are the
    clips the dashboard may still fetch. A young file that refuses is found
    only by trying it, so it does not stop the younger ones from going. *)
let sweep_audio_files ~cutoff ~max_size_bytes ~remove files =
  let by_age = List.stable_sort (fun a b -> Float.compare a.mtime b.mtime) files in
  let old_removed, stuck, young =
    List.fold_left
      (fun (removed, stuck, young) file ->
         if file.mtime >= cutoff
         then removed, stuck, file :: young
         else if remove file.path
         then removed + 1, stuck, young
         else removed, file :: stuck, young)
      (0, [], [])
      by_age
  in
  let total_of = List.fold_left (fun acc file -> acc + file.size) 0 in
  let stuck_bytes = total_of stuck in
  let cap_removed =
    if stuck_bytes > max_size_bytes
    then 0
    else (
      let _, removed =
        List.fold_left
          (fun (total, removed) file ->
             if total <= max_size_bytes
             then total, removed
             else if remove file.path
             then total - file.size, removed + 1
             else total, removed)
          (stuck_bytes + total_of young, 0)
          (List.rev young)
      in
      removed)
  in
  old_removed + cap_removed
;;

(** [remove_audio_file path] is [true] when [path] is gone afterwards. A file
    already gone has given its bytes back: another cleanup running beside this
    one removed it. *)
let remove_audio_file path =
  match Unix.unlink path with
  | () -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | exception Unix.Unix_error (_, _, _) -> false
;;

(** Clean up old audio files (>24 hours) and enforce a size cap. Runs before
    each spoken clip is synthesized. *)
let cleanup_old_audio_files () =
  let dir = Filename.concat (masc_base_dir ()) "audio" in
  if Fs_compat.is_directory dir
  then (
    let now = Time_compat.now () in
    let cutoff = now -. Masc_time_constants.day in
    let files =
      Sys.readdir dir
      |> Array.to_list
      |> List.filter_map (fun entry ->
           let path = Filename.concat dir entry in
           try
             (* lstat: a symlink in the audio dir must not make the cleanup
                count (and subtract) an outside file's size. *)
             let stat = Unix.lstat path in
             (* Only regular files are ours to age and size. *)
             if stat.st_kind = Unix.S_REG
             then Some { path; mtime = stat.st_mtime; size = stat.st_size }
             else None
           with
           | Unix.Unix_error _ | Sys_error _ -> None)
    in
    let removed =
      sweep_audio_files
        ~cutoff
        ~max_size_bytes:audio_dir_cap_bytes
        ~remove:remove_audio_file
        files
    in
    if removed > 0
    then log_info (Printf.sprintf "Cleaned up %d old audio files" removed))
;;

let play_tone freq =
  try
    ignore
      (run_voice_status
         ~timeout_sec:(Env_config_runtime.Voice.audio_test_tone_timeout_sec ())
         [ "play"; "-qn"; "synth"; "0.15"; "sine"; Printf.sprintf "%.0f" freq ])
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> Log.Transport.debug "play_tone failed: %s" (Printexc.to_string exn)
;;
