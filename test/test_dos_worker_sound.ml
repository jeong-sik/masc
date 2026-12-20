(** The DOS worker's observation carries the sound of the moves since the last
    one, and the host keeps a clip as a WAV file: the header (RFC §8, check 1),
    a silent move that writes no file (check 7), and a move whose sound is too
    big for the reply limit (check 8). *)
open Alcotest
module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)
module S = Mcp_protocol.Mcp_types
module C = Machine_controller_contract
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
let member = Yojson.Safe.Util.member
let w16 n = Printf.sprintf "%c%c" (Char.chr (n land 0xff)) (Char.chr ((n lsr 8) land 0xff))

(* A 1000 Hz tone while the program waits for a key (as in
   test_dos_machine_sound), and the same wait with the speaker left off. *)
let tone =
  "\xb0\xb6\xe6\x43" ^ "\xb8" ^ w16 1193 ^ "\xe6\x42\x88\xe0\xe6\x42"
  ^ "\xe4\x61\x0c\x03\xe6\x61" ^ "\xb4\x00\xcd\x16" ^ "\xe4\x61\x24\xfc\xe6\x61" ^ "\xcd\x20"
let quiet = "\xb4\x00\xcd\x16\xcd\x20"

(* Small enough that a 2,000,000-step move (about 0.84 s, 41,700 samples,
   222 KB in the reply) does not fit, large enough for the screen. *)
let max_reply_bytes = 65_536
let long_move = 2_000_000
(* [Dos_worker_sound.most_samples ~max_reply_bytes]: the samples the worker
   keeps before an observation, which alone fill a reply of this size. *)
let kept_before_fit = ((max_reply_bytes * 3) + 15) / 16

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
      Array.iter (fun child -> remove_tree (Filename.concat path child)) (Sys.readdir path);
      Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Unix.unlink path

let with_worker run =
  let base_path = Filename.temp_dir "dos-worker-sound-" "" in
  let programs = Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos") "programs" in
  let rec mkdir_p path =
    if not (Sys.file_exists path) then (mkdir_p (Filename.dirname path); Unix.mkdir path 0o700) in
  mkdir_p programs;
  List.iter (fun (name, bytes) ->
    Out_channel.with_open_bin (Filename.concat programs name) (fun channel -> output_string channel bytes))
    ["tone.com", tone; "quiet.com", quiet];
  Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    (match Dos_lane.screen () with
     | Ok { Dos_lane.controller = Some holder; _ } -> ignore (Dos_lane.eject ~who:holder ~announce:ignore ())
     | Ok { Dos_lane.controller = None; _ } -> ignore (Dos_lane.eject ~who:"fixture" ~announce:ignore ())
     | Error _ -> ());
    Dos_lane.install_activity_observer None;
    remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 60. (fun () ->
        Eio.Switch.run (fun sw ->
          let request_source, request_sink = Eio_unix.pipe sw in
          let response_source, response_sink = Eio_unix.pipe sw in
          Eio.Fiber.first
            (fun () -> Mcp_protocol_eio.Server.run (Dos_addon_worker.create ~base_path ~max_reply_bytes ~slot_cap ())
              ~stdin:request_source ~stdout:response_sink ~clock:(Eio.Stdenv.clock env) ())
            (fun () ->
              (* The client reads replies under the limit the host reads them
                 under: a reply that does not fit fails the call. *)
              let transport = Transport.create ~stdin:response_source ~stdout:request_sink
                ~max_size:max_reply_bytes () in
              let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
              ignore (unwrap (Client.initialize client ~client_name:"sound-fixture" ~client_version:"1"));
              let raw name arguments = unwrap (Client.call_tool client ~name ~arguments ()) in
              let call ~holder name arguments =
                let result = raw Lane_addon_call_context.tool_name
                  (Lane_addon_call_context.to_json_with_controller
                     ~controller:(Some { C.observed_holder = holder; release = None; handoff_target = None })
                     ~principal:(Lane_addon_call_context.Keeper "fixture") ~tool:name ~arguments) in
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
  with_worker (fun ~call ~observe ~store ->
    call ~holder:None "masc_dos_load" (`Assoc ["program", `String "tone.com"]);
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
    check int "at the OPL2 rate" 49716 (u32 24);
    check int "data length is two bytes a sample" (range.P.Sound.samples * 2) (u32 40);
    check int "and the file is its header and its data" (44 + (range.samples * 2)) (String.length bytes);
    (* Check 8: a move too big for the reply. *)
    let ended = range.first_sample + range.samples in
    (* [tone.com] waits for a key after it boots, so a step that stops when
       the screen is at rest would end long before [long_move]. *)
    call ~holder:(Some "fixture") "masc_dos_step"
      (`Assoc ["steps", `Int long_move; "until_ready", `Bool false]);
    let reply = observe () in
    let live, sound, _ = kept store reply in
    check string "the screen still changed" "changed" (Yojson.Safe.Util.to_string (member "state" live));
    check bool "and still arrived" true (member "screen" live <> `Null);
    let big, big_wav = clip sound in
    check bool "the oldest samples went: the clip no longer follows on" true (big.first_sample > ended);
    check bool "and the newest stayed" true (big.samples > 0);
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

(* Check 7: a move with the speaker off is silent and writes no WAV file. *)
let test_a_silent_move_writes_no_wav () =
  with_worker (fun ~call ~observe ~store ->
    call ~holder:None "masc_dos_load" (`Assoc ["program", `String "quiet.com"]);
    ignore (kept store (observe ()));
    let before = wav_files store in
    call ~holder:(Some "fixture") "masc_dos_step" (`Assoc ["steps", `Int 100_000]);
    let _, sound, _ = kept store (observe ()) in
    check bool "the move is silent" true
      (match sound with
       | P.Sound_reference.Silent range -> range.P.Sound.samples > 0
       | P.Sound_reference.Off | P.Sound_reference.Clip _ -> false);
    check int "and wrote no WAV file" before (wav_files store);
    check int "none at all" 0 before)

let () = run "DOS worker sound" ["observe", [
  test_case "a clip is a WAV file and a big move keeps its newest sound" `Quick
    test_a_clip_is_a_wav_file_and_a_big_move_keeps_its_newest_sound;
  test_case "a silent move writes no WAV" `Quick test_a_silent_move_writes_no_wav]]
