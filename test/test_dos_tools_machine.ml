open Alcotest
open Test_dos_tools_fixture

(* Poll INT 33h until the left button goes down, print D, then poll until it
   comes back up, print U, and exit. The guest therefore proves both state
   transitions; a ledger entry alone only proves that the host accepted the
   call.

   org 0x100: down: mov ax,3 / int 33h / test bx,1 / jz down
              print 'D'
              up:   mov ax,3 / int 33h / test bx,1 / jnz up
              print 'U' / int 20h *)
let mouse_click_com =
  "\xb8\x03\x00\xcd\x33\xf7\xc3\x01\x00\x74\xf5\xb2\x44\xb4\x02\xcd\x21\
   \xb8\x03\x00\xcd\x33\xf7\xc3\x01\x00\x75\xf5\xb2\x55\xb4\x02\xcd\x21\
   \xcd\x20"
;;

let test_no_machine () =
  with_workspace (fun base_path ->
    let result = dispatch ~base_path "masc_dos_screen" [] in
    check bool "screen without a machine is refused" false (is_completed result);
    check bool "and says which tool starts one" true
      (contains "masc_machine_load" (Tool_result.message result)))
;;

(* A click needs a machine to land on, like every other input tool: without one
   it is refused and names the tool that starts one. *)
let test_click_without_a_machine_is_refused () =
  with_workspace (fun base_path ->
    let result = dispatch ~base_path "masc_dos_click" [ ("x", `Int 1); ("y", `Int 1) ] in
    check bool "click without a machine is refused" false (is_completed result);
    check bool "and says which tool starts one" true
      (contains "masc_machine_load" (Tool_result.message result)))
;;

let test_load_runs_to_the_first_key_request () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let result = load ~base_path "hello.com" in
    check bool "load succeeds" true (is_completed result);
    check string "the program name" "hello.com" (string_field "program" result);
    check bool "its output is on the screen" true
      (contains "HI" (string_field "screen_text" result));
    (* The program is spinning on INT 16h with an empty ring and its screen
       has stopped moving. Both halves are why the load stopped here instead
       of burning its whole budget. *)
    check bool "it settled" true (bool_field "settled" result);
    check bool "it is waiting for a key" true (bool_field "waiting_for_key" result);
    check bool "and has not exited" false (bool_field "exited" result))
;;

(* The tools hand over the text page without its padding. What the cut may
   touch is the whole contract: only U+0020 after a row's last glyph and the
   empty rows after the last glyph, so no glyph moves or goes missing. *)
let test_trim_text_page_drops_only_padding () =
  let blank_grid = String.concat "\n" (List.init 25 (fun _ -> String.make 80 ' ')) in
  let glyph_in_grid =
    String.concat "\n"
      (List.init 25 (fun row ->
         if row = 3 then String.make 10 ' ' ^ "XYZ" ^ String.make 67 ' '
         else String.make 80 ' '))
  in
  List.iter
    (fun (name, page, expected) ->
      check string name expected (Dos_tools.trim_text_page page);
      check string (name ^ ", trimmed again") expected
        (Dos_tools.trim_text_page (Dos_tools.trim_text_page page)))
    [ ("rows, then a blank tail", "HI   \nOK  \n\n   \n", "HI\nOK")
    ; ("a blank grid", blank_grid, "")
    ; ("an empty page", "", "")
    ; ("only newlines", "\n\n", "")
    ; ("empty rows in the middle stay", "A\n\n  \nB  ", "A\n\n\nB")
    ; ("empty rows at the head stay", "\n\nA", "\n\nA")
    ; ("leading spaces stay", "  A  ", "  A")
    ; ("a tab is not padding", "A\t \n", "A\t")
    ; ("a no-break space is not padding", "A\xc2\xa0 ", "A\xc2\xa0")
    ; ("a carriage return is not padding", "A\r \n", "A\r")
    ; ("a NUL is not padding", "A\000 \n", "A\000")
    ; ("a tail row of only a tab stays", "A\n\t", "A\n\t")
    ; ("a tail row of only a no-break space stays", "A\n\xc2\xa0", "A\n\xc2\xa0")
    ; ("a tail row of only a NUL stays", "A\n\000", "A\n\000")
    ; ( "multibyte glyphs stay whole"
      , "\xe2\x94\x80\xe2\x94\x80  \n  \n"
      , "\xe2\x94\x80\xe2\x94\x80" )
    ; ("a glyph in a full grid keeps its row and column", glyph_in_grid, "\n\n\n          XYZ")
    ; ("a glyph in the last column", String.make 79 ' ' ^ "Z\n   ", String.make 79 ' ' ^ "Z")
    ]
;;

(* The wiring: [screen_text] is the machine's own page minus its padding. The
   page is read straight from the lane, so the check does not assume what the
   program drew beyond the HI it is known to print. The function's own
   behaviour is pinned by the table above and by the blank page below. *)
let test_screen_text_is_the_text_page_without_padding () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let result = load ~base_path "hello.com" in
    check bool "load succeeds" true (is_completed result);
    let page =
      match Dos_lane.screen () with
      | Ok observation -> observation.Dos_lane.screen_text
      | Error _ -> fail "machine gone"
    in
    let text = string_field "screen_text" result in
    check bool "the machine pads its text page" true
      (String.length page > String.length text);
    check string "the result is that page without the padding"
      (Dos_tools.trim_text_page page) text;
    check bool "the glyphs are still there" true (contains "HI" text))
;;

(* What the change is for: a program that never writes text leaves the page as
   the machine made it, a grid of spaces. The page the lane holds is padding
   and nothing else, and the tool result carries no text at all. The
   expectation does not call the function under test.

   org 0x100: wait: mov ah,0 / int 16h / or ax,ax / jz wait
              int 20h *)
let blank_com = "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20"

let test_a_blank_text_page_comes_back_empty () =
  with_workspace (fun base_path ->
    install_program ~base_path "blank.com" blank_com;
    let result = load ~base_path "blank.com" in
    check bool "load succeeds" true (is_completed result);
    let page =
      match Dos_lane.screen () with
      | Ok observation -> observation.Dos_lane.screen_text
      | Error _ -> fail "machine gone"
    in
    check bool "the machine hands over a padded page" true (String.length page > 0);
    check bool "that holds spaces and row breaks only" true
      (String.for_all (fun c -> c = ' ' || c = '\n') page);
    check string "the result has no text" "" (string_field "screen_text" result))
;;

(* The load and the screen say which DOS core answered. Two servers built
   from one masc commit can link different cores; a black screen from the
   older one otherwise looks like a game bug. *)
let test_load_and_screen_name_the_core () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let expected = Dos_lane.core_to_yojson Dos_lane.core in
    let core_of name result =
      match member "core" (Tool_result.data result) with
      | Some core -> core
      | None -> fail (Printf.sprintf "%s carries no core: %s" name (Tool_result.message result))
    in
    let loaded = load ~base_path "hello.com" in
    check bool "load succeeds" true (is_completed loaded);
    check string "the load names the linked core"
      (Yojson.Safe.to_string expected) (Yojson.Safe.to_string (core_of "load" loaded));
    let screen = dispatch ~base_path "masc_dos_screen" [] in
    check string "the screen names the linked core"
      (Yojson.Safe.to_string expected) (Yojson.Safe.to_string (core_of "screen" screen));
    check string "the digest is the one the core baked at its build"
      Dos_core_identity.source_digest Dos_lane.core.Dos_lane.source_digest)
;;

let test_meta_names_the_core_without_a_machine () =
  with_workspace (fun base_path ->
    let result = dispatch ~base_path "masc_dos_meta" [] in
    check bool "meta succeeds without a loaded game" true (is_completed result);
    let actual =
      match member "core" (Tool_result.data result) with
      | Some value -> value
      | None -> fail "meta carries no core"
    in
    check string "meta returns the linked core"
      (Yojson.Safe.to_string (Dos_lane.core_to_yojson Dos_lane.core))
      (Yojson.Safe.to_string actual))
;;

(* CI links the core at OCAML_DOS_SHA. This fails when the SHA moved without
   Dos_lane's pinned digest, and locally when the build linked another core
   (an older opam install, a vendored checkout on another branch). *)
(* The pin lives in these two files. Naming them here, as the literals the
   edited-tests selector reads, makes a PR that moves only OCAML_DOS_SHA run
   this suite, so a digest left behind fails that PR and not a later main. *)
let pin_script = "scripts/opam-pin-external-deps.sh"

let pin_lock = "masc.opam.locked"

let test_the_linked_core_is_the_pinned_one () =
  let core = Dos_lane.core in
  if not core.Dos_lane.matches_pin then
    fail
      (Printf.sprintf
         "linked ocaml-dos source digest %s differs from the pinned %s: either this \
          build linked a core other than OCAML_DOS_SHA (%s, %s), or the SHA moved and \
          Dos_lane.pinned_core_source_digest must become %s"
         core.source_digest core.pinned_source_digest pin_script pin_lock
         core.source_digest)
;;

let test_press_reaches_the_guest_and_the_ledger () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~agent:"vincent" ~base_path "hello.com";
    let result =
      dispatch ~base_path ~agent:"vincent" "masc_dos_press"
        [ ("keys", `List [ `String "enter" ]) ]
    in
    check bool "press succeeds" true (is_completed result);
    (* The guest took the key and ran into INT 20h. *)
    check bool "the program finished" true (bool_field "exited" result);
    match Dos_lane.ledger () with
    | [ entry ] ->
      check string "the ledger names the caller" "vincent" entry.Dos_lane.who;
      check string "and the key" "enter" entry.Dos_lane.key_name
    | entries ->
      fail (Printf.sprintf "expected one ledger entry, got %d" (List.length entries)))
;;

let test_click_reaches_the_guest_and_the_ledger () =
  with_workspace (fun base_path ->
    install_program ~base_path "mouse.com" mouse_click_com;
    boot ~agent:"vincent" ~base_path "mouse.com";
    let result =
      dispatch ~base_path ~agent:"vincent" "masc_dos_click"
        [ ("x", `Int 1); ("y", `Int 1); ("steps", `Int 1_000) ]
    in
    check bool "click succeeds" true (is_completed result);
    check bool "the guest observed release and exited" true (bool_field "exited" result);
    check bool "the guest observed down and up" true
      (contains "DU" (string_field "screen_text" result));
    check bool "down and up share one ceiling, not two" true
      (int_field "steps_run" result <= 1_000);
    match Dos_lane.ledger () with
    | [ entry ] ->
      check string "the ledger names the caller" "vincent" entry.Dos_lane.who;
      (* The default buttons is 1 (left); the entry names the button that
         went down, not the 0 the up half releases it to. *)
      check string "and the click as mouse(x,y,buttons)" "mouse(1,1,1)"
        entry.Dos_lane.key_name
    | entries ->
      fail (Printf.sprintf "expected one ledger entry, got %d" (List.length entries)))
;;

(* The step budget is declared per key. Multiplied by a caller-controlled
   number of keys it stopped bounding anything: sixty-four keys at four
   million each is a quarter of a billion instructions run under the
   machine's mutex, with every other keeper waiting. A sequence now spends
   one ceiling and says how far it got. *)
let test_a_sequence_spends_one_ceiling_not_one_per_key () =
  with_workspace (fun base_path ->
    install_program ~base_path "spin.com" spinner_com;
    boot ~base_path "spin.com";
    let result =
      dispatch ~base_path "masc_dos_press"
        [ ("keys", `List [ `String "a"; `String "b" ]); ("steps", `Int 4_000_000) ]
    in
    check bool "the press is accepted" true (is_completed result);
    check bool "the call stops at one budget, not two" true
      (int_field "steps_run" result <= 4_000_000);
    check int "and says how many keys landed" 1 (int_field "keys_pressed" result);
    (* The first key left the program busy, so the second was never put in
       the ring: a key typed into a running loop is eaten by it. *)
    check int "the unsent key is not in the ledger" 1 (List.length (Dos_lane.ledger ())))
;;

(* The ceiling bounds the machine's time, not the call's work: a program that
   has exited runs no instructions, so a sequence of any length would still
   walk every key and write every ledger line. *)
let test_a_sequence_has_a_length () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    check bool "65 keys is refused" false
      (is_completed
         (dispatch ~base_path "masc_dos_press"
            [ ("keys", `List (List.init 65 (fun _ -> `String "a"))) ]));
    check bool "and 257 characters is refused" false
      (is_completed
         (dispatch ~base_path "masc_dos_type"
            [ ("text", `String (String.make 257 'a')) ])))
;;

(* ---------- keys by time ---------- *)

let press_timed ~base_path ?sequence keys ~hold ~frames =
  dispatch ~base_path "masc_dos_press"
    ([ ("keys", `List (List.map (fun key -> `String key) keys))
     ; ("hold_frames", `Int hold)
     ; ("frames", `Int frames)
     ]
     @ match sequence with None -> [] | Some b -> [ ("sequence", `Bool b) ])
;;

(* What [key_watcher_com] saw of the keyboard so far. *)
let keys_seen result =
  String.trim (List.hd (String.split_on_char '\n' (string_field "screen_text" result)))
;;

let with_key_watcher f =
  with_workspace (fun base_path ->
    install_program ~base_path "keys.com" key_watcher_com;
    boot ~base_path "keys.com";
    f base_path)
;;

let test_a_key_stays_down_from_one_call_to_the_next () =
  with_key_watcher (fun base_path ->
    let hold frames = press_timed ~base_path [ "space" ] ~hold:frames ~frames in
    let first = hold 20 in
    check bool "the program watches the keys" true (bool_field "watches_keys" first);
    check string "the key went down" "9" (keys_seen first);
    let second = hold 16 in
    let seen = keys_seen second in
    check bool "36 frames are long enough for the keyboard to repeat it" true
      (String.length seen > 1);
    check bool "and it never went up between the calls" true (String.for_all (Char.equal '9') seen);
    check bool "no autosave is written while it is down" true
      (member "autosave" (Tool_result.data second) = None);
    let last = press_timed ~base_path [ "space" ] ~hold:1 ~frames:10 in
    check string "it goes up once, in the call that runs on after it" (seen ^ "╣") (keys_seen last);
    check bool "which writes the autosave" true
      (member "autosave" (Tool_result.data last) <> None))
;;

let test_any_other_call_lets_a_held_key_go () =
  with_key_watcher (fun base_path ->
    ignore (press_timed ~base_path [ "space" ] ~hold:10 ~frames:10 : Tool_result.result);
    let stepped =
      dispatch ~base_path "masc_dos_step" [ ("steps", `Int 100_000); ("until_ready", `Bool false) ]
    in
    check string "up as the step begins" "9╣" (keys_seen stepped))
;;

let test_a_held_key_goes_up_before_it_is_typed () =
  with_key_watcher (fun base_path ->
    ignore (press_timed ~base_path [ "x" ] ~hold:10 ~frames:10 : Tool_result.result);
    let typed =
      dispatch ~base_path "masc_dos_press"
        [ ("keys", `List [ `String "x" ]); ("steps", `Int 400_000); ("until_ready", `Bool false) ]
    in
    check string "one whole stroke after the held one" "-\u{a1}-\u{a1}" (keys_seen typed))
;;

let test_handoff_after_a_periodic_save_releases_the_key () =
  let after give_up =
    with_key_watcher (fun base_path ->
      let held = press_timed ~base_path [ "space" ] ~hold:61 ~frames:61 in
      check bool "already saved during the hold" true (member "autosave" (Tool_result.data held) <> None);
      give_up base_path;
      let again = press_timed ~base_path [ "space" ] ~hold:5 ~frames:5 in
      check string "the guest sees a break before the next make" (keys_seen held ^ "╣9") (keys_seen again))
  in
  after (fun base_path ->
    check bool "pass" true (is_completed (dispatch ~base_path "masc_dos_pass" [])));
  after (fun _ ->
    check bool "departure" true (Dos_lane.release_left ~holder:"dos-test" ~announce:ignore = Ok true))
;;

let test_a_viewer_ends_only_its_hold () =
  with_key_watcher (fun base_path ->
    let down id =
      dispatch ~base_path "masc_dos_press"
        [ "keys", `List [ `String "space" ]; "hold_id", `String id; "hold_frames", `Int 5; "frames", `Int 5 ]
    in
    let release id =
      dispatch ~base_path "masc_dos_press" [ "keys", `List []; "hold_id", `String id ]
    in
    check string "first hold" "9" (keys_seen (down "first"));
    let second = down "second" in
    check string "a new press begins" "9╣9" (keys_seen second);
    check string "receipt names the second hold" "second" (string_field "hold_id" second);
    check bool "late cleanup cannot end the new press" false (is_completed (release "first"));
    let same = down "second" in
    check string "the new press continued" (keys_seen second) (keys_seen same);
    let ended = release "second" in
    check int "no extra time" (int_field "steps" same) (int_field "steps" ended);
    check int "no extra press" 0 (int_field "keys_pressed" ended);
    check string "the release names the hold it actually ended" "second" (string_field "hold_id" ended);
    check bool "the release saves progress" true (member "autosave" (Tool_result.data ended) <> None);
    check string "the key was released" "9╣9╣9" (keys_seen (down "third")))
;;

let test_keys_go_down_together_or_in_turn () =
  with_key_watcher (fun base_path ->
    let chord = press_timed ~base_path [ "x"; "space" ] ~hold:5 ~frames:10 in
    check string "together" "-9¡╣" (keys_seen chord);
    check int "both keys went in" 2 (int_field "keys_pressed" chord);
    let taps = press_timed ~base_path ~sequence:true [ "x"; "space" ] ~hold:5 ~frames:10 in
    check string "in turn" "-9¡╣-¡9╣" (keys_seen taps);
    let filled = press_timed ~base_path ~sequence:true [ "x"; "x" ] ~hold:5 ~frames:5 in
    check bool "two taps that leave no time between them are two" true
      (String.ends_with ~suffix:"-\u{a1}-" (keys_seen filled));
    let after = press_timed ~base_path [ "space" ] ~hold:5 ~frames:10 in
    check bool "and the last one is up before the next key" true
      (String.ends_with ~suffix:"-\u{a1}-\u{a1}9\u{2563}" (keys_seen after));
    let grab = press_timed ~base_path [ "shift"; "x" ] ~hold:5 ~frames:10 in
    check bool "shift goes down before x and up after it" true
      (String.ends_with ~suffix:"*-\u{a1}\u{ac}" (keys_seen grab));
    let time result = int_field "elapsed_cycles" result in
    check bool "ten frames for each key, as against ten for all" true
      (abs (time taps - (2 * time chord)) * 100 < time taps))
;;

let test_a_timed_press_that_cannot_be_is_refused () =
  with_key_watcher (fun base_path ->
    let refused what result = refused_before_any_effect what result in
    refused "a hold longer than the call" (press_timed ~base_path [ "x" ] ~hold:31 ~frames:30);
    refused "a hold of no time" (press_timed ~base_path [ "x" ] ~hold:0 ~frames:30);
    refused "taps longer than a call runs"
      (press_timed ~base_path ~sequence:true
         (List.init (Dos_lane.max_frames_per_call / 30 + 1) (fun _ -> "x")) ~hold:5 ~frames:30);
    refused "shift with no time, which types nothing"
      (dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "shift" ]) ]);
    refused "a time without a hold"
      (dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "x" ]); ("frames", `Int 30) ]);
    check int "and nothing was pressed" 0 (List.length (Dos_lane.ledger ())))
;;

let test_a_program_that_waits_for_characters_takes_a_timed_press () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let result = press_timed ~base_path [ "a" ] ~hold:5 ~frames:30 in
    check bool "it does not watch the keys" false (bool_field "watches_keys" result);
    check string "and was given one character" "a" (keys_seen result))
;;

(* An input's answer and the observation after it carry one PNG, made once. *)
let test_one_screen_is_encoded_once () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let answered () =
      match Dos_tools.capture_png () with
      | Ok { Dos_tools.png; _ } -> png
      | Error (Dos_tools.Lane error) -> fail (Dos_lane.error_to_string error)
      | Error (Dos_tools.Encode message) -> fail message
    in
    let watched () =
      match Dos_lane.live ~since:None with
      | Dos_lane.Changed (_, frame) ->
        (match Dos_machine_tools.png_of frame with
         | Ok png -> png
         | Error message -> fail message)
      | Dos_lane.Unchanged _ | Dos_lane.Nothing_loaded -> fail "the machine has no frame"
    in
    let before = answered () in
    check bool "the watcher's PNG is the answer's" true (watched () == before);
    ignore (press_as ~base_path "dos-test" "w" : Tool_result.result);
    let after = watched () in
    check bool "a key makes another PNG" false (String.equal before after);
    check bool "which the next answer carries" true (answered () == after))
;;

let test_type_treats_line_endings_as_enter () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let result =
      dispatch ~base_path "masc_dos_type"
        [ ("text", `String "a\r\nb\nc\rd") ]
    in
    check bool "type succeeds" true (is_completed result);
    check int "one key per line ending" 7 (int_field "keys_pressed" result);
    check (list string) "the ledger records unambiguous Enter keys"
      [ "a"; "enter"; "b"; "enter"; "c"; "enter"; "d" ]
      (List.map (fun entry -> entry.Dos_lane.key_name) (Dos_lane.ledger ()));
    let result =
      dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "\n" ]) ]
    in
    check bool "press accepts literal LF" true (is_completed result);
    let expected_name =
      match Dos_machine.key_of_string "\n" with
      | Ok 0x1C0D -> "enter"
      | Ok 0x1C0A -> "\n"
      | _ -> fail "literal LF must resolve to Enter or Ctrl+Enter"
    in
    check (list string) "literal LF keeps its resolved meaning in the ledger"
      [ "a"; "enter"; "b"; "enter"; "c"; "enter"; "d"; expected_name ]
      (List.map (fun entry -> entry.Dos_lane.key_name) (Dos_lane.ledger ())))
;;

(* A fault while the program boots is still a
   load: the machine is installed and the loader holds the controller, so the
   answer is a result whose [boot] says it faulted, not an error that reads as
   "nothing was loaded". *)
let boot_status result =
  match member "boot" (Tool_result.data result) with
  | Some boot -> boot
  | None -> fail (Printf.sprintf "no boot in %s" (Tool_result.message result))
;;

let test_a_fault_while_booting_is_a_load () =
  with_workspace (fun base_path ->
    install_program ~base_path "fault.com" unimplemented;
    let loaded = load ~base_path "fault.com" in
    check bool "the load completes" true (is_completed loaded);
    check bool "and its boot says it faulted" true
      (member "status" (boot_status loaded) = Some (`String "faulted"));
    check bool "of the unimplemented-instruction kind" true
      (member "kind" (boot_status loaded) = Some (`String "unimplemented_instruction"));
    check bool "with the core's reason" true
      (match member "fault" (boot_status loaded) with
       | Some (`String reason) -> reason <> ""
       | _ -> false);
    check (option string) "the loader holds the controller" (Some "dos-test") (controller loaded);
    check bool "no autosave was written for a machine that faults again" true
      (member "autosave" (Tool_result.data loaded) = None);
    check bool "the stopped machine is loaded" true
      (is_completed (dispatch ~base_path "masc_dos_screen" [])))
;;

let test_a_clean_boot_says_so () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let loaded = load ~base_path "hello.com" in
    check bool "the boot status is booted" true
      (member "status" (boot_status loaded) = Some (`String "booted")))
;;

(* The instructions before a fault still ran and may have repainted the
   screen. The step count in tool responses and ledger positions must include
   them. Three instructions complete here (mov ax,0xb800; mov es,ax;
   mov byte es:[0],'X') before the unimplemented instruction faults. *)
let test_a_fault_keeps_the_steps_that_ran () =
  with_workspace (fun base_path ->
    install_program ~base_path "paint-then-fault.com"
      ("\xb8\x00\xb8\x8e\xc0\x26\xc6\x06\x00\x00\x58" ^ unimplemented);
    let loaded = load ~base_path "paint-then-fault.com" in
    check bool "the load completes" true (is_completed loaded);
    check int "the answer counts the completed instructions" 3 (int_field "steps" loaded);
    match Dos_lane.screen () with
    | Error e -> fail (Dos_lane.error_to_string e)
    | Ok observation ->
      check int "the completed instructions are counted" 3 observation.Dos_lane.steps)
;;

let test_unknown_key_is_refused () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let result =
      dispatch ~base_path "masc_dos_press"
        [ ("keys", `List [ `String "enter"; `String "hyperspace" ]) ]
    in
    check bool "the call is refused" false (is_completed result);
    (* Refused before anything was pressed: the good key in front of the bad
       one must not reach the ring, or half a sequence lands in the game. *)
    check int "nothing was pressed" 0 (List.length (Dos_lane.ledger ())))
;;

let test_step_cap () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let result =
      dispatch ~base_path "masc_dos_step"
        [ ("steps", `Int (Dos_lane.max_steps_per_call + 1)) ]
    in
    check bool "over the cap is refused" false (is_completed result);
    check bool "and names the cap" true
      (contains (string_of_int Dos_lane.max_steps_per_call) (Tool_result.message result)))
;;

(* A step said in frames is that much of the machine's time, whatever the program
   does with it: this one waits for a key all along, which ends a step without a
   length. Both lengths at once would leave one of them unsaid. *)
let test_a_step_lasts_the_frames_it_says () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let step fields = dispatch ~base_path "masc_dos_step" fields in
    let one = step [ "frames", `Int 10 ] and two = step [ "frames", `Int 20 ] in
    check bool "the steps run" true (is_completed one && is_completed two);
    let ratio =
      float_of_int (int_field "elapsed_cycles" two) /. float_of_int (int_field "elapsed_cycles" one) in
    check bool "twice the frames are twice the time" true (Float.abs (ratio -. 2.) < 0.01);
    check bool "and a length is not a wait for rest" false (bool_field "settled" two);
    List.iter
      (fun (name, fields) -> check bool (name ^ " is refused") false (is_completed (step fields)))
      [ "no time", [ "frames", `Int 0 ]
      ; "more than a call runs", [ "frames", `Int (Dos_lane.max_frames_per_call + 1) ]
      ; "a length in steps beside it", [ "frames", `Int 10; "steps", `Int 1000 ]
      ])
;;

let test_peek_reads_the_text_page () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let result =
      dispatch ~base_path "masc_dos_peek" [ ("address", `String "b8000"); ("length", `Int 4) ]
    in
    check bool "peek succeeds" true (is_completed result);
    (* 'H' with the default attribute, then 'I': character and attribute
       alternate in the text page. *)
    check string "the first two cells" "48074907" (string_field "hex" result))
;;

let test_peek_refuses_before_looking_for_a_machine () =
  with_workspace (fun base_path ->
    refused_before_any_effect "an address that is not hex"
      (dispatch ~base_path "masc_dos_peek" [ ("address", `String "-1") ]);
    check bool "the refusal names what was written" true
      (contains "-1"
         (Tool_result.message (dispatch ~base_path "masc_dos_peek" [ ("address", `String "-1") ]))))
;;

(* A data file named in the inventory is not a program. It used to boot as a
   COM and run its bytes as instructions. *)
let test_a_single_file_must_be_a_program () =
  with_workspace (fun base_path ->
    install_program ~base_path "notes.txt" hello_com;
    install_program ~base_path "plain" hello_com;
    install_program ~base_path "real.com" hello_com;
    install_program ~base_path "UPPER.EXE" hello_com;
    List.iter
      (fun name ->
        refused_before_any_effect name (dispatch ~base_path "masc_dos_load"
          [ ("program", `String name); ("discard_previous_autosave", `Bool true) ]))
      [ "notes.txt"; "plain" ];
    check bool "no machine was installed by the refused names" true
      (match Dos_lane.screen () with Error Dos_lane.No_machine -> true | Ok _ | Error _ -> false);
    check bool "a .com loads" true (is_completed (load ~base_path "real.com"));
    (* The name decides what is a program; the bytes decide how it boots. *)
    check bool "an .EXE name is judged without case" true
      (is_completed (load ~base_path "UPPER.EXE")))
;;

(* Ask the catalog, not the facade. The gate that decides whether a tool call
   counts as a read looks the flag up in Tool_catalog. *)
let test_read_only_classification () =
  let read_only name =
    match Tool_catalog.registered_metadata name with
    | None -> fail (name ^ " registered no runtime metadata")
    | Some metadata ->
      (match metadata.Tool_catalog.readonly with
       | Some flag -> flag
       | None -> fail (name ^ " declares no readonly flag"))
  in
  check bool "screen reads" true (read_only "masc_dos_screen");
  check bool "meta reads" true (read_only "masc_dos_meta");
  check bool "inventory reads" true (read_only "masc_dos_inventory");
  check bool "peek reads" true (read_only "masc_dos_peek");
  check bool "load changes the machine" false (read_only "masc_dos_load");
  check bool "press changes the machine" false (read_only "masc_dos_press");
  check bool "click changes the machine" false (read_only "masc_dos_click");
  check bool "step changes the machine" false (read_only "masc_dos_step");
  check bool "save writes a slot" false (read_only "masc_dos_save");
  check bool "restore replaces the machine" false (read_only "masc_dos_restore")
;;

(* Disable IRQ delivery, wait for one key, poll an empty keyboard 65535 times
   without changing the screen, print N, then echo subsequent input. CLI
   makes the guest LOOP's instruction count independent of timer interrupts.
   The polls fill more than one screen reading, so one reading over a still
   screen comes before N: it admits the next key of a sequence, and a call
   must run on past it. *)
let delayed_prompt_com =
  "\xfa\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xb9\xff\xff\
   \xb4\x01\xcd\x16\xe2\xfa\xb2\x4e\xb4\x02\xcd\x21" ^ echo_com

let test_attached_input_can_run_past_a_settling_observation () =
  with_attached_workspace (fun base_path ->
    let who = "input-reader" in
    with_holder ~base_path Running who (fun () ->
      install_program ~base_path "delayed.com" delayed_prompt_com;
      let call name fields =
        let execution = keeper_call ~base_path who name (`Assoc fields) in
        match execution.disposition, execution.data with
        | Tool_result.Completed (), Some wire ->
            (match member "structuredContent" wire with
             | Some data -> data
             | None -> fail "attached worker omitted structured observation")
        | _ -> fail execution.raw_output
      in
      let number key data = Yojson.Safe.Util.(data |> member key |> to_int) in
      let screen data = Yojson.Safe.Util.(data |> member "screen_text" |> to_string) in
      let load () = call "masc_dos_load" ["program", `String "delayed.com"; "discard_previous_autosave", `Bool true] in
      ignore (load ());
      let ordinary = call "masc_dos_press" ["keys", `List [`String "a"]] in
      check bool "the default press settles" true
        (member "settled" ordinary = Some (`Bool true));
      check bool "and waits through the still screen for the delayed prompt" true
        (contains "N" (screen ordinary));
      let minimum = Dos_lane.rest_readings * Dos_lane.settle_chunk in
      let step n = call "masc_dos_step" ["steps", `Int n] in
      let short = step (minimum - 1) in
      check int "the partial reading still spends its steps" (minimum - 1)
        (number "steps_run" short);
      check bool "a short final reading cannot settle the screen" true
        (member "settled" short = Some (`Bool false));
      check bool "rest_readings full readings settle the same screen" true
        (member "settled" (step minimum) = Some (`Bool true));
      ignore (load ());
      let sequence = call "masc_dos_press" ["keys", `List [`String "a"; `String "b"]] in
      check int "both keys of a sequence land" 2 (number "keys_pressed" sequence);
      let b_at = match Dos_lane.ledger () with
        | [ (a : Dos_lane.entry); b ] -> b.at_step - a.at_step
        | _ -> fail "the sequence left other keys in the ledger"
      in
      check bool "the second key goes in before the first one's screen is at rest" true
        (b_at < Dos_lane.rest_readings * Dos_lane.settle_chunk);
      check bool "the call ends on the screen after the last key" true
        (contains "Nb" (screen sequence));
      (* The guest's delay takes three instructions per LOOP iteration.
         Four per iteration leaves room to print and return to the echo loop. *)
      let steps = 4 * 65535 in
      List.iter (fun (name, arguments, activity) ->
        let before = load () in
        let result = call name (("until_ready", `Bool false) :: ("steps", `Int steps) :: arguments) in
        check int "full allowance actually executes" steps (number "steps_run" result);
        check int "absolute execution clock matches the receipt" steps
          (number "steps" result - number "steps" before);
        check bool "full allowance does not report readiness" true
          (member "settled" result = Some (`Bool false));
        check bool "empty polling did not stop execution" true (number "input_requests" result > 0);
        check bool "the delayed guest output is now observed" true (contains "N" (screen result));
        check int "only the first key was injected" 1 (number "keys_pressed" result);
        check (list string) "the unsent suffix is absent from the ledger" ["a"]
          (List.map (fun (entry : Dos_lane.entry) -> entry.key_name) (Dos_lane.ledger ()));
        (match Dos_lane.recent_activity () with
         | (entry : Machine_action_feed.entry) :: _ ->
             check string "activity describes only delivered input" activity entry.action
         | [] -> fail "input activity was not recorded");
        check bool "the unsent suffix was not consumed by the guest" false
          (contains "b" (screen result));
        let after = call "masc_dos_step" ["steps", `Int 1000; "until_ready", `Bool false] in
        check bool "the unsent suffix was not left queued in the BIOS ring" false
          (contains "b" (screen after)))
        [ "masc_dos_press", ["keys", `List [`String "a"; `String "b"]], "press a"
        ; "masc_dos_press", ["keys", `List [`String "a"; `String "b"];
            "expected_program", `String "delayed.com"], "press a"
        ; "masc_dos_type", ["text", `String "ab"], "type 1 chars" ]))
;;

(* Halts until a timer tick, looks once at the keyboard, and takes a key when
   there is one. Its polls are further apart than two screen readings.

   org 0x100: sti / wait: hlt / mov ah,1 / int 16h / jz wait
              mov ah,0 / int 16h / jmp wait *)
let poll_per_tick_com = "\xfb\xf4\xb4\x01\xcd\x16\x74\xf9\xb4\x00\xcd\x16\xeb\xf3"

let test_a_program_that_polls_once_a_tick_settles () =
  with_workspace (fun base_path ->
    install_program ~base_path "tick.com" poll_per_tick_com;
    check bool "load succeeds" true (is_completed (load ~base_path "tick.com"));
    let result = dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "a" ]) ] in
    check bool "the press settles" true (bool_field "settled" result);
    check bool "before the call's ceiling" true
      (int_field "steps_run" result < Dos_lane.max_steps_per_call))
;;

(* A blocking BIOS read must retain its guest continuation. IRQ0 is masked
   here so an idle interval has no guest interrupt instructions to count. *)
let blocking_read_com =
  "\xfa\xb0\x01\xe6\x21\xb4\x00\xcd\x16\xb2\x58\xb4\x02\xcd\x21\xb8\x00\x4c\xcd\x21"

let test_attached_blocking_read_and_execution_clock () =
  with_attached_workspace (fun base_path ->
    let who = "blocking-reader" in
    with_holder ~base_path Running who (fun () ->
      install_program ~base_path "blocking.com" blocking_read_com;
      let call name fields =
        let execution = keeper_call ~base_path who name (`Assoc fields) in
        match execution.disposition, execution.data with
        | Tool_result.Completed (), Some wire ->
            (match member "structuredContent" wire with
             | Some data -> data
             | None -> fail "attached worker omitted structured observation")
        | _ -> fail execution.raw_output
      in
      let number key data = Yojson.Safe.Util.(data |> member key |> to_int) in
      let screen data = Yojson.Safe.Util.(data |> member "screen_text" |> to_string) in
      let loaded = call "masc_dos_load" ["program", `String "blocking.com"] in
      check bool "empty BIOS read cannot reach exit" true
        (member "exited" loaded = Some (`Bool false));
      check bool "empty BIOS read cannot print its following marker" false
        (contains "X" (screen loaded));
      let budget = 1_000 in
      let waited = call "masc_dos_step"
        ["steps", `Int budget; "until_ready", `Bool false] in
      check int "idle time consumes the bounded execution budget" budget
        (number "steps_run" waited);
      check int "idle time preserves the input ledger clock" budget
        (number "steps" waited - number "steps" loaded);
      check int "idle time is not guest instructions" 0
        (number "instructions_run" waited);
      check bool "idle clocks advance" true (number "elapsed_cycles" waited > 0);
      check bool "no-key execution still cannot print the marker" false
        (contains "X" (screen waited));
      ignore (call "masc_dos_save" ["slot", `String "blocking-input"]);
      let complete () =
        let result = call "masc_dos_press"
          ["keys", `List [`String "a"; `String "b"];
           "steps", `Int budget; "until_ready", `Bool false] in
        check int "one supplied key completes the blocking read" 1
          (number "keys_pressed" result);
        check bool "guest instructions resume" true
          (number "instructions_run" result > 0);
        check bool "the marker is reached after input" true
          (contains "X" (screen result));
        check bool "the guest exits after the completed read" true
          (member "exited" result = Some (`Bool true));
        check (list string) "the unused suffix never enters the ledger" ["a"]
          (List.map (fun (entry : Dos_lane.entry) -> entry.key_name) (Dos_lane.ledger ()))
      in
      complete ();
      ignore (call "masc_dos_restore" ["slot", `String "blocking-input"]);
      complete ()))
;;

(* A refusal is a failure that provably changed nothing, so a Keeper turn that
   called the tool reads it and goes on. Without that declaration a bad slot
   name read as effect-outcome-unknown and ended the turn (msx-retro-mania,
   2026-10-14, masc_dos_save). *)
let test_refusals_declare_no_effect () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let refused name result =
      match result with
      | Tool_result.Failed { Tool_result.class_ = Tool_result.Workflow_rejection;
                             effect_disposition = Tool_result.Proven_pre_effect; _ } -> ()
      | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
        fail (name ^ " is not a refusal that declares no effect")
    in
    refused "a slot name with a dot" (save_as ~base_path "no.dots");
    refused "an empty-looking path slot" (save_as ~base_path "a/b");
    refused "a slot never saved" (restore_as ~base_path "never");
    refused "a key the machine has no key for"
      (dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "no-such-key" ]) ]))
;;

let test_activity_refusal_is_proven_pre_effect () =
  with_workspace @@ fun base_path ->
  List.iter (fun activity ->
    Dos_lane.install_activity_observer (Some (fun () -> activity));
    List.iter (fun (name, args) ->
      let result = dispatch ~base_path name args in
      check bool "activity refusal took no requested machine effect" true
        (match result with
         | Tool_result.Failed { effect_disposition=Tool_result.Proven_pre_effect;
             class_=Tool_result.Workflow_rejection; _ } -> true
         | _ -> false))
      ["masc_dos_step", ["steps", `Int 1];
       "masc_dos_press", ["keys", `List [`String "space"]]];
    List.iter (fun name ->
      check bool "inventory inspection remains available" true
        (is_completed (dispatch ~base_path name [])))
      ["masc_dos_load"; "masc_dos_inventory"; "masc_dos_restore"])
    [Machine_configuration.Disabled; Unobserved]
;;

let test_prepared_load_rejects_changed_save_snapshot () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let prepared = match Dos_lane.prepare_load
        ~ledger_dir:(Dos_tools.dos_dir ~base_path)
        ~saves_dir:(Dos_tools.saves_dir ~base_path "echo.com")
        ~checkpoint_dir:(checkpoints_dir ~base_path)
        ~previous_autosave:Dos_lane.Discard_previous_autosave ~program_name:"echo.com" ~program_bytes:echo_com ~files:[] with
      | Ok value -> value | Error error -> fail (Dos_lane.error_to_string error) in
    ignore (dispatch ~base_path "masc_dos_step" ["steps", `Int 1; "until_ready", `Bool false]);
    let before = mark () in
    (match Dos_lane.commit_load ~who:"dos-test" prepared ~announce:ignore with
     | Error (Dos_lane.Invalid_request _) -> ()
     | Error error -> fail (Dos_lane.error_to_string error)
     | Ok _ -> fail "a changed save snapshot was installed");
    check int "refused preparation leaves current screen unchanged" before.count (mark ()).count)
;;

let suites =
  [ ( "machine"
    , [ test_case "no machine" `Quick test_no_machine
      ; test_case "a step lasts the frames it says" `Quick test_a_step_lasts_the_frames_it_says
      ; test_case "click no machine" `Quick test_click_without_a_machine_is_refused
      ; test_case "load" `Quick test_load_runs_to_the_first_key_request
      ; test_case "text page trim" `Quick test_trim_text_page_drops_only_padding
      ; test_case "screen text without padding" `Quick
            test_screen_text_is_the_text_page_without_padding
      ; test_case "blank text page" `Quick test_a_blank_text_page_comes_back_empty
      ; test_case "load and screen name the core" `Quick
            test_load_and_screen_name_the_core
      ; test_case "meta names the core without a machine" `Quick
            test_meta_names_the_core_without_a_machine
      ; test_case "linked core is the pinned one" `Quick
            test_the_linked_core_is_the_pinned_one
      ; test_case "press" `Quick test_press_reaches_the_guest_and_the_ledger
      ; test_case "one screen is encoded once" `Quick test_one_screen_is_encoded_once
      ; test_case "type line endings" `Quick test_type_treats_line_endings_as_enter
      ; test_case "click reaches the guest" `Quick
            test_click_reaches_the_guest_and_the_ledger
      ; test_case "one ceiling" `Quick test_a_sequence_spends_one_ceiling_not_one_per_key
      ; test_case "attached input runs past a settling observation" `Quick
            test_attached_input_can_run_past_a_settling_observation
      ; test_case "a program that polls once a tick settles" `Quick
            test_a_program_that_polls_once_a_tick_settles
      ; test_case "attached blocking read and execution clock" `Quick
            test_attached_blocking_read_and_execution_clock
      ; test_case "sequence length" `Quick test_a_sequence_has_a_length
      ; test_case "a fault while booting is a load" `Quick
            test_a_fault_while_booting_is_a_load
      ; test_case "a clean boot says so" `Quick test_a_clean_boot_says_so
      ; test_case "a fault keeps the steps that ran" `Quick
            test_a_fault_keeps_the_steps_that_ran
      ; test_case "unknown key" `Quick test_unknown_key_is_refused
      ; test_case "a held key stays down between calls" `Quick
          test_a_key_stays_down_from_one_call_to_the_next
      ; test_case "pass and departure at a periodic save" `Quick test_handoff_after_a_periodic_save_releases_the_key
      ; test_case "a viewer releases only its own hold" `Quick test_a_viewer_ends_only_its_hold
      ; test_case "another call lets a held key go" `Quick test_any_other_call_lets_a_held_key_go
      ; test_case "a held key goes up before it is typed" `Quick
          test_a_held_key_goes_up_before_it_is_typed
      ; test_case "keys together or in turn" `Quick test_keys_go_down_together_or_in_turn
      ; test_case "a timed press that cannot be" `Quick test_a_timed_press_that_cannot_be_is_refused
      ; test_case "a timed press gives a character" `Quick
          test_a_program_that_waits_for_characters_takes_a_timed_press
      ; test_case "step cap" `Quick test_step_cap
      ; test_case "peek" `Quick test_peek_reads_the_text_page
      ; test_case "read-only" `Quick test_read_only_classification
      ; test_case "prepared load detects concurrent guest changes" `Quick test_prepared_load_rejects_changed_save_snapshot
      ; test_case "refusals declare no effect" `Quick test_refusals_declare_no_effect
      ; test_case "peek refuses before looking for a machine" `Quick
            test_peek_refuses_before_looking_for_a_machine
      ; test_case "a single file must be a program" `Quick test_a_single_file_must_be_a_program
      ; test_case "activity refusal is proven pre-effect" `Quick test_activity_refusal_is_proven_pre_effect
      ] )
  ]
