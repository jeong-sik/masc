(** Worker-only stdio proof using a synthetic COM program. *)
open Alcotest
module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)
module S = Mcp_protocol.Mcp_types
module C = Machine_controller_contract

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let unwrap = function Ok value -> value | Error message -> fail message
(* The DOS package's resources.max_reply_bytes: the worker sizes its replies
   to it and the client reads them under it. *)
let max_reply_bytes = 4194304
let data result = Option.value ~default:`Null result.S.structured_content
let member name result = Yojson.Safe.Util.member name (data result)

let machine_events (result : S.tool_result) =
  let events =
    match result.S._meta with
    | Some (`Assoc fields) -> (
        match List.assoc_opt "io.github.jeong-sik/masc.machine.events" fields with
        | Some (`List events) -> events
        | Some _ -> fail "machine events are not a list"
        | None -> fail "machine events are missing")
    | None | Some _ -> fail "machine event metadata is missing"
  in
  List.map
    (function
      | `Assoc fields -> (
          match (List.assoc_opt "author" fields, List.assoc_opt "content" fields) with
          | Some (`String author), Some (`String content) -> author, content
          | _ -> fail "machine event has no author and content")
      | _ -> fail "machine event is not an object")
    events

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
  let digest = Agent_core_sha256.hex bytes in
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
    |> List.find (fun artifact -> Agent_core_sha256.hex (bytes artifact) = digest) in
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

let test_stdio_controller () =
  let base_path = Filename.temp_dir "dos-addon-worker-" "" in
  let masc = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir masc 0o700;
  let dos = Filename.concat masc "dos" in
  Unix.mkdir dos 0o700;
  let programs = Filename.concat dos "programs" in
  Unix.mkdir programs 0o700;
  Out_channel.with_open_bin (Filename.concat programs "hello.com") (fun ch ->
    output_string ch "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$");
  let pads = Filename.concat dos "pads" in
  Unix.mkdir pads 0o700;
  Out_channel.with_open_bin (Filename.concat pads "hello.com.toml") (fun ch ->
    output_string ch "[BTN_SOUTH]\nkeys = [\"enter\"]\nlabel = \"Confirm\"\n");
  Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    Dos_lane.install_activity_observer None;
    Fs_compat.remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          let request_source, request_sink = Eio_unix.pipe sw in
          let response_source, response_sink = Eio_unix.pipe sw in
          Eio.Fiber.first
            (fun () -> Mcp_protocol_eio.Server.run (Dos_addon_worker.create ~base_path ~max_reply_bytes ~slot_cap ())
              ~stdin:request_source ~stdout:response_sink ~clock:(Eio.Stdenv.clock env) ())
            (fun () ->
              (* Match the DOS package reply envelope, which includes RGB artifacts. *)
              let transport = Transport.create ~stdin:response_source ~stdout:request_sink
                ~max_size:max_reply_bytes () in
              let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
              ignore (unwrap (Client.initialize client ~client_name:"worker-fixture" ~client_version:"1"));
              let tools = unwrap (Client.list_tools_all client) in
              check int "machine tools and private control ports" 20 (List.length tools);
              let raw name arguments = unwrap (Client.call_tool client ~name ~arguments ()) in
              let call ?controller ?(principal=Lane_addon_call_context.Keeper "fixture") name arguments =
                raw Lane_addon_call_context.tool_name
                  (Lane_addon_call_context.to_json_with_controller ~controller ~principal ~tool:name ~arguments) in
              let snapshot () = member "holder" (raw C.snapshot_tool (`Assoc [])) in
              let admission ?release ?handoff_target observed_holder =
                {C.observed_holder;release;handoff_target} in
              let core = member "core" (call "masc_dos_meta" (`Assoc [])) in
              check bool "worker reports its linked core before loading a machine" true
                (core = Dos_lane.core_to_yojson Dos_lane.core);
              check int "worker core source digest is present" 32
                (Yojson.Safe.Util.(core |> member "source_digest" |> to_string |> String.length));
              check bool "worker reports whether its core matches the pin" true
                (match Yojson.Safe.Util.member "matches_pin" core with `Bool _ -> true | _ -> false);
              let load_args = `Assoc ["program", `String "hello.com"] in
              check bool "direct machine call refused" true
                ((raw "masc_dos_load" load_args).is_error = Some true);
              check bool "caller alone cannot authorize controller mutation" true
                ((call "masc_dos_load" load_args).is_error = Some true);
              check bool "failed admission did not create machine" true (snapshot () = `Null);
              let loaded = call ~controller:(admission None) "masc_dos_load" load_args in
              check bool "host admitted load" false (loaded.is_error = Some true);
              check bool "verified caller owns controller" true (snapshot () = `String "fixture");
              let observed = raw "lane_observe" (`Assoc ["binding", `Assoc []; "sources", `List []]) in
              screen_png observed;
              (* Saves and deletes record who wrote or removed a slot, so a
                 caller without a name is refused both, machine or not. *)
              List.iter
                (fun (tool, principal) ->
                  let refused = call ~principal tool (`Assoc ["slot", `String "kept"]) in
                  check bool (tool ^ " refuses a caller without a name") true
                    (refused.is_error = Some true
                     && List.exists (function
                          | S.TextContent {text;_} ->
                            String.equal text "DOS saves and deletes require a verified named host principal"
                          | _ -> false) refused.content))
                [ "masc_dos_save", Lane_addon_call_context.Anonymous
                ; "masc_dos_delete", Lane_addon_call_context.Anonymous
                ; "masc_dos_delete", Lane_addon_call_context.Operator ];
              (* A call that only lists moves nothing: a caller without a name
                 gets it, and a holder who was paused keeps the pad. *)
              List.iter
                (fun (tool, listed) ->
                  let lists what (answer : S.tool_result) =
                    check bool (tool ^ " lists for " ^ what) true
                      (answer.is_error <> Some true && member listed answer <> `Null);
                    check bool (tool ^ " leaves the pad with its holder") true
                      (snapshot () = `String "fixture") in
                  lists "a caller without a name"
                    (call ~principal:Lane_addon_call_context.Anonymous tool (`Assoc []));
                  lists "somebody else while the holder is paused"
                    (call ~principal:(Lane_addon_call_context.Keeper "watcher")
                       ~controller:(admission ~release:C.Keeper_stopped (Some "fixture"))
                       tool (`Assoc [])))
                [ "masc_dos_load", "programs_available"; "masc_dos_restore", "checkpoints" ];
              let screen = call ~principal:Lane_addon_call_context.Anonymous "masc_dos_screen" (`Assoc []) in
              check bool "pad detail remains opt-in" true (member "pad" screen = `Null);
              check bool "seat saves name comes from worker observation" true
                (member "saves_name" screen = `String "hello.com");
              let pad_screen = call "masc_dos_screen" (`Assoc ["include_pad", `Bool true]) in
              let pad = member "pad" pad_screen in
              check bool "worker reads its current program pad" true
                (Yojson.Safe.Util.member "kind" pad = `String "ready");
              let saved_name, source, layout = unwrap
                (Machine_pad_layout.of_json (Yojson.Safe.Util.member "layout" pad)) in
              check string "pad is bound to loaded saved program" "hello.com" saved_name;
              check bool "pad comes from worker storage" true (source = Machine_pad_layout.Workspace);
              check bool "button keys survive worker projection" true
                (match Machine_pad_layout.binding layout Machine_pad_layout.South with
                 | Some {keys=["enter"];label="Confirm"} -> true | _ -> false);
              check bool "screen read preserves PNG" true
                (List.exists (function S.ImageContent {mime_type="image/png";data;_} ->
                  String.starts_with ~prefix:"\137PNG\r\n\026\n" (Base64.decode_exn data)
                  | _ -> false) screen.content);
              let state_only = call ~principal:Lane_addon_call_context.Anonymous "masc_dos_screen"
                (`Assoc ["include_frame", `Bool false]) in
              check bool "a state-only read carries no image" false
                (List.exists (function S.ImageContent _ -> true | _ -> false) state_only.content);
              check bool "and draws the screen as text" true (member "frame_ascii" state_only <> `Null);
              check bool "which the read with a picture leaves out" true
                (member "frame_ascii" screen = `Null);
              check bool "and keeps the seat facts" true
                (member "saves_name" state_only = `String "hello.com"
                 && member "controller" state_only = `String "fixture");
              check bool "int trail stays opt-in" true (member "ints" state_only = `Null);
              let with_ints = call "masc_dos_screen"
                (`Assoc ["include_frame", `Bool false; "include_ints", `Bool true]) in
              let trail = Yojson.Safe.Util.to_list (member "ints" with_ints) in
              check bool "booted program left an int trail" true (trail <> []);
              check bool "trail entries carry the entry registers" true
                (List.for_all
                   (fun e -> Yojson.Safe.Util.(member "vector" e |> to_int) >= 0
                    && List.for_all
                         (fun k -> Yojson.Safe.Util.(member k e |> to_int_option) <> None)
                         ["ax"; "bx"; "cx"; "dx"])
                   trail);
              let input_history = Yojson.Safe.Util.(data observed |> member "rows" |> to_list |> List.hd
                |> member "fields" |> member "input_history") in
              let count = Yojson.Safe.Util.(input_history |> member "entry_count" |> to_int) in
              let history_page = raw "lane_machine_inputs" (`Assoc [
                "incarnation", Yojson.Safe.Util.member "incarnation" input_history;
                "entry_count", `Int count; "after", `Int 0; "before", `Int count; "max_bytes", `Int 4194304]) in
              check bool "DOS history port preserves the captured input prefix" true
                (Yojson.Safe.Util.(data history_page |> member "entries" |> to_list)
                  = List.map Dos_lane.entry_json (List.rev (Dos_lane.ledger ())));
              let step_args = `Assoc ["steps", `Int 1] in
              let stale_pad = call ~controller:(admission (Some "fixture"))
                "masc_dos_press" (`Assoc ["keys", `List [`String "enter"];
                  "expected_program", `String "different-program"] ) in
              check bool "stale pad program rejected inside worker" true (stale_pad.is_error = Some true);
              let after_stale_pad = call "masc_dos_screen" (`Assoc []) in
              check bool "stale pad cannot advance the machine" true
                (member "steps" after_stale_pad = member "steps" screen);
              check bool "stale admission rejected" true
                ((call ~controller:(admission None) "masc_dos_step" step_args).is_error = Some true);
              check bool "stale admission keeps owner" true (snapshot () = `String "fixture");
              let human = call ~principal:(Lane_addon_call_context.Host_actor "fixture")
                ~controller:(admission (Some "fixture")) "masc_dos_step" step_args in
              check bool "host-admitted HTTP identity can move its controller" false (human.is_error = Some true);
              let denied = call ~controller:(admission ~handoff_target:"allowed" (Some "fixture"))
                "masc_dos_pass" (`Assoc ["to", `String "forged"]) in
              check bool "handoff cannot change admitted recipient" true (denied.is_error = Some true);
              check bool "denied handoff keeps owner" true (snapshot () = `String "fixture");
              let passed = call ~controller:(admission ~handoff_target:"next" (Some "fixture"))
                "masc_dos_pass" (`Assoc ["to", `String "next"]) in
              check bool "admitted handoff succeeds" false (passed.is_error = Some true);
              check bool "recipient owns controller" true (snapshot () = `String "next");
              let invalid = call ~controller:(admission ~release:C.Keeper_stopped (Some "next"))
                "masc_dos_step" (`Assoc ["steps", `Int 0]) in
              check bool "the worker refused input before starting the step" true
                (Lane_addon_tool_result.failure invalid =
                   (Tool_result.Policy_rejection, Tool_result.Proven_pre_effect));
              check bool "rejected arguments" true
                (invalid.is_error = Some true && member "reason" invalid = `String "invalid_args");
              check bool "validation runs before controller release" true
                (snapshot () = `String "next");
              let recovered = call ~controller:(admission ~release:C.Keeper_stopped (Some "next"))
                "masc_dos_step" step_args in
              check bool "host can release departed holder and move" false (recovered.is_error = Some true);
              check bool "moving caller takes released controller" true (snapshot () = `String "fixture");
              ignore (call ~controller:(admission ~handoff_target:"next" (Some "fixture"))
                "masc_dos_pass" (`Assoc ["to", `String "next"]));
              let partial = call ~controller:(admission ~release:C.Keeper_stopped (Some "next"))
                "masc_dos_load" (`Assoc ["program", `String "missing.com"]) in
              check bool "missing media is refused after admitted holder recovery" true (partial.is_error=Some true);
              check bool "holder release remains committed despite the load refusal" true (snapshot () = `Null);
              check bool "the refused load itself is told as nothing done" true
                (Lane_addon_tool_result.failure partial =
                  (Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect));
              check bool "and names the departed holder whose controller was freed" true
                (List.exists (function
                   | S.TextContent {text;_} -> List.mem "next" (String.split_on_char ' ' text)
                   | _ -> false) partial.content);
              ignore (call ~controller:(admission None) "masc_dos_step" step_args);
              let release holder = raw C.release_tool
                (Lane_addon_call_context.to_json_with_controller
                  ~controller:(Some (admission ~release:C.No_credential (Some holder)))
                  ~principal:(Lane_addon_call_context.Host_actor "operator")
                  ~tool:C.release_tool ~arguments:(`Assoc [])) in
              check bool "lifecycle release cannot displace another holder" true
                (member "released" (release "other-player") = `Bool false);
              check bool "mismatched release retains controller" true (snapshot () = `String "fixture");
              check bool "lifecycle release frees only its named holder" true
                (member "released" (release "fixture") = `Bool true);
              check bool "lifecycle release leaves controller free" true (snapshot () = `Null);
              ignore (call ~controller:(admission None) "masc_dos_step" step_args);
              let ejected = call ~controller:(admission (Some "fixture")) "masc_dos_eject" (`Assoc []) in
              check bool "eject succeeds" false (ejected.is_error = Some true);
              (* The trail outlives the machine: after an eject the refused
                 read still answers "what did it last call". *)
              let ejected_ints = call "masc_dos_screen"
                (`Assoc ["include_frame", `Bool false; "include_ints", `Bool true]) in
              check bool "an ejected machine's calls stay readable" true
                (Yojson.Safe.Util.to_list (member "ints" ejected_ints) <> []);
              let empty_screen = call "masc_dos_screen" (`Assoc []) in
              check bool "empty screen refuses before any effect" true
                (Lane_addon_tool_result.failure empty_screen =
                  (Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect));
              check bool "screen preserves explicit no-machine status for HTTP" true
                (C.screen_error_of_meta empty_screen._meta = Some C.Screen_no_machine);
              check bool "a state-only read reports no machine the same way" true
                (C.screen_error_of_meta
                   (call "masc_dos_screen" (`Assoc ["include_frame", `Bool false]))._meta
                 = Some C.Screen_no_machine);
              let observed = raw "lane_observe" (`Assoc ["binding", `Assoc []; "sources", `List []]) in
              check bool "eject removes context" true (Yojson.Safe.Util.(live_observation observed |> member "state") = `String "no_machine"))))))

(* The machine is process-global: a test must not hand its machine to the next. *)
let eject_whoever_holds ~default =
  let holder =
    match Dos_lane.screen () with
    | Ok {Dos_lane.controller = Some holder; _} -> holder
    | Ok _ | Error _ -> default in
  ignore (Dos_lane.eject ~who:holder ~announce:ignore () : (unit, Dos_lane.error) result)

(* ---------- a fault the lane types ----------

   A guest that meets an instruction the core does not implement ends the call
   with [Guest_fault], and the caller keeps the pad it took: the call ran.
   An exception the lane does not type ends the call the same way. That branch
   had a guest trigger, an EXEC of an MZ child whose header is longer than the
   file, until the core stopped raising on it. No guest program is known to
   raise one now, so the branch has no test here. *)

let owner = "owner"

(* LOADALL (0F 05) is an instruction the core does not implement: it raises
   instead of misbehaving. When the core learns it, any other opcode it raises
   on takes its place. *)
let unimplemented = "\x0f\x05"

let with_lane run =
  let directory = Filename.temp_dir "masc-dos-fault-" "" in
  Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect
    ~finally:(fun () ->
      eject_whoever_holds ~default:owner;
      Dos_lane.install_activity_observer None;
      Fs_compat.remove_tree directory)
    (fun () -> run directory)
;;

let require = function
  | Ok value -> value
  | Error error -> fail (Dos_lane.error_to_string error)
;;

let controller () = (require (Dos_lane.screen ())).Dos_lane.controller

let test_a_typed_outcome_still_keeps_the_pad () =
  with_lane (fun directory ->
    ignore
      (require
         (Dos_lane.load ~who:owner ~ledger_dir:directory
            ~saves_dir:(Filename.concat directory "saves")
            ~checkpoint_dir:(Filename.concat directory "checkpoints")
            ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
            ~program_bytes:("\xb4\x00\xcd\x16\x09\xc0\x74\xf8" ^ unimplemented) ~files:[]
            ~announce:ignore));
    ignore (require (Dos_lane.pass ~who:owner ~to_:None ~announce:ignore));
    (match Dos_lane.press ~who:"alice" ~keys:[ "a" ] ~steps:100_000 ~until_ready:true with
     | Error (Dos_lane.Guest_fault _) -> ()
     | Error error -> fail (Dos_lane.error_to_string error)
     | Ok _ -> fail "the program should have faulted on the unimplemented instruction");
    check (option string) "alice ran the guest, so she holds the pad" (Some "alice") (controller ()))
;;

let rec mkdir_p path =
  if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700
  end

let write_file path contents =
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

(* The worker over in-process pipes, as the host sees it. [setup] runs first,
   inside the same cleanup, so whatever it leaves behind -- a held machine, the
   activity observer, the workspace -- is removed even when it fails. *)
let with_worker_after ?(capture_sound = true) ~base_path setup run_client =
  Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
  Fun.protect ~finally:(fun () ->
    eject_whoever_holds ~default:"fixture";
    Dos_lane.install_sound_keep None;
    Dos_lane.install_activity_observer None;
    Fs_compat.remove_tree base_path) (fun () ->
    let prepared = setup () in
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          let request_source, request_sink = Eio_unix.pipe sw in
          let response_source, response_sink = Eio_unix.pipe sw in
          Eio.Fiber.first
            (fun () -> Mcp_protocol_eio.Server.run
              (Dos_addon_worker.create ~capture_sound ~base_path ~max_reply_bytes ~slot_cap ())
              ~stdin:request_source ~stdout:response_sink ~clock:(Eio.Stdenv.clock env) ())
            (fun () ->
              let transport = Transport.create ~stdin:response_source ~stdout:request_sink
                ~max_size:max_reply_bytes () in
              let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
              ignore (unwrap (Client.initialize client ~client_name:"worker-fixture"
                ~client_version:"1"));
              run_client client prepared)))))

let with_worker ~base_path run_client =
  with_worker_after ~base_path (fun () -> ()) (fun client () -> run_client client)

let test_contained_turns_an_exception_into_an_error_result () =
  let contained = Dos_addon_worker.contained ~tool_name:"masc_dos_step" ~can:C.Changes_state in
  let raised ~can =
    let answer = unwrap (Dos_addon_worker.contained ~tool_name:"masc_dos_step" ~can
      (fun () -> failwith "injected")) in
    check bool "the answer is an error" true (answer.S.is_error = Some true);
    check bool "the exception is in the structured content" true
      (Yojson.Safe.Util.member "exception" (data answer) = `String "Failure(\"injected\")");
    Lane_addon_tool_result.failure answer in
  check bool "the effect of a call that can change the machine is unknown" true
    (raised ~can:C.Changes_state = (Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown));
  check bool "a call that only reads had no effect" true
    (raised ~can:C.Reads_only = (Tool_result.Runtime_failure, Tool_result.Proven_pre_effect));
  let passes = contained (fun () ->
    Error "a handler's own error stays its own") in
  check bool "an error the handler returns is not rewritten" true
    (passes = Error "a handler's own error stays its own");
  check_raises "cancellation keeps unwinding" (Eio.Cancel.Cancelled Exit) (fun () ->
    ignore (contained (fun () -> raise (Eio.Cancel.Cancelled Exit))))

(* Prints HI, then polls the BIOS key read: a boot settles and autosaves. *)
let hello_com = "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$"

let dos_of ~base_path = Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos"
let checkpoints_of ~base_path = Filename.concat (dos_of ~base_path) "checkpoints"

(* The worker before a restart, and the files it leaves when its process stops
   while the machine runs: it booted hello.com, whose boot autosaved and
   marked the autosave as the running machine's. In one process the machine
   can only be dropped with an eject, which removes that mark, so the
   checkpoint files are put back as the eject found them. It runs as
   [with_worker_after]'s setup, inside the cleanup. *)
let boot_then_stop_the_process ~base_path () =
  let dos = dos_of ~base_path and checkpoints = checkpoints_of ~base_path in
  mkdir_p dos;
  let booted, _boot =
    require
      (Dos_lane.load ~who:"before-restart" ~ledger_dir:dos
         ~saves_dir:(Filename.concat (Filename.concat dos "saves") "hello.com")
         ~checkpoint_dir:checkpoints ~previous_autosave:Dos_lane.Keep_previous_autosave
         ~program_name:"hello.com" ~program_bytes:hello_com ~files:[ ("NOTE.DAT", "note") ]
         ~announce:ignore)
  in
  let files =
    Sys.readdir checkpoints |> Array.to_list |> List.map (Filename.concat checkpoints)
    |> List.map (fun path -> (path, In_channel.with_open_bin path In_channel.input_all))
  in
  require (Dos_lane.eject ~who:"before-restart" ~announce:ignore ());
  List.iter (fun (path, contents) -> write_file path contents) files;
  booted

let worker_call client =
  let raw name arguments = unwrap (Client.call_tool client ~name ~arguments ()) in
  let call ?controller name arguments =
    raw Lane_addon_call_context.tool_name
      (Lane_addon_call_context.to_json_with_controller ~controller
         ~principal:(Lane_addon_call_context.Keeper "fixture") ~tool:name ~arguments) in
  let snapshot () = member "holder" (raw C.snapshot_tool (`Assoc [])) in
  call, snapshot

let free = {C.observed_holder=None; release=None; handoff_target=None}

let test_only_directed_handoffs_emit_board_events () =
  let base_path = Filename.temp_dir "dos-addon-worker-events-" "" in
  let setup () =
    let programs = Filename.concat (dos_of ~base_path) "programs" in
    mkdir_p programs;
    write_file (Filename.concat programs "hello.com") hello_com;
    write_file (Filename.concat programs "fault.com") unimplemented
  in
  with_worker_after ~base_path setup (fun client () ->
    let call, _snapshot = worker_call client in
    let admission ?release ?handoff_target observed_holder =
      {C.observed_holder; release; handoff_target}
    in
    let succeeded label answer =
      check bool (label ^ " succeeds") false (answer.S.is_error = Some true);
      answer
    in
    let no_board_event label answer =
      ignore (succeeded label answer);
      check (list (pair string string)) (label ^ " emits no Board event") []
        (machine_events answer)
    in
    no_board_event "load"
      (call ~controller:free "masc_dos_load" (`Assoc ["program", `String "hello.com"]));
    let holder = admission (Some "fixture") in
    no_board_event "restore"
      (call ~controller:holder "masc_dos_restore" (`Assoc ["slot", `String "autosave"]));
    let handed_off =
      succeeded "directed handoff"
        (call ~controller:(admission ~handoff_target:"next" (Some "fixture"))
           "masc_dos_pass" (`Assoc ["to", `String "next"]))
    in
    (match machine_events handed_off with
     | [ ("fixture", text) ] ->
         check bool "directed handoff mentions @next" true
           (String_util.contains_substring text "@next");
         check bool "directed handoff mentions sender" true
           (String_util.contains_substring text "fixture")
     | other ->
         fail (Printf.sprintf "expected 1 handoff event from fixture, got %d" (List.length other)));
    no_board_event "holder recovery"
      (call ~controller:(admission ~release:C.Keeper_stopped (Some "next"))
         "masc_dos_step" (`Assoc ["steps", `Int 1]));
    no_board_event "controller release"
      (call ~controller:holder "masc_dos_pass" (`Assoc []));
    no_board_event "controller reacquisition"
      (call ~controller:free "masc_dos_step" (`Assoc ["steps", `Int 1]));
    let released =
      unwrap
        (Client.call_tool client ~name:C.release_tool
           ~arguments:
             (Lane_addon_call_context.to_json_with_controller
                ~controller:(Some (admission ~release:C.No_credential (Some "fixture")))
                ~principal:(Lane_addon_call_context.Host_actor "operator")
                ~tool:C.release_tool ~arguments:(`Assoc []))
           ())
    in
    no_board_event "credential release" released;
    no_board_event "eject" (call ~controller:free "masc_dos_eject" (`Assoc []));
    let faulted_load =
      call ~controller:free "masc_dos_load" (`Assoc ["program", `String "fault.com"])
    in
    no_board_event "boot fault load" faulted_load;
    check string "the load reports its boot fault" "faulted"
      (Yojson.Safe.Util.to_string
         (Yojson.Safe.Util.member "status" (Yojson.Safe.Util.member "boot" (data faulted_load))));
    (match Dos_lane.recent_activity () with
     | newest :: _ ->
       check (pair string string) "boot fault is visible in the activity feed"
         ("fixture", "boot faulted: unimplemented_instruction")
         (newest.Machine_action_feed.who, newest.Machine_action_feed.action)
     | [] -> fail "boot fault left no activity"))

(* A worker that replaces another one, after a server restart or an image
   upgrade, resumes the autosave before its first call. Guests are not left
   with a no_machine refusal only a controller holder could answer: the screen
   is the autosave's, nobody holds the controller, and the first caller to
   move takes it. *)
let test_a_worker_start_resumes_the_autosave () =
  let base_path = Filename.temp_dir "dos-addon-worker-resume-" "" in
  with_worker_after ~base_path (boot_then_stop_the_process ~base_path) (fun client booted ->
    let call, snapshot = worker_call client in
    let screen = call "masc_dos_screen" (`Assoc ["include_frame", `Bool false]) in
    check bool "the first call finds a machine" false (screen.is_error = Some true);
    check bool "read-only screen call emits no Board event" true
      (match screen._meta with
       | Some (`Assoc fields) ->
         List.assoc_opt "io.github.jeong-sik/masc.machine.events" fields = Some (`List [])
       | _ -> false);
    check bool "the autosave's program" true (member "saves_name" screen = `String "hello.com");
    check bool "at the autosave's steps" true (member "steps" screen = `Int booted.Dos_lane.steps);
    check bool "with the controller free" true (member "controller" screen = `Null);
    (* No load or restore answered anyone here, so this is where a player who
       goes on with the machine can read the names. *)
    check bool "the fixture mounted a file" true (booted.Dos_lane.files <> []);
    List.iter
      (fun include_frame ->
        let asked =
          call "masc_dos_screen"
            (`Assoc ["include_frame", `Bool include_frame; "include_files", `Bool true]) in
        check bool "a screen read that asks names the mounted files" true
          (member "files" asked = `List (List.map (fun f -> `String f) booted.Dos_lane.files)))
      [ true; false ];
    check bool "one that does not ask leaves them out" true (member "files" screen = `Null);
    check bool "the lane holds the resumed machine" true
      (match Dos_lane.screen () with
       | Ok o -> o.Dos_lane.program = Some "hello.com" && o.Dos_lane.steps = booted.Dos_lane.steps
       | Error _ -> false);
    check bool "and the host's controller snapshot says nobody holds it" true (snapshot () = `Null);
    let stepped = call ~controller:free "masc_dos_step" (`Assoc ["steps", `Int 10]) in
    check bool "a host-admitted caller moves it" false (stepped.is_error = Some true);
    check bool "and takes the free controller" true (snapshot () = `String "fixture"))

(* An autosave the core accepts far enough to fail while decoding it: a valid
   checkpoint and snapshot header, and the payload cut in half with its MD5
   recomputed, so the checksums pass and only the decoding can refuse it.
   The snapshot layout is the core's (Dos_snapshot): magic, format version,
   core digest, payload MD5, payload. *)
let cut_the_autosave_payload ~checkpoints =
  let slot = Dos_lane.autosave_slot in
  match Machine_checkpoint.read ~dir:checkpoints slot ~machine:Machine_checkpoint.Dos
          ~format:Dos_lane.checkpoint_format with
  | Error error -> fail (Machine_checkpoint.error_to_string error)
  | Ok { Machine_checkpoint.header; meta; machine_bytes } ->
    let digest_at = String.length "OCAML-DOS-SNAPSHOT\000" + 8 + 32 in
    let payload_at = digest_at + 16 in
    let payload = String.sub machine_bytes payload_at (String.length machine_bytes - payload_at) in
    let cut = String.sub payload 0 (String.length payload / 2) in
    (match Machine_checkpoint.write ~dir:checkpoints slot header
             ~meta:(Machine_checkpoint.Meta.of_json meta)
             ~machine_bytes:(String.sub machine_bytes 0 digest_at ^ Digest.string cut ^ cut) with
     | Ok () -> ()
     | Error message -> fail message)

let text_of (result : S.tool_result) =
  match result.S.content with
  | S.TextContent { text; _ } :: _ -> text
  | _ -> fail "the answer has no text"

let mentions needle haystack =
  let rec from i =
    i + String.length needle <= String.length haystack
    && (String.sub haystack i (String.length needle) = needle || from (i + 1)) in
  from 0

(* The worker's start must survive an autosave that will not restore: it
   comes up with no machine, keeps serving, and says why where a caller
   looks, since its container keeps no log. It does not send the caller back
   to the restore that just failed. *)
let test_a_worker_start_survives_an_autosave_that_will_not_restore () =
  let base_path = Filename.temp_dir "dos-addon-worker-bad-autosave-" "" in
  let setup () =
    ignore (boot_then_stop_the_process ~base_path () : Dos_lane.observation);
    cut_the_autosave_payload ~checkpoints:(checkpoints_of ~base_path);
    let programs = Filename.concat (dos_of ~base_path) "programs" in
    mkdir_p programs;
    write_file (Filename.concat programs "hello.com") hello_com
  in
  with_worker_after ~base_path setup (fun client () ->
    let call, snapshot = worker_call client in
    let screen = call "masc_dos_screen" (`Assoc ["include_frame", `Bool false]) in
    check bool "the worker answers with no machine" true
      (C.screen_error_of_meta screen._meta = Some C.Screen_no_machine);
    let autosave = member "autosave" screen in
    let reason = match Yojson.Safe.Util.member "restore_failed_at_start" autosave with
      | `String reason -> reason
      | _ -> fail "the autosave is not named with why the start could not restore it" in
    (* Which way the decoder refused the file, for whoever reads the log. *)
    Printf.printf "start-up restore of the cut autosave failed with: %s\n%!" reason;
    check bool "and not offered back with the command that just failed" true
      (Yojson.Safe.Util.member "resume" autosave = `Null);
    check bool "nor in the message" false (mentions "masc_machine_restore machine=dos slot=autosave" (text_of screen));
    check bool "the activity feed carries the reason" true
      (match Dos_lane.recent_activity () with
       | newest :: _ -> String.ends_with ~suffix:reason newest.Machine_action_feed.action
       | [] -> false);
    check bool "nobody holds a controller" true (snapshot () = `Null);
    let loaded = call ~controller:free "masc_dos_load" (`Assoc ["program", `String "hello.com"]) in
    check bool "the worker keeps serving: a load goes through" false (loaded.is_error = Some true);
    check bool "and the loader holds the new machine" true (snapshot () = `String "fixture"))

(* The worker declares, on its private effect port, which tools leave its
   observation as it was; the host skips the observation after a successful
   call to one of them. The MCP readOnlyHint it lists comes from the same
   classification, so both say the same thing for every machine tool. *)
let test_the_listing_declares_the_reads () =
  let base_path = Filename.temp_dir "dos-addon-worker-listing-" "" in
  with_worker ~base_path (fun client ->
    let tools = unwrap (Client.list_tools_all client) in
    check bool "the worker opts in to effect negotiation" true
      (List.exists (fun (tool : S.tool) -> tool.name = Lane_addon_call_context.effects_tool
        && Lane_addon_call_context.supports_effects_tool tool.input_schema) tools);
    let declared = unwrap (Client.call_tool client ~name:Lane_addon_call_context.effects_tool
        ~arguments:(`Assoc []) ())
      |> data
      |> Lane_addon_call_context.effects_of_json ~listed:(List.map (fun (tool : S.tool) -> tool.name) tools)
      |> unwrap in
    let reads = List.filter_map (fun (name, effect_of_call) -> match effect_of_call with
      | Lane_addon_call_context.Reads_only -> Some name
      | Lane_addon_call_context.May_change -> None) declared in
    check (list string) "the worker declares exactly the four reads"
      ["masc_dos_inventory"; "masc_dos_meta"; "masc_dos_peek"; "masc_dos_screen"]
      (List.sort String.compare reads);
    List.iter (fun tool ->
      let name = C.dos_tool_name tool in
      check bool (name ^ " has a declared effect") true (List.mem_assoc name declared);
      match List.find_opt (fun (listed : S.tool) -> String.equal listed.name name) tools with
      | None -> fail (name ^ " is not listed")
      | Some listed ->
          check (option bool) (name ^ " lists a readOnlyHint matching its declaration")
            (Some (List.mem name reads))
            (Option.bind listed.annotations (fun annotations -> annotations.S.read_only_hint)))
      C.all_of_dos_tool)

let frames (result : S.tool_result) =
  List.filter_map (function
    | S.ImageContent {mime_type; data; _} -> Some (mime_type, data)
    | S.TextContent _ | S.AudioContent _ | S.ResourceContent _ | S.ResourceLinkContent _ -> None)
    result.content

let png_signature = "\137PNG\r\n\026\n"

(* mov ah,0; int 16h; jmp back: takes every key and never exits, so one
   machine serves the four input tools in turn. *)
let key_loop_com = "\xb4\x00\xcd\x16\xeb\xfa"

(* An input call returns the screen it leaves when asked with include_frame,
   and only then: the same call without it, or with it false, answers as it
   did before. The structured answer differs in one field: the picture takes the
   place of frame_ascii. Only the load names the mounted files. *)
let test_an_input_call_returns_the_screen_only_when_asked () =
  let base_path = Filename.temp_dir "dos-addon-worker-frame-" "" in
  let setup () =
    let programs = Filename.concat (dos_of ~base_path) "programs" in
    mkdir_p programs;
    write_file (Filename.concat programs "keys.com") key_loop_com in
  with_worker_after ~base_path setup (fun client () ->
    let call, _snapshot = worker_call client in
    let loaded = call ~controller:free "masc_dos_load" (`Assoc ["program", `String "keys.com"]) in
    check bool "the key loop boots" false (loaded.is_error = Some true);
    check bool "the load names the mounted files" true
      (Yojson.Safe.Util.member "files" (data loaded) <> `Null);
    let holder = {C.observed_holder = Some "fixture"; release = None; handoff_target = None} in
    let inputs = [
      "masc_dos_step", ["steps", `Int 1000];
      "masc_dos_press", ["keys", `List [`String "a"]];
      "masc_dos_type", ["text", `String "ab"];
      "masc_dos_click", ["x", `Int 1; "y", `Int 1] ] in
    List.iter (fun (name, arguments) ->
      let ask extra = call ~controller:holder name (`Assoc (arguments @ extra)) in
      let plain = ask [] in
      let off = ask ["include_frame", `Bool false] in
      let on = ask ["include_frame", `Bool true] in
      check bool (name ^ " answers") true
        (List.for_all (fun (answer : S.tool_result) -> answer.is_error <> Some true) [plain; off; on]);
      check int (name ^ " carries no frame by default") 0 (List.length (frames plain));
      check int (name ^ " carries no frame when include_frame is false") 0 (List.length (frames off));
      (match frames on with
       | [mime_type, data] ->
           check string (name ^ " frame type") "image/png" mime_type;
           check bool (name ^ " frame is a PNG") true
             (String.starts_with ~prefix:png_signature (Base64.decode_exn data))
       | other -> fail (Printf.sprintf "%s with include_frame=true carries %d frames, expected 1"
           name (List.length other)));
      let keys answer = List.sort String.compare (List.map fst
        (Yojson.Safe.Util.to_assoc (data answer))) in
      check bool (name ^ " draws the screen as text without the frame") true
        (List.mem "frame_ascii" (keys plain));
      check (list string) (name ^ " structured answer has the picture in place of frame_ascii")
        (List.filter (fun key -> not (String.equal key "frame_ascii")) (keys plain)) (keys on);
      check bool (name ^ " text leaves frame_ascii out beside the frame") false
        (List.exists (function
          | S.TextContent {text; _} -> String_util.contains_substring text "frame_ascii"
          | S.ImageContent _ | S.AudioContent _ | S.ResourceContent _ | S.ResourceLinkContent _ -> false)
          on.content);
      check bool (name ^ " does not repeat the mounted files") false (List.mem "files" (keys plain)))
      inputs;
    let refused = call ~controller:holder "masc_dos_press"
      (`Assoc ["keys", `List [`String "no-such-key"]; "include_frame", `Bool true]) in
    check bool "an unknown key is refused" true (refused.is_error = Some true);
    check int "a refused input carries no frame" 0 (List.length (frames refused)))

(* The four input tools and the screen list include_frame; no other machine
   tool does. A tool whose listing gains the parameter without the worker
   reading it would take the argument and drop it. *)
let test_the_input_tools_list_include_frame () =
  let base_path = Filename.temp_dir "dos-addon-worker-frame-listing-" "" in
  with_worker ~base_path (fun client ->
    let call, _snapshot = worker_call client in
    check bool "a tool that does not list include_frame refuses it" true
      ((call "masc_dos_meta" (`Assoc ["include_frame", `Bool true])).is_error = Some true);
    let listed = unwrap (Client.list_tools_all client) in
    let lists_include_frame (tool : S.tool) =
      match Yojson.Safe.Util.(tool.input_schema |> member "properties" |> member "include_frame") with
      | `Null -> false
      | _ -> true in
    let machine_tools = List.filter (fun (tool : S.tool) ->
      List.exists (fun machine_tool -> String.equal (C.dos_tool_name machine_tool) tool.name)
        C.all_of_dos_tool) listed in
    check (list string) "include_frame is listed by the screen and the four input tools"
      ["masc_dos_click"; "masc_dos_press"; "masc_dos_screen"; "masc_dos_step"; "masc_dos_type"]
      (List.sort String.compare (List.map (fun (tool : S.tool) -> tool.name)
        (List.filter lists_include_frame machine_tools))))

(* PIT channel 2 tone at ~1000 Hz, speaker on, wait for key, speaker off, exit. *)
let tone_com =
  "\xb0\xb6\xe6\x43"
  ^ "\xb8\xa9\x04\xe6\x42\x88\xe0\xe6\x42"
  ^ "\xe4\x61\x0c\x03\xe6\x61"
  ^ "\xb4\x00\xcd\x16"
  ^ "\xe4\x61\x24\xfc\xe6\x61"
  ^ "\xcd\x20"

let test_capture_sound_false_emits_no_wav_artifact () =
  let base_path = Filename.temp_dir "dos-addon-worker-no-sound-" "" in
  let setup () =
    let programs = Filename.concat (dos_of ~base_path) "programs" in
    mkdir_p programs;
    write_file (Filename.concat programs "tone.com") tone_com
  in
  with_worker_after ~capture_sound:false ~base_path setup (fun client () ->
    let call, _snapshot = worker_call client in
    let loaded = call ~controller:free "masc_dos_load" (`Assoc ["program", `String "tone.com"]) in
    check bool "tone program loads" false (loaded.is_error = Some true);
    let holder = {C.observed_holder = Some "fixture"; release = None; handoff_target = None} in
    let stepped = call ~controller:holder "masc_dos_step" (`Assoc ["steps", `Int 50_000]) in
    check bool "tone program steps" false (stepped.is_error = Some true);
    let observed = unwrap (Client.call_tool client ~name:"lane_observe"
      ~arguments:(`Assoc ["binding", `Assoc []; "sources", `List []]) ()) in
    check bool "lane_observe succeeds" false (observed.is_error = Some true);
    screen_png observed;
    let live = live_observation observed in
    check bool "machine_live.sound is off" true
      (Yojson.Safe.Util.member "sound" live = `Assoc ["kind", `String "off"]);
    check bool "and says whether the program watches the keys" true
      (Yojson.Safe.Util.member "watches_keys" live = `Bool false);
    let artifacts = Yojson.Safe.Util.(data observed |> member "artifacts" |> to_list) in
    check bool "no audio/wav artifact is emitted" false
      (List.exists
         (fun artifact -> Yojson.Safe.Util.(artifact |> member "mime_type" |> to_string) = "audio/wav")
         artifacts);
    match Dos_lane.live_with_sound () with
    | Some (_, _, clip) ->
        check int "zero pending samples kept when capture_sound=false" 0 (Dos_lane.sound_samples clip)
    | None -> fail "loaded machine is observed")

let () = run "DOS standalone Add-on worker"
  ["stdio", [test_case "host admission, handoff, recovery and PNG" `Quick test_stdio_controller;
             test_case "only directed handoffs emit Board events" `Quick
               test_only_directed_handoffs_emit_board_events;
             test_case "the listing declares the reads" `Quick test_the_listing_declares_the_reads;
             test_case "an input call returns the screen only when asked" `Quick
               test_an_input_call_returns_the_screen_only_when_asked;
             test_case "the input tools list include_frame" `Quick
               test_the_input_tools_list_include_frame;
             test_case "capture_sound=false emits screen packet with no WAV artifact" `Quick
               test_capture_sound_false_emits_no_wav_artifact;
             test_case "a worker start resumes the autosave" `Quick
               test_a_worker_start_resumes_the_autosave;
             test_case "a worker start survives an autosave that will not restore" `Quick
               test_a_worker_start_survives_an_autosave_that_will_not_restore];
   "edge", [test_case "contained turns an exception into an error result" `Quick
              test_contained_turns_an_exception_into_an_error_result];
   "lane faults", [test_case "a typed fault still keeps the pad" `Quick
                     test_a_typed_outcome_still_keeps_the_pad]]
