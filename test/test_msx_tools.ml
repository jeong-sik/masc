(* MSX lane tools — the five tools through the shared worker implementation.

   Most tests start a bare machine (no BIOS, bus reads 0xFF) and the load
   tests boot a zero-filled BIOS and blank images, so none needs a game image. What they pin: the no-machine refusal, that every refusal declares
   it took no effect, the frame clock, the ledger
   edges with the caller's name, the key vocabulary, the per-call frame cap,
   and that the descriptors and schemas exist. *)

open Alcotest
open Masc

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let dispatch ~base_path ?(slot_cap = slot_cap) ?(agent = "msx-test") name assoc =
  match Msx_tool.of_name name with
  | Some tool ->
    Msx_machine_tools.dispatch ~relay:Machine_msx_host_events.relay ~base_path ~slot_cap ~agent ~tool
      ~arguments:(`Assoc assoc)
  | None -> fail (name ^ " is not an MSX tool")
;;

(* A host that exports MSX_ROMS would hand every load without roms_dir its own
   C-BIOS, and the tests would then depend on the machine they run on. The
   variable is emptied for the run, which resolves like an unset one. *)
let with_workspace f =
  let base_path = Filename.temp_dir "masc-msx-tools-" "" in
  let host_roms = Sys.getenv_opt "MSX_ROMS" in
  Unix.putenv "MSX_ROMS" "";
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MSX_ROMS" (Option.value host_roms ~default:"");
      Msx_lane.install_activity_observer None;
      ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
      Fs_compat.remove_tree base_path)
    (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      f base_path)
;;

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

(* The inventory a tool call names cartridges and disks in. *)
let carts_dir base_path =
  Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts"
;;

let write_cart carts name content =
  Out_channel.with_open_bin (Filename.concat carts name) (fun oc ->
    output_string oc content)
;;

(* A BIOS of zeros: the core runs it as a stream of NOPs. It lets a test boot an
   image, which the lane refuses to do without a BIOS. *)
let blank_bios =
  Msx_lane.Present
    { Msx_lane.main = String.make 32768 '\000'
    ; logo = String.make 16384 '\000'
    ; sub = String.make 16384 '\000'
    ; music = Msx_lane.No_music_rom
    ; fmpac = Msx_lane.No_fmpac_rom }
;;

(* The same BIOS as files, for a tool call that names roms_dir. *)
let blank_bios_dir base_path =
  let dir = Filename.concat base_path "blank-bios" in
  if not (Sys.file_exists dir) then begin
    Sys.mkdir dir 0o755;
    List.iter (fun (name, size) ->
      Out_channel.with_open_bin (Filename.concat dir name) (fun oc ->
        output_string oc (String.make size '\000')))
      [ "cbios_main_msx2.rom", 32768; "cbios_logo_msx2.rom", 16384; "cbios_sub.rom", 16384 ]
  end;
  dir
;;

let load_blank_bios_image ~ledger_dir image =
  Msx_lane.load ~ledger_dir ~bios:blank_bios ~rom_db:None ~image ~sound_cartridge:None
;;

(* Boot an image with the BIOS that [roms_dir] holds. *)
let load_image ~ledger_dir ~roms_dir image =
  match Msx_lane.read_bios ~dir:roms_dir with
  | Error e -> Error e
  | Ok triple ->
    Msx_lane.load ~ledger_dir ~bios:(Msx_lane.Present triple) ~rom_db:None ~image
      ~sound_cartridge:None
;;

(* A machine for the tests that exercise something other than load. The load
   tool boots an image and nothing else, so these boot through the lane, with
   no image and no BIOS, and report it the way a load does. *)
let boot_machine base_path =
  let ledger_dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
  match Msx_lane.For_testing.load_bare_machine ~ledger_dir with
  | Ok loaded ->
    Msx_machine_tools.of_lane ~tool_name:"masc_msx_load" ~start_time:(Tool_timing.start ())
      (Ok loaded.Msx_lane.observation)
  | Error e -> fail (Msx_lane.error_to_string e)
;;

let frame_of result =
  match member "frame" (Tool_result.data result) with
  | Some (`Int n) -> n
  | _ -> fail ("no frame in " ^ Tool_result.message result)
;;

let is_completed result = Tool_result.failure_class result = None

(* A failure the lane refused before touching anything says so. Undeclared, it
   reads as effect-outcome-unknown and ends the turn of a Keeper that ran the
   tool inside a composition. *)
let took_no_effect (result : Tool_result.result) =
  match result with
  | Tool_result.Failed
      { Tool_result.effect_disposition = Tool_result.Proven_pre_effect; _ } ->
    true
  | Tool_result.Failed
      { Tool_result.effect_disposition =
          Tool_result.Proven_post_effect | Tool_result.Effect_outcome_unknown
      ; _
      }
  | Tool_result.Completed _ | Tool_result.Deferred _ ->
    false
;;

(* The history the lane is running. A fresh ROM-less load starts at the same
   frame as the one it replaces, so only this tells a kept machine from a
   replaced one. *)
let incarnation () =
  match Msx_lane.capture_with_identity () with
  | Ok capture -> capture.Msx_lane.incarnation
  | Error e -> fail (Msx_lane.error_to_string e)
;;

let test_unknown_checkpoint_effect_is_not_refused () =
  let result = Msx_machine_tools.of_lane ~tool_name:"masc_msx_save"
    ~start_time:(Tool_timing.start ()) (Error (Msx_lane.Effect_unknown "directory sync failed after replacement")) in
  check bool "post-replacement failure is not pre-effect" false (took_no_effect result);
  check bool "uncertainty remains a runtime failure" true
    (Tool_result.failure_class result = Some Tool_result.Runtime_failure)
;;

let rejected result =
  Tool_result.failure_class result = Some Tool_result.Workflow_rejection
  && took_no_effect result
;;

let test_no_machine () =
  with_workspace @@ fun base_path ->
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  let r = dispatch ~base_path "masc_msx_screen" [] in
  check bool "screen before load is a workflow rejection" true (rejected r);
  let r = dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "space" ]) ] in
  check bool "press before load is a workflow rejection" true (rejected r)
;;

let test_load_and_clock () =
  with_workspace @@ fun base_path ->
  let r = boot_machine base_path in
  check bool "load completes without ROMs" true (is_completed r);
  check int "load runs the boot ahead" Msx_lane.boot_frames (frame_of r);
  check bool "mode is named"
    true
    (match member "mode" (Tool_result.data r) with Some (`String _) -> true | _ -> false);
  let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 10) ] in
  check int "step moves the clock" (Msx_lane.boot_frames + 10) (frame_of r);
  let r = dispatch ~base_path "masc_msx_screen" [] in
  check int "screen does not move the clock" (Msx_lane.boot_frames + 10) (frame_of r);
  let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 301) ] in
  check bool "a step over the cap is refused" true (rejected r);
  let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 0) ] in
  check bool "a zero step is refused" true (rejected r);
  let r = dispatch ~base_path "masc_msx_eject" [] in
  check bool "eject completes" true (is_completed r);
  let r = dispatch ~base_path "masc_msx_screen" [] in
  check bool "screen after eject is a workflow rejection" true (rejected r)
;;

(* One RGB pixel per cell keeps the tolerance boundaries deterministic.
   A one-level colour change below the ramp resolution must also count. *)
let msx_sample ?(width = 64) ?(height = 24) ?(value = 255) count =
  let rgb = String.init (width * height * 3)
      (fun i -> if i / 3 < count then Char.chr value else Char.chr 0) in
  match Msx_lane.Screen_change.sample ~width ~height ~rgb with
  | Ok s -> s
  | Error message -> fail message
;;

let screen_replay ?(threshold = 8) samples =
  let module S = Msx_lane.Screen_change in
  let cfg : S.config = { sample_interval_frames = 6; stable_samples = 2; cell_threshold = threshold } in
  List.fold_left (fun state s -> S.feed state ~frames:cfg.sample_interval_frames s)
    (S.initial cfg (msx_sample 0)) samples
  |> S.report
;;

let test_screen_change_core () =
  List.iter (fun n ->
    let next = msx_sample n in
    let r = screen_replay [ next; next ] in
    check (option int) "coarse cells from first to last" (Some n) r.differing_cells;
    check bool "any visible difference changes the frame" (n <> 0) r.changed;
    check bool "records observed changes" (n <> 0) r.saw_change;
    check bool "only the stop decision uses tolerance" (n <= 8) r.stable)
    [ 0; 1; 8; 9 ];
  let small = msx_sample 1 in
  let r = screen_replay ~threshold:0 [ small; small ] in
  check bool "strict policy resets on one coarse cell" false r.stable;
  check bool "policy leaves the observation intact" true r.changed;
  let minor = msx_sample ~value:1 1 in
  let r = screen_replay [ minor; minor ] in
  check (option int) "same coarse view" (Some 0) r.differing_cells;
  check bool "sub-cell RGB difference retained" true r.changed;
  let r = screen_replay [ minor; msx_sample 0 ] in
  check bool "returned to starting pixels" false r.changed;
  check bool "transient RGB change retained" true r.saw_change;
  let changed = msx_sample 9 in
  let r = screen_replay [ changed; changed; changed ] in
  check bool "new scene settled after two full intervals" true r.stable;
  let r = screen_replay [ msx_sample ~width:32 ~height:48 0 ] in
  check bool "different dimensions, identical bytes" true r.changed;
  check (option int) "no cell count across a resize" None r.differing_cells;
  check int "resize resets stability" 0 r.stable_run;
  check bool "truncated RGB has no sample" true
    (Result.is_error (Msx_lane.Screen_change.sample ~width:64 ~height:24 ~rgb:""))
;;

let test_step_until_change () =
  with_workspace @@ fun base_path ->
  let r = boot_machine base_path in
  check bool "load completes without ROMs" true (is_completed r);
  (* A ROM-less machine's screen settles once the VDP stops changing: the run
     stops before the budget. The exact frame is machine-dependent, so the
     test pins the properties. *)
  let r =
    dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 120) ]
  in
  check bool "step_until_change completes" true (is_completed r);
  check bool "settles before the budget runs out"
    true
    (frame_of r < Msx_lane.boot_frames + 120);
  (* On an already-settled screen — the key-wait scene shape — the very next
     run reports changed=false, stable=true. *)
  let r =
    dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 120) ]
  in
  check bool "a settled screen reports changed=false (key-wait candidate)"
    true
    (match member "changed" (Tool_result.data r) with
     | Some (`Bool false) -> true
     | _ -> false);
  check bool "a settled screen reports stable=true"
    true
    (match member "stable" (Tool_result.data r) with
     | Some (`Bool true) -> true
     | _ -> false);
  let receipt_int r name =
    match member name (Tool_result.data r) with
    | Some (`Int n) -> n
    | _ -> fail ("missing " ^ name)
  in
  let receipt_bool r name =
    match member name (Tool_result.data r) with
    | Some (`Bool b) -> b
    | _ -> fail ("missing " ^ name)
  in
  check bool "no sampled movement on the bare machine" false (receipt_bool r "saw_change");
  check int "same coarse view" 0 (receipt_int r "differing_cells");
  let declared key =
    let schema =
      (Tool_definition_embedded.schema "masc_msx_step_until_change").Masc_domain.input_schema
    in
    Yojson.Safe.Util.(schema |> member "properties" |> member key |> member "default" |> to_int)
  in
  List.iter (fun key ->
    check int ("uses the declared " ^ key) (declared key) (receipt_int r key))
    ["sample_interval_frames"; "stable_samples"; "cell_threshold"];
  let run budget =
    dispatch ~base_path "masc_msx_step_until_change"
      [ "max_frames", `Int budget; "sample_interval_frames", `Int 2
      ; "stable_samples", `Int 3; "cell_threshold", `Int 0 ]
  in
  let short = run 5 in
  check int "final short sample still runs" 5 (frame_of short - frame_of r);
  check int "short sample included" 3 (receipt_int short "samples");
  check int "only full intervals count" 2 (receipt_int short "stable_run");
  check bool "short budget does not prove stability" false (receipt_bool short "stable");
  let exact = run 6 in
  check bool "settled at budget" true (receipt_bool exact "stable");
  check int "same frame count in observation and report"
    (frame_of exact - frame_of short) (receipt_int exact "frames_run");
  let longer = run 30 in
  check int "custom policy stops early" 6 (frame_of longer - frame_of exact);
  check int "caller tolerance echoed" 0 (receipt_int longer "cell_threshold");
  List.iter (fun (name, n) ->
    let result = dispatch ~base_path "masc_msx_step_until_change" [name, `Int n] in
    check bool ("reject " ^ name) true (rejected result))
    [ "sample_interval_frames", 0; "stable_samples", 0; "cell_threshold", -1
    ; "sample_interval_frames", 301; "stable_samples", 301; "cell_threshold", 1537 ];
  List.iter (fun args ->
    let result = dispatch ~base_path "masc_msx_step_until_change" args in
    check bool "invalid inputs never select the default" true (rejected result))
    [ ["max_frames", `String "huge"]; ["stable_samples", `Float 1.5]
    ; ["cell_threshold", `Null]; ["sample_interval_frames", `Bool true]
    ; ["max_frames", `Int 1; "max_frames", `Int 2] ];
  check int "invalid policies never advance the machine" (frame_of longer)
    (frame_of (dispatch ~base_path "masc_msx_screen" []));
  let r =
    dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 301) ]
  in
  check bool "a budget over the cap is refused" true (rejected r);
  (* The argument is max_frames; the refusal used to call it "frames". *)
  check bool "the refusal names the max_frames argument" true
    (let message = Tool_result.message r and needle = "max_frames" in
     let n = String.length needle in
     let rec go i = i + n <= String.length message && (String.sub message i n = needle || go (i + 1)) in
     go 0);
  let r =
    dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 0) ]
  in
  check bool "a zero budget is refused" true (rejected r)
;;

(* Sprites ride an observation only when asked for (task-1484): the table is
   dead weight in every bitmap-mode screen a playing keeper reads. *)
let test_sprites_on_request () =
  with_workspace @@ fun base_path ->
  let r = boot_machine base_path in
  check bool "load completes without ROMs" true (is_completed r);
  let r = dispatch ~base_path "masc_msx_screen" [] in
  check bool "screen omits sprites by default"
    true
    (member "sprites" (Tool_result.data r) = None);
  let r = dispatch ~base_path "masc_msx_screen" [ ("sprites", `Bool true) ] in
  check bool "sprites=true includes the table"
    true
    (match member "sprites" (Tool_result.data r) with
     | Some (`List _) -> true
     | _ -> false);
  let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 1) ] in
  check bool "step observations omit sprites"
    true
    (member "sprites" (Tool_result.data r) = None)
;;

let test_press_ledger () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let r =
    dispatch ~base_path ~agent:"keeper-a" "masc_msx_press"
      [ ("keys", `List [ `String "space"; `String "right" ])
      ; ("hold_frames", `Int 2)
      ; ("frames", `Int 4)
      ]
  in
  check bool "press completes" true (is_completed r);
  check int "press advances the whole frames count" (Msx_lane.boot_frames + 4) (frame_of r);
  let entries = Msx_lane.ledger () in
  check int "two keys make four edges" 4 (List.length entries);
  let down = List.filter (fun (e : Msx_lane.entry) -> e.down) entries in
  let up = List.filter (fun (e : Msx_lane.entry) -> not e.down) entries in
  check (list int) "downs at the press frame"
    [ Msx_lane.boot_frames; Msx_lane.boot_frames ]
    (List.map (fun (e : Msx_lane.entry) -> e.at_frame) down);
  check (list int) "ups after the hold"
    [ Msx_lane.boot_frames + 2; Msx_lane.boot_frames + 2 ]
    (List.map (fun (e : Msx_lane.entry) -> e.at_frame) up);
  check (list string) "the caller's name is on every edge"
    [ "keeper-a"; "keeper-a"; "keeper-a"; "keeper-a" ]
    (List.map (fun (e : Msx_lane.entry) -> e.who) entries);
  check (list string) "canonical key spelling"
    [ "space"; "right" ]
    (List.map (fun (e : Msx_lane.entry) -> e.key_name) down);
  (* The ledger file mirrors the entries, one JSON object a line. *)
  let path = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "ledger.jsonl" in
  let lines = In_channel.with_open_bin path In_channel.input_all |> String.split_on_char '\n' |> List.filter (( <> ) "") in
  check int "ledger file has one line per edge" 4 (List.length lines);
  (match Yojson.Safe.from_string (List.hd lines) with
   | `Assoc fields ->
     check (option string) "first line is a down edge" (Some "down")
       (match List.assoc_opt "edge" fields with Some (`String s) -> Some s | _ -> None)
   | _ -> fail "ledger line is not an object");
  (* A new load starts a new ledger. *)
  ignore (boot_machine base_path : Tool_result.result);
  check int "reload empties the ledger" 0 (List.length (Msx_lane.ledger ()))
;;

let declared_outcome result =
  Tool_outcome_declaration.of_metadata (Tool_result.metadata result)
;;

(* The input-axis repeat guard drops the output fingerprint to catch a clock,
   so five [masc_msx_step {frames: 300}] in a row -- 25 seconds of play -- had
   a clock's shape to it and ended every game turn of one keeper in a yield
   (2026-09-14). The calls that move the machine declare [Progress] beside the
   observation; a read declares nothing; step_until_change declares only when
   the screen changed, so polling a key-wait scene is still a loop. The bridge
   carries the declaration to the hooks as the tool output's [_meta]. *)
let test_moving_calls_declare_progress () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let progress = Some Tool_outcome_declaration.Progress in
  let outcome =
    testable
      (fun fmt o ->
        Format.pp_print_string fmt
          (match o with Some Tool_outcome_declaration.Progress -> "Progress" | None -> "None"))
      ( = )
  in
  let observation = match Msx_lane.screen () with
    | Ok o -> o
    | Error e -> fail (Msx_lane.error_to_string e)
  in
  let screen_outcome samples =
    Msx_machine_tools.of_screen_change ~tool_name:"masc_msx_step_until_change"
      ~start_time:(Tool_timing.start ()) observation (screen_replay samples)
    |> declared_outcome
  in
  let minor = msx_sample ~value:1 1 in
  check outcome "RGB change under the coarse threshold declares progress" progress
    (screen_outcome [ minor; minor ]);
  check outcome "a transient change does not exempt repeated polls" None
    (screen_outcome [ minor; msx_sample 0 ]);
  let step = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 300) ] in
  check outcome "step declares progress" progress (declared_outcome step);
  check outcome "press declares progress" progress
    (declared_outcome
       (dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "space" ]) ]));
  check outcome "a screen read declares nothing" None
    (declared_outcome (dispatch ~base_path "masc_msx_screen" []));
  ignore
    (dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 120) ]
     : Tool_result.result);
  let settled = dispatch ~base_path "masc_msx_step_until_change" [ ("max_frames", `Int 120) ] in
  check bool "the second run on a settled screen reports changed=false" true
    (match member "changed" (Tool_result.data settled) with Some (`Bool false) -> true | _ -> false);
  check outcome "step_until_change on a settled screen declares nothing" None
    (declared_outcome settled);
  (match Tool_bridge.to_agent_core_typed_result step with
   | Ok { Agent_core.Types._meta; _ } ->
     check bool "the bridge carries the declaration as _meta and the keeper reads Progress" true
       (match Keeper_tool_outcome_metadata.declared _meta with
        | Some Keeper_tool_outcome.Progress -> true
        | Some (Keeper_tool_outcome.No_progress _ | Keeper_tool_outcome.Error _) | None -> false)
   | Error error -> fail ("bridge refused the step result: " ^ error.Agent_core.Types.message))
;;

let test_a_key_is_read_in_either_case_and_by_its_other_name () =
  let same said key =
    check bool (Printf.sprintf "%s presses %s" said key) true
      (match Msx_lane.key_of_string said, Msx_lane.key_of_string key with
       | Ok said, Ok key -> said = key
       | Error _, _ | _, Error _ -> false)
  in
  same "Escape" "esc";
  same "ENTER" "return";
  same "Trigger_A" "trigger_a";
  same "A" "a"
;;

let test_press_validation () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let before = frame_of (dispatch ~base_path "masc_msx_screen" []) in
  let r = dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "banana" ]) ] in
  check bool "an unknown key name is refused" true (rejected r);
  let r = dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "f9" ]) ] in
  check bool "f9 has no matrix place and is refused" true (rejected r);
  let r = dispatch ~base_path "masc_msx_press" [ ("keys", `List []) ] in
  check bool "no keys is refused" true (rejected r);
  let r =
    dispatch ~base_path "masc_msx_press"
      [ ("keys", `List [ `String "space" ]); ("hold_frames", `Int 10); ("frames", `Int 5) ]
  in
  check bool "hold longer than frames is refused" true (rejected r);
  check int "refusals do not move the clock" before
    (frame_of (dispatch ~base_path "masc_msx_screen" []));
  check int "refusals write no ledger edge" 0 (List.length (Msx_lane.ledger ()));
  let loaded = incarnation () in
  Fs_compat.mkdir_p (carts_dir base_path);
  write_cart (carts_dir base_path) "hero.rom" (String.make 0x4000 '\000');
  let failure_class r =
    Option.map Tool_result.tool_failure_class_to_string (Tool_result.failure_class r)
  in
  let r = dispatch ~base_path "masc_msx_load"
    [ ("roms_dir", `String "/nonexistent/roms"); ("cart", `String "hero") ] in
  check (option string) "a roms_dir that names nothing is the caller's argument"
    (Some Tool_result.Workflow_rejection |> Option.map Tool_result.tool_failure_class_to_string)
    (failure_class r);
  check bool "the missing BIOS directory is refused before the machine changes" true
    (took_no_effect r);
  check string "the refused load leaves the loaded machine in place" loaded (incarnation ());
  (* A regular file in the middle of the path names nothing either, and the
     contract puts both under the caller's argument rather than a read
     failure. *)
  let probe = Filename.concat base_path "hero.rom.probe" in
  Out_channel.with_open_bin probe (fun oc -> output_string oc "x");
  let through_file = Filename.concat probe "roms" in
  let r = dispatch ~base_path "masc_msx_load"
    [ ("roms_dir", `String through_file); ("cart", `String "hero") ] in
  check (option string) "a roms_dir through a regular file is the caller's argument"
    (Some Tool_result.Workflow_rejection |> Option.map Tool_result.tool_failure_class_to_string)
    (failure_class r);
  check bool "that refusal also leaves the machine alone" true (took_no_effect r);
  (* The other side of the line: the directory is there and resolves, and the
     ROM inside it is not. The caller named the directory, not the file, so
     this stays a read failure. *)
  let partial_roms = Filename.concat base_path "partial-roms" in
  Fs_compat.mkdir_p partial_roms;
  Out_channel.with_open_bin
    (Filename.concat partial_roms "cbios_main_msx2.rom")
    (fun oc -> output_string oc (String.make 0x8000 '\000'));
  let r = dispatch ~base_path "masc_msx_load"
    [ ("roms_dir", `String partial_roms); ("cart", `String "hero") ] in
  check (option string) "a resolved BIOS directory missing a ROM stays a read failure"
    (Some Tool_result.Runtime_failure |> Option.map Tool_result.tool_failure_class_to_string)
    (failure_class r);
  check bool "the incomplete directory is refused before the machine changes" true
    (took_no_effect r);
  check string "none of the refusals replaced the machine" loaded (incarnation ())
;;

let test_inventory () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  let listed () =
    let r = dispatch ~base_path "masc_msx_meta" [ ("include_inventory", `Bool true) ] in
    check bool "the inventory read completes" true (is_completed r);
    match member "inventory" (Tool_result.data r) with
    | Some inventory ->
      (match member "carts" inventory with
       | Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l
       | _ -> fail "inventory has no carts")
    | None -> fail "no inventory" in
  check (list string) "empty inventory is an empty list" [] (listed ());
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "hero") ] in
  check bool "an unknown name is refused" true (rejected r);
  (* Two images in the inventory: a 16KB one named with .rom, a 32KB one without. *)
  Fs_compat.mkdir_p carts;
  Out_channel.with_open_bin (Filename.concat carts "hero.rom") (fun oc ->
    output_string oc (String.make 0x4000 '\000'));
  Out_channel.with_open_bin (Filename.concat carts "big") (fun oc ->
    output_string oc (String.make 0x8000 '\000'));
  check (list string) "inventory lists both, sorted" [ "big"; "hero.rom" ] (listed ());
  check bool "reading the inventory loads no machine" true (Option.is_none (Msx_lane.frame ()));
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "hero") ] in
  check bool "a name without .rom resolves" true (is_completed r);
  check (option string) "the cartridge is named by its file" (Some "hero.rom")
    (match member "cartridge" (Tool_result.data r) with Some (`String s) -> Some s | _ -> None);
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "big") ] in
  check bool "an exact inventory name resolves" true (is_completed r);
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "nope") ] in
  check bool "an unknown name is still refused" true (rejected r);
  check bool "the refusal names the inventory" true
    (let m = Tool_result.message r in
     let has needle = let ln = String.length needle and lm = String.length m in
       let rec go i = i + ln <= lm && (String.sub m i ln = needle || go (i + 1)) in go 0 in
     has "hero.rom" && has "big")
;;

(* The FM-PAC's BIOS is the operator's fmpac.rom beside the C-BIOS. A load
   that asks for the FM-PAC plugs one only from a file the core takes, and
   the machine keeps it through a checkpoint and a disk swap. MSX has no
   autosave, so those are the only ways a machine outlives its load. A
   folder without the file
   refuses that load, naming the file and the folder; a file of the wrong
   size refuses every load by its name. No refusal replaces the machine. *)
let test_load_plugs_the_fmpac_only_from_a_usable_bios () =
  with_workspace @@ fun base_path ->
  Fs_compat.mkdir_p (carts_dir base_path);
  write_cart (carts_dir base_path) "hero.rom" (String.make 0x4000 '\000');
  let roms_dir = blank_bios_dir base_path in
  let write_fmpac size = write_cart roms_dir "fmpac.rom" (String.make size '\000') in
  let call name args = dispatch ~base_path name args in
  let load extra =
    call "masc_msx_load" ([ ("roms_dir", `String roms_dir); ("cart", `String "hero") ] @ extra) in
  let fmpac = [ ("sound_cartridge", `String "fmpac") ] in
  let sound_cartridge r =
    match member "sound_cartridge" (Tool_result.data r) with
    | Some (`String name) -> Some name
    | _ -> None in
  let failure_class r =
    Option.map Tool_result.tool_failure_class_to_string (Tool_result.failure_class r) in
  let contains ~needle haystack =
    let n = String.length needle and h = String.length haystack in
    let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
    go 0 in
  let r = load fmpac in
  check (option string) "asking without fmpac.rom is a missing dependency"
    (Some (Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable))
    (failure_class r);
  check bool "it took no effect" true (took_no_effect r);
  check bool "it names the file and the folder" true
    (contains ~needle:"fmpac.rom" (Tool_result.message r)
     && contains ~needle:roms_dir (Tool_result.message r));
  check bool "no machine was started" true (Option.is_none (Msx_lane.frame ()));
  check bool "a sound cartridge the lane does not know is refused" true
    (rejected (load [ ("sound_cartridge", `String "opl4") ]));
  let r = load [] in
  check bool "a load that does not ask boots" true (is_completed r);
  check (option string) "with slot 1 empty" None (sound_cartridge r);
  write_fmpac 0x4000;
  let r = load fmpac in
  check bool "with fmpac.rom the load boots" true (is_completed r);
  check (option string) "with the FM-PAC in slot 1" (Some "fmpac") (sound_cartridge r);
  check bool "the checkpoint is saved" true
    (is_completed (call "masc_msx_save" [ ("slot", `String "fmpac") ]));
  ignore (call "masc_msx_eject" [] : Tool_result.result);
  let r = call "masc_msx_restore" [ ("slot", `String "fmpac") ] in
  check bool "the checkpoint restores" true (is_completed r);
  check (option string) "with the FM-PAC still in slot 1" (Some "fmpac") (sound_cartridge r);
  (* A disk swap copies the machine and keeps the outgoing one as a backup
     checkpoint; the FM-PAC stays in both. *)
  List.iter (fun name -> write_cart (carts_dir base_path) name (String.make (720 * 1024) '\xf9'))
    [ "war.dsk"; "peace.dsk" ];
  let r = call "masc_msx_load"
      ([ ("roms_dir", `String roms_dir); ("cart", `String "war.dsk") ] @ fmpac) in
  check (option string) "a disk boots with the FM-PAC" (Some "fmpac") (sound_cartridge r);
  let r = call "masc_msx_change_disk" [ ("disk", `String "peace.dsk") ] in
  check bool "the disk swaps" true (is_completed r);
  check (option string) "the swapped machine keeps the FM-PAC" (Some "fmpac") (sound_cartridge r);
  ignore (call "masc_msx_eject" [] : Tool_result.result);
  let r = call "masc_msx_restore" [ ("slot", `String "before-disk-change") ] in
  check bool "the disk-change backup restores" true (is_completed r);
  check (option string) "with the FM-PAC" (Some "fmpac") (sound_cartridge r);
  let restored = incarnation () in
  write_fmpac 0x3000;
  let r = load [] in
  check (option string) "a 12 KB fmpac.rom fails the read"
    (Some (Tool_result.tool_failure_class_to_string Tool_result.Runtime_failure))
    (failure_class r);
  check bool "on a load that does not ask, naming the file" true
    (took_no_effect r && contains ~needle:"fmpac.rom" (Tool_result.message r));
  check string "the restored machine is left alone" restored (incarnation ())
;;

(* Konami's sound cartridges go in slot 2, which a disk leaves free and a game
   cartridge does not. The machine keeps one through a checkpoint and a disk
   swap. *)
let test_load_plugs_a_slot_2_sound_cartridge_only_beside_a_disk () =
  with_workspace @@ fun base_path ->
  Fs_compat.mkdir_p (carts_dir base_path);
  write_cart (carts_dir base_path) "hero.rom" (String.make 0x4000 '\000');
  List.iter (fun name -> write_cart (carts_dir base_path) name (String.make (720 * 1024) '\xf9'))
    [ "war.dsk"; "peace.dsk" ];
  let roms_dir = blank_bios_dir base_path in
  let call name args = dispatch ~base_path name args in
  let load cart extra =
    call "masc_msx_load" ([ ("roms_dir", `String roms_dir); ("cart", `String cart) ] @ extra) in
  let sound_cartridge r =
    match member "sound_cartridge" (Tool_result.data r) with
    | Some (`String name) -> Some name
    | _ -> None in
  let asks name = [ ("sound_cartridge", `String name) ] in
  let check_kept name =
    let r = load "war.dsk" (asks name) in
    check bool (name ^ ": the disk boots") true (is_completed r);
    check (option string) (name ^ ": with the cartridge") (Some name) (sound_cartridge r);
    check bool (name ^ ": the checkpoint is saved") true
      (is_completed (call "masc_msx_save" [ ("slot", `String "konami") ]));
    let r = call "masc_msx_change_disk" [ ("disk", `String "peace.dsk") ] in
    check (option string) (name ^ ": a disk swap keeps it") (Some name) (sound_cartridge r);
    ignore (call "masc_msx_eject" [] : Tool_result.result);
    let r = call "masc_msx_restore" [ ("slot", `String "konami") ] in
    check (option string) (name ^ ": a restore brings it back") (Some name) (sound_cartridge r)
  in
  List.iter check_kept [ "scc-cart"; "scc+snatcher"; "scc+sd-snatcher"; "scc+expanded" ];
  let running = incarnation () in
  let r = load "hero.rom" (asks "scc+snatcher") in
  check bool "beside a game cartridge it is refused" true (rejected r);
  check string "and the running machine is left alone" running (incarnation ());
  let r = load "war.dsk" [] in
  check (option string) "a disk load that does not ask plugs none" None (sound_cartridge r)
;;

(* The mapper of a cartridge comes from the operator's softwaredb.xml when that
   lists the image and names a mapper the core has, else from the core's guess,
   and the load says which. A file that is no database, or is cut short, refuses a
   cartridge by its name and leaves the machine alone; a disk has no mapper to look up. *)
let test_load_picks_the_mapper_from_the_software_database () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  Fs_compat.mkdir_p carts;
  let rom = String.make 0x20000 '\000' in
  write_cart carts "hero.rom" rom;
  write_cart carts "war.dsk" (String.make (720 * 1024) '\xf9');
  let roms_dir = blank_bios_dir base_path in
  let write_database = write_cart (Filename.dirname carts) "softwaredb.xml" in
  let listing entry = "<softwaredb><software title=\"Hero\">" ^ entry ^ "</software></softwaredb>" in
  let load cart =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String roms_dir); ("cart", `String cart) ] in
  let picked r = List.map (fun (name, value) -> name, Yojson.Safe.to_string value)
    (match member "cartridge_mapper" (Tool_result.data r) with
     | Some (`Assoc fields) -> fields
     | Some _ | None -> fail ("no cartridge_mapper in " ^ Tool_result.message r)) in
  let mapper = list (pair string string) in
  let guessed reason = [ "name", {|"konami"|}; "source", {|"guess"|}; "reason", reason ] in
  check mapper "with no database it is a guess" (guessed {|"no_database"|}) (picked (load "hero"));
  let hash = Sha1.hex rom in
  write_database (listing (Printf.sprintf {|<rom sha1="%s" type="R-Type"/>|} hash));
  check mapper "the database names it" [ "name", {|"r-type"|}; "source", {|"database"|} ]
    (picked (load "hero"));
  (* openMSX's files before 22 *)
  write_database
    (listing
       (Printf.sprintf "<dump><megarom><type>CrossBlaim</type><hash>%s</hash></megarom></dump>" hash));
  check mapper "in the older shape too" [ "name", {|"crossblaim"|}; "source", {|"database"|} ]
    (picked (load "hero"));
  write_database (listing (Printf.sprintf {|<rom sha1="%s" type="R-Type"/>|} (Sha1.hex "another")));
  check mapper "an image it does not list is a guess" (guessed {|"not_listed"|})
    (picked (load "hero"));
  write_database (listing (Printf.sprintf {|<rom sha1="%s"/>|} hash));
  check mapper "so is one it lists without a type" (guessed {|"listed_without_type"|})
    (picked (load "hero"));
  write_database (listing (Printf.sprintf {|<rom sha1="%s" type="Halnote"/>|} hash));
  check mapper "and one with a mapper the core does not have"
    (guessed {|"not_emulated"|} @ [ "database_type", {|"Halnote"|} ])
    (picked (load "hero"));
  let running = incarnation () in
  List.iter (fun (label, database) ->
    write_database database;
    let r = load "hero" in
    check (option string) (label ^ " fails the read")
      (Some (Tool_result.tool_failure_class_to_string Tool_result.Runtime_failure))
      (Option.map Tool_result.tool_failure_class_to_string (Tool_result.failure_class r));
    check bool (label ^ ": before anything changed") true (took_no_effect r);
    check bool (label ^ ": naming the file") true
      (String_util.contains_substring (Tool_result.message r) "softwaredb.xml");
    check string (label ^ ": the running machine is left alone") running (incarnation ()))
    [ "a file that is no database", "not a database"
      (* the cut is behind another game, so this one would pass for unlisted *)
    ; ( "a database cut short"
      , Printf.sprintf {|<softwaredb><software title="Another"><rom sha1="%s" type="R-Type"/>|}
          (Sha1.hex "another") ) ];
  let r = load "war.dsk" in
  check bool "a disk loads without it" true (is_completed r);
  check bool "and has no mapper" true
    (member "cartridge_mapper" (Tool_result.data r) = Some `Null)
;;

(* A cartridge or disk loaded with no C-BIOS used to "succeed": the machine ran
   blind, the screen stayed black, and step and press changed nothing. With no
   BIOS in any source the load is now refused as a missing dependency that names
   the ROMs, and the machine that was running is left alone. *)
let test_image_without_bios_is_refused () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  Fs_compat.mkdir_p carts;
  write_cart carts "hero.rom" (String.make 0x4000 '\000');
  let load () = dispatch ~base_path "masc_msx_load" [ ("cart", `String "hero") ] in
  let contains ~needle haystack =
    let n = String.length needle and h = String.length haystack in
    let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
    go 0 in
  let refused r =
    check (option string) "the refusal is a missing dependency"
      (Some (Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable))
      (Option.map Tool_result.tool_failure_class_to_string (Tool_result.failure_class r));
    check bool "it took no effect" true (took_no_effect r);
    List.iter (fun rom ->
      check bool ("it names " ^ rom) true (contains ~needle:rom (Tool_result.message r)))
      [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ] in
  refused (load ());
  check bool "no machine was started" true (Option.is_none (Msx_lane.frame ()));
  (* The same holds with a machine running: it is not replaced by a blind one. *)
  ignore (boot_machine base_path);
  let running = incarnation () in
  refused (load ());
  check string "the running machine is left alone" running (incarnation ());
  (* With the BIOS in the Add-on's inventory, the same call boots. *)
  let bios = Filename.concat (Filename.dirname carts) "bios" in
  Fs_compat.mkdir_p bios;
  List.iter (fun (name, size) -> write_cart bios name (String.make size '\000'))
    [ "cbios_main_msx2.rom", 32768; "cbios_logo_msx2.rom", 16384; "cbios_sub.rom", 16384 ];
  check bool "the inventory BIOS lets the same load boot" true (is_completed (load ()))

(* At the lane, the BIOS is a value. Absent refuses an image; the only way to
   start a machine without one is Msx_lane.For_testing. *)
let test_lane_boot_needs_a_bios_value () =
  with_workspace @@ fun base_path ->
  let ledger_dir = Filename.concat base_path "ledger" in
  let cart = Filename.concat base_path "hero.rom" in
  Out_channel.with_open_bin cart (fun oc -> output_string oc (String.make 0x4000 '\000'));
  List.iter (fun (label, image) ->
    match Msx_lane.load ~ledger_dir ~bios:Msx_lane.Absent ~rom_db:None ~image ~sound_cartridge:None with
    | Error (Msx_lane.Dependency_unavailable message) ->
      check bool (label ^ " names the main ROM") true
        (let needle = "cbios_main_msx2.rom" in
         let n = String.length needle in
         let rec go i = i + n <= String.length message && (String.sub message i n = needle || go (i + 1)) in
         go 0)
    | Error e -> fail (label ^ ": wrong refusal " ^ Msx_lane.error_to_string e)
    | Ok _ -> fail (label ^ ": an image must not boot without a BIOS"))
    [ "a cartridge", Msx_lane.Cartridge_file cart; "a disk", Msx_lane.Disk_file cart ];
  check bool "the refusals started no machine" true (Option.is_none (Msx_lane.frame ()));
  (match Msx_lane.For_testing.load_bare_machine ~ledger_dir with
   | Ok _ -> ()
   | Error e -> fail (Msx_lane.error_to_string e));
  check bool "a bare machine is started by naming it" true (Option.is_some (Msx_lane.frame ()))

(* A load replaces the running machine and truncates its input ledger. With no
   image named it used to do exactly that and call the result an inventory, so
   a keeper that only wanted a list lost its game. *)
let test_load_without_media_changes_nothing () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path);
  let pressed = dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "space" ]) ] in
  check bool "the machine has progress to lose" true (is_completed pressed);
  let identity = incarnation () and ledger = Msx_lane.ledger () in
  let frame = frame_of (dispatch ~base_path "masc_msx_screen" []) in
  List.iter (fun (label, args) ->
    let r = dispatch ~base_path "masc_msx_load" args in
    check bool (label ^ " is refused") true (rejected r);
    check string (label ^ " keeps the machine") identity (incarnation ());
    check bool (label ^ " keeps the ledger") true (ledger = Msx_lane.ledger ());
    check int (label ^ " keeps the clock") frame (frame_of (dispatch ~base_path "masc_msx_screen" [])))
    [ "a load with no arguments", []
    ; "a load naming only a BIOS directory", [ ("roms_dir", `String "") ]
    ; "a load with an empty cart", [ ("cart", `String "") ]
    ; "a load with a blank cart", [ ("cart", `String "   ") ] ]
;;

(* --- arcade relay -----------------------------------------------------------
   The relay is judged on the Board it posts to: the JSONL board boots in the
   test workspace, loads go through the tool handler, and the persisted posts
   are read back. A load announces a change of medium only. *)

let medium =
  testable
    (fun fmt m ->
      Format.pp_print_string fmt
        (match m with
         | Msx_lane.Cartridge n -> "cartridge:" ^ n
         | Msx_lane.Disk n -> "disk:" ^ n))
    ( = )
;;

let has_sub ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec loop i =
    if i + n > h then false
    else if String.sub haystack i n = needle then true
    else loop (i + 1)
  in
  n = 0 || loop 0
;;

let announced ~name ~kind = name ^ " (" ^ kind ^ ")"

(* The medium an announcement names, by name and kind rather than by its
   exact Korean prose. A text that names none of them stays as it is. *)
let announced_medium text =
  [ ("hero.rom", "카트리지"); ("big", "카트리지"); ("war.dsk", "디스크") ]
  |> List.find_opt (fun (name, kind) -> has_sub ~needle:name text && has_sub ~needle:kind text)
  |> function
  | Some (name, kind) -> announced ~name ~kind
  | None -> text
;;

(* What this test agent's arcade posts announce, sorted: the board's own order
   (Hot) is not what is under test. *)
let arcade_posts () =
  Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:200 ()
  |> List.filter_map (fun (post : Board.post) ->
    if String.equal post.title "MSX 아케이드"
       && String.equal (Board.Agent_id.to_string post.author) "msx-test"
    then Some (announced_medium post.body)
    else None)
  |> List.sort String.compare
;;

(* The board reads its directory from the workspace this process has chosen
   and forces its store once per process, so the store is reset to this
   workspace and the process is left as found for the tests after: no
   backend, and the workspace chosen before. *)
let with_board base_path f =
  Eio_main.run @@ fun _env ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
    f
;;

(* A cartridge is named in the inventory, never addressed. A path to a file
   that exists is refused as a path, a name cannot climb out of carts/, and
   only a regular file in carts/ is a cartridge. *)
let test_cart_is_a_name_never_a_path () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  Fs_compat.mkdir_p carts;
  write_cart carts "hero.rom" (String.make 0x4000 '\000');
  write_cart carts "game.dsk" "";
  let outside = Filename.concat base_path "outside.rom" in
  Out_channel.with_open_bin outside (fun oc -> output_string oc (String.make 0x4000 '\000'));
  Sys.mkdir (Filename.concat carts "folder.rom") 0o755;
  Unix.symlink "/nonexistent-target" (Filename.concat carts "dangling.rom");
  let load name =
    dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String name) ] in
  check bool "an inventory name loads" true (is_completed (load "hero"));
  let loaded = incarnation () in
  List.iter (fun (label, name) ->
    let r = load name in
    check bool (label ^ " is refused") true (rejected r);
    check string (label ^ " leaves the loaded machine alone") loaded (incarnation ()))
    [ "an absolute path to an existing file", outside
    ; "a relative path out of the inventory", "../../../outside.rom"
    ; "a path inside the inventory", "./hero.rom"
    ; "a name with a separator", "sub/hero.rom"
    ; "a dot file", ".hidden"
    ; "a directory", "folder.rom"
    ; "a link that points nowhere", "dangling.rom"
    ];
  let swap name = dispatch ~base_path "masc_msx_change_disk" [ ("disk", `String name) ] in
  check bool "a disk is refused by path too" true (rejected (swap (Filename.concat carts "game.dsk")))
;;

(* Reloading the cartridge in the slot or the disk in the drive posts nothing;
   a different cartridge or disk posts once more; a BIOS-only boot, an unknown
   name and a rejected disk boot leave the count where it was. *)
let test_arcade_relay_posts_once_per_medium_change () =
  with_workspace @@ fun base_path ->
  let carts = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts" in
  List.iter (fun d -> if not (Sys.file_exists d) then Sys.mkdir d 0o755)
    [ Filename.concat base_path ".masc"; Filename.dirname carts; carts ];
  write_cart carts "hero.rom" (String.make 0x4000 '\000');
  write_cart carts "big" (String.make 0x4000 '\000');
  write_cart carts "war.dsk" (String.make (720 * 1024) '\xf9');
  write_cart carts "short.dsk" "";
  with_board base_path @@ fun () ->
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  let load name =
    dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String name) ]
  in
  let posts = list string in
  check posts "the board holds no arcade post before the first load" [] (arcade_posts ());
  check bool "the first load completes" true (is_completed (load "hero"));
  let hero = announced ~name:"hero.rom" ~kind:"카트리지" in
  check posts "the first load is announced" [ hero ] (arcade_posts ());
  check bool "reloading the same cartridge completes" true (is_completed (load "hero"));
  check posts "the same cartridge again is not announced" [ hero ] (arcade_posts ());
  check bool "loading another cartridge completes" true (is_completed (load "big"));
  let expected = List.sort String.compare [ hero; announced ~name:"big" ~kind:"카트리지" ] in
  check posts "a different cartridge is announced" expected (arcade_posts ());
  check bool "an unknown name is rejected" true (rejected (load "nope"));
  check posts "an unknown name is not announced" expected (arcade_posts ());
  let running = incarnation () in
  check bool "a load with no image is rejected" true
    (rejected (dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String "") ]));
  check string "and leaves the running machine in place" running (incarnation ());
  check posts "a load with no image is not announced" expected (arcade_posts ());
  check bool "a disk loads" true (is_completed (load "war"));
  let expected = List.sort String.compare (announced ~name:"war.dsk" ~kind:"디스크" :: expected) in
  check posts "the disk is announced" expected (arcade_posts ());
  check bool "reloading the same disk completes" true (is_completed (load "war.dsk"));
  check posts "the same disk again is not announced" expected (arcade_posts ());
  check bool "an unreadable boot sector is rejected" true (rejected (load "short"));
  check posts "a rejected disk boot is not announced" expected (arcade_posts ())
;;

(* A restore that brings another game is announced as a load is, so the board's
   last word names the game on the screen. A save, and a restore or a load of
   the game that is there already, announce nothing. *)
let test_a_restore_announces_the_game_it_brings () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  Fs_compat.mkdir_p carts;
  List.iter (fun name -> write_cart carts name (String.make 0x4000 '\000')) [ "hero.rom"; "big" ];
  with_board base_path @@ fun () ->
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  let completes what name args =
    check bool what true (is_completed (dispatch ~base_path name args)) in
  let load name =
    completes (name ^ " loads") "masc_msx_load"
      [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String name) ] in
  let restore () = completes "hero is restored" "masc_msx_restore" [ ("slot", `String "hero") ] in
  let posts what expected =
    check (list string) what (List.sort String.compare expected) (arcade_posts ()) in
  let hero = announced ~name:"hero.rom" ~kind:"카트리지" in
  let big = announced ~name:"big" ~kind:"카트리지" in
  load "hero";
  completes "hero is saved" "masc_msx_save" [ ("slot", `String "hero") ];
  load "big";
  posts "the loads are announced and the save is not" [ hero; big ];
  restore ();
  posts "a restore of another game is announced" [ hero; big; hero ];
  load "hero";
  restore ();
  posts "the game that is there already is not" [ hero; big; hero ]
;;

(* The Board relay may yield and be cancelled after the machine is installed.
   The activity callback must have run before that optional side effect starts. *)
let test_load_activity_precedes_board_relay () =
  with_workspace @@ fun base_path ->
  let carts = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts" in
  List.iter (fun d -> if not (Sys.file_exists d) then Sys.mkdir d 0o755)
    [ Filename.concat base_path ".masc"; Filename.dirname carts; carts ];
  write_cart carts "hero.rom" (String.make 0x4000 '\000');
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  Fun.protect ~finally:(fun () -> ignore (Msx_lane.eject ())) (fun () ->
    let notified = ref false in
    let relay ~author:_ _message =
      check bool "activity reached the Lane before Board relay" true !notified;
      raise Exit
    in
    let interrupted =
      try
        ignore
          (Msx_machine_tools.handle_load ~tool_name:"masc_msx_load"
             ~start_time:(Tool_timing.start ()) ~base_path ~agent_name:"msx-test"
             ~after_load:(fun () -> notified := true) ~relay
             (`Assoc [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "hero") ]));
        false
      with Exit -> true
    in
    check bool "the relay interrupted the response" true interrupted;
    check bool "the machine was installed before relay" true
      (Option.is_some (Msx_lane.frame ())))
;;

(* Two loads of one cartridge at once. The lane serialises them and reads
   each transition inside that critical section, so whichever load takes the
   lock first starts from no machine and the other starts from the cartridge:
   between them the cartridge is announced once. *)
let test_concurrent_loads_announce_the_medium_once () =
  with_workspace @@ fun base_path ->
  let ledger_dir = Filename.concat base_path "ledger" in
  let cart_path = Filename.concat base_path "hero.rom" in
  Out_channel.with_open_bin cart_path (fun oc -> output_string oc (String.make 0x4000 '\000'));
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  let racers = 2 in
  let arrived = Atomic.make 0 in
  let load () =
    Atomic.incr arrived;
    while Atomic.get arrived < racers do Domain.cpu_relax () done;
    load_blank_bios_image ~ledger_dir (Msx_lane.Cartridge_file cart_path)
  in
  let transitions =
    List.init racers (fun _ -> Domain.spawn load)
    |> List.map (fun domain ->
      match Domain.join domain with
      | Ok (loaded : Msx_lane.loaded) -> loaded.transition
      | Error e -> fail (Msx_lane.error_to_string e))
  in
  let hero = Some (Msx_lane.Cartridge "hero.rom") in
  check (list (option medium)) "both loads leave the cartridge in the slot" [ hero; hero ]
    (List.map (fun (t : Msx_lane.transition) -> t.after) transitions);
  check (list (option medium)) "one load started from no machine, the other from the cartridge"
    [ None; hero ]
    (List.sort compare (List.map (fun (t : Msx_lane.transition) -> t.before) transitions));
  check (list string) "the cartridge is announced once between them"
    [ announced ~name:"hero.rom" ~kind:"카트리지" ]
    (List.filter_map
       (Msx_machine_tools.arcade_announcement ~agent_name:"msx-test")
       transitions
     |> List.map announced_medium)
;;

(* A .dsk image resolves in the same inventory and lands in the drive: the
   observation names it under "disk" with no cartridge (the interface ROM the
   core rides in the slot takes it), and a ROM-less load still completes —
   the image is synthetic, no BIOS is around to boot it. *)
let test_disk_load () =
  with_workspace @@ fun base_path ->
  let carts = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts" in
  List.iter (fun d -> if not (Sys.file_exists d) then Sys.mkdir d 0o755)
    [ Filename.concat base_path ".masc"; Filename.dirname carts; carts ];
  Out_channel.with_open_bin (Filename.concat carts "war.dsk") (fun oc ->
    output_string oc (String.make (720 * 1024) '\xf9'));
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "war") ] in
  check bool "a name ending in .dsk resolves and loads" true (is_completed r);
  check (option string) "the disk is named under disk" (Some "war.dsk")
    (match member "disk" (Tool_result.data r) with Some (`String s) -> Some s | _ -> None);
  check (option string) "no cartridge is claimed while a disk runs" None
    (match member "cartridge" (Tool_result.data r) with Some (`String s) -> Some s | _ -> None);
  let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "war.dsk") ] in
  check bool "the full file name resolves too" true (is_completed r)
;;

let test_rejected_disk_preserves_machine () =
  with_workspace @@ fun base_path ->
  let loaded = boot_machine base_path in
  check bool "initial machine load completes" true (is_completed loaded);
  let pressed = dispatch ~base_path "masc_msx_press"
    [ ("keys", `List [ `String "space" ]); ("hold_frames", `Int 2); ("frames", `Int 4) ]
  in
  check bool "initial input completes" true (is_completed pressed);
  let before = dispatch ~base_path "masc_msx_screen" [] |> frame_of in
  let ledger_dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
  let ledger_path = Filename.concat ledger_dir "ledger.jsonl" in
  let ledger_before = In_channel.with_open_bin ledger_path In_channel.input_all in
  check bool "input ledger contains prior progress" true (ledger_before <> "");
  let check_preserved () =
    check int "rejected disk preserves current frame" before
      (dispatch ~base_path "masc_msx_screen" [] |> frame_of);
    check string "rejected disk does not truncate input ledger" ledger_before
      (In_channel.with_open_bin ledger_path In_channel.input_all)
  in
  List.iter (fun size ->
    let disk_path = Filename.concat base_path (Printf.sprintf "short-%d.dsk" size) in
    Out_channel.with_open_bin disk_path (fun oc -> output_string oc (String.make size '\000'));
    (match load_blank_bios_image ~ledger_dir (Msx_lane.Disk_file disk_path) with
     | Error (Msx_lane.Invalid_request _) -> ()
     | Error e -> fail (Msx_lane.error_to_string e)
     | Ok _ -> fail "unreadable boot sector must reject load");
    check_preserved ()
  ) [0; 511];
  Fs_compat.mkdir_p (carts_dir base_path);
  Out_channel.with_open_bin (Filename.concat (carts_dir base_path) "short-0.dsk") (fun oc ->
    output_string oc "");
  let failed_load = dispatch ~base_path "masc_msx_load"
    [ ("roms_dir", `String (blank_bios_dir base_path)); ("cart", `String "short-0.dsk") ]
  in
  check bool "public load reports disk boot rejection" true (rejected failed_load);
  check_preserved ()
;;

(* With a BIOS and a real .dsk on this host, the boot chain runs: the load
   itself carries the warm-up replay (disk_boot_frames + boot_frames), then
   the machine keeps stepping and the clock advances frame by frame. CI has no
   ROM images (they are not in the repository), so without MSX_ROMS and
   MSX_DISK this case records that it did not run instead of pretending to. *)
let test_disk_boot_smoke () =
  match Sys.getenv_opt "MSX_ROMS", Sys.getenv_opt "MSX_DISK" with
  | Some roms, Some disk when roms <> "" && disk <> "" ->
    with_workspace @@ fun base_path ->
    Fs_compat.mkdir_p (carts_dir base_path);
    Unix.symlink disk (Filename.concat (carts_dir base_path) "host-disk.dsk");
    let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String roms); ("cart", `String "host-disk.dsk") ] in
    check bool "load with a BIOS and a disk completes" true (is_completed r);
    check int "the load clock carries the warm-up replay"
      (Msx_lane.disk_boot_frames + Msx_lane.boot_frames) (frame_of r);
    let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 300) ] in
    check bool "the machine steps past the boot" true (is_completed r);
    check int "the clock is replay plus boot plus the step"
      (Msx_lane.disk_boot_frames + Msx_lane.boot_frames + 300) (frame_of r);
    (* HALT is a normal VSync wait mid-boot, not a fault — the smoke's claim
       is that the chain keeps observing a named mode. *)
    check bool "a display mode is named" true
      (match member "mode" (Tool_result.data r) with Some (`String m) -> String.length m > 0 | _ -> false)
  | _ -> Printf.printf "not run: MSX_ROMS and MSX_DISK are unset on this host\n%!"
;;

let test_checkpoint_roundtrip () =
  with_workspace @@ fun base_path ->
  let call name args = dispatch ~base_path name args in
  let load = boot_machine base_path in
  check bool "initial machine loaded" true (is_completed load);
  let press = call "masc_msx_press" ["keys", `List [`String "space"]; "frames", `Int 7] in
  check bool "input recorded" true (is_completed press);
  let before = frame_of press and ledger_before = Msx_lane.ledger () in
  let save = call "masc_msx_save" ["slot", `String "campaign"] in
  check bool "checkpoint saved" true (is_completed save);
  check int "saving does not advance" before (frame_of save);
  let dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
  let path = Filename.concat (Filename.concat dir "saves") "campaign.json" in
  check bool "checkpoint is durable bytes" true (String.length (In_channel.with_open_bin path In_channel.input_all) > 0);
  ignore (call "masc_msx_step" ["frames", `Int 13] : Tool_result.result);
  ignore (call "masc_msx_eject" [] : Tool_result.result);
  let restore = call "masc_msx_restore" ["slot", `String "campaign"] in
  check bool "checkpoint restored after eject" true (is_completed restore);
  check int "restored original frame" before (frame_of restore);
  check bool "input history restored" true (Msx_lane.ledger () = ledger_before);
  List.iter (fun slot ->
    check bool "unsafe slot refused" true (rejected (call "masc_msx_save" ["slot", `String slot]));
    check int "bad slot preserves machine" before (frame_of (call "masc_msx_screen" []))
  ) [""; ".."; "../escape"; "with/slash"; "with space"];
  Out_channel.with_open_bin path (fun oc -> output_string oc "{broken");
  check bool "corrupt checkpoint refused" true (rejected (call "masc_msx_restore" ["slot", `String "campaign"]));
  check int "corrupt checkpoint preserves machine" before (frame_of (call "masc_msx_screen" []));
  check bool "corrupt checkpoint preserves ledger" true (Msx_lane.ledger () = ledger_before)
;;

let listed_slots listing =
  match member "checkpoints" (Tool_result.data listing) with
  | Some (`List rows) ->
    List.filter_map
      (fun row ->
        match member "slot" row with Some (`String slot) -> Some slot | _ -> None)
      rows
  | _ -> fail "no checkpoints in the listing"
;;

(* A restore replaces the machine every watcher shows, so a call that names no
   slot picks none: it lists what is saved and leaves the machine alone. *)
let test_restore_without_a_slot_lists_and_restores_nothing () =
  with_workspace @@ fun base_path ->
  let call name args = dispatch ~base_path name args in
  check bool "machine loaded" true (is_completed (boot_machine base_path));
  check bool "quick saved" true
    (is_completed (call "masc_msx_save" ["slot", `String "quick"]));
  check bool "campaign saved" true
    (is_completed (call "masc_msx_save" ["slot", `String "campaign"]));
  let stepped = frame_of (call "masc_msx_step" ["frames", `Int 13]) in
  let history = incarnation () in
  (* Times set so the newest-first order is the test's, not the clock's. *)
  let saves = Filename.concat (Filename.concat base_path ".masc/msx") "saves" in
  List.iter
    (fun (name, t) -> Unix.utimes (Filename.concat saves (name ^ ".json")) t t)
    [ ("campaign", 100.); ("quick", 200.) ];
  let listing = call "masc_msx_restore" [] in
  check bool "the listing completes" true (is_completed listing);
  check (list string) "both saved slots, newest first, not by name" [ "quick"; "campaign" ]
    (listed_slots listing);
  let next_cursor result =
    match member "next_cursor" (Tool_result.data result) with
    | Some (`String cursor) -> Some cursor
    | None -> None
    | Some _ -> fail "next_cursor is not a string"
  in
  check bool "one page holds them all" true (next_cursor listing = None);
  let first = call "masc_msx_restore" [ "limit", `Int 1 ] in
  check (list string) "a page of one" [ "quick" ] (listed_slots first);
  let rest =
    match next_cursor first with
    | Some cursor -> call "masc_msx_restore" [ "limit", `Int 1; "cursor", `String cursor ]
    | None -> fail "a slot remains"
  in
  check (list string) "the cursor resumes after it" [ "campaign" ] (listed_slots rest);
  check bool "and the last page has no cursor" true (next_cursor rest = None);
  check int "the machine stays where it was" stepped
    (frame_of (call "masc_msx_screen" []));
  check bool "the machine keeps its history" true (incarnation () = history);
  check bool "a named slot still restores" true
    (is_completed (call "masc_msx_restore" ["slot", `String "quick"]))
;;

(* A worker keeps a fixed number of slots. Past it a save under a new name is
   refused and writes nothing; a save over a kept name still goes, and a
   delete makes room without a machine. *)
let test_delete_and_slot_cap () =
  with_workspace @@ fun base_path ->
  let two =
    match Machine_checkpoint.slot_cap_of_int 2 with
    | Ok cap -> cap
    | Error message -> fail message
  in
  let save slot = dispatch ~base_path ~slot_cap:two "masc_msx_save" [ "slot", `String slot ] in
  let delete fields = dispatch ~base_path "masc_msx_delete" fields in
  let saves = Filename.concat (Filename.concat base_path ".masc/msx") "saves" in
  let kept slot = Sys.file_exists (Filename.concat saves (slot ^ ".json")) in
  check bool "machine loaded" true (is_completed (boot_machine base_path));
  check bool "a first name" true (is_completed (save "a"));
  check bool "a second name" true (is_completed (save "b"));
  let full = save "c" in
  check bool "a third name past the cap is refused" true (rejected full);
  check bool "and the refusal says how many to delete, with which tool" true
    (let message = Tool_result.message full
     and needle = "delete 1 of them with masc_machine_delete" in
     let n = String.length needle in
     let rec go i =
       i + n <= String.length message && (String.sub message i n = needle || go (i + 1))
     in
     go 0);
  check bool "nothing was written" false (kept "c");
  check bool "a save over a kept name needs no room" true (is_completed (save "a"));
  check bool "a slot never saved is refused" true (rejected (delete [ "slot", `String "never" ]));
  check bool "a delete without a slot is refused" true (rejected (delete []));
  check bool "both kept slots are still there" true (kept "a" && kept "b");
  check bool "machine ejected" true (is_completed (dispatch ~base_path "masc_msx_eject" []));
  let deleted = delete [ "slot", `String "b" ] in
  check bool "a delete needs no machine" true (is_completed deleted);
  check bool "the delete says which slot went" true
    (member "deleted" (Tool_result.data deleted) = Some (`String "b"));
  check bool "and takes its file" false (kept "b");
  check bool "machine loaded again" true (is_completed (boot_machine base_path));
  check bool "the freed place takes a new name" true (is_completed (save "c"))
;;

(* The backup of a disk change is the machine's own. A save or a delete to its
   name is refused, so a disk change never replaces what a caller saved. It
   takes no room from callers, and it is listed and restored like any slot. *)
let test_the_disk_change_backup_is_the_machines_own () =
  with_workspace @@ fun base_path ->
  let carts = carts_dir base_path in
  Fs_compat.mkdir_p carts;
  List.iter (fun name -> write_cart carts name (String.make (720 * 1024) '\xf9'))
    [ "war.dsk"; "peace.dsk" ];
  let one =
    match Machine_checkpoint.slot_cap_of_int 1 with
    | Ok cap -> cap
    | Error message -> fail message
  in
  let call name args = dispatch ~base_path ~slot_cap:one name args in
  let backup = "before-disk-change" in
  let listed () = listed_slots (call "masc_msx_restore" []) in
  check bool "a disk boots" true
    (is_completed
       (call "masc_msx_load"
          [ "roms_dir", `String (blank_bios_dir base_path); "cart", `String "war.dsk" ]));
  List.iter
    (fun name ->
      check bool ("a save as " ^ name ^ " is refused") true
        (rejected (call "masc_msx_save" [ "slot", `String name ])))
    [ backup; "Before-Disk-Change" ];
  check (list string) "and writes nothing" [] (listed ());
  check bool "the disk changes" true
    (is_completed (call "masc_msx_change_disk" [ "disk", `String "peace.dsk" ]));
  check (list string) "the backup is listed" [ backup ] (listed ());
  check bool "a delete of it is refused" true
    (rejected (call "masc_msx_delete" [ "slot", `String backup ]));
  check bool "the one place is still free for a caller" true
    (is_completed (call "masc_msx_save" [ "slot", `String "mine" ]));
  check bool "the backup restores" true
    (is_completed (call "masc_msx_restore" [ "slot", `String backup ]))
;;

let test_restore_listing_names_only_regular_slot_files () =
  with_workspace @@ fun base_path ->
  let call name args = dispatch ~base_path name args in
  check bool "machine loaded" true (is_completed (boot_machine base_path));
  check (list string) "no saves directory lists nothing" []
    (listed_slots (call "masc_msx_restore" []));
  let saves = Filename.concat (Filename.concat base_path ".masc/msx") "saves" in
  Fs_compat.mkdir_p saves;
  let write name =
    Out_channel.with_open_bin (Filename.concat saves name) (fun oc -> output_string oc "{}")
  in
  write "kept.json";
  write "not a slot.json";
  write "notes.txt";
  Sys.mkdir (Filename.concat saves "folder.json") 0o700;
  check (list string) "only a regular file with a slot name is listed" [ "kept" ]
    (listed_slots (call "masc_msx_restore" []))
;;

let test_restore_refuses_arguments_that_are_not_one_slot () =
  with_workspace @@ fun base_path ->
  let call name args = dispatch ~base_path name args in
  check bool "machine loaded" true (is_completed (boot_machine base_path));
  (* A slot that exists, so the pair below is refused for being a pair. *)
  check bool "quick saved" true
    (is_completed (call "masc_msx_save" ["slot", `String "quick"]));
  List.iter
    (fun (label, args) ->
      check bool label false (is_completed (call "masc_msx_restore" args)))
    [ "an empty slot name", [ "slot", `String "" ]
    ; "a null slot", [ "slot", `Null ]
    ; "an unknown field instead of a slot", [ "frames", `Int 1 ]
    ; "a slot with a path", [ "slot", `String "../escape" ]
    ; "a cursor beside a slot", [ "slot", `String "quick"; "cursor", `String "abc" ]
    ; "a limit beside a slot", [ "slot", `String "quick"; "limit", `Int 1 ]
    ; "a cursor this tool did not issue", [ "cursor", `String "abc" ]
    ; "a limit of 0", [ "limit", `Int 0 ]
    ]
;;

let lane_observation label = function
  | Ok observation -> observation
  | Error error -> fail (label ^ ": " ^ Msx_lane.error_to_string error)
;;

(* Synthetic firmware and guest code exercise the disk BIOS through CPU
   execution. SPACE reads sector 1 onto the screen; RETURN writes '!' to it.
   Disk A's boot code first writes '~', so reinserting the original image
   instead of the guest-modified image is observable. No commercial ROMs. *)
let disk_swap_fixture base_path =
  let roms = Filename.concat base_path "synthetic-bios" in
  Sys.mkdir roms 0o755;
  let main = Bytes.make 32768 '\000' in
  List.iteri (fun i n -> Bytes.set main i (Char.chr n))
    [0x3e;0xc0;0xd3;0xa8;0x18;0xfe];
  List.iter (fun (name, bytes) ->
    Out_channel.with_open_bin (Filename.concat roms name) (fun oc -> output_bytes oc bytes))
    [ "cbios_main_msx2.rom", main
    ; "cbios_logo_msx2.rom", Bytes.make 16384 '\000'
    ; "cbios_sub.rom", Bytes.make 16384 '\000' ];
  let disk = Bytes.make 1024 '\000' in
  let code offset bytes =
    List.iteri (fun i n -> Bytes.set disk (offset + i) (Char.chr n)) bytes in
  code 0x1e [0x3e;0x7e;0xcd;0x00;0xc1;0xc3;0x50;0xc0];
  code 0x50 [
    0x3e;0x07;0xd3;0xaa;0xdb;0xa9;0xe6;0x80; (* RETURN at row 7, bit 7 *)
    0x20;0x05;0x3e;0x21;0xcd;0x00;0xc1;
    0x3e;0x08;0xd3;0xaa;0xdb;0xa9;0xe6;0x01; (* SPACE at row 8, bit 0 *)
    0xc2;0x50;0xc0;0xcd;0x40;0xc1;0xc3;0x50;0xc0 ];
  code 0x100 [
    0x32;0x00;0xc2; (* LD (C200),A *)
    0xaf;0x01;0x00;0x01;0x11;0x01;0x00;0x21;0x00;0xc2;
    0x37;0xcd;0x10;0x40;0xc9 ]; (* SCF; CALL DSKIO; RET *)
  code 0x140 [
    0xaf;0x01;0x00;0x01;0x11;0x01;0x00;0x21;0x00;0xc4;
    0xcd;0x10;0x40;
    0x3e;0x00;0xd3;0x99;0x3e;0x40;0xd3;0x99;
    0x3a;0x00;0xc4;0xd3;0x98;0xc9 ];
  Fs_compat.mkdir_p (carts_dir base_path);
  let a = Filename.concat (carts_dir base_path) "A.dsk"
  and b = Filename.concat (carts_dir base_path) "B.dsk" in
  Out_channel.with_open_bin a (fun oc -> output_bytes oc disk);
  Bytes.fill disk 512 512 'B';
  Out_channel.with_open_bin b (fun oc -> output_bytes oc disk);
  let ledger_dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
  let loaded = load_image ~ledger_dir ~roms_dir:roms (Msx_lane.Disk_file a)
    |> lane_observation "synthetic disk boot" in
  check (option string) "disk A is mounted" (Some "A.dsk") loaded.observation.disk;
  ledger_dir, a, b
;;

let read_guest_disk expected =
  let result = Msx_lane.press ~who:"disk-test" ~keys:[Msx_lane.key_of_string "space" |> Result.get_ok]
    ~hold_frames:1 ~step_frames:2 ~sequence:false |> lane_observation "guest disk read" in
  check char "guest reads retained disk bytes" expected result.screen_text.[0]
;;

let test_disk_swap_retains_guest_writes_and_checkpoint () =
  with_workspace @@ fun base_path ->
  let _, a, b = disk_swap_fixture base_path in
  let call name args = dispatch ~base_path name args in
  let swap path =
    let before = Msx_lane.screen () |> lane_observation "before swap" in
    let result = call "masc_msx_change_disk" ["disk", `String (Filename.basename path)] in
    check bool "disk swap succeeds" true (is_completed result);
    check int "disk swap preserves execution frame" before.frame (frame_of result)
  in
  read_guest_disk '~';
  swap b;
  read_guest_disk 'B';
  let write = call "masc_msx_press"
    ["keys", `List [`String "return"]; "hold_frames", `Int 1; "frames", `Int 2] in
  check bool "guest modifies disk B" true (is_completed write);
  read_guest_disk '!';
  swap a;
  read_guest_disk '~';
  let saved = call "masc_msx_save" ["slot", `String "two-disks"] in
  check bool "checkpoint includes both modified media" true (is_completed saved);
  check bool "eject succeeds" true (is_completed (call "masc_msx_eject" []));
  let restored = call "masc_msx_restore" ["slot", `String "two-disks"] in
  check bool "two-disk checkpoint restores" true (is_completed restored);
  check int "checkpoint restores saved frame" (frame_of saved) (frame_of restored);
  swap b;
  read_guest_disk '!';
  swap a;
  read_guest_disk '~';
  check char "source A image remains unchanged" '\000'
    (In_channel.with_open_bin a In_channel.input_all).[512];
  check char "source B image remains unchanged" 'B'
    (In_channel.with_open_bin b In_channel.input_all).[512]
;;

let test_disk_export_survives_fresh_boot () =
  with_workspace @@ fun base_path ->
  let ledger_dir, a, b = disk_swap_fixture base_path in
  let call name args = dispatch ~base_path name args in
  let catalog = Filename.concat ledger_dir "carts" in
  check bool "mount data disk" true
    (is_completed (call "masc_msx_change_disk" ["disk", `String (Filename.basename b)]));
  check bool "guest writes data disk" true
    (is_completed (call "masc_msx_press"
      ["keys", `List [`String "return"]; "hold_frames", `Int 1; "frames", `Int 2]));
  read_guest_disk '!';
  let before = Msx_lane.screen () |> lane_observation "before export" in
  let identity = incarnation () and ledger = Msx_lane.ledger () in
  let mark = Msx_lane.current_publication () in
  let export name = call "masc_msx_export_disk" ["filename", `String name] in
  (* Preservation stays available when new execution has been disabled. *)
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Disabled));
  let result = export "campaign-data.dsk" in
  check bool "export succeeds" true (is_completed result);
  check int "export frame receipt" before.frame (frame_of result);
  check string "export does not replace machine" identity (incarnation ());
  check bool "input ledger is untouched" true (ledger = Msx_lane.ledger ());
  check bool "publication is untouched" true (mark = Msx_lane.current_publication ());
  let destination = Filename.concat catalog "campaign-data.dsk" in
  let contents = In_channel.with_open_bin destination In_channel.input_all in
  check char "export contains guest write" '!' contents.[512];
  check (option int) "receipt byte count" (Some (String.length contents))
    (match member "byte_length" (Tool_result.data result) with Some (`Int n) -> Some n | _ -> None);
  check (option string) "receipt digest identifies bytes"
    (Some (Agent_core_sha256.hex contents))
    (match member "sha256" (Tool_result.data result) with Some (`String s) -> Some s | _ -> None);
  check (option string) "receipt filename" (Some "campaign-data.dsk")
    (match member "filename" (Tool_result.data result) with Some (`String s) -> Some s | _ -> None);
  check char "source remains untouched" 'B' (In_channel.with_open_bin b In_channel.input_all).[512];
  check bool "existing export refused" true (rejected (export "campaign-data.dsk"));
  check string "existing bytes preserved" contents (In_channel.with_open_bin destination In_channel.input_all);
  List.iter (fun name -> check bool ("unsafe filename refused: " ^ name) true
    (rejected (export name))) ["../escape.dsk"; "/tmp/escape.dsk"; "data.rom"; "data.DSK"; ".dsk"; "a/b.dsk"];
  let dangling = Filename.concat catalog "dangling.dsk" in
  Unix.symlink (Filename.concat base_path "absent-target") dangling;
  check bool "dangling symlink is not overwritten" true (rejected (export "dangling.dsk"));
  check bool "dangling target not created" false (Sys.file_exists (Filename.concat base_path "absent-target"));
  let held_catalog = catalog ^ "-held" in
  Sys.rename catalog held_catalog;
  Unix.symlink held_catalog catalog;
  check bool "symlinked catalog refused" true (rejected (export "escape.dsk"));
  check bool "catalog target not written" false (Sys.file_exists (Filename.concat held_catalog "escape.dsk"));
  Unix.unlink catalog;
  Sys.rename held_catalog catalog;
  check int "all exports preserve clock" before.frame
    (Msx_lane.screen () |> lane_observation "after exports").frame;
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  ignore (Msx_lane.eject () |> lane_observation "eject");
  check bool "missing machine refused" true (rejected (export "no-machine.dsk"));
  ignore (load_image ~ledger_dir ~roms_dir:(Filename.concat base_path "synthetic-bios")
    (Msx_lane.Disk_file a) |> lane_observation "fresh boot");
  check bool "fresh boot loads exported catalog disk" true
    (is_completed (call "masc_msx_change_disk" ["disk", `String "campaign-data.dsk"]));
  read_guest_disk '!';
  ignore (Msx_lane.For_testing.load_bare_machine ~ledger_dir
    |> lane_observation "BIOS-only boot");
  check bool "no disk refused" true (rejected (export "no-disk.dsk"))
;;

(* A fresh volume has no carts/ directory. Exporting a floppy is the first
   thing that writes there, so it creates the directory instead of failing on
   the missing one. *)
let test_disk_export_creates_the_missing_catalog () =
  with_workspace @@ fun base_path ->
  let ledger_dir, _, _ = disk_swap_fixture base_path in
  let catalog = Filename.concat ledger_dir "carts" in
  Fs_compat.remove_tree catalog;
  check bool "the volume has no catalog" false (Sys.file_exists catalog);
  let result = dispatch ~base_path "masc_msx_export_disk" ["filename", `String "first.dsk"] in
  check bool "the first export on a fresh volume succeeds" true (is_completed result);
  check bool "the catalog now exists" true (Sys.file_exists catalog && Sys.is_directory catalog);
  check bool "and holds the exported floppy" true
    (Sys.file_exists (Filename.concat catalog "first.dsk"));
  check bool "a second export names a new file" true
    (is_completed (dispatch ~base_path "masc_msx_export_disk" ["filename", `String "second.dsk"]))
;;

let test_disk_backup_failure_preserves_machine () =
  with_workspace @@ fun base_path ->
  let ledger_dir, _, b = disk_swap_fixture base_path in
  read_guest_disk '~';
  let snapshot = Filename.concat base_path "before.json" in
  ignore (Msx_lane.save ~cap:slot_cap ~path:snapshot |> lane_observation "save baseline");
  let before = In_channel.with_open_bin snapshot In_channel.input_all in
  let ledger_path = Filename.concat ledger_dir "ledger.jsonl" in
  let ledger_before = In_channel.with_open_bin ledger_path In_channel.input_all in
  check bool "baseline input ledger is nonempty" true (ledger_before <> "");
  let blocked_parent = Filename.concat base_path "not-a-directory" in
  Out_channel.with_open_bin blocked_parent (fun oc -> output_string oc "keep me");
  let blocked_destination = Filename.concat base_path "destination-directory" in
  Sys.mkdir blocked_destination 0o755;
  List.iter (fun backup_path ->
    (match Msx_lane.change_disk ~path:b ~backup_path with
     | Error (Msx_lane.Unreadable _) -> ()
     | Error e -> fail ("wrong backup failure: " ^ Msx_lane.error_to_string e)
     | Ok _ -> fail "swap must not publish when its backup fails");
    ignore (Msx_lane.save ~cap:slot_cap ~path:snapshot |> lane_observation "save after rejected swap");
    check string "failed backup preserves disk, media, CPU, frame and input" before
      (In_channel.with_open_bin snapshot In_channel.input_all);
    check string "failed backup preserves on-disk ledger" ledger_before
      (In_channel.with_open_bin ledger_path In_channel.input_all)
  ) [Filename.concat blocked_parent "before.json"; blocked_destination];
  check string "existing filesystem obstruction is unchanged" "keep me"
    (In_channel.with_open_bin blocked_parent In_channel.input_all);
  read_guest_disk '~'
;;

(* #36670: a press whose ledger edge cannot be written raises. The keys it had
   put down used to stay down, so the next checkpoint carried them, and the next
   refusal that released its own keys released them too while reporting that
   nothing changed. The edge that failed to write stayed in the in-memory
   ledger as well. Each broken ledger below makes the first append raise
   before a frame runs, so the whole machine must read as it did. *)
let test_press_that_raises_releases_its_keys () =
  with_workspace @@ fun base_path ->
  let loaded = boot_machine base_path in
  check bool "machine load completes" true (is_completed loaded);
  let ledger_path =
    Filename.concat
      (Filename.concat (Filename.concat base_path ".masc") "msx")
      "ledger.jsonl"
  in
  let probe = Filename.concat base_path "probe.json" in
  let machine () =
    ignore (Msx_lane.save ~cap:slot_cap ~path:probe |> lane_observation "probe save");
    match Yojson.Safe.from_file probe with
    | `Assoc fields ->
      (match List.assoc_opt "machine" fields with
       | Some (`String bytes) -> bytes
       | Some _ | None -> fail "the checkpoint carries no machine")
    | _ -> fail "the checkpoint is not an object"
  in
  let before = machine () in
  let edges_before = List.length (Msx_lane.ledger ()) in
  let presses_raise ~ledger =
    List.iter
      (fun sequence ->
        (match
           Msx_lane.press ~who:"msx-test" ~keys:[ Msx.Space; Msx.Return ]
             ~hold_frames:2 ~step_frames:4 ~sequence
         with
         | Error (Msx_lane.Effect_unknown _) -> ()
         | Error e ->
           fail (Printf.sprintf "a press over %s must be an unknown effect, got %s" ledger
                   (Msx_lane.error_to_string e))
         | Ok _ -> fail (Printf.sprintf "a press over %s must not complete" ledger));
        check string
          (Printf.sprintf "%s, sequence=%b: no key stays held and no frame ran"
             ledger sequence)
          before (machine ());
        check int
          (Printf.sprintf "%s, sequence=%b: the unwritten edge is not in the ledger"
             ledger sequence)
          edges_before (List.length (Msx_lane.ledger ())))
      [ false; true ];
    (* The tool reports the same call as a runtime failure that is not a
       pre-effect refusal, and the worker is still there to answer. *)
    let r = dispatch ~base_path "masc_msx_press" [ ("keys", `List [ `String "space" ]) ] in
    check bool (ledger ^ ": the tool call fails") true (not (is_completed r));
    check bool (ledger ^ ": a failed ledger write is not a pre-effect refusal") false
      (took_no_effect r);
    check bool (ledger ^ ": the machine can still be read") true
      (is_completed (dispatch ~base_path "masc_msx_screen" []))
  in
  (* A directory refuses the open. *)
  Sys.remove ledger_path;
  Sys.mkdir ledger_path 0o755;
  presses_raise ~ledger:"a directory";
  (* /dev/full takes the open and fails the write with ENOSPC. The line reaches
     the device only when the channel flushes, and a close that swallows the
     error let the press finish with the edge kept in memory alone. Linux has
     the device; macOS does not. *)
  if Sys.file_exists "/dev/full" then begin
    Sys.rmdir ledger_path;
    Unix.symlink "/dev/full" ledger_path;
    presses_raise ~ledger:"/dev/full"
  end
  else Printf.printf "not run: this host has no /dev/full, so a failing write is unchecked\n%!"
;;

(* Z80 code for a program that draws by itself, in place of the BIOS. *)
module Vdp_program = struct
  let out v = [ 0x3e; v; 0xd3; 0x99 ]
  let reg (r, v) = out v @ out (0x80 lor r)
  let poke (a, v) = out (a land 0xff) @ out (0x40 lor (a lsr 8)) @ [ 0x3e; v; 0xd3; 0x98 ]
  let wait_for_the_end_of_the_picture = [ 0xdb; 0x99; 0x07; 0x30; 0xfb ]

  (* A turn of the loop is 30 of the 228 cycles of a line. *)
  let wait_lines n =
    let turns = n * 228 / 30 in
    [ 0x11; turns land 0xff; turns lsr 8; 0x1b; 0x7a; 0xb3; 0x20; 0xfb ]

  (* [start] once and then [loop] for ever. What is seen after three frames. *)
  let observe base_path ~start ~loop =
    let start = 0xf3 :: start in
    let program =
      start @ loop @ [ 0xc3; List.length start land 0xff; List.length start lsr 8 ]
    in
    let main =
      String.init 32768 (fun i ->
        match List.nth_opt program i with Some byte -> Char.chr byte | None -> '\000')
    in
    let bios =
      match blank_bios with
      | Msx_lane.Present roms -> Msx_lane.Present { roms with main }
      | Msx_lane.Absent -> fail "the blank BIOS is there"
    in
    let cart = Filename.concat base_path "blank.rom" in
    Out_channel.with_open_bin cart (fun oc -> output_string oc (String.make 0x4000 '\000'));
    let ledger_dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
    (match
       Msx_lane.load ~ledger_dir ~bios ~rom_db:None ~image:(Msx_lane.Cartridge_file cart)
         ~sound_cartridge:None
     with
     | Ok _ -> ()
     | Error error -> fail (Msx_lane.error_to_string error));
    Msx_lane.step ~frames:3 |> lane_observation "three frames"
  ;;
end

(* Below the picture the program writes the next one: a character in the corner
   becomes B and the sprite goes to x = 200. Before the display starts again it
   takes both back. A step ends between the two, and the observation has to be
   that of the picture, where neither was ever seen. *)
let test_observation_is_of_the_picture () =
  with_workspace @@ fun base_path ->
  let open Vdp_program in
  let name_table = 0x1800 in
  let observe ~regs ~sprites ~fixed =
    let corner = name_table and sprite_x = sprites + 1 in
    let start =
      List.concat_map reg ((8, 0x08) :: regs)
      @ List.concat_map poke (((corner, 0x41) :: (sprites, 80) :: (sprite_x, 100) :: fixed))
    in
    let loop =
      wait_for_the_end_of_the_picture
      @ List.concat_map poke [ (corner, 0x42); (sprite_x, 200) ]
      (* The frame ends 28 lines below the picture, and the next picture starts
         42 later. *)
      @ wait_lines 40
      @ List.concat_map poke [ (corner, 0x41); (sprite_x, 100) ]
    in
    Vdp_program.observe base_path ~start ~loop
  in
  let sprite ~pattern : Msx_lane.sprite = { index = 0; x = 100; y = 80; pattern; color = 15 } in
  let tiles =
    observe ~regs:[ (0, 0); (1, 0x40); (2, 0x06); (5, 0x36) ] ~sprites:0x1b00
      ~fixed:[ (0x1b02, 1); (0x1b03, 15); (0x1b04, 0xd0) ]
  in
  check char "SCREEN 1: the character that was shown" 'A' tiles.screen_text.[0];
  check string "SCREEN 1: its tile" "41.." (String.sub (List.hd tiles.tiles) 0 4);
  check bool "SCREEN 1: the sprite where it was shown" true
    (tiles.sprites = [ sprite ~pattern:1 ]);
  (* From SCREEN 4 on the colours have a table of their own, 512 bytes before the
     sprites, and the list ends at 0xD8. *)
  let bitmap =
    observe ~regs:[ (0, 0x06); (1, 0x40); (2, 0x1f); (5, 0x3f) ] ~sprites:0x1e00
      ~fixed:[ (0x1e02, 4); (0x1e04, 0xd8); (0x1c00, 15) ]
  in
  check string "SCREEN 5 has no text" "" bitmap.screen_text;
  check (list string) "SCREEN 5 has no tiles" [] bitmap.tiles;
  check bool "SCREEN 5: the sprite where it was shown" true
    (bitmap.sprites = [ sprite ~pattern:4 ])
;;

(* The program counts how often SPACE goes down and writes the count as a letter
   in the corner, from A. A call lets its keys go when it ends, and no frame runs
   before the next: a hold sent in pieces is one press to the game. *)
let test_a_hold_goes_on_over_calls () =
  with_workspace @@ fun base_path ->
  let open Vdp_program in
  let corner = 0x1800 in
  let start =
    List.concat_map reg [ (0, 0); (1, 0x40); (2, 0x06); (5, 0x36) ]
    @ poke (0x1b00, 0xd0)
    (* B: the letter. C: SPACE as it was last read, 1 while it is up. Row 8 of
       the keyboard has SPACE in bit 0. *)
    @ [ 0x06; 0x41; 0x0e; 0x01; 0x3e; 0x08; 0xd3; 0xaa ]
  in
  let loop =
    [ 0xdb; 0xa9; 0xe6; 0x01 ] (* read SPACE *)
    @ [ 0xb9; 0x28; 0x05 ] (* as before: to the drawing *)
    @ [ 0x4f; 0xb7; 0x20; 0x01; 0x04 ] (* remember it; gone down: one more *)
    @ out (corner land 0xff) @ out (0x40 lor (corner lsr 8)) @ [ 0x78; 0xd3; 0x98 ]
  in
  let letter (o : Msx_lane.observation) = o.screen_text.[0] in
  check char "no key yet" 'A' (letter (Vdp_program.observe base_path ~start ~loop));
  let press ~hold_frames ~step_frames =
    Msx_lane.press ~who:"msx-test" ~keys:[ Msx.Space ] ~hold_frames ~step_frames ~sequence:false
    |> lane_observation "press" |> ignore
  in
  let seen () = letter (Msx_lane.step ~frames:2 |> lane_observation "two frames") in
  press ~hold_frames:3 ~step_frames:3;
  press ~hold_frames:15 ~step_frames:15;
  press ~hold_frames:1 ~step_frames:6;
  check char "three calls, one press" 'B' (seen ());
  press ~hold_frames:3 ~step_frames:6;
  press ~hold_frames:3 ~step_frames:6;
  check char "with frames between them, two presses" 'D' (seen ())
;;

(* SCREEN 5 above and SCREEN 1 from the middle on: a row without tiles keeps its
   place, so the number of a row is its place on the screen. *)
let test_tiles_below_a_bitmap () =
  with_workspace @@ fun base_path ->
  let open Vdp_program in
  let bitmap = List.concat_map reg [ (0, 0x06); (2, 0x1f) ] in
  let tiles = List.concat_map reg [ (0, 0); (2, 0x06) ] in
  let last_row = 0x1800 + (23 * 32) in
  let seen =
    Vdp_program.observe base_path
      ~start:(List.concat_map reg [ (1, 0x40); (8, 0x0a) ] @ bitmap @ poke (last_row, 0x41))
      (* The display starts 70 lines after the end of the last one. *)
      ~loop:(wait_for_the_end_of_the_picture @ bitmap @ wait_lines (70 + 96) @ tiles)
  in
  check int "a row for every eight lines" 24 (List.length seen.tiles);
  check string "no tiles on the bitmap" "" (List.hd seen.tiles);
  check string "the tiles of the last row" "41.." (String.sub (List.nth seen.tiles 23) 0 4);
  check string "and its text" ("A" ^ String.make 31 ' ')
    (List.nth (String.split_on_char '\n' seen.screen_text) 23)
;;

(* F406: a roms_dir that holds cbios_main_msx2.rom but not the other two used
   to load, boarding "" for the missing ROMs -- a machine with a hole in it
   that no observation could tell from a real BIOS. Now the lane requires the
   whole triple and names the first file it did not find, on the direct path
   and through the tool (a runtime failure carrying that name). The
   inventory chain and the [bios] report field are read from the same
   decision (F363): an inventory with only the main ROM is still the source
   the load refuses, and no inventory at all is a missing dependency. *)
let test_incomplete_bios_triple_is_refused () =
  with_workspace @@ fun base_path ->
  ignore (Msx_lane.eject () : (unit, Msx_lane.error) result);
  let zeros = Bytes.make 16384 '\000' in
  let write_roms dir names =
    Sys.mkdir dir 0o755;
    List.iter
      (fun name ->
        Out_channel.with_open_bin (Filename.concat dir name) (fun oc -> output_bytes oc zeros))
      names
  in
  let refusal dir =
    match Msx_lane.read_bios ~dir with
    | Error (Msx_lane.Unreadable message) -> message
    | Error e -> fail ("wrong refusal: " ^ Msx_lane.error_to_string e)
    | Ok _ -> fail "an incomplete BIOS triple must not read"
  in
  let contains ~needle haystack =
    let n = String.length needle and h = String.length haystack in
    let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
    go 0
  in
  let missing_logo = Filename.concat base_path "missing-logo" in
  write_roms missing_logo [ "cbios_main_msx2.rom"; "cbios_sub.rom" ];
  check bool "a directory without the logo ROM names it" true
    (contains ~needle:"cbios_logo_msx2.rom" (refusal missing_logo));
  let missing_sub = Filename.concat base_path "missing-sub" in
  write_roms missing_sub [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom" ];
  check bool "a directory without the sub ROM names it" true
    (contains ~needle:"cbios_sub.rom" (refusal missing_sub));
  let empty = Filename.concat base_path "empty-bios" in
  write_roms empty [];
  check bool "an empty directory names the main ROM first" true
    (contains ~needle:"cbios_main_msx2.rom" (refusal empty));
  check bool "the refusal leaves no machine behind" true
    (rejected (dispatch ~base_path "masc_msx_screen" []));
  Fs_compat.mkdir_p (carts_dir base_path);
  write_cart (carts_dir base_path) "hero.rom" (String.make 0x4000 '\000');
  let with_hero roms_dir = [ ("roms_dir", `String roms_dir); ("cart", `String "hero") ] in
  let r = dispatch ~base_path "masc_msx_load" (with_hero missing_logo) in
  check (option string) "through the tool the incomplete triple is a runtime failure"
    (Some Tool_result.Runtime_failure |> Option.map Tool_result.tool_failure_class_to_string)
    (Option.map Tool_result.tool_failure_class_to_string (Tool_result.failure_class r));
  check bool "the incomplete triple is refused before any machine exists" true
    (took_no_effect r);
  check bool "the tool's failure names the missing ROM" true
    (contains ~needle:"cbios_logo_msx2.rom" (Tool_result.message r));
  (* The inventory holding only the main ROM is chosen as the source and then
     refused for the same reason -- it is not silently downgraded to no BIOS. *)
  let inventory =
    Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "bios"
  in
  Fs_compat.mkdir_p (Filename.dirname inventory);
  write_roms inventory [ "cbios_main_msx2.rom" ];
  let r = dispatch ~base_path "masc_msx_load" (with_hero "") in
  check bool "an inventory with only the main ROM is refused, not downgraded" true
    (contains ~needle:"cbios_logo_msx2.rom" (Tool_result.message r));
  let complete = Filename.concat base_path "complete-bios" in
  write_roms complete [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ];
  let r = dispatch ~base_path "masc_msx_load" (with_hero complete) in
  check bool "the whole triple loads" true (is_completed r);
  check (option string) "and boots the named cartridge" (Some "hero.rom")
    (match member "cartridge" (Tool_result.data r) with Some (`String s) -> Some s | _ -> None)
;;

let test_registration () =
  List.iter
    (fun tool ->
      let name = Msx_tool.name tool in
      check bool (name ^ " is not statically registered") true
        (Tool_schemas_misc.misc_registered_schema (Tool_schemas_misc.Misc_msx tool) = None);
      check bool (name ^ " has no static Keeper descriptor") true
        (Keeper_tool_descriptor.descriptors_for_internal name = []);
      check bool (name ^ " remains a packaged worker schema") true
        (Option.is_some (Embedded_config.read ("tools/" ^ name ^ ".toml"))))
    Msx_tool.all
;;

(* The lane reports which core it linked, the way Dos_lane.core does for DOS.
   What this pins: the linked digest equals the digest masc's pin table
   declares, so a pin bumped alone turns red here with the new digest in the
   failure instead of a server quietly running another core. *)
let test_core_identity_matches_pin () =
  let core = Msx_lane.core in
  check bool "matches_pin agrees with the two digests"
    core.matches_pin (String.equal core.source_digest core.pinned_source_digest);
  check string "the linked core is the one at the CI pin" core.pinned_source_digest core.source_digest;
  check bool "digest is 32 lowercase hex characters"
    (String.length core.source_digest = 32
    && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) core.source_digest)
    true;
  check bool "pinned_commit is a 40-hex commit"
    (String.length core.pinned_commit = 40
    && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) core.pinned_commit)
    true;
  check bool "source_commit agrees with the pin when present"
    (match core.source_commit with Some sha -> String.equal sha core.pinned_commit | None -> true)
    true;
  (* linked_commit names the exact linked commit only when it is known:
     the pin when the running core matches the pin, else the core's own
     commit. A build that links a different core (matches_pin false) with
     no recorded commit must report None, not the pin. *)
  check bool "linked_commit is the pin when the core matches the pin"
    (match core.linked_commit with
     | Some c -> core.matches_pin && String.equal c core.pinned_commit
     | None -> not core.matches_pin)
    true;
  check bool "linked_commit falls back to source_commit when not matching the pin"
    (if core.matches_pin
     then match core.linked_commit with Some c -> String.equal c core.pinned_commit | None -> false
     else core.source_commit = core.linked_commit)
    true
;;

(* Slot metadata without a restore. The machine keeps its incarnation, a slot
   that does not exist is a refusal naming the slot, and a saved checkpoint
   reports the saved edge count and the core digest that wrote it. *)
let test_checkpoint_info_reads_without_restoring () =
  with_workspace @@ fun base_path ->
  let call name args = dispatch ~base_path name args in
  let load = boot_machine base_path in
  check bool "initial machine loaded" true (is_completed load);
  let press = call "masc_msx_press" ["keys", `List [`String "space"]; "frames", `Int 7] in
  check bool "input recorded" true (is_completed press);
  let before_incarnation =
    match Msx_lane.capture_with_identity () with
    | Ok captured -> captured.incarnation
    | Error e -> fail (Msx_lane.error_to_string e) in
  let missing = call "masc_msx_checkpoint_info" ["slot", `String "no-such-slot"] in
  check bool "missing slot refused" true (rejected missing);
  check string "a refused info preserves the machine" before_incarnation
    (match Msx_lane.capture_with_identity () with
     | Ok captured -> captured.incarnation
     | Error e -> fail (Msx_lane.error_to_string e));
  let save = call "masc_msx_save" ["slot", `String "info-slot"] in
  check bool "checkpoint saved" true (is_completed save);
  let info = call "masc_msx_checkpoint_info" ["slot", `String "info-slot"] in
  check bool "info completes" true (is_completed info);
  (* Version 1 never recorded a frame, so the field was always null. *)
  check bool "the report carries no frame field" true
    (member "frame" (Tool_result.data info) = None);
  check bool "a returned slot reports exists=true" true
    (match member "exists" (Tool_result.data info) with
     | Some (`Bool true) -> true
     | _ -> false);
  check bool "mtime_utc renders an ISO 8601 UTC instant" true
    (match member "mtime_utc" (Tool_result.data info) with
     | Some (`String s) ->
       String.length s = 20
       && s.[4] = '-' && s.[7] = '-' && s.[10] = 'T' && s.[13] = ':' && s.[16] = ':'
       && s.[19] = 'Z'
     | _ -> false);
  check bool "no media names on a BIOS-only save" true
    (match (member "cartridge" (Tool_result.data info), member "disk" (Tool_result.data info)) with
     | Some `Null, Some `Null -> true
     | _ -> false);
  check bool "saved core digest reported and current" true
    (match (member "core_sha" (Tool_result.data info), member "core_matches_current" (Tool_result.data info)) with
     | Some (`String sha), Some (`Bool true) -> String.equal sha Msx_lane.core.source_digest
     | _ -> false);
  check int "one press is two edges" 2
    (match member "ledger_entries" (Tool_result.data info) with
     | Some (`Int n) -> n
     | _ -> -1);
  check string "info does not replace the machine" before_incarnation
    (match Msx_lane.capture_with_identity () with
     | Ok captured -> captured.incarnation
     | Error e -> fail (Msx_lane.error_to_string e));
  let unsafe = call "masc_msx_checkpoint_info" ["slot", `String "../escape"] in
  check bool "unsafe slot refused" true (rejected unsafe);
  let dir = Filename.concat (Filename.concat base_path ".masc") "msx" in
  let path = Filename.concat (Filename.concat dir "saves") "info-slot.json" in
  let payload = In_channel.with_open_bin path In_channel.input_all in
  check int "checkpoint byte length reported" (String.length payload)
    (match member "byte_length" (Tool_result.data info) with
     | Some (`Int n) -> n
     | _ -> -1);
  check string "checkpoint sha256 reported"
    (Agent_core_sha256.hex payload)
    (match member "sha256" (Tool_result.data info) with
     | Some (`String s) -> s
     | _ -> "");
  let legacy_path = Filename.concat (Filename.concat dir "saves") "legacy-slot.json" in
  let legacy_payload =
    match Yojson.Safe.from_string payload with
    | `Assoc fields ->
      Yojson.Safe.to_string (`Assoc (List.remove_assoc "core_sha" fields))
    | _ -> fail "saved checkpoint is not an object" in
  Out_channel.with_open_bin legacy_path (fun oc -> output_string oc legacy_payload);
  let legacy = call "masc_msx_checkpoint_info" ["slot", `String "legacy-slot"] in
  check bool "legacy checkpoint info completes" true (is_completed legacy);
  check bool "legacy core identity is unknown" true
    (match (member "core_sha" (Tool_result.data legacy), member "core_matches_current" (Tool_result.data legacy)) with
     | Some `Null, Some `Null -> true
     | _ -> false);
  let expect_malformed label malformed =
    Out_channel.with_open_bin path (fun oc -> output_string oc malformed);
    let result = call "masc_msx_checkpoint_info" ["slot", `String "info-slot"] in
    check bool (label ^ " is refused") true (rejected result);
    check string (label ^ " preserves the machine") before_incarnation
      (match Msx_lane.capture_with_identity () with
       | Ok captured -> captured.incarnation
       | Error e -> fail (Msx_lane.error_to_string e))
  in
  expect_malformed "missing envelope fields" "{}";
  expect_malformed "wrong envelope field types" {|{"version":"broken","ledger":"broken"}|};
  Out_channel.with_open_bin path (fun oc -> output_string oc "{broken");
  let broken = call "masc_msx_checkpoint_info" ["slot", `String "info-slot"] in
  check bool "unparsable slot refused" true (rejected broken);
  check string "refusal still preserves the machine" before_incarnation
    (match Msx_lane.capture_with_identity () with
     | Ok captured -> captured.incarnation
     | Error e -> fail (Msx_lane.error_to_string e))
;;

(* RAM introspection: peek reads memory as hex and takes the snapshot,
   ram_diff reports what changed since. The cases that are certain on a
   ROM-less machine: refusal before any peek, a hex of the asked size, an
   idle diff being empty (peek itself changes nothing), and a bad address
   being refused. How much a reload changes is not certain here, so it is
   not asserted. *)
let test_peek_and_ram_diff () =
  with_workspace @@ fun base_path ->
  let r = boot_machine base_path in
  check bool "load completes without ROMs" true (is_completed r);
  let r = dispatch ~base_path "masc_msx_ram_diff" [] in
  check bool "diff before any peek is refused" true (rejected r);
  let r =
    dispatch ~base_path "masc_msx_peek" [ ("address", `String "e000"); ("length", `Int 8) ]
  in
  check bool "peek completes" true (is_completed r);
  check bool "eight bytes arrive as sixteen hex chars" true
    (match member "hex" (Tool_result.data r) with
     | Some (`String h) -> String.length h = 16
     | _ -> false);
  check string "the address is echoed as four hex digits" "e000"
    (match member "address" (Tool_result.data r) with
     | Some (`String a) -> a
     | _ -> "");
  let r = dispatch ~base_path "masc_msx_ram_diff" [] in
  check bool "a diff right after the peek sees no change" true
    (match member "changed_bytes" (Tool_result.data r) with
     | Some (`Int 0) -> true
     | _ -> false);
  let r =
    dispatch ~base_path "masc_msx_peek" [ ("address", `String "zz"); ("length", `Int 4) ]
  in
  check bool "an unparsable address is refused" true (rejected r);
  let r =
    dispatch ~base_path "masc_msx_peek" [ ("address", `String "fff0"); ("length", `Int 32) ]
  in
  check bool "a peek past the address space is refused" true (rejected r)
;;

(* A logical address is 16 bits and is always hex, as the DOS lane reads it: an
   optional "0x" and hex digits, so "4096" is 0x4096 and "65535" is 0x65535,
   which is out of range. The value is bounded while it is read, so no spelling
   can wrap an int. *)
let test_address_grammar () =
  let value text =
    match Msx_lane.Address.parse text with
    | Ok address -> Some (Msx_lane.Address.to_int address)
    | Error _ -> None
  in
  List.iter
    (fun (text, expected) -> check (option int) ("reads " ^ text) (Some expected) (value text))
    [ "e000", 0xe000
    ; "0xE000", 0xe000
    ; "4096", 0x4096
    ; "0x4096", 0x4096
    ; "255", 0x255
    ; "  0XfF  ", 0xff
    ; "ffff", 0xffff
    ; "0", 0
    ; "0000e000", 0xe000
    ; "0b11", 0xb11 (* there is no binary notation *)
    ];
  List.iter
    (fun text -> check (option int) ("refuses " ^ String.escaped text) None (value text))
    [ ""
    ; "0x"
    ; "zz"
    ; "-1"
    ; "1_000"
    ; "0xg1"
    ; "0x10000"
    ; "10000"
    ; "65535" (* 0x65535 is above 0xFFFF *)
    ; "0x0x10"
    ; "3fffffffffffffff"
    ; "4611686018427387903"
    ; "99999999999999999999999999"
    ];
  (* to_hex is the spelling parse reads back, for every address, at one fixed
     width of lowercase digits. *)
  for n = 0 to 0xffff do
    match Msx_lane.Address.parse (Printf.sprintf "%x" n) with
    | Error message -> fail message
    | Ok address ->
      let hex = Msx_lane.Address.to_hex address in
      if String.length hex <> 4 || hex <> String.lowercase_ascii hex then
        fail (Printf.sprintf "0x%x spelled %S" n hex);
      (match Msx_lane.Address.parse hex with
       | Ok again when Msx_lane.Address.to_int again = n -> ()
       | Ok _ | Error _ -> fail (Printf.sprintf "0x%x does not come back from %S" n hex))
  done
;;

let test_peek_address_bounds () =
  with_workspace @@ fun base_path ->
  let r = boot_machine base_path in
  check bool "load completes" true (is_completed r);
  let before = frame_of (dispatch ~base_path "masc_msx_screen" []) in
  (* 0x3fffffffffffffff plus the length wrapped negative, passed the range
     check and indexed the snapshot out of bounds. *)
  let r =
    dispatch ~base_path "masc_msx_peek"
      [ ("address", `String "3fffffffffffffff"); ("length", `Int 16) ]
  in
  check bool "an address beyond 16 bits is refused, not raised" true (rejected r);
  let r =
    dispatch ~base_path "masc_msx_peek" [ ("address", `String "ffff"); ("length", `Int 2) ]
  in
  check bool "a range that ends past the address space is refused" true (rejected r);
  check int "refusals leave the machine at its frame" before
    (frame_of (dispatch ~base_path "masc_msx_screen" []));
  let address_of r =
    match member "address" (Tool_result.data r) with Some (`String a) -> a | _ -> ""
  in
  check string "bare digits are hex, as in the DOS lane" "4096"
    (address_of (dispatch ~base_path "masc_msx_peek" [ ("address", `String "4096"); ("length", `Int 4) ]));
  check string "a 0x prefix is optional" "4096"
    (address_of (dispatch ~base_path "masc_msx_peek" [ ("address", `String "0x4096"); ("length", `Int 4) ]));
  check bool "bare digits that read above 0xFFFF are refused: 65535" true
    (rejected (dispatch ~base_path "masc_msx_peek" [ ("address", `String "65535"); ("length", `Int 1) ]))
;;

(* The address peek answers is the one it was asked for, at one width. *)
let test_peek_address_answer_is_four_hex_digits () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  List.iter
    (fun (asked, expected) ->
      let r =
        dispatch ~base_path "masc_msx_peek" [ ("address", `String asked); ("length", `Int 1) ] in
      check string ("peek " ^ asked) expected
        (match member "address" (Tool_result.data r) with
         | Some (`String a) -> a
         | _ -> "no address"))
    [ "0", "0000"; "0x0", "0000"; "1000", "1000"; "0x1000", "1000"; "e0", "00e0"
    ; "  0XFFFF ", "ffff"; "ffff", "ffff" ]
;;

(* Files the lane reads or creates can fail at the open. Each failure is a
   typed refusal that leaves the loaded machine and its ledger as they were;
   it used to raise out of the worker. *)
let test_load_file_failures_are_typed () =
  with_workspace @@ fun base_path ->
  let ledger_dir = Filename.concat base_path "ledger" in
  let load ?(ledger_dir = ledger_dir) image =
    Msx_lane.load ~ledger_dir ~bios:blank_bios ~rom_db:None ~image ~sound_cartridge:None in
  (match Msx_lane.For_testing.load_bare_machine ~ledger_dir with
   | Ok _ -> ()
   | Error e -> fail (Msx_lane.error_to_string e));
  let loaded = incarnation () in
  let ledger_before = Msx_lane.ledger () in
  let unreadable label = function
    | Error (Msx_lane.Unreadable _) -> ()
    | Error e -> fail (label ^ ": wrong refusal " ^ Msx_lane.error_to_string e)
    | Ok _ -> fail (label ^ ": must not load")
  in
  let directory = Filename.concat base_path "a-directory" in
  Sys.mkdir directory 0o755;
  unreadable "a directory as the cartridge" (load (Msx_lane.Cartridge_file directory));
  unreadable "a directory as the disk" (load (Msx_lane.Disk_file directory));
  let blocked = Filename.concat base_path "ledger-is-a-file" in
  Out_channel.with_open_bin blocked (fun oc -> output_string oc "not a directory");
  unreadable "a ledger directory that is a file"
    (Msx_lane.For_testing.load_bare_machine ~ledger_dir:blocked);
  check string "the loaded machine is still installed" loaded (incarnation ());
  check bool "its ledger is unchanged" true (ledger_before = Msx_lane.ledger ())
;;

let test_missing_media_path_is_the_callers_argument () =
  with_workspace @@ fun base_path ->
  let ledger_dir = Filename.concat base_path "ledger" in
  let load image = Msx_lane.load ~ledger_dir ~bios:blank_bios ~rom_db:None ~image ~sound_cartridge:None in
  let missing label = function
    | Error (Msx_lane.Invalid_request _) -> ()
    | Error _ -> fail (label ^ ": not Invalid_request")
    | Ok _ -> fail (label ^ ": must not load")
  in
  let unreadable label = function
    | Error (Msx_lane.Unreadable _) -> ()
    | Error _ -> fail (label ^ ": not Unreadable")
    | Ok _ -> fail (label ^ ": must not load")
  in
  let absent = Filename.concat base_path "not-there.rom" in
  missing "cartridge that names nothing" (load (Msx_lane.Cartridge_file absent));
  missing "disk that names nothing" (load (Msx_lane.Disk_file absent));
  let directory = Filename.concat base_path "a-directory" in
  Sys.mkdir directory 0o755;
  unreadable "directory as the cartridge" (load (Msx_lane.Cartridge_file directory));
  unreadable "directory as the disk" (load (Msx_lane.Disk_file directory));
;;

let inventory_meta ~base_path =
  dispatch ~base_path "masc_msx_meta" [ ("include_inventory", `Bool true) ]
;;

let inventory_names r =
  match member "inventory" (Tool_result.data r) with
  | Some inventory ->
    (match member "carts" inventory with
     | Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l
     | _ -> fail "inventory has no carts")
  | None -> fail "no inventory"
;;

(* The inventory lists regular files only. An entry that cannot be inspected
   is not a cartridge, and a directory that will not list is an error the
   caller can tell from an empty one; neither raises. *)
let test_inventory_with_hostile_entries () =
  with_workspace @@ fun base_path ->
  let carts = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts" in
  let meta () = inventory_meta ~base_path in
  let names = inventory_names in
  check (list string) "a volume with no carts directory has an empty inventory" []
    (names (meta ()));
  Fs_compat.mkdir_p carts;
  write_cart carts "good.rom" "x";
  Unix.symlink "/nonexistent-target" (Filename.concat carts "dangling.rom");
  Sys.mkdir (Filename.concat carts "sub.rom") 0o755;
  check (list string) "only the regular file is a cartridge" [ "good.rom" ] (names (meta ()))
;;

(* A directory with mode 000 refuses to list for an ordinary user only; root
   reads it anyway, so the case cannot be made there. *)
let test_inventory_that_will_not_list () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_workspace @@ fun base_path ->
  let carts = Filename.concat (Filename.concat (Filename.concat base_path ".masc") "msx") "carts" in
  Fs_compat.mkdir_p carts;
  write_cart carts "good.rom" "x";
  Unix.chmod carts 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod carts 0o755) (fun () ->
    let r = inventory_meta ~base_path in
    check bool "an inventory that will not list is a failure, not an empty list" true
      (not (is_completed r));
    check bool "the failure is a runtime failure" true
      (Tool_result.failure_class r = Some Tool_result.Runtime_failure))
;;

(* Through the tool path: with a BIOS and XSpelunker on this
   host, two Space presses take the game from "BRAIN GAMES PRESENTS" to the
   LEVEL 1-1 card, and each press changes what the name table shows. CI has
   no ROM images (they are not in the repository), so without MSX_ROMS and
   MSX_CART this case records that it did not run instead of pretending to. *)
let test_xspelunker_two_presses () =
  match Sys.getenv_opt "MSX_ROMS", Sys.getenv_opt "MSX_CART" with
  | Some roms, Some cart when roms <> "" && cart <> "" ->
    with_workspace @@ fun base_path ->
    Fs_compat.mkdir_p (carts_dir base_path);
    Unix.symlink cart (Filename.concat (carts_dir base_path) "host-cart.rom");
    let r = dispatch ~base_path "masc_msx_load" [ ("roms_dir", `String roms); ("cart", `String "host-cart.rom") ] in
    check bool "load with ROMs completes" true (is_completed r);
    let nonzero_tiles result =
      match member "tiles" (Tool_result.data result) with
      | Some (`List rows) ->
        List.fold_left
          (fun acc row ->
            match row with
            | `String s ->
              let n = ref 0 in
              String.iteri (fun i c -> if i mod 2 = 0 && c <> '.' then incr n) s;
              acc + !n
            | _ -> acc)
          0 rows
      | _ -> 0
    in
    (* Boot logo, fade, cartridge init: the first screen waits at ~330. *)
    let r = dispatch ~base_path "masc_msx_step" [ ("frames", `Int 300) ] in
    let presents = nonzero_tiles r in
    let r =
      dispatch ~base_path ~agent:"keeper-a" "masc_msx_press"
        [ ("keys", `List [ `String "space" ]); ("hold_frames", `Int 5); ("frames", `Int 90) ]
    in
    let title = nonzero_tiles r in
    check bool "the title screen shows more tiles than the presents card" true (title > presents);
    let r =
      dispatch ~base_path ~agent:"keeper-a" "masc_msx_press"
        [ ("keys", `List [ `String "space" ]); ("hold_frames", `Int 5); ("frames", `Int 200) ]
    in
    let level = nonzero_tiles r in
    check bool "the level card differs from the title" true (level <> title);
    check string "still GRAPHIC2" "GRAPHIC2"
      (match member "mode" (Tool_result.data r) with Some (`String m) -> m | _ -> "");
    check int "four edges in the ledger" 4 (List.length (Msx_lane.ledger ()))
  | _ ->
    Printf.printf "not run: MSX_ROMS and MSX_CART are unset on this host\n%!"
;;

(* The workspace has one shared [Msx.t], so two keepers drive it
   together. Each press advances the same clock and appends to the same ledger
   under its own caller name — that is the workspace's co-play. keeper-b picks
   up the frame keeper-a left, a third caller reads that same clock, and the
   ledger names both in the order their edges happened. No ROM is needed; the
   point is the one machine and the two names, not any game. *)
let test_two_keepers_share_one_machine () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let press who key =
    dispatch ~base_path ~agent:who "masc_msx_press"
      [ ("keys", `List [ `String key ]); ("hold_frames", `Int 2); ("frames", `Int 4) ]
  in
  let r_a = press "keeper-a" "right" in
  check bool "keeper-a's press completes" true (is_completed r_a);
  check int "keeper-a advances the shared clock" (Msx_lane.boot_frames + 4) (frame_of r_a);
  let r_b = press "keeper-b" "left" in
  check bool "keeper-b's press completes" true (is_completed r_b);
  check int "keeper-b advances the same clock further" (Msx_lane.boot_frames + 8) (frame_of r_b);
  let r_screen = dispatch ~base_path ~agent:"keeper-c" "masc_msx_screen" [] in
  check int "a third caller reads the shared clock, not its own"
    (Msx_lane.boot_frames + 8) (frame_of r_screen);
  let entries = Msx_lane.ledger () in
  check int "both presses land in one ledger" 4 (List.length entries);
  check (list string) "the ledger names both keepers"
    [ "keeper-a"; "keeper-b" ]
    (List.sort_uniq compare (List.map (fun (e : Msx_lane.entry) -> e.who) entries));
  let downs = List.filter (fun (e : Msx_lane.entry) -> e.down) entries in
  check (list string) "keeper-a's edge precedes keeper-b's on the shared timeline"
    [ "keeper-a"; "keeper-b" ]
    (List.map (fun (e : Msx_lane.entry) -> e.who) downs)
;;

let test_press_sequence () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let r =
    dispatch ~base_path ~agent:"keeper-a" "masc_msx_press"
      [ ("keys", `List [ `String "down"; `String "return" ])
      ; ("hold_frames", `Int 2)
      ; ("frames", `Int 4)
      ; ("sequence", `Bool true)
      ]
  in
  check bool "sequence press completes" true (is_completed r);
  (* each key gets the whole frames window, so two keys advance twice as far as
     a chord would -- they are tapped in turn, not held together. *)
  check int "sequence advances frames per key" (Msx_lane.boot_frames + (2 * 4)) (frame_of r);
  check int "two keys still make four edges" 4 (List.length (Msx_lane.ledger ()))
;;

let test_backspace_sequence_ledger () =
  with_workspace @@ fun base_path ->
  ignore (boot_machine base_path : Tool_result.result);
  let r = dispatch ~base_path ~agent:"editor" "masc_msx_press"
    [ "keys", `List [ `String "1"; `String "backspace"; `String "2"; `String "return" ]
    ; "hold_frames", `Int 2; "frames", `Int 4; "sequence", `Bool true ] in
  check bool "editing sequence accepted" true (is_completed r);
  let edges = Msx_lane.ledger () in
  check (list string) "editing edges replay in order"
    [ "1"; "1"; "backspace"; "backspace"; "2"; "2"; "return"; "return" ]
    (List.map (fun (e : Msx_lane.entry) -> e.key_name) edges);
  check (list bool) "each key released before next key"
    [ true; false; true; false; true; false; true; false ]
    (List.map (fun (e : Msx_lane.entry) -> e.down) edges);
  check int "four frame windows" (Msx_lane.boot_frames + 16) (frame_of r)
;;

let test_msx_path_containment () =
  with_workspace @@ fun base_path ->
  with_workspace @@ fun outside_dir ->
  let ext_roms = blank_bios_dir outside_dir in
  Fs_compat.mkdir_p (carts_dir base_path);
  write_cart (carts_dir base_path) "hero.rom" "x";
  let r_ext_roms =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String ext_roms); ("cart", `String "hero") ]
  in
  check bool "external roms_dir outside workspace is rejected" true (rejected r_ext_roms);
  let ws_roms = blank_bios_dir base_path in
  let outside_secret = Filename.concat outside_dir "secret.rom" in
  Out_channel.with_open_bin outside_secret (fun oc -> output_string oc (String.make 16384 '\000'));
  Unix.symlink outside_secret (Filename.concat (carts_dir base_path) "escape.rom");
  let r_sym_cart =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String ws_roms); ("cart", `String "escape") ]
  in
  check bool "symlinked cart pointing outside workspace is rejected" true (rejected r_sym_cart);
  let sym_bios_dir = Filename.concat base_path "sym_bios" in
  Fs_compat.mkdir_p sym_bios_dir;
  Unix.symlink outside_secret (Filename.concat sym_bios_dir "cbios_main_msx2.rom");
  Unix.symlink outside_secret (Filename.concat sym_bios_dir "cbios_logo_msx2.rom");
  Unix.symlink outside_secret (Filename.concat sym_bios_dir "cbios_sub.rom");
  let r_sym_bios =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String sym_bios_dir); ("cart", `String "hero") ]
  in
  check bool "symlinked BIOS ROM inside workspace roms_dir is rejected" true (rejected r_sym_bios);
  (* The optional MSX-MUSIC ROM is read from the same directory: three
     regular ROMs and a linked cbios_music.rom are refused too. *)
  let music_parent = Filename.concat base_path "music-link" in
  Fs_compat.mkdir_p music_parent;
  let sym_music_dir = blank_bios_dir music_parent in
  Unix.symlink outside_secret (Filename.concat sym_music_dir "cbios_music.rom");
  let r_sym_music =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String sym_music_dir); ("cart", `String "hero") ]
  in
  check bool "symlinked MSX-MUSIC ROM inside workspace roms_dir is rejected" true
    (rejected r_sym_music);
  let r_ok =
    dispatch ~base_path "masc_msx_load"
      [ ("roms_dir", `String ws_roms); ("cart", `String "hero") ]
  in
  check bool "workspace-contained roms_dir and regular cart succeed" true (is_completed r_ok)
;;

let () =
  run "msx tools"
    [ ( "lane"
      , [ test_case "no machine" `Quick test_no_machine
        ; test_case "load, step, screen, eject" `Quick test_load_and_clock
        ; test_case "sprites on request" `Quick test_sprites_on_request
        ; test_case "screen change core (pure)" `Quick test_screen_change_core
        ; test_case "step until change" `Quick test_step_until_change
        ; test_case "press writes the ledger" `Quick test_press_ledger
        ; test_case "moving calls declare progress" `Quick test_moving_calls_declare_progress
        ; test_case "Backspace sequence ledger" `Quick test_backspace_sequence_ledger
        ; test_case "a key is read in either case and by its other name" `Quick
            test_a_key_is_read_in_either_case_and_by_its_other_name
        ; test_case "press validation" `Quick test_press_validation
        ; test_case "press sequence taps keys in turn" `Quick test_press_sequence
        ; test_case "cartridge inventory" `Quick test_inventory
        ; test_case "a cart is a name, never a path" `Quick test_cart_is_a_name_never_a_path
        ; test_case "a load without media changes nothing" `Quick test_load_without_media_changes_nothing
        ; test_case "an image without a BIOS is refused" `Quick test_image_without_bios_is_refused
        ; test_case "load plugs the FM-PAC only from a usable BIOS" `Quick
            test_load_plugs_the_fmpac_only_from_a_usable_bios
        ; test_case "load plugs a slot 2 sound cartridge only beside a disk" `Quick
            test_load_plugs_a_slot_2_sound_cartridge_only_beside_a_disk
        ; test_case "load picks the mapper from the software database" `Quick
            test_load_picks_the_mapper_from_the_software_database
        ; test_case "the lane boots an image only with a BIOS value" `Quick test_lane_boot_needs_a_bios_value
        ; test_case "arcade relay posts once per medium change" `Quick
            test_arcade_relay_posts_once_per_medium_change
        ; test_case "a restore announces the game it brings" `Quick
            test_a_restore_announces_the_game_it_brings
        ; test_case "load activity precedes Board relay" `Quick
            test_load_activity_precedes_board_relay
        ; test_case "concurrent loads announce the medium once" `Quick
            test_concurrent_loads_announce_the_medium_once
        ; test_case "disk image loads into the drive" `Quick test_disk_load
        ; test_case "uncertain checkpoint effect is not refused" `Quick test_unknown_checkpoint_effect_is_not_refused
        ; test_case "checkpoint survives eject and rejects corruption" `Quick test_checkpoint_roundtrip
        ; test_case "restore without a slot lists and restores nothing" `Quick
            test_restore_without_a_slot_lists_and_restores_nothing
        ; test_case "delete and slot cap" `Quick test_delete_and_slot_cap
        ; test_case "the backup of a disk change is the machine's own" `Quick
            test_the_disk_change_backup_is_the_machines_own
        ; test_case "restore listing names only regular slot files" `Quick
            test_restore_listing_names_only_regular_slot_files
        ; test_case "restore refuses arguments that are not one slot" `Quick
            test_restore_refuses_arguments_that_are_not_one_slot
        ; test_case "disk swaps retain guest writes across checkpoint restore" `Quick test_disk_swap_retains_guest_writes_and_checkpoint
        ; test_case "exported guest disk survives fresh boot" `Quick test_disk_export_survives_fresh_boot
        ; test_case "export creates the missing catalog" `Quick test_disk_export_creates_the_missing_catalog
        ; test_case "failed disk backup preserves machine and ledger" `Quick test_disk_backup_failure_preserves_machine
        ; test_case "failed disk boot preserves machine and ledger" `Quick test_rejected_disk_preserves_machine
        ; test_case "a press that raises releases its keys" `Quick test_press_that_raises_releases_its_keys
        ; test_case "disk boot smoke (host ROMs)" `Quick test_disk_boot_smoke
        ; test_case "a hold goes on over calls" `Quick test_a_hold_goes_on_over_calls
        ; test_case "an observation is of the picture" `Quick
            test_observation_is_of_the_picture
        ; test_case "tiles below a bitmap" `Quick test_tiles_below_a_bitmap
        ; test_case "incomplete BIOS triple is refused by name" `Quick
            test_incomplete_bios_triple_is_refused
        ; test_case "registration" `Quick test_registration
        ; test_case "peek and ram_diff" `Quick test_peek_and_ram_diff
        ; test_case "address grammar is bounded and explicit" `Quick test_address_grammar
        ; test_case "peek address bounds" `Quick test_peek_address_bounds
        ; test_case "peek answers four hex digits" `Quick
            test_peek_address_answer_is_four_hex_digits
        ; test_case "load file failures are typed" `Quick test_load_file_failures_are_typed
        ; test_case "a media path that names nothing is the caller's argument"
            `Quick test_missing_media_path_is_the_callers_argument
        ; test_case "inventory with hostile entries" `Quick test_inventory_with_hostile_entries
        ; test_case "inventory that will not list" `Quick test_inventory_that_will_not_list
        ; test_case "core identity matches the pin" `Quick test_core_identity_matches_pin
        ; test_case "checkpoint info reads without restoring" `Quick
            test_checkpoint_info_reads_without_restoring
        ; test_case "xspelunker: two presses reach the level card" `Quick
            test_xspelunker_two_presses
        ; test_case "two keepers share one machine" `Quick
            test_two_keepers_share_one_machine
        ; test_case "roms_dir and cart symlink escapes are refused" `Quick
            test_msx_path_containment
        ] )
    ]
;;
