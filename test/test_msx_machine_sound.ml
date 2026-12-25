(** The sound each MSX move made, through Msx_lane: a boot ROM the test
    writes itself sounds PSG channel A and loops, and the clips the lane
    seals are checked against the core run by itself, with and without
    sound, across a restore, and under the waiting-sample bound (RFC §8,
    checks 3 to 6). Then MSX-MUSIC's ROM: with [cbios_music.rom] in the
    BIOS directory the machine shows it at slot 3-1, without it slot 3-1
    is empty, and the YM2413 answers its ports either way. Last the
    FM-PAC: a load that asks for it shows its BIOS in page 1 of slot 1. *)
open Alcotest

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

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

let with_loaded ?(roms = roms) ?music ?fmpac ?sound_cartridge ?(cartridge = cartridge) run =
  let directory = Filename.temp_dir "masc-msx-sound-" "" in
  let write name bytes =
    Out_channel.with_open_bin (Filename.concat directory name) (fun channel -> output_string channel bytes) in
  List.iter2 write [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ] roms;
  Option.iter (write "cbios_music.rom") music;
  Option.iter (write "fmpac.rom") fmpac;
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
      ~bios:(Msx_lane.Present bios) ~image:(Msx_lane.Cartridge_file (Filename.concat directory "blank.rom"))
      ~sound_cartridge));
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
  let saved = require (Msx_lane.save ~cap:slot_cap ~path) in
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

(* MSX-MUSIC's ROM. This boot ROM looks where software that searches for
   MSX-MUSIC does: it writes the PPI's mode word (port C drives its pins, so
   the key click goes low), puts pages 1 and 3 in slot 3, and gives slot 3's
   sub-slot register 3-1 for page 1 and 3-2, the RAM, for page 3. Then it
   keys a YM2413 note through ports 0x7C/0x7D (instrument 1 at full volume,
   F-number 0x1AC, block 4) and loops. *)
let music_bios =
  let opll r v = [ 0x3e; r; 0xd3; 0x7c; 0x3e; v; 0xd3; 0x7d ] in
  [ 0xf3; 0x3e; 0x82; 0xd3; 0xab; 0x3e; 0xcc; 0xd3; 0xa8; 0x3e; 0x84; 0x32; 0xff; 0xff ]
  @ opll 0x30 0x10 @ opll 0x10 0xac @ opll 0x20 0x19 @ [ 0x18; 0xfe ]

let music_roms = [ rom 32768 music_bios; rom 16384 []; rom 16384 [] ]

(* No C-BIOS byte: 16 KB of zeros with the signature at 0x18, so page 1
   shows it at 0x4018. *)
let music_rom =
  let bytes = Bytes.make 16384 '\000' in
  Bytes.blit_string "APRLOPLL" 0 bytes 0x18 8;
  Bytes.to_string bytes

let hex text = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq text)))

let signature () =
  let address = match Msx_lane.Address.parse "4018" with Ok address -> address | Error message -> fail message in
  require (Msx_lane.peek ~address ~length:8)

(* After the boot, the click is low and the PSG at its power-on registers:
   only the YM2413 can make the move's clip sound. *)
let note_sounds () =
  ignore (observe ());
  move 30;
  String.exists (fun c -> c <> '\000') (observe ()).pcm

let test_the_music_rom_sits_at_slot_3_1 () =
  let signature, sounds = with_loaded ~roms:music_roms ~music:music_rom (fun _ ->
    let signature = signature () in
    signature, note_sounds ()) in
  check string "page 1 of slot 3-1 holds the signature" (hex "APRLOPLL") signature;
  check bool "a note keyed through 0x7C/0x7D sounds" true sounds

(* Installs with only the three ROMs keep the machine they had: slot 3-1
   reads 0xFF and the YM2413 still answers its ports. *)
let test_without_the_music_rom_slot_3_1_is_empty () =
  let signature, sounds = with_loaded ~roms:music_roms (fun _ ->
    let signature = signature () in
    signature, note_sounds ()) in
  check string "page 1 of slot 3-1 reads 0xFF" (hex (String.make 8 '\255')) signature;
  check bool "a note keyed through 0x7C/0x7D sounds" true sounds

(* The core raises on a fourth ROM that is not a power of two up to 16 KB,
   so the lane refuses one at read_bios, naming the file. *)
let test_a_music_rom_the_core_would_not_take_is_refused () =
  let directory = Filename.temp_dir "masc-msx-music-" "" in
  let names = [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom"; "cbios_music.rom" ] in
  let write name bytes =
    Out_channel.with_open_bin (Filename.concat directory name) (fun channel -> output_string channel bytes) in
  Fun.protect ~finally:(fun () ->
    List.iter (fun name -> Sys.remove (Filename.concat directory name)) names;
    Unix.rmdir directory) (fun () ->
    List.iter2 write names (music_roms @ [ String.sub music_rom 0 12288 ]);
    match Msx_lane.read_bios ~dir:directory with
    | Ok _ -> fail "a 12 KB music ROM was taken"
    | Error (Msx_lane.Unreadable message) ->
      check bool "the refusal names the file" true
        (String.starts_with ~prefix:(Filename.concat directory "cbios_music.rom") message)
    | Error error -> fail (Msx_lane.error_to_string error))

(* ocaml-msx #174: a Konami SCC cartridge's chip answers at 0x9800-0x9FFF
   while bank 3's register is 0x3F, and a read of 0x98E0-0x98FF writes its
   deformation register, as the Z80's read would. This boot ROM puts page 2
   in slot 2 and writes 0x3F to 0x9000. The cartridge is 128 KB holding one
   LD (0x9000),A, which the core's guess reads as a Konami SCC cart. A peek
   reads 0x98E0 with the rest, and the machine saved after it is the one
   saved before. *)
let scc_bios = [ 0xf3; 0x3e; 0x20; 0xd3; 0xa8; 0x3e; 0x3f; 0x32; 0x00; 0x90; 0x18; 0xfe ]
let scc_cartridge = rom 131072 [ 0x32; 0x00; 0x90 ]

let test_a_peek_leaves_an_scc_cartridge_as_it_was () =
  with_loaded ~roms:[ rom 32768 scc_bios; rom 16384 []; rom 16384 [] ] ~cartridge:scc_cartridge
    (fun directory ->
      let saved name = Agent_core_sha256.to_hex
          (require (Msx_lane.save ~cap:slot_cap ~path:(Filename.concat directory name))).checkpoint_sha256 in
      let before = saved "before.json" in
      ignore (signature ());
      check string "the machine after the peek is the machine before it" before (saved "after.json"))

(* The FM-PAC answers in page 1 of slot 1. This boot ROM puts page 1 in
   slot 1 (PPI port A = 0x04, the other pages in slot 0) and loops. The
   FM-PAC BIOS is 16 KB of zeros with the signature software looks for at
   0x4018, so bank 0 shows it there; no FM-BIOS byte is needed. *)
let fmpac_roms = [ rom 32768 [ 0xf3; 0x3e; 0x04; 0xd3; 0xa8; 0x18; 0xfe ]; rom 16384 []; rom 16384 [] ]

let fmpac_rom =
  let bytes = Bytes.make 16384 '\000' in
  Bytes.blit_string "PAC2OPLL" 0 bytes 0x18 8;
  Bytes.to_string bytes

let slot1 () = signature (), (require (Msx_lane.screen ())).Msx_lane.sound_cartridge

(* fmpac.rom in the folder plugs nothing by itself: only the load that asks
   for the FM-PAC gets one. *)
let test_the_fmpac_a_load_asks_for_answers_in_slot_1 () =
  let asked = with_loaded ~roms:fmpac_roms ~fmpac:fmpac_rom ~sound_cartridge:Msx_lane.Fm_pac
      (fun _ -> slot1 ()) in
  let not_asked = with_loaded ~roms:fmpac_roms ~fmpac:fmpac_rom (fun _ -> slot1 ()) in
  check string "page 1 of slot 1 shows the FM-PAC's BIOS" (hex "PAC2OPLL") (fst asked);
  check bool "and the observation names the FM-PAC" true (snd asked = Some Msx_lane.Fm_pac);
  check string "a load that does not ask leaves slot 1 empty" (hex (String.make 8 '\255'))
    (fst not_asked);
  check bool "and names no sound cartridge" true (snd not_asked = None)

let () = run "MSX machine sound" ["clips", [
  test_case "three moves follow on as the core plays them" `Quick
    test_three_moves_follow_on_as_the_core_plays_them;
  test_case "a restore starts the sound again" `Quick test_a_restore_starts_the_sound_again;
  test_case "waiting samples stop at what one observation carries" `Quick
    test_waiting_samples_stop_at_what_one_observation_carries];
  "MSX-MUSIC ROM", [
  test_case "the music ROM sits at slot 3-1" `Quick test_the_music_rom_sits_at_slot_3_1;
  test_case "without the music ROM slot 3-1 is empty" `Quick
    test_without_the_music_rom_slot_3_1_is_empty;
  test_case "a music ROM the core would not take is refused" `Quick
    test_a_music_rom_the_core_would_not_take_is_refused;
  test_case "a peek leaves an SCC cartridge as it was" `Quick
    test_a_peek_leaves_an_scc_cartridge_as_it_was];
  "FM-PAC", [
  test_case "the FM-PAC a load asks for answers in slot 1" `Quick
    test_the_fmpac_a_load_asks_for_answers_in_slot_1]]
