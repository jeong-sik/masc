(** The sound each DOS move made, through Dos_lane: a COM program holds a
    1000 Hz tone while it waits for a key, and the clips the lane seals are
    checked against the tone, against a run cut into other pieces, and
    against the core run by itself (RFC §8, checks 2 to 6). *)
open Alcotest

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let require = function Ok value -> value | Error error -> fail (Dos_lane.error_to_string error)
let who = "sound-fixture"
let w16 n = Printf.sprintf "%c%c" (Char.chr (n land 0xff)) (Char.chr ((n lsr 8) land 0xff))

(* PIT channel 2 in mode 3 at 1193 (1193182 / 1193 = 1000.15 Hz), the
   speaker on, a wait for a key (INT 16h AH=0), the speaker off, exit. The
   bytes of ocaml-dos test/dos_audio_machine_test, with the key wait in place
   of its loops, so the tone lasts as long as the lane runs the machine. *)
let tone_count = 1193
let set_count n = "\xb8" ^ w16 n ^ "\xe6\x42\x88\xe0\xe6\x42"
let tone =
  "\xb0\xb6\xe6\x43" ^ set_count tone_count
  ^ "\xe4\x61\x0c\x03\xe6\x61"          (* in al,61h; or al,3; out 61h,al *)
  ^ "\xb4\x00\xcd\x16"                  (* mov ah,0; int 16h *)
  ^ "\xe4\x61\x24\xfc\xe6\x61"          (* speaker off *)
  ^ "\xcd\x20"

(* Waiting for a key, the machine spends about two cycles a step, so this
   many steps is about 0.84 s of machine time. *)
let long_move = 2_000_000

let with_loaded program run =
  let directory = Filename.temp_dir "masc-dos-sound-" "" in
  let checkpoints = Filename.concat directory "checkpoints" in
  Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path in
  Fun.protect ~finally:(fun () ->
    ignore (Dos_lane.eject ~who ~announce:ignore ());
    Dos_lane.install_activity_observer None;
    remove directory) (fun () ->
    let _, boot = require (Dos_lane.load ~who ~ledger_dir:directory
      ~saves_dir:(Filename.concat directory "saves") ~checkpoint_dir:checkpoints
      ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"tone.com"
      ~program_bytes:program ~files:[] ~announce:ignore) in
    let booted = match boot with
      | Dos_lane.Booted ran -> ran
      | Dos_lane.Boot_faulted _ -> fail "the tone program boots" in
    run ~checkpoints booted)

let observe () = match Dos_lane.live_with_sound () with
  | Some observed -> observed
  | None -> fail "a loaded machine is observed"

let move steps = snd (require (Dos_lane.step ~who ~steps ~until_ready:false))

(* The clip of the boot, then one observation after each move, and the
   cycles the moves took. *)
let moved moves =
  let _, _, boot = observe () in
  let clips, cycles = List.fold_left (fun (clips, cycles) steps ->
    let ran = move steps in
    let _, _, clip = observe () in
    (clip :: clips, cycles + ran.Dos_lane.elapsed_cycles)) ([boot], 0) moves in
  (List.rev clips, cycles)

let clips_of moves = fst (moved moves)

let pcm clips = String.concat "" (List.map (fun (clip : Dos_lane.sound_clip) -> clip.pcm) clips)
let sha256 bytes = Agent_core_sha256.(to_hex (digest_string bytes))
let samples bytes = Array.init (String.length bytes / 2) (fun i -> String.get_int16_le bytes (2 * i))

(* Check 6: each clip starts where the one before it ended. *)
let follow_on clips =
  ignore (List.fold_left (fun expected (clip : Dos_lane.sound_clip) ->
    check int "a clip starts where the one before it ended" expected clip.first_sample;
    clip.first_sample + Dos_lane.sound_samples clip) 0 clips)

(* Check 2: with the mean taken off, the samples change sign 1000 +/- 2 times
   in half a second of the tone. Check 6: each clip starts where the one
   before it ended. *)
let test_the_tone_sounds_in_its_clips () = with_loaded tone (fun ~checkpoints:_ _ ->
  let clips = clips_of [long_move] in
  List.iter (fun (clip : Dos_lane.sound_clip) ->
    check int "the clip is at the OPL2 rate" Dos_audio.opl2_rate clip.rate;
    check int "sample 0 is the cycle the load made the machine at" 0 clip.origin) clips;
  follow_on clips;
  let s = samples (pcm clips) in
  let first = let rec go i = if i >= Array.length s || s.(i) > 0 then i else go (i + 1) in go 0 in
  let window = Dos_audio.opl2_rate / 2 in
  check bool "half a second of tone after it starts" true (first + window <= Array.length s);
  let mean = (Array.fold_left ( + ) 0 (Array.sub s first window)) / window in
  let changes = ref 0 in
  for i = first + 1 to first + window - 1 do
    if s.(i - 1) - mean > 0 <> (s.(i) - mean > 0) then incr changes
  done;
  check bool (Printf.sprintf "1000 +/- 2 sign changes in 0.5 s (%d)" !changes) true
    (abs (!changes - 1000) <= 2))

(* Check 3: the same machine time cut into other moves gives the same sound.
   Check 6 again, across three moves. *)
let test_moves_cut_differently_sound_the_same () =
  let once = with_loaded tone (fun ~checkpoints:_ _ -> pcm (clips_of [1_200_000])) in
  let thrice = with_loaded tone (fun ~checkpoints:_ _ ->
    let clips = clips_of [400_000; 400_000; 400_000] in
    follow_on clips;
    pcm clips) in
  check bool "some sound was made" true (String.length once > 0);
  check string "one move and three moves of the same steps hash the same" (sha256 once) (sha256 thrice)

(* Check 4: the lane's clips are the bytes the core gives when it runs the
   same steps by itself and is taken from once. Check 5: the core run without
   sound takes the same path: the same cycles and the same screen. *)
let test_the_sound_is_the_cores_and_changes_nothing () =
  let steps, cycles, lane_pcm, frame = with_loaded tone (fun ~checkpoints:_ (booted : Dos_lane.ran) ->
    let clips, moved_cycles = moved [300_000; 700_000] in
    let _, frame, _ = observe () in
    ((require (Dos_lane.screen ())).Dos_lane.steps, booted.elapsed_cycles + moved_cycles, pcm clips, frame)) in
  let bare ~sound =
    let m = Dos_machine.create () in
    if sound then Dos_machine.start_audio m ~rate:Dos_audio.opl2_rate;
    Dos_machine.load_com m tone;
    ignore (Dos_machine.run_until m ~max_steps:steps ~stop:(fun _ -> false));
    m in
  let heard = bare ~sound:true and silent = bare ~sound:false in
  let core_pcm = match Dos_machine.take_audio heard with
    | Some bytes -> Bytes.to_string bytes
    | None -> fail "the core started its sound" in
  check string "the lane's clips are the core's samples" (sha256 core_pcm) (sha256 lane_pcm);
  check int "sound on and off run the same cycles"
    (Cpu86.cycles (Dos_machine.cpu_of silent)) (Cpu86.cycles (Dos_machine.cpu_of heard));
  check int "the lane's moves took those cycles" (Cpu86.cycles (Dos_machine.cpu_of silent)) cycles;
  check string "and leave the same screen" (Digest.to_hex (Digest.string (Dos_machine.frame_rgb silent)))
    (Digest.to_hex (Digest.string frame.Dos_lane.rgb))

(* A restored machine starts its sound at the cycle it was saved at; nothing
   the machine played before the restore follows it. *)
let test_a_restore_starts_the_sound_again () = with_loaded tone (fun ~checkpoints (booted : Dos_lane.ran) ->
  let slot = match Machine_checkpoint.slot_of_string "sound" with Ok slot -> slot | Error error -> fail error in
  let named = match Dos_lane.classify_slot slot with
    | Dos_save_laws.Named named -> named
    | Dos_save_laws.Current_autosave | Dos_save_laws.Previous_autosave -> fail "sound is a name a caller chose" in
  ignore (require (Dos_lane.save ~cap:slot_cap ~who ~dir:checkpoints ~slot:named));
  ignore (clips_of [100_000]);
  ignore (require (Dos_lane.restore ~who ~dir:checkpoints ~slot
    ~previous_autosave:Dos_lane.Keep_previous_autosave ~ledger_dir:(Filename.dirname checkpoints)
    ~saves_dir_of:(fun _ -> Filename.concat (Filename.dirname checkpoints) "saves") ~announce:ignore));
  let _, _, restored = observe () in
  check int "the restored machine has played nothing yet" 0 (Dos_lane.sound_samples restored);
  check int "its sample 0 is the cycle it was saved at" booted.elapsed_cycles restored.origin;
  ignore (move 10_000);
  let _, _, after = observe () in
  check int "its first clip starts at sample 0" 0 after.first_sample;
  check bool "and holds the move's samples" true (Dos_lane.sound_samples after > 0))

(* A worker installs the most samples one reply can carry. Older waiting
   samples go as a run passes that count: the clip keeps the newest, and its
   first sample shows how many went before it. *)
let test_waiting_samples_stop_at_what_one_observation_carries () =
  let keep = 1000 in
  let whole = with_loaded tone (fun ~checkpoints:_ _ -> List.nth (clips_of [long_move]) 1) in
  Dos_lane.install_sound_keep (Some keep);
  let kept = Fun.protect ~finally:(fun () -> Dos_lane.install_sound_keep None) (fun () ->
    with_loaded tone (fun ~checkpoints:_ _ -> List.nth (clips_of [long_move]) 1)) in
  check bool "the move made more samples than are kept" true (Dos_lane.sound_samples whole > keep);
  check int "the clip holds the samples kept" keep (Dos_lane.sound_samples kept);
  check int "and starts past the ones that went"
    (whole.first_sample + Dos_lane.sound_samples whole - keep) kept.first_sample;
  check string "they are the newest the move made"
    (String.sub whole.pcm (String.length whole.pcm - (2 * keep)) (2 * keep)) kept.pcm

let () = run "DOS machine sound" ["clips", [
  test_case "the tone sounds in its clips" `Quick test_the_tone_sounds_in_its_clips;
  test_case "moves cut differently sound the same" `Quick test_moves_cut_differently_sound_the_same;
  test_case "the sound is the core's and changes nothing" `Quick test_the_sound_is_the_cores_and_changes_nothing;
  test_case "a restore starts the sound again" `Quick test_a_restore_starts_the_sound_again;
  test_case "waiting samples stop at what one observation carries" `Quick
    test_waiting_samples_stop_at_what_one_observation_carries]]
