(* GET /api/v1/lane-addons/live: the MSX and DOS machine change counters
   and the read route over them. Drives the real Msx_lane with no ROM (the
   bus reads 0xFF), the real Dos_lane with hand-assembled COM programs, and
   the real lane-addon router. *)

open Alcotest
module Lane = Msx_lane
module Routes = Server_routes_http_routes_lane_addons
module Sources = Masc.Lane_addon_sources

(* The saved-slot cap the workers read from their manifests; this test
   saves one slot, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let published_dos_answer ~since =
  Routes.answer_from_publication Masc.Machine_lane.Dos ~since
    (Machine_live_publication.map
      (fun {Dos_lane.count;incarnation} -> {Routes.count;incarnation})
      (Dos_lane.current_publication ()))

let remove_tree path =
  let rec go path =
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path
  in
  go path

let with_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)

let eject_if_loaded () =
  match Lane.eject () with
  | Ok () | Error Lane.No_machine -> ()
  | Error e -> fail (Lane.error_to_string e)

let ok what = function
  | Ok _ -> ()
  | Error e -> fail (what ^ ": " ^ Lane.error_to_string e)

(* A machine whose ledger lives in [dir]/ledger, ejected afterwards. *)
let with_machine f =
  with_dir "msx-live-" (fun dir ->
    let ledger_dir = Filename.concat dir "ledger" in
    Fun.protect ~finally:(fun () ->
      Msx_lane.install_activity_observer None;
      eject_if_loaded ()) (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      ok "load" (Lane.For_testing.load_bare_machine ~ledger_dir);
      f ~dir ~ledger_dir))

let mark () =
  match Lane.live ~since:None with
  | Lane.Changed (mark, _) -> mark
  | Lane.Unchanged _ -> fail "a read without since answered unchanged"
  | Lane.Nothing_loaded -> fail "no machine is loaded"

let count () = (mark ()).Lane.count

(* The lock-free mark must be the one a locked read reports. *)
let published_matches what =
  let m = mark () in
  check bool (what ^ ": the published mark is the locked one") true
    (Lane.current_publication () = Lane.Stable m)

let rises what before =
  let after = count () in
  check bool (what ^ " raises the change count") true (after > before);
  published_matches what;
  after

let stays what before = check int (what ^ " leaves the change count") before (count ())

let space = Result.get_ok (Lane.key_of_string "space")
let return = Result.get_ok (Lane.key_of_string "return")

let test_counter_moves_on_every_change () =
  eject_if_loaded ();
  check bool "no machine reads as nothing loaded" true
    (match Lane.live ~since:None with
     | Lane.Nothing_loaded -> true
     | Lane.Unchanged _ | Lane.Changed _ -> false);
  with_machine (fun ~dir ~ledger_dir ->
    let c = count () in
    ok "step" (Lane.step ~frames:1);
    let c = rises "step" c in
    ok "step_until_change" (Lane.step_until_change ~max_frames:2);
    let c = rises "step_until_change" c in
    ok "chord press"
      (Lane.press ~who:"live-test" ~keys:[space] ~hold_frames:1 ~step_frames:2 ~sequence:false);
    let previous = c in
    let c = rises "a chord press" c in
    check int "a chord publishes one completed mark" (previous + 1) c;
    ok "sequence press"
      (Lane.press ~who:"live-test" ~keys:[space; return] ~hold_frames:1 ~step_frames:2
         ~sequence:true);
    let previous = c in
    let c = rises "a sequence press" c in
    check int "a multi-tap press publishes one completed mark" (previous + 1) c;
    ok "step_frame" (Lane.step_frame ~frames:1);
    let c = rises "step_frame (the tick)" c in
    (* Reads and refusals leave it. *)
    let checkpoint = Filename.concat dir "slot.json" in
    ok "save" (Lane.save ~path:checkpoint ~cap:slot_cap);
    stays "save" c;
    ok "screen" (Lane.screen ());
    ok "capture_with_identity" (Lane.capture_with_identity ());
    stays "reads" c;
    check bool "a zero-frame step is refused" true (Result.is_error (Lane.step ~frames:0));
    check bool "a hold longer than the press is refused" true
      (Result.is_error
         (Lane.press ~who:"live-test" ~keys:[space] ~hold_frames:3 ~step_frames:2
            ~sequence:false));
    stays "a refusal" c;
    let incarnation = (mark ()).Lane.incarnation in
    ok "restore" (Lane.restore ~path:checkpoint ~ledger_dir);
    let c = rises "restore" c in
    check bool "restore names a new incarnation" true
      (not (String.equal incarnation (mark ()).Lane.incarnation));
    let before_eject = mark () in
    ok "eject" (Lane.eject ());
    check bool "an ejected machine publishes no mark" true
      (Lane.current_publication () = Lane.No_screen);
    check bool "an ejected machine reads as nothing loaded" true
      (match Lane.live ~since:(Some { before_eject with Lane.count = c }) with
       | Lane.Nothing_loaded -> true
       | Lane.Unchanged _ | Lane.Changed _ -> false);
    ok "reload" (Lane.For_testing.load_bare_machine ~ledger_dir);
    let c = rises "eject and a new load (the count is never reused)" c in
    (* A press whose ledger write fails: the ledger file is now a directory, so
       recording the first edge fails before any frame runs, and the keys go
       back up. The press answers with an unknown effect rather than raising.
       Nothing a watcher sees moved, so the count stays. No test can make a
       later edge fail; a failure after frames ran finds the count moved
       because the enclosing operation publishes its final mark when it
       releases the machine lock. *)
    let ledger_path = Filename.concat ledger_dir "ledger.jsonl" in
    Sys.remove ledger_path;
    Sys.mkdir ledger_path 0o755;
    (match
       Lane.press ~who:"live-test" ~keys:[space; return] ~hold_frames:1 ~step_frames:2
         ~sequence:true
     with
     | Error (Lane.Effect_unknown _) -> ()
     | Error _ | Ok _ -> fail "a press over a directory ledger must be an unknown effect");
    stays "a press that raised before any frame" c;
    published_matches "a press that raised before any frame")

let test_since_answers_unchanged () =
  with_machine (fun ~dir:_ ~ledger_dir:_ ->
    let m = mark () in
    (match Lane.live ~since:(Some m) with
     | Lane.Unchanged same ->
         check int "unchanged carries the count" m.Lane.count same.Lane.count;
         check string "unchanged carries the incarnation" m.Lane.incarnation
           same.Lane.incarnation
     | Lane.Changed _ | Lane.Nothing_loaded -> fail "the current count must answer unchanged");
    (match Lane.live ~since:(Some { m with Lane.incarnation = "another-incarnation" }) with
     | Lane.Changed _ -> ()
     | Lane.Unchanged _ | Lane.Nothing_loaded ->
         fail "the same count under another incarnation must get the frame");
    (match Lane.live ~since:(Some { m with Lane.count = m.Lane.count - 1 }) with
     | Lane.Changed (again, frame) ->
         check int "an older count gets the current count" m.Lane.count again.Lane.count;
         check int "the frame is width*height*3 RGB bytes"
           (frame.Lane.width * frame.Lane.height * 3) (String.length frame.Lane.rgb)
     | Lane.Unchanged _ | Lane.Nothing_loaded -> fail "an older count must get the frame");
    ok "step" (Lane.step ~frames:1);
    match Lane.live ~since:(Some m) with
    | Lane.Changed (after, _) ->
        check bool "a step makes the old count stale" true (after.Lane.count > m.Lane.count)
    | Lane.Unchanged _ | Lane.Nothing_loaded -> fail "a step must change the answer")

let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

let test_decode_live_query () =
  let decode = Routes.decode_live_query in
  List.iter
    (fun machine ->
      let kind = Sources.kind_of_machine machine in
      let wire = Sources.kind_to_string kind in
      check bool (wire ^ " maps back to its machine") true
        (Sources.kind_of_string wire = Some kind
         && Sources.machine_of_kind kind = Some machine))
    Masc.Machine_lane.all;
  check bool "msx_capture with no since" true
    (decode ["source_kind", "msx_capture"] = Ok (Masc.Machine_lane.Msx, None));
  check bool "msx_capture with a since" true
    (decode ["since", "7"; "incarnation", "inc-a"; "source_kind", "msx_capture"]
     = Ok (Masc.Machine_lane.Msx, Some { Routes.count = 7; incarnation = "inc-a" }));
  check bool "dos_capture decodes to the DOS screen" true
    (decode ["source_kind", "dos_capture"; "since", "0"; "incarnation", "inc-b"]
     = Ok (Masc.Machine_lane.Dos, Some { Routes.count = 0; incarnation = "inc-b" }));
  let refused what fields expected =
    match decode fields with
    | Ok _ -> fail (what ^ " must be refused")
    | Error message ->
        check bool (what ^ ": " ^ message) true
          (contains ~sub:expected message)
  in
  List.iter
    (fun kind -> refused kind ["source_kind", kind] "live accepts msx_capture and dos_capture")
    ["snapshot_file"; "lane_output"; "browser_document"];
  refused "an unknown kind" ["source_kind", "vcr_capture"] "unknown source_kind";
  refused "a missing kind" [] "requires source_kind";
  let with_inc fields = ("incarnation", "inc-a") :: fields in
  refused "a negative since" (with_inc ["source_kind", "msx_capture"; "since", "-1"]) "since";
  refused "a text since" (with_inc ["source_kind", "msx_capture"; "since", "latest"]) "since";
  refused "a hex since" (with_inc ["source_kind", "msx_capture"; "since", "0x10"]) "since";
  refused "an underscored since" (with_inc ["source_kind", "msx_capture"; "since", "1_000"]) "since";
  refused "a since past the largest int"
    (with_inc ["source_kind", "msx_capture"; "since", "99999999999999999999999"]) "too large";
  refused "an empty incarnation"
    ["source_kind", "msx_capture"; "since", "7"; "incarnation", ""] "incarnation must be non-empty";
  refused "a since without an incarnation" ["source_kind", "msx_capture"; "since", "7"] "together";
  refused "an incarnation without a since" ["source_kind", "msx_capture"; "incarnation", "inc-a"]
    "together";
  refused "a repeated kind" ["source_kind", "msx_capture"; "source_kind", "msx_capture"]
    "duplicate";
  refused "an unknown parameter" ["source_kind", "msx_capture"; "until", "3"] "unknown live parameter"

(* ---- DOS ------------------------------------------------------------------ *)

(* Prints HI, waits for a key, exits. The same bytes as test_dos_tools's.

   org 0x100: mov ah,9 / mov dx,msg / int 21h
              wait: mov ah,0 / int 16h / or ax,ax / jz wait
              int 20h / "HI$" *)
let hello_com =
  "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$"

(* LOADALL (0F 05): an instruction the core does not implement, the same one
   test_dos_lane_autosave uses. Cpu86 raises Unsupported and leaves IP on the
   instruction, so every run attempt -- the load's boot, then one step --
   faults at its first instruction and [steps] never move. The earlier
   lea ax, ax (8D C0) stopped faulting once the core's default CPU became an
   80286: that encoding is an INT 6 there, which the guest's vector handles,
   so the boot ran on instead of faulting. When the core learns LOADALL, any
   other opcode it raises on takes its place. *)
let fault_com = "\x0f\x05"

let who = "live-test"
let dos_ok what = function
  | Ok _ -> ()
  | Error e -> fail (what ^ ": " ^ Dos_lane.error_to_string e)

let dos_eject_if_loaded () =
  match Dos_lane.eject ~who ~announce:ignore () with
  | Ok () | Error Dos_lane.No_machine -> ()
  | Error e -> fail (Dos_lane.error_to_string e)

let dos_load ~dir program_bytes =
  Dos_lane.load ~who ~ledger_dir:(Filename.concat dir "ledger")
    ~saves_dir:(Filename.concat dir "saves") ~checkpoint_dir:(Filename.concat dir "checkpoints")
    ~previous_autosave:Dos_lane.Discard_previous_autosave ~program_name:"game.com" ~program_bytes
    ~files:[] ~announce:ignore

let with_dos f =
  with_dir "dos-live-" (fun dir ->
    Fun.protect ~finally:(fun () ->
      Dos_lane.install_activity_observer None;
      dos_eject_if_loaded ()) (fun () ->
      Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      f ~dir))

let dos_mark () =
  match Dos_lane.live ~since:None with
  | Dos_lane.Changed (mark, _) -> mark
  | Dos_lane.Unchanged _ -> fail "a read without since answered unchanged"
  | Dos_lane.Nothing_loaded -> fail "no DOS machine is loaded"

let dos_count () =
  let m = dos_mark () in
  check bool "the published DOS mark is the locked one" true
    (Dos_lane.current_publication () = Dos_lane.Stable m);
  m.Dos_lane.count

let dos_steps () =
  match Dos_lane.screen () with
  | Ok o -> o.Dos_lane.steps
  | Error e -> fail (Dos_lane.error_to_string e)

let dos_rises what before =
  let after = dos_count () in
  check bool (what ^ " raises the DOS change count") true (after > before);
  after

let dos_stays what before =
  check int (what ^ " leaves the DOS change count") before (dos_count ())

(* The mouse is not driven here: #38726 makes a click on a program that never
   asked for a mouse a refusal, so a click case would pin today's accepting
   shape. [click] marks through the same call as [step]. *)
let test_dos_counter_moves_on_every_run () =
  dos_eject_if_loaded ();
  check bool "no DOS machine publishes no mark" true
    (Dos_lane.current_publication () = Dos_lane.No_screen);
  check bool "no DOS machine reads as nothing loaded" true
    (match Dos_lane.live ~since:None with
     | Dos_lane.Nothing_loaded -> true
     | Dos_lane.Unchanged _ | Dos_lane.Changed _ -> false);
  with_dos (fun ~dir ->
    dos_ok "load" (dos_load ~dir hello_com);
    let c = dos_count () in
    dos_ok "step" (Dos_lane.step ~who ~steps:1000 ~until_ready:true);
    let c = dos_rises "step" c in
    (* Reads and refusals leave it. *)
    dos_ok "screen" (Dos_lane.screen ());
    dos_ok "capture_with_identity" (Dos_lane.capture_with_identity ());
    dos_ok "pass" (Dos_lane.pass ~who ~to_:(Some who) ~announce:ignore);
    dos_stays "reads and a pass" c;
    check bool "an empty press is refused" true
      (Result.is_error (Dos_lane.press ~until_ready:true ~who ~keys:[] ~steps:1000));
    check bool "an unknown key is refused" true
      (Result.is_error (Dos_lane.press ~until_ready:true ~who ~keys:["hyperspace"] ~steps:1000));
    check bool "another caller is refused" true
      (Result.is_error (Dos_lane.step ~who:"someone-else" ~steps:1000 ~until_ready:true));
    dos_stays "a refusal" c;
    dos_ok "press" (Dos_lane.press ~until_ready:true ~who ~keys:["x"] ~steps:100_000);
    let c = dos_rises "press" c in
    (* The program took its key and exited; typing still runs the core (for
       no instructions) and still counts as an attempt. *)
    dos_ok "type_text" (Dos_lane.type_text ~until_ready:true ~who ~text:"y" ~steps:100_000);
    let c = dos_rises "type_text" c in
    dos_ok "eject" (Dos_lane.eject ~who ~announce:ignore ());
    check bool "an ejected DOS machine publishes no mark" true
      (Dos_lane.current_publication () = Dos_lane.No_screen);
    (* A program that faults at its first instruction: the boot and every
       step after it run zero instructions, so [steps] stays at 0, and the
       count still rises on each attempt. *)
    check bool "the faulting load installs the machine and reports the fault" true
      (match dos_load ~dir fault_com with
       | Ok (_, Dos_lane.Boot_faulted _) -> true
       | Ok (_, Dos_lane.Booted _) | Error _ -> false);
    let c = dos_rises "a load after an eject (the count is never reused)" c in
    let steps = dos_steps () in
    check bool "the faulting step reports the fault" true
      (match Dos_lane.step ~who ~steps:1000 ~until_ready:false with
       | Error (Dos_lane.Guest_fault _) -> true
       | Ok _ | Error _ -> false);
    check int "a zero-step fault leaves steps" steps (dos_steps ());
    ignore (dos_rises "a run that faulted at its first instruction" c : int))

(* The same program loaded twice boots the same way and can reach the same
   steps; a spectator holding the first machine's mark must still get the
   second machine's frame. *)
let test_dos_reload_is_not_unchanged () =
  with_dos (fun ~dir ->
    dos_ok "first load" (dos_load ~dir hello_com);
    let first = dos_mark () in
    let first_steps = dos_steps () in
    dos_ok "second load" (dos_load ~dir hello_com);
    let second = dos_mark () in
    check int "the same program boots to the same steps" first_steps (dos_steps ());
    check bool "each load names its own incarnation" false
      (String.equal first.Dos_lane.incarnation second.Dos_lane.incarnation);
    (match Dos_lane.live ~since:(Some first) with
     | Dos_lane.Changed (now, frame) ->
         check int "the reload's count comes back" second.Dos_lane.count now.Dos_lane.count;
         check int "the frame is width*height*3 RGB bytes"
           (frame.Dos_lane.width * frame.Dos_lane.height * 3) (String.length frame.Dos_lane.rgb)
     | Dos_lane.Unchanged _ | Dos_lane.Nothing_loaded ->
         fail "the first load's mark must not answer unchanged");
    (match Dos_lane.live ~since:(Some { second with Dos_lane.incarnation = first.Dos_lane.incarnation }) with
     | Dos_lane.Changed _ -> ()
     | Dos_lane.Unchanged _ | Dos_lane.Nothing_loaded ->
         fail "the current count under the old incarnation must get the frame");
    match Dos_lane.live ~since:(Some second) with
    | Dos_lane.Unchanged _ -> ()
    | Dos_lane.Changed _ | Dos_lane.Nothing_loaded -> fail "the current mark must answer unchanged")

(* [pass] runs [announce] while it holds the machine lock. The lane's mutex is
   an OCaml 5 error-checking mutex, so a read that took the lock here would
   raise Sys_error instead of answering. *)
let test_dos_mark_reads_while_the_lock_is_held () =
  with_dos (fun ~dir ->
    dos_ok "load" (dos_load ~dir hello_com);
    let before = dos_mark () in
    let seen = ref None in
    dos_ok "pass"
      (Dos_lane.pass ~who ~to_:(Some who)
         ~announce:(fun () -> seen := Some (Dos_lane.current_publication ())));
    check bool "the stable mark is readable under a held lock" true
      (!seen = Some (Dos_lane.Stable before)))

(* ---- the route, through the real router and auth -------------------------- *)

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"

let dispatch_get ?(headers = []) ?(add_routes = fun ~sw ~clock router -> Routes.add_routes ~sw ~clock router)
    ~sw ~clock ~state ?(auth_headers = []) target =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router = add_routes ~sw ~clock (Masc.Http_server_eio.Router.create ()) in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
      let response_buf = Buffer.create 4096 in
      let conn =
        Httpun.Server_connection.create (fun reqd ->
          Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
      in
      let all_headers = auth_headers @ headers in
      let has_origin =
        List.exists (fun (name, _) -> String.equal (String.lowercase_ascii name) "origin") all_headers
      in
      let origin_header = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let request_str =
        Printf.sprintf
          "GET %s HTTP/1.1\r\n\
           Host: 127.0.0.1:8935\r\n\
           %s%s\r\n"
          target
          origin_header
          (String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") all_headers))
      in
      let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str in
      ignore (Httpun.Server_connection.read_eof conn bytes ~off:0 ~len:(Bigstringaf.length bytes));
      let rec flush () =
        match Httpun.Server_connection.next_write_operation conn with
        | `Write iovecs ->
            let written =
              List.fold_left
                (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                  Buffer.add_string response_buf
                    (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                  total + iov.len)
                0 iovecs
            in
            Httpun.Server_connection.report_write_result conn (`Ok written);
            flush ()
        | `Yield | `Close _ -> ()
      in
      flush ();
      Buffer.contents response_buf))

let status_of_response response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> failf "could not parse response status: %S" response

let header_value name response =
  let head = match String.index_opt response '\r' with
    | None -> response
    | Some _ ->
        let separator = "\r\n\r\n" in
        let rec find i =
          if i + 4 > String.length response then String.length response
          else if String.sub response i 4 = separator then i
          else find (i + 1) in
        String.sub response 0 (find 0) in
  List.find_map (fun line ->
    match String.index_opt line ':' with
    | Some colon when String.lowercase_ascii (String.sub line 0 colon) = name ->
        Some (String.trim (String.sub line (colon + 1) (String.length line - colon - 1)))
    | Some _ | None -> None)
    (String.split_on_char '\n' head)

let body_bytes response =
  let separator = "\r\n\r\n" in
  let rec find i =
    if i + 4 > String.length response then failf "no body in %S" response
    else if String.sub response i 4 = separator then i + 4
    else find (i + 1)
  in
  let start = find 0 in
  String.sub response start (String.length response - start)

let body_json response = Yojson.Safe.from_string (body_bytes response)

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let string_member name json =
  match member name json with Some (`String s) -> s | _ -> failf "no string %s" name

let int_member name json =
  match member name json with Some (`Int n) -> n | _ -> failf "no int %s" name

(* The frame JSON names the screen's PNG blob, evidence/<sha256>.png named
   lane-png:<sha256>. That file holds only the PNG, and the screen route
   sends the same bytes as image/png (#49804). *)
let check_screen_png ~config ~get ~source_kind screen =
  check string "the screen is a PNG" "png" (string_member "format" screen);
  check bool "the frame JSON carries no pixels" true
    (member "png_base64" screen = None && member "rgb_base64" screen = None);
  let png = match member "png" screen with Some json -> json | None -> fail "the screen names no PNG blob" in
  let sha256 = string_member "sha256" png in
  check string "the screen is named as a PNG blob" ("lane-png:" ^ sha256) (string_member "uri" png);
  let evidence = Filename.concat (Filename.concat (Masc.Lane_addon_store.root (Masc.Lane_addon_store.of_config config)) "evidence") (String.sub sha256 0 2) in
  check bool "the screen blob is stored as a .png file, not a .json one" true
    (Sys.file_exists (Filename.concat evidence (sha256 ^ ".png"))
     && not (Sys.file_exists (Filename.concat evidence (sha256 ^ ".json"))));
  let stored = In_channel.with_open_bin (Filename.concat evidence (sha256 ^ ".png")) In_channel.input_all in
  check bool "the stored screen blob starts with the PNG signature" true
    (String.starts_with ~prefix:Rgb_png.signature stored);
  check (option (pair int int)) "the stored PNG holds the declared raster"
    (Some (int_member "width" screen, int_member "height" screen))
    (Rgb_png.dimensions stored);
  let picture = get ("/api/v1/lane-addons/live/screen.png?source_kind=" ^ source_kind) in
  check int "the screen route answers" 200 (status_of_response picture);
  check (option string) "the screen route answers image/png" (Some "image/png")
    (header_value "content-type" picture);
  check string "the screen route sends the stored PNG" stored (body_bytes picture)

(* Verify the live HTTP body's activity field matches the producing lane. *)
let check_live_activity source json =
  match source, member "activity" json with
  | Masc.Machine_lane.Msx, None -> ()
  | Masc.Machine_lane.Dos, Some (`List entries) ->
      let decoded =
        List.map
          (fun entry ->
            ( match member "at" entry with
              | Some (`Float f) -> f
              | Some (`Int n) -> float_of_int n
              | _ -> fail "activity entry missing numeric at" )
            , string_member "who" entry
            , string_member "action" entry )
          entries
      in
      let expected =
        List.map
          (fun (entry : Machine_action_feed.entry) -> entry.at, entry.who, entry.action)
          (Dos_lane.recent_activity ())
      in
      check bool "live activity exactly matches the producing DOS lane" true
        (decoded = expected)
  | Masc.Machine_lane.Msx, Some _ -> fail "MSX live response unexpectedly carried activity"
  | Masc.Machine_lane.Dos, (None | Some _) -> fail "DOS live response missing activity list"

(* Every file under [root], relative, sorted. *)
let tree root =
  let rec go relative acc =
    let path = Filename.concat root relative in
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then
      Array.fold_left
        (fun acc name -> go (Filename.concat relative name) acc)
        acc (Sys.readdir path)
    else relative :: acc
  in
  List.sort String.compare
    (Array.fold_left (fun acc name -> go name acc) [] (Sys.readdir root))

(* An attached worker for [machine]; [refresh] asks it to observe and waits
   for the new observation to be published. *)
let with_attached ~config ~clock ~sw ~base_path machine f =
  let run ~detach =
    let name = match machine with Masc.Machine_lane.Msx -> "masc_msx_screen" | Dos -> "masc_dos_screen" in
    let snapshot () = Masc.Lane_addon_exports.observation_for_export ~config
      ~access:Sources.Unauthenticated ~name in
    let refresh () =
      let previous = match snapshot () with Ok (Some snapshot) -> snapshot.observation_seq | _ -> 0 in
      let exports = (Masc.Lane_addon_exports.tool_export_snapshot ~config ~access:Sources.Unauthenticated ~reserved:[]).exports in
      let export = List.find (fun (export : Masc.Lane_addon_tool_export.t) -> export.tool.name=name) exports in
      (match Masc.Lane_addon_runtime.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
        ~config ~access:Sources.Operator_configuration
        ~operation:Masc.Lane_addon_operation.Observe (`Assoc ["instance_id",`String export.instance_id]) with
       | Ok _ -> () | Error error -> fail (Masc.Lane_addon_operation.error_to_string error));
      let rec wait () = match snapshot () with
        | Ok (Some snapshot) when snapshot.observation_seq > previous && not snapshot.refreshing -> ()
        | _ -> Eio.Time.sleep clock 0.001; wait () in
      wait () in
    refresh ();
    f ~refresh;
    detach () in
  match machine with
  | Masc.Machine_lane.Msx -> Machine_worker_fixture.with_msx ~clock ~sw ~base_path (fun ~invoke:_ ~detach -> run ~detach)
  | Dos -> Machine_worker_fixture.with_dos ~clock ~sw ~base_path (fun ~invoke:_ ~detach -> run ~detach)

let test_live_route () =
  with_dir "lane-live-route-" (fun base_path ->
    Eio_main.run (fun env ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path in
      let admin = Masc_test_rbac_fixture.admin_headers fx in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
      Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
        Masc.Lane_addon_runtime.For_testing.reset ();
        let config = Masc.Workspace.default_config base_path in
        let clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) in
        let get ?(auth_headers = admin) ?headers target =
          dispatch_get ?headers ~sw ~clock ~state ~auth_headers target
        in
        let with_attached = with_attached ~config ~clock ~sw ~base_path in
        let live = "/api/v1/lane-addons/live?source_kind=msx_capture" in
        eject_if_loaded ();
        let refused = get ~auth_headers:[] live in
        check int "no credential is refused" 401 (status_of_response refused);
        with_attached Masc.Machine_lane.Msx (fun ~refresh ->
        let nothing = get live in
        check int "no machine is still a 200" 200 (status_of_response nothing);
        check string "no machine is a typed answer" "no_machine"
          (string_member "state" (body_json nothing));
        check_live_activity Masc.Machine_lane.Msx (body_json nothing);
        check int "no machine has no screen to send" 404
          (status_of_response (get "/api/v1/lane-addons/live/screen.png?source_kind=msx_capture"));
        with_machine (fun ~dir:_ ~ledger_dir:_ ->
          refresh ();
          let first = get live in
          check int "a loaded machine answers 200" 200 (status_of_response first);
          let json = body_json first in
          check string "no since gets the frame" "changed" (string_member "state" json);
          check string "the answer names its source kind" "msx_capture"
            (string_member "source_kind" json);
          check bool "an MSX answer carries no activity field (DOS-only for now)" true
            (member "activity" json = None);
          check_live_activity Masc.Machine_lane.Msx json;
          let n = int_member "change_count" json in
          let incarnation = string_member "incarnation" json in
          let screen = match member "screen" json with Some s -> s | None -> fail "no screen" in
          check_screen_png ~config ~get:(fun target -> get target) ~source_kind:"msx_capture" screen;
          let screen_png = "/api/v1/lane-addons/live/screen.png?source_kind=msx_capture" in
          check int "the screen route takes no since" 400
            (status_of_response (get (screen_png ^ "&since=0&incarnation=" ^ incarnation)));
          check int "the screen route asks for a credential" 401
            (status_of_response (get ~auth_headers:[] screen_png));
          (* Every watcher of one observation gets the one prepared frame. *)
          let again = get live in
          check bool "the same observation is the same frame body" true
            (body_json again = body_json first);
          let etag = match header_value "etag" first with
            | Some tag -> tag | None -> fail "a frame carries an entity tag" in
          check (option string) "and the same entity tag" (Some etag) (header_value "etag" again);
          check int "a matching If-None-Match answers 304" 304
            (status_of_response (get ~headers:[ "If-None-Match", etag ] live));
          let files_before = tree base_path in
          let since n = "&since=" ^ string_of_int n ^ "&incarnation=" ^ incarnation in
          let same = get (live ^ since n) in
          let json = body_json same in
          check string "since at the current count is unchanged" "unchanged"
            (string_member "state" json);
          check int "unchanged carries the count" n (int_member "change_count" json);
          check string "unchanged carries the incarnation" incarnation
            (string_member "incarnation" json);
          check bool "unchanged sends no screen" true (member "screen" json = None);
          check_live_activity Masc.Machine_lane.Msx json;
          check (list string) "unchanged live reads write no workspace files" files_before (tree base_path);
          ok "step" (Lane.step ~frames:1);
          refresh ();
          let moved = body_json (get (live ^ since n)) in
          check string "a step makes the old since stale" "changed" (string_member "state" moved);
          check bool "the new count is larger" true (int_member "change_count" moved > n);
          check bool "a new observation is not served from the old frame" true
            (int_member "change_count" (body_json (get live)) > n);
          let files_before = tree base_path in
          List.iter
            (fun (target, what) ->
              check int what 400 (status_of_response (get target)))
            [ "/api/v1/lane-addons/live?source_kind=snapshot_file", "a screenless kind is a 400"
            ; "/api/v1/lane-addons/live?source_kind=browser_document", "a browser document is a 400"
            ; "/api/v1/lane-addons/live?source_kind=vcr_capture", "an unknown kind is a 400"
            ; "/api/v1/lane-addons/live", "a missing kind is a 400"
            ; live ^ "&since=soon&incarnation=" ^ incarnation, "a text since is a 400"
            ; live ^ "&since=" ^ string_of_int n, "a since without its incarnation is a 400" ];
          check (list string) "live reads write no file under the workspace" files_before
            (tree base_path)));
        let dos_live = "/api/v1/lane-addons/live?source_kind=dos_capture" in
        dos_eject_if_loaded ();
        (* Activity is process-global and never reset (Dos_lane.dos_lane.ml),
           so an earlier test case in this same binary may have left entries
           on it; this asserts the route reads exactly what Dos_lane itself
           holds at this instant, not that the feed starts empty. *)
        let activity_list json =
          match member "activity" json with
          | Some (`List l) -> l
          | _ -> fail "no activity list"
        in
        with_attached Masc.Machine_lane.Dos (fun ~refresh ->
        let no_machine_json = body_json (get dos_live) in
        check string "no DOS machine is a typed answer" "no_machine"
          (string_member "state" no_machine_json);
        check_live_activity Masc.Machine_lane.Dos no_machine_json;
        check (list string) "no-machine activity matches Dos_lane.recent_activity"
          (List.map (fun e -> e.Machine_action_feed.who) (Dos_lane.recent_activity ()))
          (List.map (fun j -> string_member "who" j) (activity_list no_machine_json));
        with_dos (fun ~dir ->
          dos_ok "load" (dos_load ~dir hello_com);
          refresh ();
          let json = body_json (get dos_live) in
          check string "no since gets the DOS frame" "changed" (string_member "state" json);
          check string "the answer names dos_capture" "dos_capture"
            (string_member "source_kind" json);
          check_live_activity Masc.Machine_lane.Dos json;
          let loaded_activity = activity_list json in
          check bool "activity is non-empty right after a load" true (loaded_activity <> []);
          let newest = List.hd loaded_activity in
          check string "the newest entry is who loaded it" who (string_member "who" newest);
          check bool "the newest entry names the load" true
            (let action = string_member "action" newest in
             String.length action >= 4 && String.sub action 0 4 = "load");
          let screen = match member "screen" json with Some s -> s | None -> fail "no screen" in
          check_screen_png ~config ~get:(fun target -> get target) ~source_kind:"dos_capture" screen;
          let since =
            "&since=" ^ string_of_int (int_member "change_count" json)
            ^ "&incarnation=" ^ string_member "incarnation" json in
          let current_mark =
            { Routes.count = int_member "change_count" json
            ; incarnation = string_member "incarnation" json } in
          let dos_since = Some current_mark in
          List.iter
            (fun source ->
              check bool "a running machine never answers unchanged from its old mark" true
                (match Routes.answer_from_publication source ~since:dos_since
                         (Machine_live_publication.Running current_mark) with
                 | Routes.Needs_locked_read -> true
                 | Routes.Answered _ -> false))
            Masc.Machine_lane.all;
          (* Decided while [pass] holds the machine lock: an unchanged answer
             must come from the published mark. Taking the lock on this
             thread raises (the stdlib mutex checks its owner). The request
             itself is not forked here: every authenticated GET suspends in
             the auth lookup's systhread file read before it reaches the
             route, so whether it finished before [announce] returned says
             nothing about the machine lock. *)
          let held = ref None in
          dos_ok "pass"
            (Dos_lane.pass ~who ~to_:(Some who)
               ~announce:(fun () ->
                 held := Some (published_dos_answer ~since:dos_since)));
          (match !held with
           | Some (Routes.Answered json) ->
               check string "unchanged is decided under a held lock" "unchanged"
                 (string_member "state" json)
           | Some Routes.Needs_locked_read -> fail "a current since asked for the locked read"
           | None -> fail "announce did not run");
          refresh ();
          let same = body_json (get (dos_live ^ since)) in
          check string "since at the current DOS count is unchanged" "unchanged"
            (string_member "state" same);
          check bool "unchanged sends no DOS screen" true (member "screen" same = None);
          check_live_activity Masc.Machine_lane.Dos same;
          (* The refreshed worker observation retains the new activity even
             though its pixels and machine mark did not change. *)
          let unchanged_activity = List.hd (activity_list same) in
          check string "an unchanged answer still carries the pass" who
            (string_member "who" unchanged_activity);
          check bool "and names it" true
            (let action = string_member "action" unchanged_activity in
             String.length action >= 4 && String.sub action 0 4 = "pass");
          dos_ok "press" (Dos_lane.press ~until_ready:true ~who ~keys:["x"] ~steps:100_000);
          check bool "a moved DOS mark needs the locked read" true
            (match published_dos_answer ~since:dos_since with
             | Routes.Needs_locked_read -> true
             | Routes.Answered _ -> false);
          refresh ();
          check string "a press makes the old DOS since stale" "changed"
            (string_member "state" (body_json (get (dos_live ^ since))))))))))))

(* Live asks for CanPlayMachine,
   so an invited Player watches the machine through it while every
   CanReadState route on the same router stays closed to it. A Worker holds
   both and keeps watching. *)
let test_player_watches_live_and_reads_nothing_else () =
  with_dir "lane-live-player-" (fun base_path ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Server_auth.clear_server_state ()) (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let player =
            Masc_test_rbac_fixture.player_credential_headers
              (Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"invited-guest")
          in
          let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          let clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) in
          Eio.Time.with_timeout_exn clock 30. (fun () ->
            Eio.Switch.run (fun sw ->
              Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
                ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
                Masc.Lane_addon_runtime.For_testing.reset ();
                let config = Masc.Workspace.default_config base_path in
                let get auth_headers target = dispatch_get ~sw ~clock ~state ~auth_headers target in
                let status auth_headers target = status_of_response (get auth_headers target) in
                let exercise machine ~detach =
                  let source_kind, tool_name = match machine with
                    | Masc.Machine_lane.Msx -> "msx_capture", "masc_msx_screen"
                    | Dos -> "dos_capture", "masc_dos_screen" in
                  let live = "/api/v1/lane-addons/live?source_kind=" ^ source_kind in
                  let rec await_observation () =
                    match Masc.Lane_addon_exports.observation_for_export ~config
                      ~access:Sources.Unauthenticated ~name:tool_name with
                    | Ok (Some observation) when not observation.refreshing -> ()
                    | _ -> Eio.Time.sleep clock 0.001; await_observation () in
                  await_observation ();
                  let answer = get player live in
                  check int ("a player watches attached " ^ source_kind) 200 (status_of_response answer);
                  check string "attached empty worker reports no_machine" "no_machine"
                    (string_member "state" (body_json answer));
                  check_live_activity machine (body_json answer);
                  check int ("a player reaches the screen route of " ^ source_kind) 404
                    (status player ("/api/v1/lane-addons/live/screen.png?source_kind=" ^ source_kind));
                  check int ("a worker still watches " ^ source_kind) 200 (status worker live);
                  detach ();
                  check int "detached machine is unavailable to a permitted reader" 503 (status player live)
                in
                eject_if_loaded ();
                dos_eject_if_loaded ();
                List.iter (fun source_kind ->
                  check int "missing worker is unavailable, not an empty machine" 503
                    (status player ("/api/v1/lane-addons/live?source_kind=" ^ source_kind)))
                  ["msx_capture"; "dos_capture"];
                Machine_worker_fixture.with_msx ~clock ~sw ~base_path
                  (fun ~invoke:_ ~detach -> exercise Masc.Machine_lane.Msx ~detach);
                Machine_worker_fixture.with_dos ~clock ~sw ~base_path
                  (fun ~invoke:_ ~detach -> exercise Masc.Machine_lane.Dos ~detach);
                List.iter (fun target -> check int ("a player is refused " ^ target) 403 (status player target))
                  ["/api/v1/lane-addons"; "/api/v1/lane-addons/slice"; "/api/v1/lane-addons/actions"])))))))

(* The play seat answers from the DOS worker's last observation, not from a
   worker RPC (#46416): an empty worker is no machine, a loaded program names
   its saves and its loader's controller, and a release shows once the worker
   observes again. *)
let test_seat_reads_the_last_dos_observation () =
  with_dir "play-seat-" (fun base_path ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Server_auth.clear_server_state ()) (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let player =
            Masc_test_rbac_fixture.player_credential_headers
              (Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"invited-guest")
          in
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          let clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) in
          Eio.Time.with_timeout_exn clock 30. (fun () ->
            Eio.Switch.run (fun sw ->
              Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
                ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
                Masc.Lane_addon_runtime.For_testing.reset ();
                let config = Masc.Workspace.default_config base_path in
                let seat () = dispatch_get ~sw ~clock ~state ~auth_headers:player
                  ~add_routes:(fun ~sw:_ ~clock:_ router -> Server_routes_http_routes_play_page.add_routes router)
                  "/api/v1/play/seat" in
                let snapshot () = Masc.Lane_addon_exports.observation_for_export ~config
                  ~access:Sources.Unauthenticated ~name:"masc_dos_screen" in
                let rec await_observed previous = match snapshot () with
                  | Ok (Some observation) when observation.observation_seq > previous && not observation.refreshing -> ()
                  | _ -> Eio.Time.sleep clock 0.001; await_observed previous in
                let refresh () =
                  let previous = match snapshot () with Ok (Some observation) -> observation.observation_seq | _ -> 0 in
                  let exports = (Masc.Lane_addon_exports.tool_export_snapshot ~config
                      ~access:Sources.Unauthenticated ~reserved:[]).exports in
                  let export = List.find (fun (export : Masc.Lane_addon_tool_export.t) ->
                    export.tool.name = "masc_dos_screen") exports in
                  (match Masc.Lane_addon_runtime.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
                    ~config ~access:Sources.Operator_configuration
                    ~operation:Masc.Lane_addon_operation.Observe (`Assoc ["instance_id", `String export.instance_id]) with
                   | Ok _ -> () | Error error -> fail (Masc.Lane_addon_operation.error_to_string error));
                  await_observed previous in
                dos_eject_if_loaded ();
                check int "a missing DOS worker is unavailable" 503 (status_of_response (seat ()));
                Machine_worker_fixture.with_dos ~clock ~sw ~base_path (fun ~invoke:_ ~detach ->
                  await_observed 0;
                  let empty = body_json (seat ()) in
                  check bool "an empty worker is no machine" true (member "machine" empty = Some (`Bool false));
                  with_dos (fun ~dir ->
                    dos_ok "load" (dos_load ~dir hello_com);
                    refresh ();
                    let loaded = body_json (seat ()) in
                    check bool "a loaded program is a machine" true (member "machine" loaded = Some (`Bool true));
                    check bool "a loaded program names its saves" true
                      (match member "saves_name" loaded with Some (`String _) -> true | _ -> false);
                    check bool "the loader holds the controller" true (member "controller" loaded = Some (`String who));
                    dos_ok "pass" (Dos_lane.pass ~who ~to_:None ~announce:ignore);
                    check bool "the seat answers the last observation until the worker observes again" true
                      (member "controller" (body_json (seat ())) = Some (`String who));
                    refresh ();
                    check bool "a released controller shows once observed" true
                      (member "controller" (body_json (seat ())) = Some `Null));
                  detach ()))))))))

let test_the_machine_stream_is_passive () =
  with_dir "machine-stream-" (fun base_path ->
    let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
    Fun.protect ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore previous_runtime;
      Fs_compat.clear_fs ()) @@ fun () ->
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    let config = Masc.Workspace.default_config base_path in
    Eio_main.run (fun env ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
      let player_cred = Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"viewer" in
      let player = Masc_test_rbac_fixture.player_credential_headers player_cred
      and operator = Masc_test_rbac_fixture.admin_headers fx
      and read_only_pat =
        let scope =
          { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
          ; channels =
              Authz_types.Channel_scope.only
                (Authz_types.Channel.Set.singleton Authz_types.Channel.Direct)
          ; allowed_effects =
              Authz_types.Effect_scope.only
                (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state)
          }
        in
        match
          Authz_pat.issue
            fx.zone
            ~user_id:fx.worker_user_id
            ~draw:(fun () -> "pat-machine-stream-readonly")
            ~scope
            ~expires_at_ms:(Some (fx.now_ms () + (60 * 60 * 1000)))
        with
        | Ok pat -> Masc_test_rbac_fixture.pat_headers pat
        | Error err -> fail (Authz_write.error_to_string err)
      in
      let clock = Eio.Stdenv.clock env in
      Masc_test_deps.init_eio_clock env;
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Time.with_timeout_exn clock 30. (fun () ->
        Eio.Switch.run (fun sw ->
          let net = Eio.Stdenv.net env in
          Eio_context.with_test_env ~sw ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env)
            (fun () ->
              let runtime_path = Filename.concat base_path "runtime.toml" in
              Out_channel.with_open_bin runtime_path (fun channel -> output_string channel {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
[machines.msx]
enabled = true
|});
              (match Runtime.init_default ~config_path:runtime_path with
               | Ok () -> () | Error detail -> fail detail);
              Masc.Lane_addon_runtime.For_testing.reset ();
              let add_routes = Server_routes_http_routes_machine_stream.add_routes in
              let target = "/api/v1/machines/stream?machine=msx" in
              let get ?headers auth_headers path =
                dispatch_get ?headers ~add_routes ~sw ~clock ~state ~auth_headers path
                |> status_of_response in
              check int "a credential is required" 401 (get [] target);
              check int "a read-only PAT lacking play permission is refused" 403
                (get read_only_pat target);
              check int "the source cannot be ambiguous" 400
                (get operator (target ^ "&machine=dos"));
              check int "presence parameters are refused" 400
                (get operator (target ^ "&client_id=observer"));
              let owner_header = Sse_wire.instance_header in
              check int "a retired observer instance is refused" 409
                (get ~headers:[owner_header, "other-workspace"] operator target);
              check int "an ambiguous observer instance is refused" 400
                (get ~headers:[owner_header, "first"; owner_header, "second"]
                   operator target);
              let router = add_routes ~sw ~clock (Masc.Http_server_eio.Router.create ()) in
              let authority = loopback_request_authority () in
              let socket = Eio.Net.listen ~sw ~backlog:8 net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
              let port = match Eio.Net.listening_addr socket with
                | `Tcp (_, port) -> port | `Unix _ -> fail "expected temporary TCP listener" in
              Eio.Fiber.fork_daemon ~sw (fun () ->
                Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label:"machine stream test"
                  ~request_handler:(fun _ wrapped ->
                    let request = Httpun.Reqd.request wrapped.Gluten.Reqd.reqd in
                    Server_request_authority.with_current authority (fun () ->
                      Masc.Http_server_eio.Router.dispatch router request
                        (Masc.Http_reqd.of_gluten wrapped)));
                `Stop_daemon);
              let subscribe ?expected_instance ~client_sw auth_headers =
                let events = Eio.Stream.create max_int in
                let head, respond = Eio.Promise.create () in
                let decoder = Sse_wire.create_decoder () in
                let url = Printf.sprintf "http://127.0.0.1:%d%s" port target in
                let result = Eio.Fiber.fork_promise ~sw:client_sw (fun () ->
                  Masc_http_client.get_stream ~clock ~idle_timeout_sec:5. ~url
                    ~headers:(auth_headers @ ["Accept", "text/event-stream"]
                      @ Option.to_list (Option.map (fun instance -> owner_header, instance) expected_instance))
                    ~on_response:(fun ~status ~headers -> Eio.Promise.resolve respond (status, headers))
                    ~on_chunk:(fun chunk ->
                      Sse_wire.feed_named decoder chunk |> List.iter (Eio.Stream.add events)) ()) in
                let status, headers = Eio.Promise.await head in
                check int "a machine viewer gets the stream" 200 status;
                let headers = Httpun.Headers.of_list headers in
                let instance = match Httpun.Headers.get headers owner_header with
                  | Some value -> value | None -> fail "missing stream instance" in
                let deadline_header = Server_mcp_transport_http_headers.observer_idle_timeout_header in
                let deadline = Server_mcp_transport_http_headers.observer_idle_timeout_ms in
                check (option string) "the idle deadline is advertised" (Some (string_of_int deadline))
                  (Httpun.Headers.get headers deadline_header);
                let next () =
                  let name, (frame : Sse_wire.frame) = Eio.Stream.take events in
                  name, Yojson.Safe.from_string frame.data in
                next, result, instance in
              let expect_event next event_type =
                let name, json = next () in
                check (option string) "the expected SSE event" (Some event_type) name;
                json in
              let expect_eof result =
                match Eio.Promise.await_exn result with
                | Ok (Masc_http_client.Pool.Streamed _) -> ()
                | Ok (Masc_http_client.Pool.Buffered _) | Error _ ->
                    fail "the retired viewer did not complete its SSE stream" in
              Server_auth.publish_server_state state;
              Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
                Eio.Switch.run (fun client_sw ->
                  Masc_http_client.with_scoped_pool ~sw:client_sw ~env (fun () ->
                    let player_next, player_finished, player_instance = subscribe ~client_sw player in
                    let absent = expect_event player_next "machine_frame" in
                    check string "a missing worker has no frame" "no_machine"
                      (string_member "state" absent);
                    with_machine (fun ~dir:_ ~ledger_dir:_ ->
                      Machine_worker_fixture.with_msx ~clock ~sw ~base_path (fun ~invoke:_ ~detach ->
                        let automatic_steps = ref 0 in
                        Server_machine_spectator.For_testing.with_step
                          (fun ~config:_ ~machine:_ -> incr automatic_steps; Ok ())
                          (fun () ->
                            let operator_next, operator_finished, operator_instance =
                              subscribe ~expected_instance:player_instance ~client_sw operator in
                            check string "both viewers bind to the same workspace" player_instance operator_instance;
                            let before = count () in
                            let rec await_frame next =
                              match next () with
                              | Some "unavailable", _ -> await_frame next
                              | name, json ->
                                  check (option string) "the expected frame event"
                                    (Some "machine_frame") name;
                                  json in
                            let frame_identity json =
                              List.map (fun field -> member field json)
                                ["source_kind"; "incarnation"; "change_count"; "screen"] in
                            let frame = await_frame player_next in
                            let screen = match member "screen" frame with
                              | Some screen -> screen | None -> fail "no streamed screen" in
                            check string "the stream names a PNG screen" "png" (string_member "format" screen);
                            check bool "the stream carries the PNG's reference, not its pixels" true
                              (member "png" screen <> None && member "png_base64" screen = None);
                            check int "attaching publishes the existing frame" before
                              (int_member "change_count" frame);
                            check bool "two roles see the same published frame" true
                              (frame_identity (await_frame operator_next) = frame_identity frame);
                            check int "opening two viewers does not advance MSX" before (count ());
                            check int "viewers start no spectator ticker" 0 !automatic_steps;
                            (match Masc.Machine_addon_host.call_shared ~config
                                     ~principal:Lane_addon_call_context.Operator
                                     ~name:"masc_msx_step"
                                     ~arguments:(`Assoc ["frames", `Int 1]) with
                             | Ok result -> check bool "the operator's explicit step succeeded" false
                                 (result.Mcp_protocol.Mcp_types.is_error = Some true)
                             | Error (Unavailable detail | Outcome_unknown detail
                                 | Host_refusal (Lane_addon_call_context.Rejected detail
                                   | Unavailable detail | Activity_disabled detail
                                   | Activity_unobserved detail)) ->
                                 fail ("the operator's explicit step failed: " ^ detail));
                            let moved = await_frame operator_next in
                            check bool "a subsequent published frame reaches the viewer" true
                              (int_member "change_count" moved > before);
                            check bool "the other viewer receives the same update" true
                              (frame_identity (await_frame player_next) = frame_identity moved);
                            (match
                               Authz_player_credential.revoke
                                 fx.zone
                                 ~author:Authz_records.Author.Local_operator
                                 (Authz_credential_token.Player_credential.id player_cred)
                             with
                             | Ok () -> ()
                             | Error err -> fail (Authz_write.error_to_string err));
                            Masc.Workspace_dataset_event.announce Masc.Workspace_dataset_event.Play_seats;
                            ignore (expect_event player_next "unavailable" : Yojson.Safe.t);
                            expect_eof player_finished;
                            check int "an explicit step still starts no spectator ticker" 0 !automatic_steps;
                            detach ();
                            check string "detaching removes the last live frame" "no_machine"
                              (string_member "state" (await_frame operator_next));
                            (match Masc.Mcp_server.set_workspace_config state config with
                             | Ok () -> ()
                             | Error error ->
                                 fail (Masc.Mcp_server.workspace_switch_error_to_string error));
                            ignore (expect_event operator_next "unavailable" : Yojson.Safe.t);
                            expect_eof operator_finished;
                            check int "the retired stream cannot resume in the replacement workspace" 409
                              (get ~headers:[owner_header, operator_instance] operator target)))))))))))))

(* GET /api/v1/lane-addons/live/sound.wav (RFC "The DOS and MSX viewers play
   the sound each move made", check 9), read with a Player bearer: the
   current mark's clip is the WAV file its frame names, a mark the machine
   has moved past is a 409, and a silent or unrecorded sound is a 404. *)

(* PIT channel 2 in mode 3 with count 1193 (1000 Hz), the speaker on, then a
   wait for a key: test_dos_worker_sound's tone. The quiet one only waits. *)
let w16 n = Printf.sprintf "%c%c" (Char.chr (n land 0xff)) (Char.chr ((n lsr 8) land 0xff))
let tone_com =
  "\xb0\xb6\xe6\x43" ^ "\xb8" ^ w16 1193 ^ "\xe6\x42\x88\xe0\xe6\x42"
  ^ "\xe4\x61\x0c\x03\xe6\x61" ^ "\xb4\x00\xcd\x16" ^ "\xe4\x61\x24\xfc\xe6\x61" ^ "\xcd\x20"
let quiet_com = "\xb4\x00\xcd\x16\xcd\x20"

(* PSG channel A at period 112 and full volume, tone only, from a boot ROM
   the test writes itself: test_msx_worker_sound's tone. No C-BIOS byte is
   needed. *)
let msx_rom size code =
  let bytes = Bytes.make size '\000' in
  List.iteri (fun i b -> Bytes.set bytes i (Char.chr b)) code;
  Bytes.to_string bytes
let msx_tone =
  let psg r v = [ 0x3e; r; 0xd3; 0xa0; 0x3e; v; 0xd3; 0xa1 ] in
  [ 0xf3 ] @ psg 7 0xbe @ psg 0 112 @ psg 1 0 @ psg 8 15 @ [ 0x18; 0xfe ]

(* test_msx_worker_sound's quiet program: the PPI's mode word drives the key
   click (port C bit 7) low a few T-states in, then it loops. A machine whose
   port C is never driven holds the click high and is never silent
   (ocaml-msx #173). *)
let msx_quiet = [ 0xf3; 0x3e; 0x82; 0xd3; 0xab; 0x18; 0xfe ]

let with_msx_program program f =
  with_dir "msx-tone-" (fun dir ->
    let write name bytes =
      Out_channel.with_open_bin (Filename.concat dir name) (fun channel -> output_string channel bytes) in
    List.iter2 write [ "cbios_main_msx2.rom"; "cbios_logo_msx2.rom"; "cbios_sub.rom" ]
      [ msx_rom 32768 program; msx_rom 16384 []; msx_rom 16384 [] ];
    (* A blank cartridge: no "AB" header, so nothing jumps into it. *)
    write "blank.rom" (msx_rom 16384 []);
    Fun.protect ~finally:(fun () ->
      Msx_lane.install_activity_observer None;
      eject_if_loaded ()) (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      let bios = match Lane.read_bios ~dir with
        | Ok bios -> bios | Error e -> fail (Lane.error_to_string e) in
      ok "load" (Lane.load ~ledger_dir:(Filename.concat dir "ledger") ~bios:(Lane.Present bios)
        ~image:(Lane.Cartridge_file (Filename.concat dir "blank.rom")) ~sound_cartridge:None);
      f ()))

let test_sound_route () =
  with_dir "lane-live-sound-" (fun base_path ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Server_auth.clear_server_state ()) (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let player =
            Masc_test_rbac_fixture.player_credential_headers
              (Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"invited-guest")
          in
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          let clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) in
          Eio.Time.with_timeout_exn clock 30. (fun () ->
            Eio.Switch.run (fun sw ->
              Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
                ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
                Masc.Lane_addon_runtime.For_testing.reset ();
                let config = Masc.Workspace.default_config base_path in
                let with_attached = with_attached ~config ~clock ~sw ~base_path in
                let get target = dispatch_get ~sw ~clock ~state ~auth_headers:player target in
                let frame source_kind =
                  let answer = get ("/api/v1/lane-addons/live?source_kind=" ^ source_kind) in
                  check int "the frame reads" 200 (status_of_response answer);
                  body_json answer in
                let sound frame = match member "sound" frame with
                  | Some sound -> sound | None -> fail "every frame names its sound" in
                let sound_of source_kind frame =
                  get (Printf.sprintf "/api/v1/lane-addons/live/sound.wav?source_kind=%s&incarnation=%s&change_count=%d"
                    source_kind (string_member "incarnation" frame) (int_member "change_count" frame)) in
                eject_if_loaded ();
                dos_eject_if_loaded ();
                with_attached Masc.Machine_lane.Dos (fun ~refresh ->
                  with_dos (fun ~dir ->
                    dos_ok "load" (dos_load ~dir tone_com);
                    refresh ();
                    let toned = frame "dos_capture" in
                    let clip = sound toned in
                    check string "the tone is a clip" "clip" (string_member "kind" clip);
                    let wav = match member "wav" clip with Some wav -> wav | None -> fail "a clip names its WAV" in
                    let answer = sound_of "dos_capture" toned in
                    check int "the current mark's clip is sent" 200 (status_of_response answer);
                    let body = body_bytes answer in
                    check string "the bytes are the WAV the frame names"
                      (string_member "sha256" wav) (Agent_core_sha256.hex body);
                    check (list (option string)) "as audio/wav of its length, never cached or sniffed"
                      [Some "audio/wav"; Some (string_of_int (String.length body)); Some "no-store"; Some "nosniff"]
                      (List.map (fun name -> header_value name answer)
                         ["content-type"; "content-length"; "cache-control"; "x-content-type-options"]);
                    dos_ok "step" (Dos_lane.step ~who ~steps:100_000 ~until_ready:false);
                    refresh ();
                    check bool "the step moved the mark" true
                      (int_member "change_count" (frame "dos_capture") > int_member "change_count" toned);
                    check int "a mark the machine moved past is a conflict" 409
                      (status_of_response (sound_of "dos_capture" toned)));
                  with_dos (fun ~dir ->
                    dos_ok "load" (dos_load ~dir quiet_com);
                    refresh ();
                    let quiet = frame "dos_capture" in
                    check string "the quiet program is silent" "silent" (string_member "kind" (sound quiet));
                    check int "a silent mark has no clip" 404 (status_of_response (sound_of "dos_capture" quiet))));
                with_attached Masc.Machine_lane.Msx (fun ~refresh ->
                  with_msx_program msx_tone (fun () ->
                    refresh ();
                    let toned = frame "msx_capture" in
                    let clip = sound toned in
                    check string "the MSX tone is a clip" "clip" (string_member "kind" clip);
                    let wav = match member "wav" clip with Some wav -> wav | None -> fail "a clip names its WAV" in
                    let answer = sound_of "msx_capture" toned in
                    check int "the current MSX mark's clip is sent" 200 (status_of_response answer);
                    let body = body_bytes answer in
                    check string "the bytes are the WAV the MSX frame names"
                      (string_member "sha256" wav) (Agent_core_sha256.hex body);
                    check (option string) "as audio/wav" (Some "audio/wav") (header_value "content-type" answer);
                    ok "step" (Lane.step ~frames:10);
                    refresh ();
                    check bool "the MSX step moved the mark" true
                      (int_member "change_count" (frame "msx_capture") > int_member "change_count" toned);
                    check int "an MSX mark the machine moved past is a conflict" 409
                      (status_of_response (sound_of "msx_capture" toned)));
                  with_msx_program msx_quiet (fun () ->
                    (* This refresh observes the boot, which began with the
                       click high; the step's clip is the next one. *)
                    refresh ();
                    ok "step" (Lane.step ~frames:10);
                    refresh ();
                    let msx = frame "msx_capture" in
                    check string "a move with the click low and the PSG at rest is silent" "silent"
                      (string_member "kind" (sound msx));
                    check int "so its mark has no clip" 404 (status_of_response (sound_of "msx_capture" msx)))))))))))

let () =
  run "lane addon live route"
    [ ( "change counter"
      , [ test_case "every path that runs or replaces the machine raises it" `Quick
            test_counter_moves_on_every_change
        ; test_case "since at the current count answers unchanged" `Quick
            test_since_answers_unchanged ] )
    ; ( "dos change counter"
      , [ test_case "every run attempt raises it, a zero-step fault too" `Quick
            test_dos_counter_moves_on_every_run
        ; test_case "the same program loaded twice is not unchanged" `Quick
            test_dos_reload_is_not_unchanged
        ; test_case "the published mark reads while the lock is held" `Quick
            test_dos_mark_reads_while_the_lock_is_held ] )
    ; ( "route"
      , [ test_case "the query decodes into a typed source" `Quick test_decode_live_query
        ; test_case "auth, unchanged, frame, 400, DOS, and no store writes" `Quick test_live_route
        ; test_case "a player watches live and reads nothing else" `Quick
            test_player_watches_live_and_reads_nothing_else
        ; test_case "the play seat reads the last DOS observation" `Quick
            test_seat_reads_the_last_dos_observation
        ; test_case "machine viewers follow publications without advancing MSX" `Quick
            test_the_machine_stream_is_passive
        ; test_case "the sound route sends the current mark's clip" `Quick test_sound_route ] )
    ]
