(** The MSX worker's observation carries the sound of the moves since the
    last one, and the host keeps a clip as a WAV file: the header (RFC §8,
    check 1), a silent move that writes no file (check 7), and a move whose
    sound is too big for the reply limit (check 8). The machine boots a ROM
    the test writes itself; no C-BIOS or game byte is needed. *)
open Alcotest
module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)
module S = Mcp_protocol.Mcp_types
module P = Machine_observation_packet
module Store = Masc.Lane_addon_store

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let unwrap = function Ok value -> value | Error message -> fail message
let require = function Ok value -> value | Error error -> fail (Msx_lane.error_to_string error)
let member = Yojson.Safe.Util.member

let rom size code =
  let bytes = Bytes.make size '\000' in
  List.iteri (fun i b -> Bytes.set bytes i (Char.chr b)) code;
  Bytes.to_string bytes

(* Run at reset from page 0 of the main BIOS ROM: DI, PSG channel A at
   period 112 and full volume with only its tone on, then JR $ (as in
   test_msx_machine_sound). The quiet one writes the PPI's mode word, as a
   BIOS does first, and loops. The key click, PPI port C bit 7, holds high
   from power-on until port C is driven (ocaml-msx #173); the mode word
   drives it low a few T-states in. From then on the PSG keeps its power-on
   registers and every sample is zero. *)
let psg r v = [ 0x3e; r; 0xd3; 0xa0; 0x3e; v; 0xd3; 0xa1 ]
let tone = [ 0xf3 ] @ psg 7 0xbe @ psg 0 112 @ psg 1 0 @ psg 8 15 @ [ 0x18; 0xfe ]
let quiet = [ 0xf3; 0x3e; 0x82; 0xd3; 0xab; 0x18; 0xfe ]

(* Small enough that a 300-frame move (about 5 s, 248,900 samples, 1.3 MB in
   the reply) does not fit, large enough for the screen and the
   observation's text. *)
let max_reply_bytes = 131_072
(* [Msx_worker_sound.most_samples ~max_reply_bytes]: the samples the worker
   keeps before an observation, which alone fill a reply of this size. *)
let kept_before_fit = ((max_reply_bytes * 3) + 15) / 16

(* The samples the core makes by itself from power-on through [frames]
   frames with [program] booted, as the lane loads it: the end of the last
   clip after the same frames. *)
let samples_after program ~frames =
  let m = Msx.create ~machine:{ Msx.ram_kb = 512; vram_kb = 128;
                                roms = [ rom 32768 program; rom 16384 []; rom 16384 [] ] } in
  Msx.start_audio m ~rate:49716;
  Msx.load_cartridge m (rom 16384 []);
  Msx.step m ~frames;
  match Msx.take_audio m with
  | Some bytes -> Bytes.length bytes / 2
  | None -> fail "the core started its sound"

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
      Array.iter (fun child -> remove_tree (Filename.concat path child)) (Sys.readdir path);
      Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Unix.unlink path

let with_worker program run =
  let base_path = Filename.temp_dir "msx-worker-sound-" "" in
  let write name bytes =
    Out_channel.with_open_bin (Filename.concat base_path name) (fun channel -> output_string channel bytes) in
  List.iter2 write [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ]
    [ rom 32768 program; rom 16384 []; rom 16384 [] ];
  (* A blank cartridge: no "AB" header, so nothing jumps into it. *)
  write "blank.rom" (rom 16384 []);
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    ignore (Msx_lane.eject ());
    Msx_lane.install_activity_observer None;
    remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 60. (fun () ->
        Eio.Switch.run (fun sw ->
          let request_source, request_sink = Eio_unix.pipe sw in
          let response_source, response_sink = Eio_unix.pipe sw in
          Eio.Fiber.first
            (fun () -> Mcp_protocol_eio.Server.run (Msx_addon_worker.create ~base_path ~max_reply_bytes ~slot_cap ())
              ~stdin:request_source ~stdout:response_sink ~clock:(Eio.Stdenv.clock env) ())
            (fun () ->
              (* The client reads replies under the limit the host reads them
                 under: a reply that does not fit fails the call. *)
              let transport = Transport.create ~stdin:response_source ~stdout:request_sink
                ~max_size:max_reply_bytes () in
              let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
              ignore (unwrap (Client.initialize client ~client_name:"sound-fixture" ~client_version:"1"));
              (* The worker was made first, so its waiting-sample bound holds
                 from the boot on. *)
              let bios = require (Msx_lane.read_bios ~dir:base_path) in
              ignore (require (Msx_lane.load ~ledger_dir:(Filename.concat base_path "ledger")
                ~bios:(Msx_lane.Present bios)
                ~image:(Msx_lane.Cartridge_file (Filename.concat base_path "blank.rom"))
                ~sound_cartridge:None));
              let raw name arguments = unwrap (Client.call_tool client ~name ~arguments ()) in
              let call name arguments =
                let result = raw Lane_addon_call_context.tool_name
                  (Lane_addon_call_context.to_json ~tool:name ~arguments
                     ~principal:(Lane_addon_call_context.Keeper "fixture")) in
                check bool (name ^ " succeeds") false (result.S.is_error = Some true) in
              let store = Store.create ~root:(Filename.concat base_path "retained") in
              run ~call ~observe:(fun () ->
                raw "lane_observe" (`Assoc ["binding", `Assoc []; "sources", `List []])) ~store)))))

let wav_files store =
  let evidence = Filename.concat (Store.root store) "evidence" in
  if Sys.file_exists evidence then
    let rec walk acc dir =
      Array.fold_left (fun acc name ->
        let full = Filename.concat dir name in
        if Sys.is_directory full then walk acc full
        else if Filename.check_suffix name ".wav" then acc + 1
        else acc)
        acc (Sys.readdir dir)
    in
    walk 0 evidence
  else 0

(* What the host keeps of one observation: the machine_live JSON and its
   sound, after the packet is decoded into the store. *)
let kept store (result : S.tool_result) =
  let packet = Option.value ~default:`Null result.structured_content in
  let output = unwrap (Masc.Lane_addon_packet.decode ~store packet) in
  let row = List.hd output.Masc.Lane_addon_types.rows in
  let live_ref = unwrap (Masc.Lane_addon_types.evidence_of_json (List.assoc "machine_live" row.fields)) in
  let live = Yojson.Safe.from_string (unwrap (Store.read_blob store live_ref)) in
  (live, unwrap (P.Sound_reference.of_json (member "sound" live)), row.evidence)

let clip = function
  | P.Sound_reference.Clip (range, wav) -> (range, wav)
  | P.Sound_reference.Off | P.Sound_reference.Silent _ -> fail "the tone is a clip"

let test_a_clip_is_a_wav_file_and_a_big_move_keeps_its_newest_sound () =
  with_worker tone (fun ~call ~observe ~store ->
    let _, sound, evidence = kept store (observe ()) in
    let range, wav = clip sound in
    check bool "the clip's WAV is row evidence" true
      (List.mem { Masc.Lane_addon_types.uri = wav.uri; sha256 = Some wav.sha256 } evidence);
    (* Check 1: the stored file's header. *)
    let bytes = unwrap (Store.read_blob store { Masc.Lane_addon_types.uri = wav.uri; sha256 = Some wav.sha256 }) in
    let u16 at = String.get_uint16_le bytes at and u32 at = Int32.to_int (String.get_int32_le bytes at) in
    check (list string) "RIFF WAVE with fmt and data chunks" ["RIFF"; "WAVE"; "fmt "; "data"]
      [String.sub bytes 0 4; String.sub bytes 8 4; String.sub bytes 12 4; String.sub bytes 36 4];
    check (list int) "PCM, mono, 16-bit" [1; 1; 16] [u16 20; u16 22; u16 34];
    check int "at the YM2413's rate" 49716 (u32 24);
    check int "data length is two bytes a sample" (range.P.Sound.samples * 2) (u32 40);
    check int "and the file is its header and its data" (44 + (range.samples * 2)) (String.length bytes);
    (* Check 8: a move too big for the reply. *)
    let ended = range.first_sample + range.samples in
    call "masc_msx_step" (`Assoc ["frames", `Int Msx_lane.max_frames_per_call]);
    let live, sound, _ = kept store (observe ()) in
    check string "the screen still changed" "changed" (Yojson.Safe.Util.to_string (member "state" live));
    check bool "and still arrived" true (member "screen" live <> `Null);
    let big, big_wav = clip sound in
    check bool "the oldest samples went: the clip no longer follows on" true (big.first_sample > ended);
    check int "and the newest stayed: the clip ends at the move's last sample"
      (samples_after tone ~frames:(Msx_lane.boot_frames + Msx_lane.max_frames_per_call))
      (big.first_sample + big.samples);
    check bool "the reply's limit dropped more than the worker kept" true
      (big.samples < kept_before_fit);
    (* Observing the same mark again gives the same clip, or its newest part
       when the rest of the reply grew (observed_at can print a digit longer). *)
    let _, again, _ = kept store (observe ()) in
    let again_range, again_wav = clip again in
    check int "a second observation of the move ends where the first did"
      (big.first_sample + big.samples) (again_range.first_sample + again_range.samples);
    check bool "and names the same WAV unless it dropped more of the oldest samples" true
      (again_range.first_sample > big.first_sample
       || (again_range.first_sample = big.first_sample && String.equal again_wav.sha256 big_wav.sha256)))

(* Check 7: a move with the click low and the PSG at its power-on
   registers is silent and writes no WAV file. *)
let test_a_silent_move_writes_no_wav () =
  with_worker quiet (fun ~call ~observe ~store ->
    ignore (kept store (observe ()));
    let before = wav_files store in
    call "masc_msx_step" (`Assoc ["frames", `Int 60]);
    let _, sound, _ = kept store (observe ()) in
    check bool "the move is silent" true
      (match sound with
       | P.Sound_reference.Silent range -> range.P.Sound.samples > 0
       | P.Sound_reference.Off | P.Sound_reference.Clip _ -> false);
    check int "and wrote no WAV file" before (wav_files store);
    check int "none at all" 0 before)

let () = run "MSX worker sound" ["observe", [
  test_case "a clip is a WAV file and a big move keeps its newest sound" `Quick
    test_a_clip_is_a_wav_file_and_a_big_move_keeps_its_newest_sound;
  test_case "a silent move writes no WAV" `Quick test_a_silent_move_writes_no_wav]]
