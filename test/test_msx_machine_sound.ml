(** The sound each MSX move made, through Msx_lane: a boot ROM the test
    writes itself sounds PSG channel A and loops, and the clips the lane
    seals are checked against the core run by itself, with and without
    sound, across a restore, and under the waiting-sample bound (RFC §8,
    checks 3 to 6). *)
open Alcotest

let require = function Ok value -> value | Error error -> fail (Msx_lane.error_to_string error)

(* At reset the Z80 runs page 0 of slot 0, the main BIOS ROM: DI, then
   R#7 = 0xBE (tone A only, port B output), R#0-1 = 112 (1789773 / 16 / 112,
   about 999 Hz), R#8 = 15, then JR $. No C-BIOS byte is needed. *)
let tone_bios =
  let psg r v = [ 0x3e; r; 0xd3; 0xa0; 0x3e; v; 0xd3; 0xa1 ] in
  [ 0xf3 ] @ psg 7 0xbe @ psg 0 112 @ psg 1 0 @ psg 8 15 @ [ 0x18; 0xfe ]

let rom size code =
  let bytes = Bytes.make size '\000' in
  List.iteri (fun i b -> Bytes.set bytes i (Char.chr b)) code;
  Bytes.to_string bytes

(* The lane boots a BIOS triple and one image. The cartridge is blank: no
   "AB" header, so nothing jumps into it. *)
let roms = [ rom 32768 tone_bios; rom 16384 []; rom 16384 [] ]
let cartridge = rom 16384 []

let with_loaded run =
  let directory = Filename.temp_dir "masc-msx-sound-" "" in
  let write name bytes =
    Out_channel.with_open_bin (Filename.concat directory name) (fun channel -> output_string channel bytes) in
  List.iter2 write [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ] roms;
  write "blank.rom" cartridge;
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path in
  Fun.protect ~finally:(fun () ->
    ignore (Msx_lane.eject ());
    Msx_lane.install_activity_observer None;
    remove directory) (fun () ->
    let bios = require (Msx_lane.read_bios ~dir:directory) in
    ignore (require (Msx_lane.load ~ledger_dir:(Filename.concat directory "ledger")
      ~bios:(Msx_lane.Present bios) ~image:(Msx_lane.Cartridge_file (Filename.concat directory "blank.rom"))));
    run directory)

let observe () = match Msx_lane.live_with_sound () with
  | Some (_, _, clip) -> clip
  | None -> fail "a loaded machine is observed"

let move frames = ignore (require (Msx_lane.step ~frames))

(* The clip of the boot, then one observation after each move. *)
let clips_of moves =
  let boot = observe () in
  boot :: List.map (fun frames -> move frames; observe ()) moves

let pcm clips = String.concat "" (List.map (fun (clip : Msx_lane.sound_clip) -> clip.pcm) clips)
let sha256 bytes = Agent_core_sha256.(to_hex (digest_string bytes))

(* Check 6: each clip starts where the one before it ended. *)
let follow_on clips =
  ignore (List.fold_left (fun expected (clip : Msx_lane.sound_clip) ->
    check int "a clip starts where the one before it ended" expected clip.first_sample;
    clip.first_sample + Msx_lane.sound_samples clip) 0 clips)

(* Checks 3, 4 and 6: the boot and three moves follow on clip to clip, and
   together they are the bytes the core gives when it runs the same frames
   by itself and is taken from once. Check 5: the core run without sound
   leaves the same machine and the same screen as the lane's. *)
let test_three_moves_follow_on_as_the_core_plays_them () =
  let moves = [ 100; 100; 100 ] in
  let clips, frame = with_loaded (fun _ ->
    let clips = clips_of moves in
    match Msx_lane.live_with_sound () with
    | Some (_, frame, _) -> clips, frame
    | None -> fail "a loaded machine is observed") in
  List.iter (fun (clip : Msx_lane.sound_clip) ->
    check int "the clip is at the YM2413's rate" 49716 clip.rate;
    check int "sample 0 is where the load made the machine" 0 clip.origin) clips;
  follow_on clips;
  let lane = pcm clips in
  check bool "the tone sounds" true (String.exists (fun c -> c <> '\000') lane);
  let bare ~sound =
    let m = Msx.create ~machine:{ Msx.ram_kb = 512; vram_kb = 128; roms } in
    if sound then Msx.start_audio m ~rate:(List.hd clips).rate;
    Msx.load_cartridge m cartridge;
    Msx.step m ~frames:(Msx_lane.boot_frames + List.fold_left ( + ) 0 moves);
    m in
  let heard = bare ~sound:true and silent = bare ~sound:false in
  let core = match Msx.take_audio heard with
    | Some bytes -> Bytes.to_string bytes
    | None -> fail "the core started its sound" in
  check int "as many samples as the core made" (String.length core / 2) (String.length lane / 2);
  check string "the lane's clips are the core's samples" (sha256 core) (sha256 lane);
  check string "sound on and off leave the same machine"
    (sha256 (Msx.serialize silent)) (sha256 (Msx.serialize heard));
  check int "the lane ran those frames" (Msx.frame_number silent) frame.Msx_lane.number;
  check string "and shows the same screen" (sha256 (Msx.frame_rgb silent)) (sha256 frame.rgb)

(* A restored machine starts its sound at the frame it was saved at; nothing
   the machine played before the restore follows it, not even samples still
   waiting for an observation. *)
let test_a_restore_starts_the_sound_again () = with_loaded (fun directory ->
  move 30;
  let path = Filename.concat directory "sound.json" in
  let saved = require (Msx_lane.save ~path) in
  ignore (observe ());
  (* Played and not yet observed when the restore comes. *)
  move 20;
  ignore (require (Msx_lane.restore ~path ~ledger_dir:(Filename.concat directory "ledger")));
  let restored = observe () in
  check int "the restored machine has played nothing yet" 0 (Msx_lane.sound_samples restored);
  check int "its recording begins at the frame it was saved at"
    saved.Msx_lane.observation.frame restored.origin;
  move 10;
  let after = observe () in
  check int "its first clip starts at sample 0" 0 after.first_sample;
  check bool "and holds the move's samples" true (Msx_lane.sound_samples after > 0))

(* A worker installs the most samples one reply can carry. Older waiting
   samples go as frames run past that count: the clip keeps the newest, and
   its first sample shows how many went before it. *)
let test_waiting_samples_stop_at_what_one_observation_carries () =
  let keep = 1000 in
  let whole = with_loaded (fun _ -> List.nth (clips_of [ 60 ]) 1) in
  Msx_lane.install_sound_keep (Some keep);
  let kept = Fun.protect ~finally:(fun () -> Msx_lane.install_sound_keep None) (fun () ->
    with_loaded (fun _ -> List.nth (clips_of [ 60 ]) 1)) in
  check bool "the move made more samples than are kept" true (Msx_lane.sound_samples whole > keep);
  check int "the clip holds the samples kept" keep (Msx_lane.sound_samples kept);
  check int "and starts past the ones that went"
    (whole.first_sample + Msx_lane.sound_samples whole - keep) kept.first_sample;
  check string "they are the newest the move made"
    (String.sub whole.pcm (String.length whole.pcm - (2 * keep)) (2 * keep)) kept.pcm

let () = run "MSX machine sound" ["clips", [
  test_case "three moves follow on as the core plays them" `Quick
    test_three_moves_follow_on_as_the_core_plays_them;
  test_case "a restore starts the sound again" `Quick test_a_restore_starts_the_sound_again;
  test_case "waiting samples stop at what one observation carries" `Quick
    test_waiting_samples_stop_at_what_one_observation_carries]]
