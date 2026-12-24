(** The standalone worker's SDK stdio path, on synthetic machines: an empty
    one, and an original guest that changes its screen on a key press, booted
    from a synthetic ROM. No MASC server, Docker daemon, real BIOS image or
    copyrighted media is needed. *)
open Alcotest
module Client = Mcp_protocol_eio.Client
module S = Mcp_protocol.Mcp_types

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let unwrap = function Ok value -> value | Error message -> fail message
(* The MSX package's resources.max_reply_bytes: the worker sizes each
   observation's sound to it. *)
let msx_max_reply_bytes = 4194304
let data result = Option.value ~default:`Null result.S.structured_content
let frame result = Yojson.Safe.Util.(data result |> member "frame" |> to_int)


let live_observation result =
  let open Yojson.Safe.Util in
  let packet = data result in
  let row = packet |> member "rows" |> to_list |> List.hd in
  let reference = row |> member "fields" |> member "machine_live" in
  check bool "model context contains a reference, not screen pixels" true
    (match reference with `Assoc fields -> List.sort String.compare (List.map fst fields) = ["sha256"; "uri"] | _ -> false);
  let artifact_id = row |> member "evidence" |> to_list |> List.hd |> member "artifact_id" |> to_string in
  let artifact = packet |> member "artifacts" |> to_list
    |> List.find (fun artifact -> artifact |> member "id" |> to_string = artifact_id) in
  check string "live artifact is JSON" "application/json" (artifact |> member "mime_type" |> to_string);
  let bytes = artifact |> member "data_base64" |> to_string |> Base64.decode_exn in
  let digest = Agent_core_sha256.(to_hex (digest_string bytes)) in
  check string "context digest identifies the screen artifact" digest (reference |> member "sha256" |> to_string);
  check string "context URI identifies the screen artifact" ("lane-evidence:" ^ digest) (reference |> member "uri" |> to_string);
  Yojson.Safe.from_string bytes

(* The screen leaves as its own image/png artifact, declared as row evidence;
   machine_live.screen keeps only its format, size and digest (#49804). *)
let screen_png result =
  let open Yojson.Safe.Util in
  let packet = data result in
  let row = packet |> member "rows" |> to_list |> List.hd in
  let screen = live_observation result |> member "screen" in
  check string "the screen format stays in the observation JSON" "png"
    (screen |> member "format" |> to_string);
  let digest = screen |> member "png" |> member "sha256" |> to_string in
  check string "the screen reference names its retained PNG blob" ("lane-png:" ^ digest)
    (screen |> member "png" |> member "uri" |> to_string);
  let bytes artifact = artifact |> member "data_base64" |> to_string |> Base64.decode_exn in
  let artifact = packet |> member "artifacts" |> to_list
    |> List.find (fun artifact -> Agent_core_sha256.(to_hex (digest_string (bytes artifact))) = digest) in
  check string "the screen artifact is a PNG file" "image/png" (artifact |> member "mime_type" |> to_string);
  check bool "the screen artifact is declared row evidence" true
    (List.mem (artifact |> member "id")
       (row |> member "evidence" |> to_list |> List.map (member "artifact_id")));
  let png = bytes artifact in
  check bool "the screen bytes start with the PNG signature" true
    (String.starts_with ~prefix:"\137PNG\r\n\026\n" png);
  check (pair int int) "the observation names the size in the PNG header"
    (Int32.to_int (String.get_int32_be png 16), Int32.to_int (String.get_int32_be png 20))
    (screen |> member "width" |> to_int, screen |> member "height" |> to_int)

let rec remove_owned_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
      Array.iter (fun child -> remove_owned_tree (Filename.concat path child)) (Sys.readdir path);
      Unix.rmdir path
  | _ -> Unix.unlink path

(* The worker over an in-process stdio pipe, with an initialized client. *)
let with_stdio_worker ~base_path f =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
      Eio.Switch.run (fun sw ->
        let request_source, request_sink = Eio_unix.pipe sw in
        let response_source, response_sink = Eio_unix.pipe sw in
        Eio.Fiber.first
          (fun () -> Mcp_protocol_eio.Server.run
              (Msx_addon_worker.create ~base_path ~max_reply_bytes:msx_max_reply_bytes ~slot_cap ())
            ~stdin:request_source ~stdout:response_sink ~clock:(Eio.Stdenv.clock env) ())
          (fun () ->
            let client = Client.create ~stdin:response_source ~stdout:request_sink
              ~clock:(Eio.Stdenv.clock env) () in
            ignore (unwrap (Client.initialize client ~client_name:"worker-fixture" ~client_version:"1"));
            f client))))

(* A machine tool called as the host calls it, for the Keeper "fixture". *)
let call_as_fixture client name arguments =
  let name, arguments = if String.equal name "lane_observe" then name, arguments
    else Lane_addon_call_context.tool_name,
      Lane_addon_call_context.to_json ~tool:name ~arguments
        ~principal:(Lane_addon_call_context.Keeper "fixture") in
  unwrap (Client.call_tool client ~name ~arguments ())

let frame_bytes result =
  Yojson.Safe.Util.(data result |> member "rgb_base64" |> to_string |> Base64.decode_exn)

(* A Keeper that steps with include_frame reads these bytes as the screen,
   so they must be the machine's own. *)
let check_frame_bytes label result =
  match Msx_lane.frame () with
  | Some (frame : Msx_lane.frame) ->
      check string (label ^ " carries the machine's own bytes") frame.rgb (frame_bytes result)
  | None -> fail "the machine disappeared"

let names_player who result =
  match Yojson.Safe.Util.member "players" (data result) with
  | `List players -> List.exists (fun player -> Yojson.Safe.Util.member "who" player = `String who) players
  | _ -> false

let test_stdio_machine_lifecycle () =
  let base_path = Filename.temp_dir "msx-addon-worker-" "" in
  let masc = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir masc 0o700;
  let msx = Filename.concat masc "msx" in
  Unix.mkdir msx 0o700;
  let carts = Filename.concat msx "carts" in
  Unix.mkdir carts 0o700;
  Out_channel.with_open_bin (Filename.concat carts "fixture.rom") (fun channel ->
    output_string channel "inventory-only fixture");
  (* The worker takes its C-BIOS from the volume's bios/ inventory: three
     zero-filled ROMs stand in for it. A host MSX_ROMS would override the
     inventory, so it is emptied for the run. *)
  let bios = Filename.concat msx "bios" in
  Unix.mkdir bios 0o700;
  List.iter (fun (name, size) ->
    Out_channel.with_open_bin (Filename.concat bios name) (fun channel ->
      output_string channel (String.make size '\000')))
    ["cbios_main_msx2.rom", 32768; "cbios_logo_msx2.rom", 16384; "cbios_sub.rom", 16384];
  let host_roms = Sys.getenv_opt "MSX_ROMS" in
  Unix.putenv "MSX_ROMS" "";
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    Unix.putenv "MSX_ROMS" (Option.value host_roms ~default:"");
    ignore (Msx_lane.eject ());
    Msx_lane.install_activity_observer None;
    remove_owned_tree base_path) (fun () ->
    with_stdio_worker ~base_path (fun client ->
              let tools = unwrap (Client.list_tools_all client) in
              check int "machine tools and private control ports" 18 (List.length tools);
              check bool "disk export is discovered through the worker protocol" true
                (List.exists (fun (tool : S.tool) -> tool.name = "masc_msx_export_disk") tools);
              List.iter (fun msx_tool ->
                let name = Msx_tool.name msx_tool in
                match List.find_opt (fun (listed : S.tool) -> String.equal listed.name name) tools with
                | None -> fail (name ^ " is not listed")
                | Some listed ->
                  check (option bool) (name ^ " exposes readOnlyHint")
                    (Some (Msx_tool.reads_only msx_tool))
                    (Option.bind listed.annotations (fun a -> a.S.read_only_hint)))
                Msx_tool.all;
              let call = call_as_fixture client in
              let direct = unwrap (Client.call_tool client ~name:"masc_msx_load" ~arguments:(`Assoc []) ()) in
              check bool "direct calls cannot omit caller context" true (direct.is_error = Some true);
              let observe () = call "lane_observe" (`Assoc ["binding", `Assoc []; "sources", `List []]) in
              check bool "unloaded worker has no screen context" true
                (Yojson.Safe.Util.(live_observation (observe ()) |> member "state") = `String "no_machine");
              let meta = call "masc_msx_meta" (`Assoc ["include_inventory", `Bool true]) in
              check bool "worker metadata does not impersonate host activity policy" true
                (Yojson.Safe.Util.member "activity" (data meta) = `Null);
              let inventory = Yojson.Safe.Util.member "inventory" (data meta) in
              check bool "inventory is read from worker-owned storage" true
                (Yojson.Safe.Util.member "carts" inventory = `List [`String "fixture.rom"]);
              check bool "inventory read does not load a machine" true
                (Yojson.Safe.Util.member "loaded" inventory = `Bool false);
              let absent_export = call "masc_msx_export_disk" (`Assoc ["filename", `String "new-data.dsk"]) in
              check bool "export before loading is refused through caller-context port" true
                (absent_export.is_error = Some true);
              check bool "refused export creates no file" false
                (Sys.file_exists (Filename.concat carts "new-data.dsk"));
              let refused = call "masc_msx_load" (`Assoc ["roms_dir", `String ""]) in
              check bool "a load that names no image is refused" true (refused.is_error = Some true);
              check bool "and loads no machine" true
                (Yojson.Safe.Util.(live_observation (observe ()) |> member "state") = `String "no_machine");
              let loaded = call "masc_msx_load" (`Assoc ["roms_dir", `String ""; "cart", `String "fixture"]) in
              check bool "load succeeds with an inventory image" false (loaded.is_error = Some true);
              let before = frame loaded in
              let overflow = call "masc_msx_peek" (`Assoc ["address", `String "3fffffffffffffff";
                "length", `Int 16]) in
              check bool "an address beyond 16 bits is refused" true (overflow.is_error = Some true);
              check int "the worker still answers after the refusal" before
                (frame (call "masc_msx_screen" (`Assoc [])));
              let digits = call "masc_msx_peek" (`Assoc ["address", `String "4096"; "length", `Int 4]) in
              check string "bare digits are a hex address, answered as four hex digits" "4096"
                Yojson.Safe.Util.(data digits |> member "address" |> to_string);
              screen_png (observe ());
              let invalid = call "masc_msx_step" (`Assoc ["frames", `Int 301]) in
              check bool "the worker refused input before starting the step" true
                (Lane_addon_tool_result.failure invalid =
                   (Tool_result.Policy_rejection, Tool_result.Proven_pre_effect));
              check bool "invalid arguments" true
                (Yojson.Safe.Util.member "reason" (data invalid) = `String "invalid_args");
              check bool "worker enforces the same declared frame bound" true (invalid.is_error = Some true);
              let screen = call "masc_msx_screen" (`Assoc ["sprites", `Bool true]) in
              check int "invalid step has no machine effect" before (frame screen);
              check bool "screen carries actual PNG bytes" true
                (List.exists (function S.ImageContent {mime_type="image/png";data;_} ->
                  let bytes = Base64.decode_exn data in
                  String.starts_with ~prefix:"\137PNG\r\n\026\n" bytes | _ -> false) screen.content);
              check bool "sprite option survives worker projection" true
                (match Yojson.Safe.Util.member "sprites" (data screen) with `List _ -> true | _ -> false);
              let ordinary_screen = call "masc_msx_screen" (`Assoc []) in
              check bool "sprite detail remains opt-in" true
                (Yojson.Safe.Util.member "sprites" (data ordinary_screen) = `Null);
              let saved = call "masc_msx_save" (`Assoc ["slot", `String "fixture"]) in
              check bool "checkpoint saved" false (saved.is_error = Some true);
              ignore (call "masc_msx_step" (`Assoc ["frames", `Int 1]));
              let restored = call "masc_msx_restore" (`Assoc ["slot", `String "fixture"]) in
              check int "restore returns to the persisted frame" before (frame restored);
              let pressed = call "masc_msx_press" (`Assoc ["keys", `List [`String "space"];
                "hold_frames", `Int 1; "frames", `Int 1]) in
              check bool "host-named press succeeds" false (pressed.is_error = Some true);
              check bool "input ledger preserves the host's named principal" true
                (List.exists (fun (entry : Msx_lane.entry) -> entry.who = "fixture") (Msx_lane.ledger ()));
              ignore (call "masc_msx_press" (`Assoc ["keys", `List [`String "space"];
                "hold_frames", `Int 1; "frames", `Int 1]));
              let captured = data (observe ()) in
              let history = Yojson.Safe.Util.(captured |> member "rows" |> to_list |> List.hd
                |> member "fields" |> member "input_history") in
              let count = Yojson.Safe.Util.(history |> member "entry_count" |> to_int) in
              let incarnation = Yojson.Safe.Util.member "incarnation" history in
              let read_history ~before ~max_bytes = Client.call_tool client ~name:"lane_machine_inputs"
                ~arguments:(`Assoc ["incarnation",incarnation;"entry_count",`Int count;
                  "before",`Int before;"max_bytes",`Int max_bytes]) () in
              let all = data (unwrap (read_history ~before:count ~max_bytes:4194304)) in
              let entries = Yojson.Safe.Util.(all |> member "entries" |> to_list) in
              check bool "history matches the frame's captured prefix" true
                (entries = List.map Msx_lane.entry_json (List.rev (Msx_lane.ledger ())));
              check bool "fixture has multiple input records" true (count >= 2);
              let first = `Assoc ["incarnation",incarnation;"entry_count",`Int count;
                "before",`Int count;"next_before",`Int (count-1);"entries",`List [List.hd entries]] in
              let max_bytes = String.length (Yojson.Safe.to_string first) in
              let first_page = data (unwrap (read_history ~before:count ~max_bytes)) in
              check bool "byte envelope produces an exact first page" true (first_page = first);
              let rest = data (unwrap (read_history ~before:(count-1) ~max_bytes:4194304)) in
              check bool "next cursor neither duplicates nor omits inputs" true
                (Yojson.Safe.Util.(rest |> member "entries" |> to_list) = List.tl entries);
              let tiny = read_history ~before:count ~max_bytes:1 in
              check bool "insufficient envelope is an explicit refusal" true
                (match tiny with Error _ -> true | Ok result -> result.is_error = Some true);
              ignore (call "masc_msx_press" (`Assoc ["keys", `List [`String "space"];
                "hold_frames", `Int 1; "frames", `Int 1]));
              check bool "live input cannot change a published prefix" true
                (data (unwrap (read_history ~before:count ~max_bytes:4194304)) = all);
              ignore (observe ());
              check bool "superseded capture cannot serve an old cursor" true
                (match read_history ~before:count ~max_bytes:4194304 with
                 | Error _ -> true | Ok result -> result.is_error = Some true);
              let frame_tick () =
                call "masc_msx_step" (`Assoc ["frames", `Int 1; "include_frame", `Bool true]) in
              let tick = frame_tick () in
              check bool "atomic frame tick succeeds" false (tick.is_error = Some true);
              check_frame_bytes "a frame tick" tick;
              (match Msx_lane.current_publication () with
               | Msx_lane.Stable (mark : Msx_lane.change_mark) ->
                   check int "tick carries the machine change count" mark.count
                     Yojson.Safe.Util.(data tick |> member "change_count" |> to_int);
                   check string "tick carries the machine incarnation" mark.incarnation
                     Yojson.Safe.Util.(data tick |> member "incarnation" |> to_string)
               | Msx_lane.No_screen | Msx_lane.Running _ -> fail "the machine is not settled after a tick");
              let next = frame_tick () in
              let n result = Yojson.Safe.Util.(data result |> member "number" |> to_int) in
              check int "tick advances exactly once" (n tick + 1) (n next);
              check bool "a frame tick names the recent presser" true (names_player "fixture" next);
              check int "worker exposes one owned screen context" 1
                Yojson.Safe.Util.(data (observe ()) |> member "rows" |> to_list |> List.length);
              ignore (call "masc_msx_eject" (`Assoc []));
              check bool "eject removes screen context" true
                (Yojson.Safe.Util.(live_observation (observe ()) |> member "state") = `String "no_machine");
              (* Asking for the frame must not turn a refused advance into a
                 success: the step answers no_machine as the plain step does. *)
              let unloaded = frame_tick () in
              check bool "a frame tick without a machine is refused" true
                (unloaded.is_error = Some true);
              check (option string) "and names the missing machine" (Some "no_machine")
                (match unloaded.S._meta with
                 | Some (`Assoc fields) ->
                   (match List.assoc_opt "io.github.jeong-sik/masc.machine.errorCode" fields with
                    | Some (`String code) -> Some code
                    | Some _ | None -> None)
                 | Some _ | None -> None)))

(* Original synthetic firmware and cartridge whose screen changes once per key
   press. The boot ROM routes page 1 to slot 2, the cartridge, and jumps into
   it: the pinned core does not select the cartridge slot itself. The
   cartridge enables text display, then scans keyboard rows 0..9 (OUT (0xAA)
   row select, IN A,(0xA9), active low) and toggles palette colour 2/3 once
   per press, re-armed only when every row reads idle. A guest that waited on
   the VBlank flag instead never saw it on CI and kept one screen. *)
let write_toggle_guest base_path =
  let roms_dir = Filename.concat base_path "pixel-bios" in
  Unix.mkdir roms_dir 0o700;
  let write_code bytes offset code =
    List.iteri (fun i n -> Bytes.set bytes (offset + i) (Char.chr n)) code in
  let bios = Bytes.make 32768 '\000' in
  write_code bios 0 [ 0x3e; 0x08; 0xd3; 0xa8; 0xc3; 0x10; 0x40 ]; (* LD A,0x08; OUT (0xA8),A; JP 4010 *)
  Out_channel.with_open_bin (Filename.concat roms_dir "cbios_main_msx2.rom")
    (fun channel -> output_bytes channel bios);
  List.iter (fun name ->
    Out_channel.with_open_bin (Filename.concat roms_dir name)
      (fun channel -> output_bytes channel (Bytes.make 16384 '\000')))
    ["cbios_logo_msx2.rom"; "cbios_sub.rom"];
  let cart = Bytes.make 16384 '\000' in
  write_code cart 0 [ 0x41; 0x42; 0x10; 0x40 ];
  write_code cart 0x10
    [ 0xf3 (* DI *)
    ; 0x06; 0x02 (* LD B,2: palette colour seed *)
    ; 0x0e; 0x00 (* LD C,0: not yet toggled this press *)
    ; 0x3e; 0x50; 0xd3; 0x99 (* text mode, display enabled *)
    ; 0x3e; 0x81; 0xd3; 0x99 (* write VDP register 1 *)
    ; 0x16; 0x00 (* LD D,0: row counter *)
    ; 0x3e; 0x50; 0xb2; 0xd3; 0xaa (* 401F: A=0x50|D; OUT (0xAA) selects row D *)
    ; 0xdb; 0xa9 (* IN A,(0xA9) reads the row, active low *)
    ; 0xfe; 0xff (* CP 0xff: any key down? *)
    ; 0x20; 0x0b (* JR NZ,4035 *)
    ; 0x14 (* INC D *)
    ; 0x7a; 0xfe; 0x0a (* LD A,D; CP 10 *)
    ; 0x20; 0xef (* JR NZ,401F *)
    ; 0x0e; 0x00 (* every row idle: re-arm C *)
    ; 0xc3; 0x1f; 0x40 (* JP 401F *)
    ; 0x79; 0xb7 (* 4035: LD A,C; OR A: already toggled while held? *)
    ; 0x20; 0x0c (* JR NZ,4045 *)
    ; 0x0e; 0x01 (* LD C,1 *)
    ; 0x78; 0xee; 0x01; 0x47 (* toggle colour 2/3 *)
    ; 0xd3; 0x99; 0x3e; 0x87; 0xd3; 0x99 (* write VDP register 7 *)
    ; 0xc3; 0x1f; 0x40 (* 4045: JP 401F *)
    ];
  let cart_path = Filename.concat base_path "pixel-toggle.rom" in
  Out_channel.with_open_bin cart_path (fun channel -> output_bytes channel cart);
  roms_dir, cart_path

(* A Keeper steps with include_frame to see the screen. When the guest
   changes its screen, the next step carries the new bytes. *)
let test_frame_pixels_follow_the_guest () =
  let base_path = Filename.temp_dir "msx-addon-worker-pixels-" "" in
  Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    ignore (Msx_lane.eject ());
    Msx_lane.install_activity_observer None;
    remove_owned_tree base_path) (fun () ->
    let roms_dir, cart_path = write_toggle_guest base_path in
    (match Result.bind (Msx_lane.read_bios ~dir:roms_dir) (fun triple ->
       Msx_lane.load ~ledger_dir:(Filename.concat base_path "ledger")
         ~bios:(Msx_lane.Present triple) ~image:(Msx_lane.Cartridge_file cart_path)
         ~sound_cartridge:None) with
     | Ok _ -> ()
     | Error error -> fail (Msx_lane.error_to_string error));
    with_stdio_worker ~base_path (fun client ->
      let call = call_as_fixture client in
      let frame_tick frames =
        call "masc_msx_step" (`Assoc ["frames", `Int frames; "include_frame", `Bool true]) in
      let first = frame_tick 2 in
      check_frame_bytes "the first tick" first;
      let idle = frame_tick 2 in
      check bool "an idle guest keeps its screen" true (String.equal (frame_bytes first) (frame_bytes idle));
      let pressed = call "masc_msx_press" (`Assoc ["keys", `List [`String "space"];
        "hold_frames", `Int 1; "frames", `Int 1]) in
      check bool "the press succeeds" false (pressed.is_error = Some true);
      let changed = frame_tick 1 in
      check bool "the press changes the screen" false (String.equal (frame_bytes idle) (frame_bytes changed));
      check_frame_bytes "the tick after the press" changed;
      check bool "the tick after the press names the presser" true (names_player "fixture" changed)))

(* The exception boundary every machine call passes through. *)
let test_exception_boundary () =
  let contain ?(tool = Msx_tool.Step) run =
    Msx_addon_worker.contain ~tool ~start_time:(Tool_timing.start ()) run in
  let completed = {S.content = []; is_error = Some false; structured_content = None; _meta = None} in
  check bool "a completed call passes through unchanged" true (contain (fun () -> completed) == completed);
  List.iter (fun (label, raise_it) ->
    let result = contain raise_it in
    check bool (label ^ " becomes an error result") true (result.S.is_error = Some true);
    check bool (label ^ " is an unknown-effect runtime failure") true
      (Lane_addon_tool_result.failure result
       = (Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown)))
    ["Sys_error", (fun () -> raise (Sys_error "disk full"));
     "Invalid_argument", (fun () -> raise (Invalid_argument "index out of bounds"));
     "Not_found", (fun () -> raise Not_found);
     "Failure", (fun () -> failwith "defect")];
  check bool "a tool that only reads had no effect" true
    (Lane_addon_tool_result.failure (contain ~tool:Msx_tool.Screen (fun () -> failwith "defect"))
     = (Tool_result.Runtime_failure, Tool_result.Proven_pre_effect));
  check_raises "cancellation is not a failure" (Eio.Cancel.Cancelled Exit)
    (fun () -> ignore (contain (fun () -> raise (Eio.Cancel.Cancelled Exit))))

(* The result names the exception; the log keeps where it was raised. *)
let test_exception_boundary_logs_the_raise_site () =
  Printexc.record_backtrace true;
  let marker = "boundary-log-marker-7f3a" in
  let contains text needle =
    let n = String.length needle in
    let rec go i = i + n <= String.length text && (String.sub text i n = needle || go (i + 1)) in
    go 0 in
  ignore (Msx_addon_worker.contain ~tool:Msx_tool.Screen
    ~start_time:(Tool_timing.start ()) (fun () -> failwith marker));
  let logged =
    Log.Ring.recent ~limit:50 ~module_filter:"Msx" ()
    |> List.filter (fun (entry : Log.Ring.entry) -> contains entry.message marker) in
  match logged with
  | [ entry ] ->
      check bool "it is an error line" true (entry.level = Log.Error);
      check bool "it carries the raise site" true (contains entry.message "Raised at")
  | entries ->
      fail (Printf.sprintf "expected one log line for the exception, got %d" (List.length entries))

let () = run "MSX standalone Add-on worker"
  ["stdio", [test_case "tool validation, screen and checkpoint lifecycle" `Quick test_stdio_machine_lifecycle;
             test_case "frame pixels follow a guest whose screen changes" `Quick test_frame_pixels_follow_the_guest];
   "boundary", [test_case "an escaped exception becomes a result" `Quick test_exception_boundary;
                test_case "an escaped exception is logged with its raise site" `Quick
                  test_exception_boundary_logs_the_raise_site]]
