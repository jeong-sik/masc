(* The worker as the host calls it, on a Mac that is played. The tests look at what reached the app, at which
   elements and pictures the Keeper gets, and at what the answer says to a program. *)

open Mac_apps.Mac_port
open Played_mac
module Worker = Mac_apps_worker.Worker
module Context = Lane_addon_call_context
module S = Mcp_protocol.Mcp_types

let check = Alcotest.check
let bool = Alcotest.bool
let int = Alcotest.int
let string = Alcotest.string
let list = Alcotest.list
let option = Alcotest.option
let case name test = Alcotest.test_case name `Quick test

let largest = { Mac_apps_worker.View.edge = 1568; patches = 1568 }
let limits = { Worker.picture = largest; longest_run = 120.; max_reply_bytes = 1_000_000 }

(* -- What comes back. -- *)

type answer = { words : string; pictures : string list; run : Yojson.Safe.t; refused : bool; whole : S.tool_result }

let answer (result : S.tool_result) =
  let words = List.filter_map (function S.TextContent { text; _ } -> Some text | _ -> None) result.content in
  let pictures =
    List.filter_map (function S.ImageContent { data; _ } -> Some (Base64.decode_exn data) | _ -> None) result.content in
  { words = String.concat "\n" words; pictures; run = Option.value result.structured_content ~default:`Null;
    refused = result.is_error = Some true; whole = result }

let has text part = String_util.contains_substring text part
let last them = List.nth them (List.length them - 1)

(* In a list. What a step did can name an element, too. *)
let find_line { words; _ } called =
  List.find_opt (fun line -> String.starts_with ~prefix:"[" line && has line ("] " ^ called))
    (List.map String.trim (String.split_on_char '\n' words))

let line_of answer called = match find_line answer called with
  | Some line -> line
  | None -> Alcotest.failf "no line has %s in:\n%s" called answer.words

let tells answer called = Option.is_some (find_line answer called)
let number_of answer called = Scanf.sscanf (line_of answer called) "[%d]" Fun.id

let after text part =
  let rec from at =
    if at + String.length part > String.length text then Alcotest.failf "there is no %S in %S" part text
    else if String.sub text at (String.length part) = part then at + String.length part
    else from (at + 1) in
  let start = from 0 in
  String.sub text start (String.length text - start)

(* Where a list says that an element is. *)
let place_of answer called = Scanf.sscanf (after (line_of answer called) " at ") "%f,%f" (fun x y -> x, y)

let member = Yojson.Safe.Util.member
let marks picture = List.map Yojson.Safe.Util.to_int (Yojson.Safe.Util.to_list (member "clicks" picture))
let rows key { run; _ } = Yojson.Safe.Util.to_list (member key run)
let failed_at { run; _ } = match run with
  | `Assoc _ -> (match member "failure" run with `Null -> None | failure -> Yojson.Safe.Util.to_int_option (member "index" failure))
  | _ -> None

let went_well answer =
  check (option int) ("every step is done: " ^ answer.words) None (failed_at answer);
  check bool "it is no error" false answer.refused

let stops_at step answer =
  check (option int) ("a step fails: " ^ answer.words) (Some step) (failed_at answer);
  check int "those before it are done" step (List.length (rows "completed" answer));
  check bool "what is done is no error" false answer.refused

(* -- What goes in. -- *)

let step kind more : Yojson.Safe.t = `Assoc (("kind", `String kind) :: more)
let on number = "element", `Int number
let there (x, y) = [ "x", `Float x; "y", `Float y ]
let texts them = `List (List.map (fun it -> `String it) them)
let click ?(more = []) where = step "click" (where @ more)
let write text = step "keyboard.type" [ "text", `String text ]
let press key = step "keyboard.press" [ "key", `String key ]
let wait milliseconds = step "waitForTimeout" [ "milliseconds", `Int milliseconds ]
let choose ?from path = step "menu" (("path", texts path) :: Option.to_list (Option.map on from))
let screenshot = step "screenshot" []
let area x y width height = "region", `Assoc [ "x", `Int x; "y", `Int y; "width", `Int width; "height", `Int height ]

(* -- Notes, behind a terminal that somebody works in. -- *)

let behind = In_the_back { pid = 10; window = 1 }
let still = { x = 5.; y = 5. }

module Scene () = struct
  module Mac = Played_mac.Make ()
  module Work = Worker.Make (Mac)

  let start ?(limits = limits) () = Work.create limits Mac.clock
  let worker = start ()

  (* The program does so as long as a run goes on. *)
  let rec keep_looking_at_their_hands () =
    Work.look_at_their_hands worker;
    Mac.after Mac_apps_worker.Hands.glance keep_looking_at_their_hands

  let by ?(worker = worker) principal tool arguments =
    answer (Work.answer worker Context.tool_name (Some (Context.to_json ~tool ~arguments:(`Assoc arguments) ~principal)))

  let call ?worker ?(keeper = "ada") tool arguments = by ?worker (Keeper keeper) tool arguments
  let look ?worker ?keeper ?(more = []) window = call ?worker ?keeper "mac_look" (("window", `Int window) :: more)

  let run ?worker ?keeper ?(front = false) ?(window = Some 1) steps =
    call ?worker ?keeper "mac_run"
      (Option.to_list (Option.map (fun window -> "window", `Int window) window)
       @ (if front then [ "front", `Bool true ] else []) @ [ "steps", `List steps ])

  (* By the clock of this Mac. *)
  let time_of steps =
    let began = !Mac.time in
    went_well (run steps);
    !Mac.time -. began

  let stands_for ?(keeper = "ada") ?(window = Some 1) steps =
    let arguments = `Assoc (Option.to_list (Option.map (fun window -> "window", `Int window) window)
                            @ [ "steps", `List steps ]) in
    let told =
      Work.answer worker Context.explain_tool
        (Some (Context.to_json ~tool:"mac_run" ~arguments ~principal:(Keeper keeper))) in
    match told.structured_content with
    | Some words when told.is_error <> Some true -> Context.explained_of_json words
    | Some _ | None -> Error (answer told).words

  let pressed : string list ref = ref []
  let note it () = pressed := !pressed @ [ it ]; Ok ()

  let button ?(by_app = true) ?does name place =
    let does = Option.value does ~default:(note name) in
    element "AXButton" (("AXTitle", Text name) :: ("AXEnabled", Flag true) :: place)
      ~does:(if by_app then [ "AXPress", does ] else [])

  let label text place = element "AXStaticText" (("AXValue", Text text) :: place)

  let field ?(takes_text = true) held place =
    let length = String.length held in
    element "AXTextArea" (("AXValue", Text held) :: ("AXNumberOfCharacters", Number (Float.of_int length))
                          :: ("AXSelectedTextRange", Span (length, 0)) :: place)
      ~takes:(if takes_text then [ "AXSelectedText"; "AXSelectedTextRange"; "AXFocused" ] else [ "AXFocused" ])

  let terminal = Mac.new_app ~pid:7 "Terminal"
  let (_ : element) = Mac.window terminal ~number:70 ~title:"zsh" { left = 0.; top = 0.; wide = 90.; high = 90. } []
  let notes = Mac.new_app ~pid:10 ~bundle:"com.example.notes" "Notes"
  let new_note = button "New" (at 110. 210. 60. 24.)
  let body = field "Slow bread" (at 110. 250. 600. 500.)
  let frame = { left = 100.; top = 200.; wide = 800.; high = 600. }
  let window = Mac.window notes ~number:1 ~title:"Bread" frame [ new_note; label "3 notes" (at 200. 210. 80. 20.); body ]

  let mail = Mac.new_app ~pid:20 "Mail"
  let open_mail () = let (_ : element) = Mac.window mail ~number:200 ~title:"Inbox" frame [] in ()

  let pointer () =
    List.filter_map (function
        | Mouse { towards; motion; on_screen; in_window; clicks; held } -> Some (towards, motion, on_screen, in_window, clicks, held)
        | Wheel _ | Key _ -> None) (Mac.input ())
  let keys () =
    List.filter_map (function Key { text; code; held; towards } -> Some (towards, code, text, held) | _ -> None) (Mac.input ())
  let nothing_is_sent () = check int "nothing reaches an app" 0 (List.length (Mac.input ()) + List.length !pressed)

  (* Of what looks different at any other time. *)
  let moving () = Char.chr (Float.to_int (!Mac.time *. 1000.) mod 200)
  let on_top () = (List.hd (Mac.windows ~on_screen_only:true)).number
end

let held it = match get it "AXValue" with Text text -> text | _ -> ""
let for_a_password field = set field "AXSubrole" (Text "AXSecureTextField"); field

(* -- Looking. -- *)

let drawn picture =
  Scanf.sscanf picture "picture %d of window %d, %fx%f from %f,%f as %dx%d"
    (fun drawing window wide high _ _ width height -> drawing, window, (wide, high), (width, height))

let sizes = [ 800., 600.; 3000., 2000.; 2000., 300.; 120., 60. ]

(* The place that a list or a picture gives is the one that a step takes, however large the window is. *)
let a_place_in_a_list_is_the_place_that_is_clicked () =
  List.iter (fun (wide, high) ->
      let module S = Scene () in
      let left = 40. and top = 30. in
      let thing = { left = left +. (wide *. 0.7); top = top +. (high *. 0.6); wide = 12.; high = 9. } in
      let place = at thing.left thing.top thing.wide thing.high in
      let (_ : element) =
        S.Mac.window S.notes ~number:2 ~title:"Map" { left; top; wide; high } [ S.button ~by_app:false "Here" place ] in
      let told = S.look 2 in
      went_well (S.run ~window:(Some 2) [ click (there (place_of told "button \"Here\"")) ]);
      match S.pointer () with
      | (_, _, on_screen, in_window, _, _) :: _ ->
        check bool "it is on the element" true (holds thing on_screen);
        check bool "and in the window it is there, too" true
          (holds thing { x = in_window.x +. left; y = in_window.y +. top })
      | [] -> Alcotest.fail "nothing is clicked") sizes

let a_picture_is_as_large_as_a_model_takes_it () =
  List.iter (fun (wide, high) ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Map" { left = 0.; top = 0.; wide; high } [] in
      let _, window, whole, (width, height) = drawn (List.hd (S.look 2).pictures) in
      let squares length = (length + 27) / 28 in
      check int "of this window" 2 window;
      check (Alcotest.pair (Alcotest.float 1.) (Alcotest.float 1.)) "all of it, but for a part of a pixel" (wide, high) whole;
      check bool "no side is too long" true (max width height <= 1568);
      check bool "nor has it too many squares" true (squares width * squares height <= 1568)) sizes;
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Ask" { left = 0.; top = 0.; wide = 120.; high = 60. } [] in
  let _, _, _, (width, height) = drawn (List.hd (S.look 2).pictures) in
  check bool "a small window is large enough to read" true (min width height >= 200)

let a_part_is_as_sharp_as_the_screen () =
  let module S = Scene () in
  let told = S.look 1 ~more:[ area 0 0 100 50 ] in
  let _, _, part, size = drawn (List.hd told.pictures) in
  check (Alcotest.pair (Alcotest.float 0.) (Alcotest.float 0.)) "of this part" (100., 50.) part;
  check bool "with more than a pixel for a point" true (fst size > 100 && snd size > 50);
  check bool "it tells what is there" true (tells told "button \"New\"");
  check bool "and nothing of the rest" false (has told.words "Slow bread")

(* An answer says how to call for what has no room in it. *)
let a_long_text_can_be_read_to_its_end () =
  let module S = Scene () in
  let whole = String.concat "\n" (List.init 2_000 (Printf.sprintf "%d번째 줄입니다")) in
  set S.body "AXValue" (Text whole);
  let number = number_of (S.look 1) "text area" in
  let is_next line = has line "mac_look {" in
  let rec read so_far arguments =
    let lines = String.split_on_char '\n' (S.call "mac_look" arguments).words in
    let next = List.find_opt is_next lines in
    let rec text = function
      | line :: more when String.starts_with ~prefix:"Its text" line -> List.filter (fun line -> not (is_next line)) more
      | _ :: more -> text more
      | [] -> Alcotest.fail "there is no text" in
    let so_far = so_far ^ String.concat "\n" (text lines) in
    match Option.map (fun line -> Yojson.Safe.from_string ("{" ^ after line "mac_look {")) next with
    | Some (`Assoc arguments) -> read so_far arguments
    | Some _ | None -> so_far in
  check string "nothing is missing" whole (read "" [ "window", `Int 1; on number ]);
  let name = "Let it rise " ^ String.concat " " (List.init 100 string_of_int) in
  set S.body "AXTitle" (Text name);
  check string "and nothing of a long name either" (name ^ "\n" ^ whole) (read "" [ "window", `Int 1; on number ]);
  add S.window (S.button name (at 720. 300. 100. 100.));
  let told = S.look 1 in
  check bool "a list cuts a long name" false (has told.words name);
  check bool "and one element has all of it" true
    (has (S.look 1 ~more:[ on (number_of told "button \"Let it rise") ]).words name)

let windows_have_the_numbers_that_the_tools_take () =
  let module S = Scene () in
  let (_ : element) =
    S.Mac.window S.notes ~number:2 ~title:"Recipes" ~on_screen:false { S.frame with left = 300. } [] in
  let told = S.call "mac_windows" [ "app", `String "com.example.notes" ] in
  check (list bool) "its windows, and no other" [ true; true; false ]
    (List.map (has told.words) [ "1 \"Bread\""; "2 \"Recipes\""; "70 \"zsh\"" ]);
  check bool "all of them" true (has (S.call "mac_windows" []).words "70 \"zsh\"");
  let _, window, _, _ = drawn (List.hd (S.call "mac_look" [ "app", `String "notes" ]).pictures) in
  check int "an app stands for the window that it has in front" 1 window

(* macOS does not list its window there. *)
let an_app_that_fills_the_screen_is_used_from_another_one () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ S.button "Reply" (at 110. 210. 60. 24.) ] in
  S.Mac.goes_to_another_space 200;
  let told = S.look 200 in
  went_well (S.run ~window:(Some 200) [ click [ on (number_of told "button \"Reply\"") ] ]);
  check (list string) "it is pressed where it is" [ "Reply" ] !S.pressed

(* macOS lists one window of an app there: the one that the app works in. *)
let each_window_in_another_space_has_its_turn () =
  List.iter (fun elsewhere ->
      let module S = Scene () in
      let archive = S.button "Archive" (at 110. 210. 60. 24.) in
      let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ archive ] in
      let (_ : element) = S.Mac.window S.mail ~number:201 ~title:"Drafts" { S.frame with left = 1_000. } [] in
      List.iter S.Mac.goes_to_another_space elsewhere;
      went_well (S.run ~window:(Some 200) [ wait 1 ]);
      check bool "a run in it is enough for its elements" true (tells (S.look 200) "button \"Archive\"");
      let click_in front number =
        let ran = S.run ~front ~window:(Some number) [ click (there (10., 10.)) ] in
        went_well ran;
        check bool "that is in no doubt" true (member "doubt" (List.hd (rows "completed" ran)) = `Null);
        check int "the person has their app" 7 !S.Mac.front in
      List.iter (click_in false) [ 201; 200; 201 ];
      List.iter (click_in true) [ 200; 201; 200 ];
      let down (_, motion, on_screen, _, _, _) = if motion = Down Left then Some on_screen.x else None in
      check (list (Alcotest.float 0.)) "each click comes to its window" [ 1_010.; 110.; 1_010.; 110.; 1_010.; 110. ]
        (List.filter_map down (S.pointer ())))
    [ [ 200; 201 ]; [ 200 ] ]

(* One that is built with Electron begins to tell of its page two seconds after it was asked to for the last time.
   Chrome goes by what a screen reader does, and says all the same that it has no such thing. Both are busy when they
   are asked first. *)
let an_app_made_of_web_pages_tells_of_them () =
  List.iter (fun (question, answer, is_here) ->
      let module S = Scene () in
      let chat = S.Mac.new_app ~pid:30 "Chat" in
      let tabs = element "AXGroup" [ "ChromeAXNodeId", Text "1" ] in
      let window = S.Mac.window chat ~number:3 ~title:"Chat" { S.frame with left = 1_000. } [ tabs ] in
      let page = element "AXWebArea" (("AXTitle", Text "Chat") :: at 1_000. 200. 800. 600.) in
      add page (S.button "Send" (at 1_300. 210. 60. 20.));
      chat.itself.takes <- [ question ];
      if not is_here then S.Mac.goes_to_another_space 3;
      let asked = ref 0 in
      S.Mac.on_write := (fun _ _ ->
          incr asked;
          let this = !asked in
          if this = 1 then Error No_answer
          else begin
            S.Mac.after 2. (fun () -> if !asked = this then add window page);
            answer
          end);
      check bool "it has not heard" false (tells (S.look 3) "button \"Send\"");
      let told = S.look 3 in
      went_well (S.run ~window:(Some 3) [ click [ on (number_of told "button \"Send\"") ] ]);
      check (list string) "what is in the page can be used" [ "Send" ] !S.pressed)
    [ "AXManualAccessibility", Ok (), true; "AXEnhancedUserInterface", Error Not_offered, true;
      "AXEnhancedUserInterface", Error Not_offered, false ]

(* A thread that comes here first stands still until it may go on. *)
type gate = { stand : unit -> unit; until_somebody_stands : unit -> unit; go_on : unit -> unit }

let gate () =
  let arrived = Semaphore.Binary.make false and opens = Semaphore.Binary.make false and passed = ref false in
  { stand = (fun () ->
        if not !passed then begin
          passed := true;
          Semaphore.Binary.release arrived;
          Semaphore.Binary.acquire opens
        end);
    until_somebody_stands = (fun () -> Semaphore.Binary.acquire arrived);
    go_on = (fun () -> Semaphore.Binary.release opens) }

let rec comes_true ?(left = 500) it = !it || (left > 0 && (Thread.delay 0.01; comes_true ~left:(left - 1) it))

let an_app_that_hangs_holds_up_nobody_elsewhere () =
  let module S = Scene () in
  let chat = S.Mac.new_app ~pid:30 "Chat" in
  let (_ : element) = S.Mac.window chat ~number:3 ~title:"Chat" S.frame [] in
  chat.itself.takes <- [ "AXManualAccessibility" ];
  let gate = gate () in
  S.Mac.on_write := (fun _ _ -> gate.stand (); Error No_answer);
  let look ~keeper window seen = Thread.create (fun () -> went_well (S.look ~keeper window); seen := true) () in
  let ada = look ~keeper:"ada" 3 (ref false) in
  gate.until_somebody_stands ();
  let seen = ref false in
  let bob = look ~keeper:"bob" 1 seen in
  let is_seen = comes_true seen in
  gate.go_on ();
  List.iter Thread.join [ ada; bob ];
  check bool "another app is seen in the meantime" true is_seen

(* As when it opens something that takes it seconds to lay out. *)
let an_app_that_is_busy_is_waited_for () =
  let module S = Scene () in
  let is_busy_for seconds = S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. seconds) in
  is_busy_for 5.;
  let told = S.look 1 in
  check bool "a look has the elements" true (tells told "button \"New\"");
  S.new_note.does <- [ "AXPress", (fun () ->
      is_busy_for 5.;
      S.Mac.after 5.1 (fun () -> S.Mac.drawing := 1; add S.window (S.label "Baked" (at 700. 250. 60. 20.)));
      Ok ()) ];
  let ran = S.run [ click [ on (number_of told "button \"New\"") ] ] in
  went_well ran;
  check bool "and so has the end of a run" true (tells ran "static text \"Baked\"");
  let drawing, _, _, _ = drawn (last ran.pictures) in
  check int "and its picture shows them" 1 drawing;
  is_busy_for infinity;
  let began = !S.Mac.time in
  check bool "there are none of one that hangs" false (tells (S.look 1) "button \"New\"");
  check bool "and nobody waits for it for long" true (!S.Mac.time -. began < 15.)

let another_app_that_comes_up_meanwhile_goes_back () =
  let module S = Scene () in
  S.open_mail ();
  let comes = ref 0. and goes = ref infinity in
  S.Mac.on_front := (fun pid -> (if pid = S.mail.pid then comes else goes) := !S.Mac.time);
  S.new_note.does <- [ "AXPress", (fun () ->
      S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. 6.);
      S.Mac.after 1. (fun () -> S.Mac.bring_up S.mail.pid);
      Ok ()) ];
  went_well (S.run [ click [ on (number_of (S.look 1) "button \"New\"") ] ]);
  check bool "the person does not have to wait for the busy one" true (!goes -. !comes < 3.)

(* -- Pressing. -- *)

let an_app_presses_its_own_elements () =
  let module S = Scene () in
  let told = S.look 1 in
  went_well (S.run [ click [ on (number_of told "button \"New\"") ] ]);
  check (list string) "the app is asked" [ "New" ] !S.pressed;
  check int "no pointer comes" 0 (List.length (S.pointer ()));
  check int "what was in front still is" 7 !S.Mac.front

let what_an_app_cannot_press_gets_the_pointer () =
  let module S = Scene () in
  add S.window (S.button ~by_app:false "Old" (at 300. 210. 60. 20.));
  let told = S.look 1 in
  let old = on (number_of told "button \"Old\"") in
  went_well (S.run [ click [ old ] ~more:[ "count", `Int 2; "modifiers", texts [ "Shift" ] ] ]);
  let moves = List.map (fun (towards, motion, _, _, clicks, held) -> towards, motion, clicks, held) (S.pointer ()) in
  check bool "two presses in the window behind" true
    (moves = [ behind, Down Left, 1, [ Shift ]; behind, Up Left, 1, [ Shift ]; behind, Down Left, 2, [ Shift ];
               behind, Up Left, 2, [ Shift ] ]);
  check bool "the cursor stays where it is" true (!S.Mac.pointer = still)

(* A button of a tool bar asks the window with the keyboard who does its work, and nobody answers in the back. *)
let an_app_in_the_back_does_what_it_does_in_front () =
  let module S = Scene () in
  let share = S.button "Share" (at 300. 210. 60. 20.) in
  share.does <- [ "AXPress", (fun () -> if S.notes.active && S.notes.key then S.note "Share" () else Ok ()) ];
  add S.window share;
  went_well (S.run [ click [ on (number_of (S.look 1) "button \"Share\"") ] ]);
  check (list string) "it shares" [ "Share" ] !S.pressed;
  check int "what was in front still is" 7 !S.Mac.front;
  S.notes.hears <- false;
  S.notes.active <- false;
  let ran = S.run [ click (there (10., 10.)) ] in
  check bool "one that minds nothing of it is in doubt" true (member "doubt" (List.hd (rows "completed" ran)) <> `Null)

(* What is in the Dock or hidden cannot have the keyboard. *)
let an_app_in_another_space_does_what_it_does_in_front () =
  List.iter (fun (where, goes_there, pressed) ->
      let module S = Scene () in
      let share = S.button "Share" (at 110. 210. 60. 24.) in
      share.does <- [ "AXPress", (fun () -> if S.mail.active && S.mail.key then S.note "Share" () else Ok ()) ];
      let window = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ share ] in
      S.Mac.goes_to_another_space 200;
      goes_there S.mail.itself window;
      went_well (S.run ~window:(Some 200) [ click [ on (number_of (S.look 200) "button \"Share\"") ] ]);
      check (list string) where pressed !S.pressed;
      check int "what is in front stays there" 7 !S.Mac.front)
    [ "in a space of its own", (fun _ _ -> ()), [ "Share" ];
      "in the Dock", (fun _ window -> set window "AXMinimized" (Flag true)), [];
      "with its app hidden", (fun app _ -> set app "AXHidden" (Flag true)), [] ]

(* The tool bar of Safari is off there until its app takes itself for the one in front. A panel for saving has its button
   off as long as it does not show. *)
let what_is_off_in_another_space_can_come_on () =
  let module S = Scene () in
  let share = S.button "Share" (at 110. 210. 60. 24.) and save = S.button "Save" (at 210. 210. 60. 24.) in
  let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ share; save ] in
  S.Mac.goes_to_another_space 200;
  let shows () = List.mem 200 (List.map (fun (window : window) -> window.number) (S.Mac.windows ~on_screen_only:true)) in
  S.Mac.on_sleep := (fun () ->
      set share "AXEnabled" (Flag S.mail.active);
      set save "AXEnabled" (Flag (shows ())));
  S.Mac.sleep 1.;
  let told = S.look 200 in
  let press ?front called =
    S.run ?front ~window:(Some 200) [ click [ on (number_of told ("button \"" ^ called ^ "\"")) ] ] in
  went_well (press "Share");
  stops_at 0 (press "Save");
  check (list string) "only what comes on is pressed" [ "Share" ] !S.pressed;
  went_well (press ~front:true "Save");
  check bool "front does the rest" false (List.is_empty (S.pointer ()))

(* The app says that it uses the window there, and nothing of the popover. *)
let a_popover_in_another_space_is_pressed () =
  let module S = Scene () in
  let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [] in
  let later = S.button "Later" (at 310. 310. 60. 20.) in
  let place = { left = 300.; top = 300.; wide = 150.; high = 90. } in
  add inbox (S.Mac.window S.mail ~number:201 ~role:"AXPopover" place [ later ]);
  List.iter S.Mac.goes_to_another_space [ 200; 201 ];
  let told = S.look 200 in
  let ran = S.run ~window:(Some 200) [ click [ on (number_of told "button \"Later\"") ] ] in
  went_well ran;
  check (list string) "its button does its work" [ "Later" ] !S.pressed;
  check bool "and that is in no doubt" true (member "doubt" (List.hd (rows "completed" ran)) = `Null);
  went_well (S.run ~window:(Some 200) [ click (there (place_of told "button \"Later\"")) ]);
  let popover = In_the_back { pid = S.mail.pid; window = 201 } in
  check (list bool) "a press at its place goes to the popover, and not below it" [ true; true ]
    (List.map (fun (towards, _, _, _, _, _) -> towards = popover) (S.pointer ()))

let an_app_is_in_the_back_again_after_a_while () =
  let module S = Scene () in
  let go_on seconds = S.Mac.sleep seconds; S.Work.look_after S.worker in
  let press () = went_well (S.run [ click (there (10., 10.)) ]) in
  press ();
  go_on 30.;
  check bool "what a run has opened is still there for the next one" true S.notes.active;
  press ();
  go_on 45.;
  check bool "counted from the last one" true S.notes.active;
  go_on 45.;
  check bool "nobody goes on" false S.notes.active;
  press ();
  check int "a later run is heard, too" 6 (List.length (S.pointer ()));
  S.Mac.bring_up 10;
  go_on 100.;
  check bool "one that somebody works in stays as it is" true S.notes.active;
  S.Mac.bring_up 7;
  press ();
  S.Work.stop S.worker;
  check bool "none is left when the worker ends" false S.notes.active

(* A run leaves the keyboard in its own window, and somebody sees the one that lies over it. *)
type way_to_the_app = By_the_switcher | By_opening_it | When_it_is_in_the_back_again

let whoever_comes_to_the_app_of_a_run_types_where_they_look () =
  List.iter (fun (way, during_the_run) ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      let they_come () =
        S.Mac.by_hand ();
        S.Mac.bring_up ~its_windows_come:(way <> By_opening_it) S.notes.pid in
      if during_the_run then S.Mac.after 2. they_come;
      let press = click (there (10., 10.)) in
      went_well (S.run [ press; wait 4_000; press ]);
      check int "each press has reached the window of the run" 4 (List.length (S.pointer ()));
      if not during_the_run then begin
        check (option int) "which has the keyboard" (Some 1) S.notes.main;
        if way = When_it_is_in_the_back_again then begin
          S.Mac.sleep 100.;
          S.Work.look_after S.worker
        end;
        they_come ();
        S.Work.look_after S.worker
      end;
      check (option int) "it is in the window on top" (Some 2) S.notes.main;
      check int "which lies over those of other apps" 2 (S.on_top ()))
    [ By_the_switcher, false; By_opening_it, false; When_it_is_in_the_back_again, false; By_the_switcher, true;
      By_opening_it, true ]

(* Nobody can tell at first which window has the keyboard, or which one they see. *)
type what_takes_its_time = Its_answer | The_way_to_its_space

let whoever_comes_to_a_busy_app_types_where_they_look_later () =
  List.iter (fun takes ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      went_well (S.run [ click (there (10., 10.)) ]);
      let seconds = 5. in
      (match takes with
       | Its_answer -> S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. seconds)
       | The_way_to_its_space ->
         List.iter S.Mac.goes_to_another_space [ 1; 2 ];
         S.Mac.follows_apps := false;
         S.Mac.after seconds S.Mac.turn_to_the_other_space);
      S.Mac.bring_up S.notes.pid;
      S.Work.look_after S.worker;
      check (option int) "it is where the run has left it" (Some 1) S.notes.main;
      S.Mac.sleep seconds;
      S.Work.look_after S.worker;
      check (option int) "and then in the window on top" (Some 2) S.notes.main)
    [ Its_answer; The_way_to_its_space ]

(* On macOS 26 the press that gives the keyboard to another window brings that one up. *)
let an_app_that_nobody_goes_on_in_stays_below_the_others () =
  List.iter (fun is_macos_26 ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      went_well (S.run [ click (there (10., 10.)) ]);
      S.Mac.sleep 100.;
      S.Work.look_after S.worker;
      check bool "it is in the back again" false S.notes.active;
      check int "under the window that somebody works in" 70 (S.on_top ())) [ false; true ]

(* Finder is in front there. Its windows lie under those of the app before, and none of them has the keyboard. *)
let no_window_comes_up_for_somebody_at_the_desktop () =
  List.iter (fun during_the_run ->
      let module S = Scene () in
      let desktop = 9 in
      let (_ : element) = S.Mac.window S.notes ~number:desktop ~layer:(-1) ~role:"AXScrollArea" S.frame [] in
      let they_go_there () =
        S.Mac.by_hand ();
        S.Mac.bring_up ~its_windows_come:false S.notes.pid;
        S.notes.main <- Some desktop in
      if during_the_run then S.Mac.after 2. they_go_there;
      let press = click (there (10., 10.)) in
      went_well (S.run [ press; wait 4_000; press ]);
      check int "each press has reached the window of the run" 4 (List.length (S.pointer ()));
      if not during_the_run then they_go_there ();
      S.Work.look_after S.worker;
      check int "what was on top stays there" 70 (S.on_top ())) [ false; true ]

let a_panel_over_the_windows_of_an_app_keeps_the_keyboard () =
  List.iter (fun they_press_it ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Export" ~layer:8 { S.frame with left = 300. } [] in
      went_well (S.run ~window:(Some 2) [ click (there (10., 10.)) ]);
      S.Mac.bring_up ~its_windows_come:(not they_press_it) S.notes.pid;
      let on_top = S.on_top () in
      S.Work.look_after S.worker;
      check (option int) "nothing takes it to the one below" (Some 2) S.notes.main;
      check int "which stays where it is" on_top (S.on_top ())) [ false; true ]

(* A press can bring its own app up, also while somebody writes in theirs, and a link the browser. *)
let what_comes_up_by_itself_goes_back () =
  List.iter (fun (pid, they_write) ->
      let module S = Scene () in
      S.open_mail ();
      let number = number_of (S.look 1) "button \"New\"" in
      if they_write then S.Mac.on_sleep := S.Mac.writes;
      S.new_note.does <- [ "AXPress", (fun () -> S.Mac.after 0.1 (fun () -> S.Mac.bring_up pid); Ok ()) ];
      went_well (S.run [ click [ on number ] ]);
      check int "the person has their app again" 7 !S.Mac.front) [ 10, false; 10, true; 20, false ]

(* The app can come up with it, or while the run is already at another step. *)
let an_alert_goes_back_while_somebody_uses_their_app () =
  List.iter (fun (later, they_write) ->
      let module S = Scene () in
      let number = number_of (S.look 1) "button \"New\"" in
      let has_come_up = ref false in
      S.new_note.does <- [ "AXPress", (fun () ->
          S.Mac.after 0.1 (fun () ->
              let ok = S.button "OK" (at 310. 310. 60. 20.) in
              let (_ : element) =
                S.Mac.window S.notes ~number:3 { left = 300.; top = 300.; wide = 300.; high = 100. } [ ok ] in
              S.Mac.after later (fun () -> has_come_up := true; S.Mac.bring_up S.notes.pid));
          Ok ()) ];
      S.Mac.on_sleep := if they_write then S.Mac.writes else S.Mac.by_hand;
      went_well (S.run (click [ on number ] :: List.init 12 (fun _ -> wait 300)));
      check bool "the app came up during the run" true !has_come_up;
      check int "the person has their app again" 7 !S.Mac.front) [ 0., false; 0., true; 2., false; 2., true ]

(* To the one that the run works in, or to another one. It can come up at once, or while the run is already at another
   step. *)
let whoever_goes_to_another_app_stays_there () =
  List.iter (fun (pid, later, by_return) ->
      let module S = Scene () in
      S.open_mail ();
      S.Mac.after 1. (fun () ->
          if by_return then S.Mac.writes () else S.Mac.by_hand ();
          S.Mac.after later (fun () -> S.Mac.bring_up pid));
      went_well (S.run (List.init 12 (fun _ -> wait 300)));
      check int "they keep it" pid !S.Mac.front)
    (List.concat_map (fun (pid, later) -> [ pid, later, false; pid, later, true ]) [ 10, 0.1; 10, 2.; 20, 0.1; 20, 2. ])

let whoever_starts_an_app_stays_in_it () =
  List.iter (fun front ->
      let module S = Scene () in
      S.Mac.after 1. S.Mac.by_hand;
      S.Mac.after 6. (fun () -> S.open_mail (); S.Mac.bring_up S.mail.pid);
      went_well (S.run ~front (List.init 8 (fun _ -> wait 1_000)));
      check int "they keep it" S.mail.pid !S.Mac.front) [ false; true ]

let an_app_that_a_run_starts_goes_back () =
  List.iter (fun has_a_window ->
      let module S = Scene () in
      S.Mac.on_sleep := S.Mac.by_hand;
      S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
      S.Mac.starts := (fun _ _ ->
          S.Mac.after 1. (fun () -> if has_a_window then S.open_mail (); S.Mac.bring_up S.mail.pid);
          S.mail.pid);
      let ran = S.run ~window:None [ step "open" [ "app", `String "Mail" ] ] in
      if has_a_window then went_well ran else stops_at 0 ran;
      check int "the person has their app again" 7 !S.Mac.front) [ true; false ]

(* macOS can take somebody to the space of the app before there is a window in it. *)
let an_app_that_comes_up_before_its_window_goes_back_at_once () =
  let module S = Scene () in
  let back = ref infinity in
  S.Mac.on_sleep := S.Mac.by_hand;
  S.Mac.on_front := (fun pid -> if pid = S.terminal.pid then back := !S.Mac.time);
  S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
  S.Mac.starts := (fun _ _ ->
      S.Mac.bring_up S.mail.pid;
      S.Mac.after 1. S.open_mail;
      S.mail.pid);
  went_well (S.run ~window:None [ step "open" [ "app", `String "Mail" ] ]);
  check int "the person has their app again" 7 !S.Mac.front;
  check bool "before the window is there" true (!back < 1.)

(* Its window is there before it has come up, and goes on moving for a while. *)
let nor_does_one_stay_that_comes_up_after_its_window () =
  List.iter (fun seconds ->
      let module S = Scene () in
      let comes = ref neg_infinity and goes = ref infinity in
      S.Mac.on_front := (fun pid -> (if pid = S.mail.pid then comes else goes) := !S.Mac.time);
      S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
      S.Mac.grey := (fun (window : window) _ _ -> if window.number = 200 then S.moving () else 'g');
      S.Mac.starts := (fun _ _ ->
          S.open_mail ();
          S.Mac.after seconds (fun () -> S.Mac.bring_up S.mail.pid);
          S.mail.pid);
      went_well (S.run ~window:None [ step "open" [ "app", `String "Mail" ] ]);
      check bool "the person has their app again at once" true (!goes -. !comes < 0.1)) [ 0.5; 0.65 ]

(* A system can put a window of an app in the back over the one that somebody works in. *)
let whoever_works_in_front_has_their_window_on_top_again () =
  let module S = Scene () in
  let come_up number =
    let is_it ((window : window), _) = window.number = number in
    let it, others = List.partition is_it !S.Mac.shown in
    S.Mac.shown := it @ others in
  let number = number_of (S.look 1) "button \"New\"" in
  S.new_note.does <- [ "AXPress", (fun () -> S.Mac.after 0.1 (fun () -> come_up 1); Ok ()) ];
  let press () = went_well (S.run [ click [ on number ] ]) in
  press ();
  check int "it comes up again" 70 (S.on_top ());
  (snd (S.Mac.with_number 70)).does <- [ "AXRaise", (fun () -> Error Not_offered) ];
  press ();
  check int "with its app, if it does not by itself" 70 (S.on_top ());
  come_up 1;
  press ();
  check int "what lay over it before is left there" 1 (S.on_top ())

let somebody_in_the_same_app_has_the_keyboard_again () =
  List.iter (fun leaves_a_sheet ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up 10;
      let place = { left = 300.; top = 220.; wide = 400.; high = 300. } in
      S.Mac.on_press := (fun _ ->
          if leaves_a_sheet then add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place []));
      went_well (S.run [ click (there (10., 10.)) ]);
      check int "the press has reached the window" 2 (List.length (S.pointer ()));
      check (option int) "and theirs has the keyboard afterwards" (Some 2) S.notes.main) [ false; true ]

let somebody_in_the_same_app_has_their_window_in_front_again () =
  List.iter (fun is_elsewhere ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
      S.Mac.bring_up 10;
      if is_elsewhere then S.Mac.goes_to_another_space 1;
      went_well (S.run ~front:true [ click (there (10., 10.)) ]);
      check bool "the press has reached the window" true
        (List.exists (fun (_, motion, on_screen, _, _, _) -> motion = Down Left && on_screen.x = 110.) (S.pointer ()));
      check (option int) "and theirs has the keyboard afterwards" (Some 2) S.notes.main;
      check bool "in its space" true (fst (S.Mac.with_number 2)).on_screen) [ false; true ]

(* What a step opens can take the screen to its space: a sheet, because its app is in front, or another app. *)
type what_a_press_does = Opens_a_sheet | Closes_the_sheet | Brings_another_app

let somebody_in_the_same_app_stays_in_their_space () =
  List.iter (fun ((does, later), they_go_on) ->
      let module S = Scene () in
      S.Mac.grey := (fun _ x _ -> if x > 50 then Char.chr (Float.to_int (!S.Mac.time *. 1000.) mod 200) else 'g');
      S.open_mail ();
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
      let (_ : element) = S.Mac.window S.notes ~number:4 ~title:"Shopping" { S.frame with left = 1_100. } [] in
      S.Mac.bring_up S.notes.pid;
      let open_a_sheet () =
        let place = { left = 300.; top = 300.; wide = 400.; high = 300. } in
        add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place []);
        S.Mac.goes_to_another_space 3 in
      (match does with
       | Closes_the_sheet -> open_a_sheet ()
       | Opens_a_sheet | Brings_another_app -> ());
      let number = number_of (S.look 1) "button \"New\"" in
      S.notes.main <- Some (if they_go_on then 4 else 2);
      List.iter S.Mac.goes_to_another_space [ 1; 200 ];
      S.Mac.sliding_takes := 0.7;
      let it_comes () = match does with
        | Opens_a_sheet -> open_a_sheet (); S.Mac.raise_window 3
        | Closes_the_sheet -> S.Mac.close 3; S.Mac.raise_window 1
        | Brings_another_app -> S.Mac.bring_up S.mail.pid in
      S.new_note.does <- [ "AXPress", (fun () ->
          add S.window (S.label "Baked" (at 700. 250. 60. 20.));
          if later = 0. then it_comes () else S.Mac.after later it_comes;
          Ok ()) ];
      (* Somebody who uses their window has not gone anywhere. *)
      (match does with
       | Opens_a_sheet | Closes_the_sheet -> S.Mac.by_hand ()
       | Brings_another_app -> ());
      S.Mac.sleep 1.;
      if they_go_on then S.Mac.after 1. (fun () -> S.Mac.by_hand (); S.Mac.raise_window 2);
      let ran = S.run ((if they_go_on then [ wait 5_000 ] else []) @ [ click [ on number ]; wait 2_000 ]) in
      went_well ran;
      check bool "the run goes on in its own window" true (tells ran "static text \"Baked\"");
      check int "their app is in front" S.notes.pid !S.Mac.front;
      check (option int) "the keyboard is in their window" (Some 2) S.notes.main;
      check bool "and its space shows" true (fst (S.Mac.with_number 2)).on_screen)
    (List.concat_map (fun it -> [ it, false; it, true ])
       [ Opens_a_sheet, 0.; Opens_a_sheet, 0.5; Closes_the_sheet, 0.; Closes_the_sheet, 0.5; Brings_another_app, 0.5;
         Brings_another_app, 2.5 ])

(* macOS is still on its way to the space of what the step has opened. *)
let whoever_leaves_while_the_spaces_slide_stays_away () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
  S.Mac.bring_up S.notes.pid;
  let number = number_of (S.look 1) "button \"New\"" in
  S.Mac.raise_window 2;
  S.Mac.goes_to_another_space 1;
  S.Mac.sliding_takes := 0.7;
  let place = { left = 300.; top = 300.; wide = 400.; high = 300. } in
  S.new_note.does <- [ "AXPress", (fun () ->
      add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place []);
      S.Mac.goes_to_another_space 3;
      S.Mac.raise_window 3;
      S.Mac.after 0.3 (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.terminal.pid);
      Ok ()) ];
  went_well (S.run [ click [ on number ]; wait 2_000 ]);
  check int "they are in the app that they have gone to" S.terminal.pid !S.Mac.front

(* A window comes up together with the sheet that opens in it, and by itself when that one closes. *)
type what_comes_up = With_a_sheet | Without_the_sheet | A_new_window | One_that_was_there

(* Over theirs or beside it. The run need not go on in it. *)
let what_comes_up_in_a_run_does_not_take_their_keyboard () =
  List.iter (fun (comes, left, goes_on) ->
      let module S = Scene () in
      let one_more ?title ?role number place = S.Mac.window S.notes ~number ?title ?role place [] in
      let drafts () = ignore (one_more 3 ~title:"Drafts" { S.frame with left } : element) in
      if comes = One_that_was_there then drafts ();
      let (_ : element) = one_more 2 ~title:"Recipes" { S.frame with left = 300. } in
      let open_a_sheet () =
        S.Mac.raise_window 1;
        add S.window (one_more 3 ~role:"AXSheet" { left = 300.; top = 300.; wide = 400.; high = 300. }) in
      S.Mac.bring_up S.notes.pid;
      if comes = Without_the_sheet then open_a_sheet ();
      let number = number_of (S.look 1) "button \"New\"" in
      S.Mac.raise_window 2;
      S.new_note.does <- [ "AXPress", (fun () ->
          S.Mac.after 0.2 (fun () -> match comes with
            | With_a_sheet -> open_a_sheet ()
            | Without_the_sheet -> S.Mac.close 3; S.Mac.raise_window 1
            | A_new_window -> drafts ()
            | One_that_was_there -> S.Mac.raise_window 3);
          Ok ()) ];
      (* Somebody who has pressed something in their window and writes there has not gone anywhere since. *)
      S.Mac.by_hand ();
      S.Mac.sleep 0.5;
      S.Mac.on_sleep := S.Mac.writes;
      S.Mac.sleep 0.5;
      let in_the_middle = ref None in
      S.Mac.after 2.5 (fun () -> in_the_middle := S.notes.main);
      let goes_on = if goes_on then [ step "waitForWindow" [ "title", `String "Drafts" ] ] else [] in
      went_well (S.run (click [ on number ] :: goes_on @ [ wait 3_000 ]));
      check (option int) "their window has the keyboard while the run waits" (Some 2) !in_the_middle;
      check (option int) "and afterwards" (Some 2) S.notes.main;
      check int "on top of the others" 2 (S.on_top ()))
    ([ With_a_sheet, 0., false; Without_the_sheet, 0., false ]
     @ List.concat_map (fun comes ->
         List.concat_map (fun left -> [ comes, left, false; comes, left, true ]) [ 100.; 1_200. ])
       [ A_new_window; One_that_was_there ])

(* While the run does one thing after the other, so what comes up can have come of that, too. *)
type goes = To_the_window_of_the_run | To_a_third_one | To_one_that_opens | To_another_app

let whoever_goes_somewhere_stays_there () =
  List.iter (fun (goes, by_a_shortcut) ->
      let module S = Scene () in
      let their_window number title left =
        ignore (S.Mac.window S.notes ~number ~title { S.frame with left } [] : element) in
      their_window 3 "Drafts" 1_900.;
      their_window 2 "Recipes" 1_000.;
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      let number = number_of (S.look 1) "button \"New\"" in
      let goes_there () = match goes with
        | To_the_window_of_the_run -> S.Mac.raise_window 1
        | To_a_third_one -> S.Mac.raise_window 3
        | To_one_that_opens -> their_window 4 "Shopping" 1_100.
        | To_another_app -> S.Mac.bring_up S.terminal.pid in
      S.keep_looking_at_their_hands ();
      S.Mac.on_sleep := S.Mac.writes;
      (* A hand that is on the mouse writes nothing. *)
      if not by_a_shortcut then S.Mac.after 1.5 (fun () -> S.Mac.on_sleep := ignore);
      S.Mac.after 2.2 (fun () ->
          if by_a_shortcut then S.Mac.by_a_shortcut goes_there
          else begin
            S.Mac.by_hand ();
            S.Mac.after 0.2 goes_there
          end);
      S.Mac.after 3.2 (fun () -> S.Mac.on_sleep := S.Mac.writes);
      went_well (S.run (List.init 8 (fun _ -> click [ on number ]) @ [ click (there (10., 10.)); wait 2_000 ]
                        @ List.init 8 (fun _ -> click [ on number ])));
      let there_is number =
        check int "their app is in front" S.notes.pid !S.Mac.front;
        check (option int) "the keyboard is in the window that they went to" (Some number) S.notes.main;
        check int "which is on top" number (S.on_top ()) in
      match goes with
      | To_the_window_of_the_run -> there_is 1
      | To_a_third_one -> there_is 3
      | To_one_that_opens -> there_is 4
      | To_another_app -> check int "they keep it" S.terminal.pid !S.Mac.front)
    (List.concat_map (fun goes -> [ goes, false; goes, true ])
       [ To_the_window_of_the_run; To_a_third_one; To_one_that_opens; To_another_app ])

(* Some close when they lose the keyboard. What somebody has pressed some time before was for something else. *)
let what_comes_up_stays_until_they_write () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
  let number = number_of (S.look 1) "button \"New\"" in
  S.Mac.bring_up S.notes.pid;
  S.Mac.raise_window 2;
  S.keep_looking_at_their_hands ();
  S.new_note.does <- [ "AXPress", (fun () ->
      S.Mac.after 0.2 (fun () -> ignore (S.Mac.window S.notes ~number:3 ~title:"Drafts" S.frame [] : element));
      Ok ()) ];
  let on_top_in_a_run they_do =
    S.Mac.by_hand ();
    S.Mac.sleep 2.;
    let on_top = ref [] in
    let note () = on_top := !on_top @ [ S.on_top () ] in
    S.Mac.after 2. note;
    S.Mac.after 2.5 they_do;
    S.Mac.after 4. note;
    went_well (S.run [ click [ on number ]; wait 4_000 ]);
    S.Mac.on_sleep := ignore;
    check int "theirs is on top afterwards" 2 (S.on_top ());
    check (option int) "and has the keyboard" (Some 2) S.notes.main;
    S.Mac.close 3;
    !on_top in
  check (list int) "the run can go on in it" [ 3; 3 ] (on_top_in_a_run ignore);
  check (list int) "also when they save theirs" [ 3; 3 ] (on_top_in_a_run (fun () -> S.Mac.by_a_shortcut ignore));
  check (list int) "until they write" [ 3; 2 ] (on_top_in_a_run (fun () -> S.Mac.on_sleep := S.Mac.writes))

(* Somebody can open it with Return. *)
let what_comes_up_long_after_a_step_stays () =
  List.iter (fun they_write ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      S.Mac.after 5. (fun () -> if they_write then S.Mac.writes ());
      S.Mac.after 5.2 (fun () -> ignore (S.Mac.window S.notes ~number:3 ~title:"Drafts" S.frame [] : element));
      went_well (S.run [ click (there (10., 10.)); wait 7_000; click (there (10., 10.)) ]);
      check int "it is on top" 3 (S.on_top ());
      check (option int) "and has the keyboard" (Some 3) S.notes.main) [ false; true ]

(* As it is for somebody with a tool that gives the keyboard to the window below the cursor. *)
let what_lay_over_their_window_stays_there () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
  S.Mac.bring_up S.notes.pid;
  S.Mac.raise_window 1;
  S.notes.main <- Some 2;
  went_well (S.run [ click (there (10., 10.)) ]);
  check int "the same one is on top" 1 (S.on_top ());
  check (option int) "and theirs has the keyboard" (Some 2) S.notes.main

(* Somebody works in another window of the app than the run. What the run presses in its own one brings up a third. *)
module Drafts_over_theirs () = struct
  include Scene ()

  let (_ : element) = Mac.window notes ~number:2 ~title:"Recipes" { frame with left = 300. } []
  let new_one = click [ on (number_of (look 1) "button \"New\"") ]
  let () =
    Mac.bring_up notes.pid;
    Mac.raise_window 2

  let come_up seconds ~meanwhile =
    new_note.does <- [ "AXPress", (fun () ->
        Mac.after seconds (fun () ->
            ignore (Mac.window notes ~number:3 ~title:"Drafts" frame [] : element);
            meanwhile ());
        Ok ()) ]

  let wait_for_it = step "waitForWindow" [ "title", `String "Drafts" ]

  (* The window on top, and the one with the keyboard. *)
  let where_they_are () = on_top (), notes.main
end

let where = Alcotest.(pair int (option int))

(* It comes up while they look on, or when they have gone already. By the switcher all windows of the app come with
   them. When they open the app, and a run has told it that it is in front, none does. An app that comes up soon after
   it has opened a window does so by itself, so they come back later than that. *)
let whoever_comes_back_has_their_window_on_top () =
  List.iter (fun (comes_up, way, by_a_shortcut, during_the_run) ->
      let module S = Drafts_over_theirs () in
      S.keep_looking_at_their_hands ();
      S.come_up comes_up ~meanwhile:ignore;
      let go_to what = if by_a_shortcut then S.Mac.by_a_shortcut what else begin S.Mac.by_hand (); what () end in
      let come_back () =
        go_to (fun () -> S.Mac.bring_up ~its_windows_come:(way = By_the_switcher) S.notes.pid) in
      let in_the_run = ref (2, Some 2) in
      S.Mac.after 1. (fun () -> go_to (fun () -> S.Mac.bring_up S.terminal.pid));
      if during_the_run then begin
        S.Mac.after 6. come_back;
        S.Mac.after 7.5 (fun () -> in_the_run := S.where_they_are ())
      end;
      went_well (S.run [ S.new_one; wait 8_000 ]);
      if not during_the_run then begin
        check int "nothing comes up over the app that they are in" 70 (S.on_top ());
        come_back ();
        S.Mac.sleep 1.;
        S.Work.look_after S.worker
      end;
      check where "while the run goes on" (2, Some 2) !in_the_run;
      check where "and afterwards" (2, Some 2) (S.where_they_are ()))
    (List.concat_map (fun (comes_up, way) ->
         List.concat_map (fun by_a_shortcut ->
             [ comes_up, way, by_a_shortcut, true; comes_up, way, by_a_shortcut, false ]) [ true; false ])
       [ 0.2, By_the_switcher; 1.5, By_the_switcher; 1.5, By_opening_it ])

(* They press something in it, and look on or write there. Or they press something in theirs just before it comes up. *)
let whoever_is_in_a_window_stays_there_when_the_run_comes () =
  List.iter (fun (they_press, they_write, theirs) ->
      let module S = Drafts_over_theirs () in
      S.come_up 0.3 ~meanwhile:ignore;
      S.Mac.after they_press S.Mac.by_hand;
      if they_write then S.Mac.after 1.5 (fun () -> S.Mac.on_sleep := S.Mac.writes);
      went_well (S.run [ S.new_one; wait 5_000; S.wait_for_it; wait 2_000 ]);
      check where "it is on top, with the keyboard" (theirs, Some theirs) (S.where_they_are ()))
    [ 1., false, 3; 1., true, 3; 0.2, false, 2 ]

(* They have opened it with Return, long after the run has done something. *)
let whoever_has_opened_a_window_stays_there_when_the_run_comes () =
  let module S = Drafts_over_theirs () in
  S.Mac.after 5. S.Mac.writes;
  S.Mac.after 5.1 (fun () ->
      let (_ : element) = S.Mac.window S.notes ~number:3 ~title:"Drafts" S.frame [] in
      S.Mac.on_sleep := S.Mac.writes);
  went_well (S.run [ click (there (10., 10.)); wait 11_500; S.wait_for_it; wait 2_000 ]);
  check where "it is on top, with the keyboard" (3, Some 3) (S.where_they_are ())

(* Nobody can tell in the meantime what has come up, or which window has the keyboard. What they save then is theirs. *)
let what_comes_up_in_a_busy_app_goes_back_later () =
  List.iter (fun (comes_up, they_save) ->
      let module S = Drafts_over_theirs () in
      S.keep_looking_at_their_hands ();
      S.come_up comes_up ~meanwhile:(fun () -> S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. 6.));
      if they_save then S.Mac.after 0.8 (fun () -> S.Mac.by_a_shortcut ignore);
      went_well (S.run [ S.new_one; wait 10_000 ]);
      check where "theirs is on top, with the keyboard" (2, Some 2) (S.where_they_are ()))
    [ 0.2, false; 0.2, true; 1.5, false ]

(* Something of the run lies over theirs already, and the app is busy when it is asked about that. The next one comes up
   before it answers. *)
let what_comes_up_before_the_app_answers_goes_back () =
  List.iter (fun they_leave ->
      let module S = Drafts_over_theirs () in
      let open_one number title = ignore (S.Mac.window S.notes ~number ~title S.frame [] : element) in
      let go_to pid = S.Mac.by_hand (); S.Mac.bring_up pid in
      S.Mac.after 0.2 (fun () -> open_one 4 "Rye");
      S.new_note.does <- [ "AXPress", (fun () ->
          S.Mac.after 1.2 (fun () -> S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. 4.));
          S.Mac.after 2.5 (fun () -> open_one 3 "Drafts");
          if they_leave then begin
            S.Mac.after 3. (fun () -> go_to S.terminal.pid);
            S.Mac.after 8. (fun () -> go_to S.notes.pid)
          end;
          Ok ()) ];
      went_well (S.run [ click (there (10., 10.)); S.new_one; wait 11_000 ]);
      check where "theirs is on top, with the keyboard" (2, Some 2) (S.where_they_are ())) [ false; true ]

(* An app can take seconds to open what the run waits for, and it has the keyboard at once. Somebody else can open it
   in the meantime, too. *)
type what_they_do = Write | Press_in_theirs | Open_it | Open_it_by_a_shortcut

let what_a_run_waits_for_does_not_take_their_keyboard () =
  List.iter (fun (they_do, theirs) ->
      let module S = Drafts_over_theirs () in
      S.keep_looking_at_their_hands ();
      S.come_up 4. ~meanwhile:ignore;
      (match they_do with
       | Write -> S.Mac.on_sleep := S.Mac.writes
       | Press_in_theirs -> S.Mac.after 2. S.Mac.by_hand
       | Open_it -> S.Mac.after 3.8 S.Mac.by_hand
       | Open_it_by_a_shortcut -> S.Mac.after 3.8 (fun () -> S.Mac.by_a_shortcut ignore));
      went_well (S.run [ S.new_one; S.wait_for_it; wait 2_000 ]);
      check where "it is on top, with the keyboard" (theirs, Some theirs) (S.where_they_are ()))
    [ Write, 2; Press_in_theirs, 2; Open_it, 3; Open_it_by_a_shortcut, 3 ]

(* The run makes sure of what they have done at its end. They leave before that, in the middle of it, or later. *)
let whoever_leaves_as_a_run_ends_finds_their_window_on_top () =
  List.iter (fun tenths ->
      let module S = Drafts_over_theirs () in
      S.keep_looking_at_their_hands ();
      S.come_up 0.2 ~meanwhile:ignore;
      let go_to pid = S.Mac.by_hand (); S.Mac.bring_up pid in
      S.Mac.after (Float.of_int tenths /. 10.) (fun () -> go_to S.terminal.pid);
      went_well (S.run [ S.new_one; wait 3_000 ]);
      S.Mac.sleep 3.;
      go_to S.notes.pid;
      S.Mac.sleep 1.;
      S.Work.look_after S.worker;
      check where (Printf.sprintf "when they have left after %d tenths of a second" tenths) (2, Some 2)
        (S.where_they_are ()))
    (List.init 25 (fun more -> 25 + more))

(* The same as they press another window of the app. *)
let whoever_goes_to_another_window_as_a_run_ends_stays_there () =
  List.iter (fun tenths ->
      let module S = Drafts_over_theirs () in
      S.come_up 0.2 ~meanwhile:ignore;
      let (_ : element) = S.Mac.window S.notes ~number:4 ~title:"Rye" { S.frame with left = 1000. } [] in
      S.Mac.raise_window 2;
      S.Mac.after (Float.of_int tenths /. 10.) (fun () -> S.Mac.by_hand (); S.Mac.raise_window 4);
      went_well (S.run [ S.new_one; wait 3_000 ]);
      S.Mac.sleep 3.;
      check where (Printf.sprintf "when they have pressed it after %d tenths of a second" tenths) (4, Some 4)
        (S.where_they_are ()))
    (List.init 25 (fun more -> 25 + more))

let what_comes_up_goes_back_when_the_worker_ends () =
  List.iter (fun have_left ->
      let module S = Drafts_over_theirs () in
      S.come_up 0.2 ~meanwhile:ignore;
      if have_left then S.Mac.after 1. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.terminal.pid);
      let at_the_end = ref (0, None) in
      S.Mac.after 3. (fun () ->
          S.Work.stop S.worker;
          if have_left then S.Mac.bring_up S.notes.pid;
          at_the_end := S.where_they_are ());
      let (_ : answer) = S.run [ S.new_one; wait 4_000 ] in
      check where "theirs is on top, with the keyboard" (2, Some 2) !at_the_end) [ false; true ]

(* A run that begins in their window and goes on in another one has nothing more to do in theirs. *)
let what_comes_up_goes_back_after_the_run_has_left_their_window () =
  List.iter (fun they_leave ->
      let module S = Drafts_over_theirs () in
      let go_to pid = S.Mac.by_hand (); S.Mac.bring_up pid in
      S.come_up 0.2 ~meanwhile:(fun () ->
          if they_leave then S.Mac.after 1. (fun () -> go_to S.terminal.pid));
      let goes_on = step "waitForWindow" [ "title", `String "Bread" ] in
      went_well (S.run ~window:(Some 2) [ goes_on; S.new_one; wait 5_000 ]);
      if they_leave then go_to S.notes.pid;
      check where "theirs is on top, with the keyboard" (2, Some 2) (S.where_they_are ())) [ false; true ]

let what_comes_up_does_not_stay_over_their_sheet () =
  let module S = Drafts_over_theirs () in
  S.come_up 0.2 ~meanwhile:ignore;
  let place = { S.frame with left = 400.; wide = 300.; high = 200. } in
  add (snd (S.Mac.with_number 2)) (S.Mac.window S.notes ~number:5 ~role:"AXSheet" place []);
  went_well (S.run [ S.new_one; wait 3_000 ]);
  check where "the sheet is on top, with the keyboard" (5, Some 5) (S.where_they_are ())

(* Their app is busy with what they have opened, and they use the keyboard for something else before it answers. *)
type with_the_keys = Use_another_shortcut | Hold_them_down

let whoever_opens_a_window_by_a_shortcut_stays_there () =
  List.iter (fun they_do ->
      let module S = Drafts_over_theirs () in
      S.keep_looking_at_their_hands ();
      let open_one () =
        ignore (S.Mac.window S.notes ~number:4 ~title:"Rye" S.frame [] : element);
        S.Mac.busy := Some (S.notes.pid, !S.Mac.time +. 3.) in
      S.Mac.after 1. (fun () -> S.Mac.by_a_shortcut open_one);
      (match they_do with
       | Use_another_shortcut -> S.Mac.after 2. (fun () -> S.Mac.by_a_shortcut ignore)
       | Hold_them_down ->
         S.Mac.after 1.2 (fun () -> S.Mac.at_a_shortcut := true);
         S.Mac.after 2.2 (fun () -> S.Mac.at_a_shortcut := false));
      went_well (S.run [ click (there (10., 10.)); wait 8_000 ]);
      check where "it is on top, with the keyboard" (4, Some 4) (S.where_they_are ()))
    [ Use_another_shortcut; Hold_them_down ]

(* While a run goes on, and for a while after it, the app has the keyboard in the window of the run. macOS 26 does not
   bring up every window that a press gives the keyboard. *)
type worker_ends = In_the_run | After_it | Later

let whoever_comes_back_after_a_run_types_where_they_look () =
  List.iter (fun (worker_ends, is_macos_26) ->
      let module S = Drafts_over_theirs () in
      S.Mac.is_macos_26 := is_macos_26;
      if is_macos_26 then S.Mac.after 1. (fun () -> S.notes.main <- Some 1);
      S.Mac.after 2. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.terminal.pid);
      let stop () = S.Work.stop S.worker in
      if worker_ends = In_the_run then S.Mac.after 4. stop;
      let (_ : answer) = S.run [ click (there (10., 10.)); wait 5_000 ] in
      if worker_ends = After_it then stop ();
      S.Mac.by_hand ();
      S.Mac.bring_up S.notes.pid;
      if worker_ends = Later then S.Work.look_after S.worker;
      check where "theirs is on top, with the keyboard" (2, Some 2) (S.where_they_are ()))
    (List.concat_map (fun ends -> [ ends, false; ends, true ]) [ In_the_run; After_it; Later ])

(* The window of the run lies beside theirs, where nobody has to see it go, and it comes back with the keyboard. *)
let whoever_comes_back_has_the_keyboard_beside_the_window_of_a_run () =
  List.iter (fun (is_macos_26, by_a_shortcut) ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      S.keep_looking_at_their_hands ();
      let window number title left =
        ignore (S.Mac.window S.notes ~number ~title { S.frame with left } [] : element) in
      window 2 "Recipes" 1_000.;
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      let new_one = click [ on (number_of (S.look 1) "button \"New\"") ] in
      S.new_note.does <- [ "AXPress", (fun () -> S.Mac.after 0.2 (fun () -> window 3 "Drafts" 1_900.); Ok ()) ];
      (* On macOS 26 a press brings up the one that the run is in already. *)
      let steps =
        if is_macos_26 then [ click (there (10., 10.)) ]
        else [ new_one; step "waitForWindow" [ "title", `String "Drafts" ] ] in
      let go_to pid =
        let go () = S.Mac.bring_up pid in
        if by_a_shortcut then S.Mac.by_a_shortcut go else begin S.Mac.by_hand (); go () end in
      S.Mac.after 3. (fun () -> go_to S.terminal.pid);
      S.Mac.after 8. (fun () -> go_to S.notes.pid);
      let where_they_are () = S.on_top (), S.notes.main in
      let in_the_run = ref (0, None) in
      S.Mac.after 9.5 (fun () -> in_the_run := where_they_are ());
      went_well (S.run (steps @ [ wait 12_000 ]));
      check where "while the run goes on" (2, Some 2) !in_the_run;
      check where "and afterwards" (2, Some 2) (where_they_are ()))
    [ false, false; false, true; true, false; true, true ]

(* On macOS 26 a run cannot give its window the keyboard without that. *)
let what_comes_up_by_a_press_does_not_stay_over_theirs () =
  List.iter (fun they_press_it ->
      let module S = Scene () in
      S.Mac.is_macos_26 := true;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      (* Somebody who uses their window has not gone anywhere. *)
      S.Mac.by_hand ();
      S.Mac.sleep 1.;
      if they_press_it then S.Mac.after 3. (fun () -> S.Mac.by_hand (); S.Mac.raise_window 1);
      let press = click (there (10., 10.)) in
      went_well (S.run [ press; wait 5_000; press ]);
      let top = if they_press_it then 1 else 2 in
      check int "theirs is on top" top (S.on_top ());
      check (option int) "and has the keyboard" (Some top) S.notes.main) [ false; true ]

(* The press of the run comes soon after theirs, and brings up its window beside theirs. *)
let whoever_presses_in_theirs_before_a_run_does_goes_on_there () =
  List.iter (fun tenths ->
      let module S = Scene () in
      S.Mac.is_macos_26 := true;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      S.Mac.after (Float.of_int tenths /. 10.) (fun () -> S.Mac.by_hand (); S.Mac.raise_window 2);
      let press = click (there (10., 10.)) in
      went_well (S.run [ press; wait 3_000; press; wait 4_000 ]);
      check where (Printf.sprintf "when they have pressed after %d tenths of a second" tenths) (2, Some 2)
        (S.on_top (), S.notes.main))
    (List.init 12 (fun more -> 24 + more))

(* They go on to a third window just before the press of the run brings up its own one over both of theirs. macOS tells
   of a press half a second later. *)
let whoever_goes_to_a_third_window_before_a_run_presses_stays_there () =
  List.iter (fun (they_write, left) ->
      for twentieths = 50 to 80 do
        let module S = Scene () in
        S.Mac.is_macos_26 := true;
        let their_window number title left =
          ignore (S.Mac.window S.notes ~number ~title { S.frame with left } [] : element) in
        their_window 3 "Drafts" left;
        their_window 2 "Recipes" 300.;
        S.Mac.bring_up S.notes.pid;
        S.Mac.raise_window 2;
        if they_write then S.Mac.on_sleep := S.Mac.writes;
        let seconds = Float.of_int twentieths /. 20. in
        S.Mac.after seconds (fun () -> S.Mac.by_hand (); S.Mac.raise_window 3);
        let press = click (there (10., 10.)) in
        went_well (S.run [ press; wait 3_000; press; wait 2_000 ]);
        check where (Printf.sprintf "when they have pressed it after %.2f seconds" seconds) (3, Some 3)
          (S.on_top (), S.notes.main)
      done) [ false, 200.; true, 200.; false, 1_000. ]

let whoever_leaves_the_app_of_a_run_sees_the_other_one () =
  List.iter (fun is_macos_26 ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      S.Mac.after 2. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.terminal.pid);
      let on_top = ref 0 in
      S.Mac.after 6. (fun () -> on_top := S.on_top ());
      went_well (S.run [ click (there (10., 10.)); wait 12_000 ]);
      check int "for as long as the run waits" 70 !on_top) [ false; true ]

let whoever_comes_back_to_the_window_of_a_run_stays_there () =
  List.iter (fun is_macos_26 ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 2;
      S.Mac.after 2. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.terminal.pid);
      (* By a press on it, so the others stay where they are. *)
      S.Mac.after 5. (fun () ->
          S.Mac.by_hand ();
          S.notes.main <- Some 1;
          S.Mac.bring_up ~its_windows_come:false S.notes.pid;
          S.Mac.raise_window 1);
      went_well (S.run [ click (there (10., 10.)); wait 8_000 ]);
      check int "it is on top" 1 (S.on_top ());
      check (option int) "and has the keyboard" (Some 1) S.notes.main) [ false; true ]

(* From the desktop, where no other app has a window over theirs, and just as the run has done something. *)
let whoever_comes_back_to_another_window_stays_there () =
  let module S = Scene () in
  let their_window number left =
    ignore (S.Mac.window S.notes ~number ~title:"Recipes" { S.frame with left } [] : element) in
  their_window 4 1_100.;
  their_window 2 300.;
  S.Mac.close 70;
  let finder = S.Mac.new_app ~pid:40 "Finder" in
  S.Mac.bring_up S.notes.pid;
  S.Mac.raise_window 2;
  let by_hand seconds what = S.Mac.after seconds (fun () -> S.Mac.by_hand (); what ()) in
  by_hand 2. (fun () -> S.Mac.bring_up finder.pid);
  by_hand 6. (fun () -> S.Mac.bring_up ~its_windows_come:false S.notes.pid; S.Mac.raise_window 4);
  let press = click (there (10., 10.)) in
  went_well (S.run [ press; wait 5_000; press; wait 4_000 ]);
  check where "it is on top, with the keyboard" (4, Some 4) (S.on_top (), S.notes.main)

(* Also when they have come just before that. The run has not seen them yet, and the app goes on in its window. *)
let whoever_is_in_the_app_has_the_keyboard_again_when_the_worker_ends () =
  List.iter (fun have_just_come ->
      let module S = Scene () in
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      let come () = S.Mac.bring_up S.notes.pid; S.Mac.raise_window 2 in
      if not have_just_come then come ();
      let during = ref None and afterwards = ref None in
      S.Mac.after 2. (fun () ->
          if have_just_come then begin
            come ();
            S.notes.main <- Some 1
          end;
          during := S.notes.main;
          S.Work.stop S.worker;
          afterwards := S.notes.main);
      let (_ : answer) = S.run [ click (there (10., 10.)); wait 4_000 ] in
      check (option int) "a run has it in its own window" (Some 1) !during;
      check (option int) "and theirs has it afterwards" (Some 2) !afterwards) [ false; true ]

let whoever_goes_to_the_window_of_a_run_stays_there () =
  List.iter (fun (is_elsewhere, is_macos_26) ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      S.Mac.bring_up S.notes.pid;
      S.notes.main <- Some 2;
      if is_elsewhere then S.Mac.goes_to_another_space 1;
      S.Mac.after 1. (fun () -> S.Mac.by_hand (); S.Mac.raise_window 1);
      went_well (S.run [ wait 2_000; wait 4_000; wait 1_000 ]);
      check (option int) "the keyboard is in that one" (Some 1) S.notes.main;
      check int "which is on top" 1 (S.on_top ());
      check bool "in the space that shows" true (fst (S.Mac.with_number 1)).on_screen)
    [ false, false; true, false; true, true ]

(* While a run has the keyboard in its own window, and the app comes back with that one. *)
type way_to_a_window =
  | From_another_app
  | From_another_app_twice
  | From_another_window
  | Back_by_the_switcher
  | Back_by_opening_it

let whoever_goes_to_a_window_of_the_app_has_the_keyboard_there_again () =
  List.iter (fun (way, is_macos_26, waits) ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      S.Mac.grey := (fun _ x _ -> if x > 50 then Char.chr (Float.to_int (!S.Mac.time *. 1000.) mod 200) else 'g');
      let their_window number left =
        ignore (S.Mac.window S.notes ~number ~title:"Recipes" { S.frame with left } [] : element) in
      their_window 2 300.;
      their_window 4 1_100.;
      let by_hand seconds what = S.Mac.after seconds (fun () -> S.Mac.by_hand (); what ()) in
      (match way with
       | From_another_app | From_another_app_twice ->
         by_hand 2. (fun () -> S.Mac.bring_up S.notes.pid; S.Mac.raise_window 2);
         if way = From_another_app_twice then begin
           by_hand 3.5 (fun () -> S.notes.main <- Some 1; S.Mac.bring_up S.terminal.pid);
           by_hand 5. (fun () -> S.Mac.bring_up S.notes.pid)
         end
       | From_another_window ->
         S.Mac.bring_up S.notes.pid;
         S.Mac.raise_window 4;
         by_hand 2. (fun () -> S.Mac.raise_window 2)
       | Back_by_the_switcher | Back_by_opening_it ->
         S.Mac.bring_up S.notes.pid;
         S.Mac.raise_window 2;
         by_hand 2. (fun () -> S.Mac.bring_up S.terminal.pid);
         by_hand 5. (fun () -> S.Mac.bring_up ~its_windows_come:(way = Back_by_the_switcher) S.notes.pid));
      (* macOS 26 does not bring up every window that a press gives the keyboard. *)
      if is_macos_26 then S.Mac.after 1. (fun () -> S.notes.main <- Some 1);
      let where_they_are () = S.on_top (), S.notes.main in
      let in_the_run = ref (0, None) in
      S.Mac.after 6. (fun () -> in_the_run := where_they_are ());
      let press = click (there (10., 10.)) in
      went_well (S.run [ press; waits; press ]);
      check int "each press has reached the window of the run" 4 (List.length (S.pointer ()));
      check where "theirs is on top, with the keyboard, while the run waits" (2, Some 2) !in_the_run;
      check where "and afterwards" (2, Some 2) (where_they_are ()))
    (let in_every_wait (way, is_macos_26) =
       List.map (fun waits -> way, is_macos_26, waits) [ wait 6_000; step "waitForQuiet" [] ] in
     (* On macOS 26 the window of the run comes up alone then, as by a press on it. *)
     List.concat_map in_every_wait
       ((Back_by_opening_it, false)
        :: List.concat_map (fun way -> [ way, false; way, true ])
          [ From_another_app; From_another_app_twice; From_another_window; Back_by_the_switcher ]))

(* The run has not taken the keyboard since they went there. *)
let whoever_comes_back_to_where_they_wrote_goes_on_there () =
  List.iter (fun is_macos_26 ->
      let module S = Scene () in
      S.Mac.is_macos_26 := is_macos_26;
      let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
      let by_hand seconds what = S.Mac.after seconds (fun () -> S.Mac.by_hand (); what ()) in
      S.Mac.bring_up S.notes.pid;
      by_hand 1. (fun () -> S.Mac.raise_window 2);
      by_hand 3. (fun () -> S.Mac.bring_up S.terminal.pid);
      by_hand 6. (fun () -> S.Mac.bring_up S.notes.pid);
      let has_it = ref None in
      S.Mac.after 8. (fun () -> has_it := S.notes.main);
      went_well (S.run [ click (there (10., 10.)); wait 10_000 ]);
      check (option int) "their window has the keyboard while the run waits" (Some 2) !has_it;
      check (option int) "and afterwards" (Some 2) S.notes.main) [ false; true ]

(* The keyboard stays in the window of the run then. A later step can open one more. *)
let whoever_closes_their_window_during_a_run_types_in_the_next_one () =
  List.iter (fun (it_goes_into_the_dock, one_more_opens) ->
      let module S = Scene () in
      let their_window number left = S.Mac.window S.notes ~number ~title:"Recipes" { S.frame with left } [] in
      let (_ : element) = their_window 4 600. in
      let theirs = their_window 2 300. in
      let number = number_of (S.look 1) "button \"New\"" in
      S.new_note.does <- [ "AXPress", (fun () ->
          S.Mac.after 0.2 (fun () -> ignore (S.Mac.window S.notes ~number:3 ~title:"Drafts" S.frame [] : element));
          Ok ()) ];
      S.Mac.bring_up S.notes.pid;
      S.Mac.raise_window 4;
      S.Mac.raise_window 2;
      S.Mac.after 2. (fun () ->
          S.Mac.by_hand ();
          if it_goes_into_the_dock then begin
            set theirs "AXMinimized" (Flag true);
            S.Mac.change 2 (fun window -> { window with on_screen = false })
          end
          else S.Mac.close 2);
      let more = if one_more_opens then [ click [ on number ]; wait 2_000 ] else [] in
      went_well (S.run ([ click (there (10., 10.)); wait 4_000 ] @ more));
      check where "the next one is on top, with the keyboard" (4, Some 4) (S.on_top (), S.notes.main))
    [ false, false; false, true; true, false; true, true ]

(* What a step brings up has the keyboard before the run goes on there, whether or not it was open. *)
let a_run_that_goes_on_in_another_window_has_not_taken_theirs () =
  List.iter (fun was_open ->
      let module S = Scene () in
      let one_more number title left =
        ignore (S.Mac.window S.notes ~number ~title { S.frame with left } [] : element) in
      let drafts () = one_more 3 "Drafts" 1_100. in
      if was_open then drafts ();
      one_more 2 "Recipes" 1_000.;
      S.Mac.bring_up S.notes.pid;
      let number = number_of (S.look 1) "button \"New\"" in
      S.notes.main <- Some 2;
      S.new_note.does <- [ "AXPress", (fun () -> if was_open then S.Mac.raise_window 3 else drafts (); Ok ()) ];
      let goes_on = step "waitForWindow" [ "title", `String "Drafts" ] in
      went_well (S.run [ click [ on number ]; goes_on; click (there (10., 10.)) ]);
      check (list bool) "it has gone on there" [ true; true ]
        (List.map (fun (towards, _, _, _, _, _) -> towards = In_the_back { pid = 10; window = 3 }) (S.pointer ()));
      check (option int) "and theirs has the keyboard afterwards" (Some 2) S.notes.main) [ false; true ]

(* A window can be there without a colour, as the bar over one that fills the screen, and theirs can close. *)
type beside_theirs = Nothing_more | One_without_a_colour | One_that_closes

let no_step_waits_for_a_window_that_nobody_sees () =
  let seconds_with beside =
    let module S = Scene () in
    let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
    S.Mac.bring_up S.notes.pid;
    let number = number_of (S.look 1) "button \"New\"" in
    let one_more ~on_screen =
      ignore (S.Mac.window S.notes ~number:3 ~title:"Tip" ~on_screen { S.frame with left = 1_000. } [] : element) in
    (match beside with
     | Nothing_more -> ()
     | One_without_a_colour -> one_more ~on_screen:false; S.Mac.without_colour := [ 3 ]
     | One_that_closes -> one_more ~on_screen:true);
    S.notes.main <- Some (if beside = One_that_closes then 3 else 2);
    S.new_note.does <- [ "AXPress", (fun () ->
        if beside = One_that_closes && S.Mac.is_shown 3 then S.Mac.close 3;
        Ok ()) ];
    let began = !S.Mac.time in
    let press = click [ on number ] in
    went_well (S.run [ press; wait 4_000; press; press ]);
    !S.Mac.time -. began in
  let alone = seconds_with Nothing_more in
  List.iter (fun beside -> check bool "the run takes no longer" true (seconds_with beside -. alone < 0.5))
    [ One_without_a_colour; One_that_closes ]

(* macOS stays in the space that it is in when the app that comes to the front has a window there, too. *)
let somebody_with_a_window_in_each_space_has_the_same_one_again () =
  List.iter (fun front ->
      let module S = Scene () in
      S.open_mail ();
      let (_ : element) = S.Mac.window S.terminal ~number:71 ~title:"logs" { S.frame with left = 1_000. } [] in
      S.terminal.main <- Some 70;
      List.iter S.Mac.goes_to_another_space [ 71; 200 ];
      if front then went_well (S.run ~front ~window:(Some 200) [ click (there (10., 10.)) ])
      else begin
        let number = number_of (S.look 1) "button \"New\"" in
        S.new_note.does <- [ "AXPress", (fun () -> S.Mac.after 0.1 (fun () -> S.Mac.bring_up S.mail.pid); Ok ()) ];
        went_well (S.run [ click [ on number ] ])
      end;
      check int "the person has their app again" 7 !S.Mac.front;
      check (option int) "the keyboard is in their window" (Some 70) S.terminal.main;
      check bool "and its space shows" true (fst (S.Mac.with_number 70)).on_screen;
      let is_for_them (towards, _, _, _, _, _) = match towards with
        | In_the_back { pid; window = _ } -> pid = S.terminal.pid
        | In_front -> false in
      check bool "without a press in it" false (List.exists is_for_them (S.pointer ()))) [ true; false ]

(* Finder is in front of the bare desktop, and the window that it works in can be in another space. *)
let somebody_at_the_bare_desktop_stays_there () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.terminal ~number:71 ~layer:(-1) ~role:"AXScrollArea" S.frame [] in
  S.terminal.main <- Some 70;
  S.Mac.goes_to_another_space 70;
  went_well (S.run ~front:true [ click (there (10., 10.)) ]);
  check int "the person has their app again" 7 !S.Mac.front;
  check bool "and no other space comes" true (fst (S.Mac.with_number 71)).on_screen

let what_a_run_puts_into_the_dock_stays_there () =
  let module S = Scene () in
  S.Mac.bring_up 10;
  S.window.takes <- "AXMinimized" :: S.window.takes;
  S.Mac.on_press := (fun _ ->
      set S.window "AXMinimized" (Flag true);
      S.Mac.change 1 (fun window -> { window with on_screen = false }));
  went_well (S.run ~front:true [ click (there (10., 10.)) ]);
  check bool "also when somebody was in this window" true (get S.window "AXMinimized" = Flag true)

(* They work on one display. On the other one the run takes them to another space, or puts its window over theirs. *)
let each_display_shows_again_what_it_did () =
  List.iter (fun (is_elsewhere, fills) ->
      let module S = Scene () in
      S.Mac.edge := { x = 2_000.; y = 2_000. };
      S.Mac.second_display := Some { left = 2_000.; top = 0.; wide = 2_000.; high = 2_000. };
      let (_ : element) = S.Mac.window S.terminal ~number:71 ~title:"logs" { S.frame with left = 2_100. } [] in
      S.Mac.close 70;
      let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
      let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ secret ] in
      if is_elsewhere then S.Mac.goes_to_another_space 200;
      let fill number = step "fill" [ on number; "text", `String "s3cret" ] in
      went_well (S.run ~front:true ~window:(Some 200)
                   [ if fills then fill (number_of (S.look 200) "secure text field") else click (there (10., 10.)) ]);
      let of_others = List.filter (fun (window : window) -> window.pid <> 7) (S.Mac.windows ~on_screen_only:true) in
      check int "the same window is on top" 1 (List.hd of_others).number;
      check int "the person has their app again" 7 !S.Mac.front;
      check (option int) "and their window" (Some 71) S.terminal.main;
      check bool "and their cursor" true (!S.Mac.pointer = still))
    [ true, false; false, false; true, true; false, true ]

let what_only_rests_on_a_thing_needs_the_front () =
  let module S = Scene () in
  stops_at 0 (S.run [ step "hover" (there (10., 10.)) ]);
  S.nothing_is_sent ();
  went_well (S.run ~front:true [ step "hover" (there (10., 10.)) ])

let what_an_app_may_have_done_is_not_done_again () =
  let module S = Scene () in
  add S.window (S.button "Pay" (at 300. 210. 60. 20.) ~does:(fun () -> Error (Code (-25200))));
  stops_at 0 (S.run [ click [ on (number_of (S.look 1) "button \"Pay\"") ] ]);
  check int "no pointer comes after it" 0 (List.length (S.pointer ()))

let an_element_that_is_another_by_now_is_not_pressed () =
  let module S = Scene () in
  let send = S.button "Send" (at 300. 210. 60. 20.) in
  add S.window send;
  let number = number_of (S.look 1) "button \"Send\"" in
  set send "AXTitle" (Text "Delete");
  stops_at 0 (S.run [ click [ on number ] ]);
  S.nothing_is_sent ();
  (* The answer has told of the new name, so now it is what the Keeper means. *)
  went_well (S.run [ click [ on number ] ]);
  check int "it is pressed now" 1 (List.length !S.pressed)

(* What names a row is in a cell of it. *)
let table_row place inside =
  let row = element "AXRow" place and cell = element "AXCell" place in
  List.iter (add cell) inside;
  add row cell;
  row

let a_row_is_known_by_the_text_in_it () =
  let module S = Scene () in
  let place = at 720. 250. 100. 20. in
  add S.window (table_row place [ S.label "Rye" place ]);
  went_well (S.run [ click [ on (number_of (S.look 1) "row \"Rye\"") ] ]);
  check int "it is pressed" 2 (List.length (S.pointer ()))

(* Some apps name the cell in place of the row, and have rows for the room between others. *)
let a_row_with_one_cell_is_that_cell () =
  let module S = Scene () in
  let place = at 720. 250. 100. 20. in
  let row = table_row place [ S.button "Eject" place ] in
  let name_cell name = List.iter (fun cell -> set cell "AXTitle" (Text name)) (inside row) in
  name_cell "Backup";
  add S.window row;
  add S.window (table_row [] []);
  let told = S.look 1 in
  let rows = List.filter (fun line -> has line "] row") (String.split_on_char '\n' told.words) in
  check int "it has one line" 1 (List.length rows);
  check bool "with the name of its cell" true (tells told "row \"Backup\"" && not (tells told "cell"));
  name_cell "Photos";
  stops_at 0 (S.run [ click [ on (number_of told "button \"Eject\"") ] ]);
  S.nothing_is_sent ()

(* An app can say of every row that it has the focus. *)
let one_element_has_the_focus () =
  let module S = Scene () in
  let place = at 720. 250. 100. 20. in
  let row = table_row place [ S.label "Rye" place ] in
  set row "AXFocused" (Flag true);
  add S.window row;
  went_well (S.run [ click [ on (number_of (S.look 1) "text area") ] ]);
  let told = S.look 1 in
  let has_it called = has (line_of told called) "focused" in
  check (list bool) "the field that was clicked, and no row" [ true; false ] [ has_it "text area"; has_it "row \"Rye\"" ]

(* Chromium says of what is scrolled out of view that it is at the edge, and one point wide or high. *)
let a_scrolled_control_must_still_be_usable () =
  let module S = Scene () in
  let send = S.button ~by_app:false "Send" (at 300. 210. 60. 20.) in
  add S.window send;
  let told = S.look 1 in
  let button = number_of told "button \"Send\"" and field = number_of told "text area" in
  let place it position = List.iter (fun (key, value) -> set it key value) position in
  let away it = place it (at 300. 200. 60. 1.) in
  away send;
  away S.body;
  stops_at 0 (S.run [ step "fill" [ on field; "text", `String "Oats" ] ]);
  check string "an unsuccessful scroll cannot write the old field" "Slow bread" (held S.body);
  send.does <- [ "AXScrollToVisible", (fun () ->
      place send (at 300. 210. 60. 20.); set send "AXEnabled" Unread; Ok ()) ];
  S.body.does <- [ "AXScrollToVisible", (fun () ->
      place S.body (at 110. 250. 600. 500.); set S.body "AXEnabled" (Flag false); Ok ()) ];
  stops_at 0 (S.run [ click [ on button ] ]);
  stops_at 0 (S.run [ step "fill" [ on field; "text", `String "Rye" ] ]);
  check string "a newly disabled field keeps its text" "Slow bread" (held S.body);
  S.nothing_is_sent ()

let what_is_out_of_view_in_a_page_comes_into_view_first () =
  let module S = Scene () in
  let send = S.button ~by_app:false "Send" (at 300. 210. 60. 20.) in
  add S.window send;
  let first = S.look 1 in
  let put it place = List.iter (fun (name, value) -> set it name value) place in
  let scroll_away it ~back =
    put it (at 300. 200. 60. 1.);
    it.does <- [ "AXScrollToVisible", (fun () -> put it back; Ok ()) ] in
  scroll_away send ~back:(at 700. 500. 60. 20.);
  scroll_away S.body ~back:(at 110. 250. 600. 500.);
  let is_away it = match frame_of it with Some { high; _ } -> high = 1. | None -> false in
  S.Mac.on_write := (fun it _ -> if is_away it then Error Not_offered else Ok ());
  let told = S.look 1 in
  check (list bool) "a list has neither" [ false; false ] [ tells told "button \"Send\""; tells told "text area" ];
  went_well (S.run [ click [ on (number_of first "button \"Send\"") ];
                     step "fill" [ on (number_of first "text area"); "text", `String "Rye" ] ]);
  check (list bool) "the press goes where it is then" [ true; true ]
    (List.map (fun (_, _, on_screen, _, _, _) -> on_screen = { x = 730.; y = 510. }) (S.pointer ()));
  check string "and so does the text" "Rye" (held S.body);
  scroll_away S.body ~back:(at 110. 250. 600. 500.);
  check bool "what has the keyboard is told all the same" true (has (line_of (S.look 1) "text area") "focused")

(* A bar stays where it is while a page scrolls below it, and a notice lies over what it tells of. *)
let what_lies_over_an_element_does_not_get_its_press () =
  let module S = Scene () in
  let save = S.button ~by_app:false "Save" (at 720. 250. 100. 20.) and over = S.button "Delete" (at 750. 240. 40. 40.) in
  List.iter (add S.window) [ save; over ];
  let number = number_of (S.look 1) "button \"Save\"" in
  let drag = step "drag" [ "from", `Assoc [ on number ]; "to", `Assoc (there (300., 300.)) ] in
  List.iter (fun (front, use) -> stops_at 0 (S.run ~front [ use ]))
    [ false, click [ on number ]; true, click [ on number ]; false, drag; true, step "hover" [ on number ];
      false, step "scroll" [ on number; "down", `Int 300 ] ];
  S.nothing_is_sent ();
  let goes_to label place =
    let before = List.length (S.pointer ()) in
    went_well (S.run [ click [ on number ] ]);
    let ways = List.filteri (fun at _ -> at >= before) (S.pointer ()) in
    check (list bool) label [ true; true ] (List.map (fun (_, _, on_screen, _, _, _) -> on_screen = place) ways) in
  let moves it left top = S.Mac.after 0.5 (fun () -> set it "AXPosition" (Place { x = left; y = top })) in
  moves over 750. 500.;
  goes_to "it is pressed when that has gone" { x = 770.; y = 260. };
  set over "AXPosition" (Place { x = 750.; y = 240. });
  (* The page has scrolled, and its app tells of that by then. *)
  moves save 720. 400.;
  goes_to "or where it is itself by then" { x = 770.; y = 410. }

let what_is_in_an_element_or_around_it_does_not_lie_over_it () =
  let module S = Scene () in
  let place = at 720. 250. 100. 20. in
  let row = table_row place [ S.label "Rye" place ] in
  add S.window row;
  let open_it = click [ on (number_of (S.look 1) "row \"Rye\"") ] ~more:[ "count", `Int 2 ] in
  went_well (S.run [ open_it ]);
  (* Not every app says more than which window it is. *)
  S.Mac.says_is_there := (fun _ _ -> Some S.window);
  went_well (S.run [ open_it ]);
  check int "both times" 8 (List.length (S.pointer ()))

(* Chrome has a group without a name over its tabs, and Safari shows an address as a text over the field for it. A button
   can have a picture for a name, and what a page shows as a text can be there to be pressed. *)
let only_what_takes_a_press_is_in_the_way () =
  let place = at 720. 250. 100. 20. in
  let is_reached_below (role, has, does) =
    let module S = Scene () in
    let over = element role (has @ place) ~does:(List.map (fun action -> action, S.note "over") does) in
    List.iter (add S.window) [ S.button ~by_app:false "Rye" place; over ];
    let is_pressed = failed_at (S.run [ click [ on (number_of (S.look 1) "button \"Rye\"") ] ]) = None in
    check int "nothing goes out for a step that fails" (if is_pressed then 2 else 0) (List.length (S.pointer ()));
    is_pressed in
  check (list bool) "what is only drawn there lets it through" [ true; true; true ]
    (List.map is_reached_below
       [ "AXGroup", [], []; "AXStaticText", [ "AXValue", Text "rye.example" ], []; "AXImage", [ "AXTitle", Text "Ear" ], [] ]);
  check (list bool) "and what takes one does not" [ false; false; false ]
    (List.map is_reached_below
       [ "AXButton", [], []; "AXGroup", [ "AXTitle", Text "Delete this?" ], [];
         "AXStaticText", [ "AXValue", Text "Buy" ], [ "AXPress" ] ])

(* A press in the back goes to a window by its number. In front it goes to what is on top. *)
let a_popover_is_in_the_way_only_in_front () =
  let module S = Scene () in
  let place = at 720. 250. 60. 20. in
  add S.window (S.button ~by_app:false "Save" place);
  let number = number_of (S.look 1) "button \"Save\"" in
  let there = { left = 700.; top = 240.; wide = 150.; high = 90. } in
  add S.window (S.Mac.window S.notes ~number:3 ~role:"AXPopover" there [ S.button "Inside" place ]);
  went_well (S.run [ click [ on number ] ]);
  let ways = S.pointer () in
  check (list bool) "the window gets it" [ true; true ]
    (List.map (fun (towards, _, _, _, _, _) -> towards = In_the_back { pid = 10; window = 1 }) ways);
  stops_at 0 (S.run ~front:true [ click [ on number ] ]);
  check int "and nothing gets the other one" (List.length ways) (List.length (S.pointer ()))

(* macOS asks no app about a window in another space, and the elements in it do not say which of two is on top. *)
let of_two_things_in_one_place_only_front_presses_one () =
  List.iter (fun (role, has, does) ->
      let module S = Scene () in
      let below = element role (has @ at 150. 240. 40. 40.) ~does:(List.map (fun action -> action, S.note "below") does) in
      let save = S.button ~by_app:false "Save" (at 120. 250. 100. 20.) in
      let link = S.button ~by_app:false "Link" (at 300. 250. 60. 20.) in
      let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ below; save; link ] in
      S.Mac.goes_to_another_space 200;
      let told = S.look 200 in
      let twice ?front called =
        S.run ?front ~window:(Some 200) [ click [ on (number_of told called) ] ~more:[ "count", `Int 2 ] ] in
      let are_pressed label places =
        check bool label true
          (List.for_all (fun (_, _, on_screen, _, _, _) -> List.mem on_screen places) (S.pointer ())
           && List.for_all (fun place -> List.exists (fun (_, _, it, _, _, _) -> it = place) (S.pointer ())) places) in
      stops_at 0 (twice "button \"Save\"");
      S.nothing_is_sent ();
      went_well (twice "button \"Link\"");
      are_pressed "what has its place for itself is pressed there" [ { x = 330.; y = 260. } ];
      went_well (twice ~front:true "button \"Save\"");
      are_pressed "and the upper one of the two in front" [ { x = 330.; y = 260. }; { x = 170.; y = 260. } ])
    [ "AXButton", [ "AXTitle", Text "Delete" ], []; "AXGroup", [], [ "AXPress" ] ]

(* An app can have more in a window than anybody reads. *)
let what_lies_over_a_thing_in_another_space_has_to_be_known () =
  let module S = Scene () in
  let link = S.button ~by_app:false "Link" (at 300. 250. 60. 20.) in
  let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ link ] in
  S.Mac.goes_to_another_space 200;
  let told = S.look 200 in
  let by_number = [ on (number_of told "button \"Link\"") ] and by_place = there (place_of told "button \"Link\"") in
  let run ?front step = S.run ?front ~window:(Some 200) [ step ] in
  set inbox "AXChildren" (elements (link :: List.init 20_000 (fun _ -> S.label "Rye" (at 500. 500. 40. 20.))));
  let presses where =
    [ click where ~more:[ "count", `Int 2 ];
      step "drag" [ "from", `Assoc where; "to", `Assoc (there (300., 300.)) ] ] in
  let scroll where = step "scroll" (("down", `Int 300) :: where) in
  List.iter (fun press -> stops_at 0 (run press)) (presses by_number);
  S.nothing_is_sent ();
  List.iter (fun press -> went_well (run ~front:true press)) (presses by_number @ presses by_place);
  List.iter (fun use -> went_well (run use)) (scroll by_number :: scroll by_place :: presses by_place);
  (* A popover takes what comes to its place, and nobody has read that there is one. *)
  let place = { left = 280.; top = 240.; wide = 100.; high = 60. } in
  let popover = S.Mac.window S.mail ~number:201 ~role:"AXPopover" place [] in
  add inbox popover;
  S.Mac.goes_to_another_space 201;
  let sent = List.length (S.Mac.input ()) in
  List.iter (fun use -> stops_at 0 (run use)) (scroll by_place :: presses by_place);
  check int "nothing goes there" sent (List.length (S.Mac.input ()));
  set inbox "AXChildren" (elements (popover :: inside inbox));
  went_well (run (click by_place));
  let towards, _, _, _, _, _ = last (S.pointer ()) in
  check bool "a press goes to one that was read" true (towards = In_the_back { pid = S.mail.pid; window = 201 })

(* macOS lists only that one then. *)
let a_window_in_another_space_is_known_when_another_one_has_opened () =
  let module S = Scene () in
  let answer = S.button "Answer" (at 110. 210. 60. 24.) and delete = S.button "Delete" (at 150. 240. 40. 40.) in
  let save = S.button ~by_app:false "Save" (at 120. 250. 100. 20.) in
  let link = S.button ~by_app:false "Link" (at 300. 250. 60. 20.) in
  let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ answer; delete; save; link ] in
  S.Mac.goes_to_another_space 200;
  let opened = ref 200 in
  let open_another () =
    incr opened;
    let (_ : element) = S.Mac.window S.mail ~number:!opened ~title:"Re: Rye" S.frame [] in
    S.Mac.goes_to_another_space !opened in
  answer.does <- [ "AXPress", (fun () -> open_another (); Ok ()) ];
  let told = S.look 200 in
  let on_ called = on (number_of told ("button \"" ^ called ^ "\"")) in
  let after_that step = S.run ~window:(Some 200) [ click [ on_ "Answer" ]; step ] in
  let press_twice called = click [ on_ called ] ~more:[ "count", `Int 2 ] in
  stops_at 1 (after_that (press_twice "Save"));
  S.nothing_is_sent ();
  went_well (after_that (press_twice "Link"));
  went_well (after_that (step "waitForText" [ "text", `String "Link" ]));
  S.Mac.after 1. open_another;
  S.Mac.after 2. (fun () -> add inbox (S.label "Sent" (at 700. 250. 60. 20.)));
  went_well (S.run ~window:(Some 200) [ step "waitForText" [ "text", `String "Sent" ] ])

(* macOS lists only their window then, and the run can wait. *)
let somebody_in_the_same_app_keeps_the_keyboard_while_a_run_waits () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
  S.Mac.goes_to_another_space 1;
  S.Mac.bring_up 10;
  let has_it = ref [] in
  S.Mac.after 1. (fun () -> S.Mac.by_hand (); S.Mac.raise_window 2);
  List.iter (fun later -> S.Mac.after later (fun () -> has_it := S.notes.main :: !has_it)) [ 2.; 3.; 4. ];
  S.Mac.after 5. (fun () -> S.Mac.by_hand (); S.Mac.bring_up 7);
  S.Mac.after 6. (fun () -> add S.window (S.label "Baked" (at 700. 250. 60. 20.)));
  went_well (S.run [ step "waitForText" [ "text", `String "Baked" ] ]);
  check (list (option int)) "their window has it" [ Some 2; Some 2; Some 2 ] !has_it

(* What a list says is "Delete", a text without a name, a box with a mark: the same words for another thing. *)
let what_stands_for_another_thing_by_now_is_not_pressed () =
  let module S = Scene () in
  let place = at 720. 250. 100. 20. in
  let name = S.label "Rye" place in
  let loud = element "AXCheckBox" (("AXTitle", Text "Loud") :: ("AXValue", Number 0.) :: at 720. 290. 100. 20.)
      ~does:[ "AXPress", S.note "Loud" ] in
  add S.window (table_row place [ name; S.button "Delete" place ]);
  add S.window loud;
  let first = S.look 1 in
  let once called ~change use =
    let number = number_of first called in
    change ();
    stops_at 0 (S.run [ use number ]);
    (* The answer has told what it is now. *)
    went_well (S.run [ use number ]) in
  let press number = click [ on number ] in
  (* A list that scrolls shows another row with what it has. *)
  once "button \"Delete\"" press ~change:(fun () -> set name "AXValue" (Text "Oat"));
  once "check box \"Loud\"" press ~change:(fun () -> set loud "AXValue" (Number 1.));
  check (list string) "each only when it was the one that was read" [ "Delete"; "Loud" ] !S.pressed;
  once "text area" (fun number -> step "fill" [ on number; "text", `String "Rye" ])
    ~change:(fun () -> set S.body "AXValue" (Text "Fast bread"));
  check string "and so for a text" "Rye" (held S.body)

(* An app can be too slow to be asked for all of them before the run begins. *)
let what_has_changed_before_a_run_is_not_used_later_in_it () =
  List.iter (fun reading_takes ->
      let module S = Scene () in
      let told = S.look 1 in
      let body = number_of told "text area" in
      set S.body "AXValue" (Text "Fast bread");
      S.Mac.reading_takes := reading_takes;
      stops_at 1 (S.run [ click [ on (number_of told "button \"New\"") ];
                          step "fill" [ on body; "text", `String "Rye" ] ]);
      check string "it has the text that nobody has read" "Fast bread" (held S.body)) [ 0.; 0.6 ]

(* A press would turn it back, and the last look shows it as it was before. *)
let what_another_step_has_turned_on_is_not_turned_off () =
  let module S = Scene () in
  let one = element "AXCheckBox" (("AXTitle", Text "One") :: ("AXValue", Number 0.) :: at 720. 250. 100. 20.)
      ~does:[ "AXPress", S.note "One" ] in
  add S.window one;
  add S.window (S.button "All" (at 720. 290. 60. 20.) ~does:(fun () -> set one "AXValue" (Number 1.); Ok ()));
  let told = S.look 1 in
  let press called = click [ on (number_of told called) ] in
  stops_at 1 (S.run [ press "button \"All\""; press "check box \"One\"" ]);
  check (list string) "it is still on" [] !S.pressed;
  (* The answer has told that it is. *)
  went_well (S.run [ press "check box \"One\"" ]);
  check (list string) "and now it is meant" [ "One" ] !S.pressed

let a_run_goes_on_with_what_it_has_changed_itself () =
  let module S = Scene () in
  let play = S.button "Play" (at 300. 210. 60. 20.) in
  play.does <- [ "AXPress", (fun () -> set play "AXTitle" (Text "Pause"); S.note "Play" ()) ];
  add S.window play;
  let number = number_of (S.look 1) "button \"Play\"" in
  went_well (S.run [ click [ on number ]; click [ on number ] ]);
  check int "twice" 2 (List.length !S.pressed);
  add S.window (S.button "Clear" (at 720. 290. 60. 20.) ~does:(fun () -> set S.body "AXValue" (Text ""); Ok ()));
  let size name is_on top =
    element "AXRadioButton" (("AXTitle", Text name) :: ("AXValue", Number is_on) :: at 720. top 100. 20.) in
  let small = size "Small" 1. 320. and large = size "Large" 0. 350. in
  let choose it other = [ "AXPress", (fun () -> set it "AXValue" (Number 1.); set other "AXValue" (Number 0.); Ok ()) ] in
  small.does <- choose small large;
  large.does <- choose large small;
  List.iter (add S.window) [ small; large ];
  let told = S.look 1 in
  let press called = click [ on (number_of told called) ] in
  went_well (S.run [ press "button \"Clear\""; step "fill" [ on (number_of told "text area"); "text", `String "Rye" ];
                     press "radio button \"Large\""; press "radio button \"Small\"" ]);
  check string "the text that it has cleared" "Rye" (held S.body);
  check bool "and there and back" true (get small "AXValue" = Number 1.)

let nobody_presses_a_number_that_they_were_not_told () =
  let module S = Scene () in
  let number = number_of (S.look 1) "button \"New\"" in
  stops_at 0 (S.run ~keeper:"bob" [ click [ on number ] ]);
  S.nothing_is_sent ()

(* Whoever approves a run has not seen the lists that its numbers come from. *)

let words_of = function
  | Ok { Context.in_words; window } -> in_words, window
  | Error why -> Alcotest.failf "the run is refused: %s" why

let steps_in words = Yojson.Safe.Util.to_list (member "steps" words)
let element_in step = Yojson.Safe.Util.to_string (member "element" step)

let a_run_says_what_its_numbers_stand_for () =
  let module S = Scene () in
  add S.window (table_row (at 720. 250. 160. 20.)
                  [ S.label "Rye" (at 720. 250. 60. 20.); S.button "Delete" (at 800. 250. 60. 20.) ]);
  let told = S.look 1 in
  let delete = on (number_of told "button \"Delete\"") and page = on (number_of told "text area") in
  let typed = write "window 1, element 2" in
  let words, window =
    words_of (S.stands_for [ click [ delete ]; step "drag" [ "from", `Assoc [ page ]; "to", `Assoc [ delete ] ]; typed ]) in
  check bool "the window" true (window = Some { Context.app = "Notes"; title = "Bread" });
  check bool "its number has the app" true (has (Yojson.Safe.Util.to_string (member "window" words)) "Notes");
  (match steps_in words with
   | [ pressed; dragged; as_it_was ] ->
     check (list bool) "a button, and the row that it is for" [ true; true ]
       (List.map (has (element_in pressed)) [ "Delete"; "Rye" ]);
     check bool "what has no name by what it holds" true (has (element_in (member "from" dragged)) "Slow bread");
     check bool "both ends of a drag" true (has (element_in (member "to" dragged)) "Delete");
     check bool "a text is as it was" true (as_it_was = typed)
   | steps -> Alcotest.failf "it has %d steps" (List.length steps));
  let opens = [ step "open" [ "app", `String "Notes" ]; choose [ "File"; "New" ] ] in
  let words, window = words_of (S.stands_for ~window:None opens) in
  check bool "one that opens its window has none yet" true (window = None && steps_in words = opens);
  S.nothing_is_sent ()

let a_run_says_what_is_at_its_places () =
  let module S = Scene () in
  let sheet = element "AXSheet" (at 720. 240. 160. 100.) in
  add sheet (S.button "Discard" (at 740. 260. 60. 20.));
  List.iter (add S.window) [ sheet; S.button "Save" (at 740. 260. 60. 20.) ];
  let press = click (there (660., 70.)) and beside = `Assoc (there (650., 500.)) in
  let drag = step "drag" [ "from", `Assoc (there (300., 300.)); "to", beside ] in
  let steps = [ press; drag; step "screenshot" [ area 0 50 600 500 ]; step "waitForWindow" []; press ] in
  let told () = steps_in (fst (words_of (S.stands_for steps))) in
  check bool "they stay as they are in a window that was not looked at" true (told () = steps);
  let (_ : answer) = S.look 1 in
  (match told () with
   | pressed :: dragged :: others ->
     let on_what it = Yojson.Safe.Util.to_string (member "y" it) in
     check bool "the button of the sheet, and not the one below it" true (has (on_what pressed) "Discard");
     check bool "where a drag starts" true (has (on_what (member "from" dragged)) "text area");
     check bool "nothing where there is nothing" true (member "to" dragged = beside);
     check bool "nor for a picture, or in a window that is still to open" true
       (others = List.filteri (fun at _ -> at > 1) steps)
   | [ _ ] | [] -> Alcotest.fail "the steps are gone");
  S.nothing_is_sent ()

(* An approval is for these words. *)
let a_run_says_the_same_while_it_does_the_same () =
  let module S = Scene () in
  let name = element "AXTextField" (("AXTitle", Text "Name") :: ("AXValue", Text "Rye") :: at 720. 250. 100. 20.)
  and loud = element "AXCheckBox" (("AXTitle", Text "Loud") :: ("AXValue", Number 0.) :: at 720. 290. 100. 20.) in
  List.iter (add S.window) [ name; loud ];
  let told = S.look 1 in
  let steps = List.map (fun it -> click [ on (number_of told it) ]) [ "text field \"Name\""; "check box \"Loud\"" ] in
  let now () = let (_ : answer) = S.look 1 in words_of (S.stands_for steps) in
  let before, _ = now () in
  set name "AXValue" (Text "Oat");
  S.Mac.change 1 (fun (window : window) -> { window with title = "Oat" });
  let after, window = now () in
  check bool "a field holds another text, in a window with another title" true (after = before);
  check bool "and that title is told beside it" true (window = Some { Context.app = "Notes"; title = "Oat" });
  set loud "AXValue" (Number 1.);
  check bool "the same press would turn it off by now" false (fst (now ()) = before);
  set loud "AXValue" (Number 0.);
  set name "AXTitle" (Text "Delete all");
  check bool "the number stands for another thing" false (fst (now ()) = before)

let a_run_that_nobody_can_make_is_refused_before_anybody_is_asked () =
  let module S = Scene () in
  let press = [ click [ on (number_of (S.look 1) "button \"New\"") ] ] in
  let refused label told = check bool label true (Result.is_error told) in
  refused "a number that there is not" (S.stands_for [ click [ on 999 ] ]);
  refused "a number that another Keeper was told" (S.stands_for ~keeper:"bob" press);
  refused "a step that there is not" (S.stands_for [ step "paint" [] ]);
  S.Mac.may_use := false;
  refused "without the permission of macOS" (S.stands_for press);
  S.Mac.may_use := true;
  S.Mac.close 1;
  refused "a window that is closed" (S.stands_for press);
  S.nothing_is_sent ()

let a_text_view_can_take_text_without_an_enabled_flag () =
  let module S = Scene () in
  let label = S.label "Label" (at 520. 210. 80. 20.) in
  set label "AXEnabled" (Flag false);
  label.does <- [ "AXPress", S.note "label" ];
  add S.window label;
  let told = S.look 1 in
  let body = number_of told "text area" in
  check bool "the app supplies no AXEnabled for its editor" true (get S.body "AXEnabled" = Nothing);
  went_well (S.run [ click [ on body ]; step "fill" [ on body; "text", `String "Rye" ] ]);
  check string "the writable editor took the text" "Rye" (held S.body);
  went_well (S.run [ click [ on (number_of told "static text \"Label\"") ] ]);
  check (list string) "a static label still names a place" [ "label" ] !S.pressed;
  set S.body "AXEnabled" (Flag false);
  let disabled = number_of (S.look 1) "text area" in
  set S.body "AXEnabled" Nothing;
  stops_at 0 (S.run [ step "fill" [ on disabled; "text", `String "Bread" ] ]);
  check string "losing a disabled flag cannot re-enable the editor" "Rye" (held S.body)

let a_view_can_be_pressed_without_an_enabled_flag () =
  let module S = Scene () in
  let screen = S.field ~takes_text:false "$ " (at 720. 250. 100. 20.) in
  set screen "AXTitle" (Text "Shell");
  screen.does <- [ "AXPress", S.note "terminal" ];
  let group = element "AXGroup" (("AXTitle", Text "Tools") :: at 720. 280. 100. 20.)
      ~does:[ "AXPress", S.note "group" ] in
  add S.window screen;
  add S.window group;
  set S.new_note "AXEnabled" Nothing;
  let told = S.look 1 in
  let press name = click [ on (number_of told name) ] in
  List.iter (fun view -> check bool "no enabled flag" true (get view "AXEnabled" = Nothing))
    [ screen; group; S.new_note ];
  went_well (S.run [ press "text area \"Shell\""; press "group \"Tools\""; press "button \"New\"" ]);
  check (list string) "even views that take no text can take a press"
    [ "terminal"; "group"; "New" ] !S.pressed

let a_control_with_an_unreadable_state_is_not_used () =
  let module S = Scene () in
  let told = S.look 1 in
  let button = number_of told "button \"New\"" and body = number_of told "text area" in
  let fill = step "fill" [ on body; "text", `String "Rye" ] in
  let press = click [ on button ] in
  List.iter (fun answer ->
      set S.new_note "AXEnabled" answer;
      set S.body "AXEnabled" answer;
      stops_at 0 (S.run [ press ]);
      stops_at 0 (S.run [ fill ]);
      check string "the field was not written" "Slow bread" (held S.body);
      S.nothing_is_sent ()) [ Unread; Text "true"; Number 1. ];
  S.Mac.omits_enabled_in_bulk := true;
  List.iter (fun problem ->
      S.Mac.enabled_error := Some problem;
      stops_at 0 (S.run [ press ]);
      stops_at 0 (S.run [ fill ]);
      check string "no change after a read error" "Slow bread" (held S.body);
      S.nothing_is_sent ()) [ No_answer; Gone; Not_offered; Code 19 ];
  S.Mac.enabled_error := None;
  set S.new_note "AXEnabled" (Flag false);
  stops_at 0 (S.run [ press ]);
  S.nothing_is_sent ();
  set S.new_note "AXEnabled" (Flag true);
  set S.body "AXEnabled" (Flag true);
  went_well (S.run [ press; fill ]);
  check (list string) "the recovered button accepts one press" [ "New" ] !S.pressed;
  check string "the recovered field accepts the text" "Rye" (held S.body)

let losing_the_flag_does_not_enable_a_control () =
  let module S = Scene () in
  set S.new_note "AXEnabled" (Flag false);
  let number = number_of (S.look 1) "button \"New\"" in
  S.Mac.on_sleep := (fun () -> set S.new_note "AXEnabled" Nothing);
  stops_at 0 (S.run [ click [ on number ] ]);
  S.nothing_is_sent ()

let a_disabled_element_is_not_pressed () =
  let module S = Scene () in
  set S.new_note "AXEnabled" (Flag false);
  let number = number_of (S.look 1) "button \"New\"" in
  stops_at 0 (S.run [ click [ on number ] ]);
  S.nothing_is_sent ();
  went_well (S.run ~front:true [ step "hover" [ on number ] ])

(* The same numbers would be another place. *)
let a_place_in_a_window_of_another_size_is_not_clicked () =
  let module S = Scene () in
  let (_ : answer) = S.look 1 in
  let narrower (window : window) = { window with frame = { window.frame with wide = 500. } } in
  S.Mac.change 1 narrower;
  stops_at 0 (S.run [ click (there (400., 20.)) ]);
  S.nothing_is_sent ();
  went_well (S.run [ click (there (400., 20.)) ])

let a_place_outside_of_the_window_is_not_clicked () =
  let module S = Scene () in
  stops_at 0 (S.run [ click (there (801., 20.)) ]);
  S.nothing_is_sent ()

(* To bring a row into view the list scrolls, and then the other row is somewhere else. *)
let a_drag_starts_where_things_are_by_then () =
  let module S = Scene () in
  let part_in_view = element "AXScrollArea" (at 110. 300. 200. 100.) in
  let row name top = element "AXRow" (("AXTitle", Text name) :: at 110. (300. +. top) 200. 20.) in
  let rye = row "Rye" 30. and oat = row "Oat" 70. and corn = row "Corn" 400. in
  let scroll by =
    List.iter (fun row -> match get row "AXPosition" with
        | Place { x; y } -> set row "AXPosition" (Place { x; y = y -. by })
        | _ -> Alcotest.fail "a row has a place") [ rye; oat; corn ] in
  let shows row by = row.does <- [ "AXScrollToVisible", (fun () -> scroll by; Ok ()) ] in
  List.iter (add part_in_view) [ rye; oat; corn ];
  add S.window part_in_view;
  scroll 340.;
  let corn_is = number_of (S.look 1) "row \"Corn\"" in
  scroll (-340.);
  let told = S.look 1 in
  let rye_is = number_of told "row \"Rye\"" and oat_is = number_of told "row \"Oat\"" in
  let drag from to_ = step "drag" [ "from", `Assoc [ on from ]; "to", `Assoc [ on to_ ] ] in
  scroll (-35.);
  shows oat 25.;
  went_well (S.run [ drag rye_is oat_is ]);
  let way = List.map (fun (_, motion, on_screen, _, _, _) -> motion, on_screen) (S.pointer ()) in
  check bool "from the one to the other, as they are now" true
    (List.hd way = (Down Left, { x = 210.; y = 350. }) && last way = (Up Left, { x = 210.; y = 390. }));
  shows corn 315.;
  stops_at 0 (S.run [ drag rye_is corn_is ]);
  check int "two that are never in view together are not dragged" (List.length way) (List.length (S.pointer ()))

(* -- A run. -- *)

let a_run_ends_at_the_first_step_that_fails () =
  let module S = Scene () in
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; click [ on 999 ]; click [ on number ] ] in
  stops_at 1 ran;
  check int "nothing after it is done" 1 (List.length !S.pressed);
  check int "the Keeper sees where that left the window" 1 (List.length ran.pictures)

let the_end_tells_what_is_new () =
  let module S = Scene () in
  let row = S.button "Untitled" (at 720. 250. 100. 20.) in
  S.new_note.does <- [ "AXPress", (fun () -> add S.window row; Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ] ] in
  let untitled = number_of ran "button \"Untitled\"" in
  check bool "what was known is not told again" false (has ran.words "Slow bread");
  went_well (S.run [ click [ on untitled ] ]);
  check (list string) "its number can be used at once" [ "Untitled" ] !S.pressed;
  set row "AXTitle" (Text "Rye");
  let ran = S.run [ wait 10 ] in
  check int "a change is told under the same number" untitled (number_of ran "button \"Rye\"")

(* Whoever goes by the places in an older list has to hear that they are old. *)
let what_has_moved_is_told_once () =
  let module S = Scene () in
  let (_ : answer) = S.look 1 in
  let said () = (S.run [ wait 10 ]).words in
  let nothing_new = said () in
  List.iter (fun (key, value) -> set S.new_note key value) (at 410. 210. 60. 24.);
  check bool "the Keeper hears of it" false (said () = nothing_new);
  check string "and not a second time" nothing_new (said ())

(* A window can have more elements than an answer has room for. *)
let what_had_no_room_does_not_come_back_as_news () =
  let module S = Scene () in
  let name = Printf.sprintf "Row %03d of a long list of things to bake" in
  let row at_ = S.button (name at_) (at (110. +. Float.of_int (at_ mod 20 * 30)) (260. +. Float.of_int (at_ / 20 * 15)) 25. 12.) in
  let all = List.init 500 row in
  List.iter (add S.window) all;
  let told = S.look 1 in
  check (list bool) "there is room for the first ones only" [ true; false ] (List.map (has told.words) [ name 0; name 499 ]);
  let ran = S.run [ wait 10 ] in
  check bool "none of them is news" false (has ran.words "of a long list");
  set (last all) "AXTitle" (Text "Row 499 is baked");
  let ran = S.run [ wait 10 ] in
  check bool "a change in one is" true (tells ran "button \"Row 499 is baked\"");
  check bool "and nothing else" false (has ran.words "of a long list")

let the_picture_waits_until_the_app_has_drawn () =
  let module S = Scene () in
  let begins = ref infinity in
  S.new_note.does <- [ "AXPress", (fun () ->
      begins := !S.Mac.time;
      S.Mac.after 1.2 (fun () -> S.Mac.drawing := 1);
      Ok ()) ];
  S.Mac.grey := (fun _ x _ ->
      let moves = !S.Mac.time >= !begins && !S.Mac.time < !begins +. 1.2 in
      if moves && x > 50 then Char.chr (Float.to_int (!S.Mac.time *. 1000.) mod 200) else 'g');
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ] ] in
  let drawing, _, _, _ = drawn (last ran.pictures) in
  check int "it shows the end of it" 1 drawing

let what_never_rests_does_not_hold_a_run_up () =
  let module S = Scene () in
  S.Mac.grey := (fun _ x _ -> if x > 50 then Char.chr (Float.to_int (!S.Mac.time *. 1000.) mod 200) else 'g');
  went_well (S.run [ click (there (10., 10.)); step "waitForQuiet" [] ]);
  check bool "it goes on after some seconds" true (!S.Mac.time < 30.)

let a_caret_that_blinks_is_no_movement () =
  let module S = Scene () in
  S.Mac.grey := (fun _ x _ -> if x = 30 && Float.rem !S.Mac.time 1. > 0.5 then 'z' else 'g');
  went_well (S.run [ step "waitForQuiet" [] ]);
  check bool "the run does not wait for it" true (!S.Mac.time < 2.)

let a_window_rests_once_for_all_that_look_at_it () =
  let module S = Scene () in
  let press = click (there (10., 10.)) and quiet = step "waitForQuiet" [] in
  let (_ : float) = S.time_of [ press ] in
  check (Alcotest.float 0.01) "nobody waits a second time" (S.time_of [ press; quiet ])
    (S.time_of [ press; quiet; screenshot; quiet ]);
  let began = !S.Mac.time in
  let ran = S.run [ quiet ] in
  let rests_after = Yojson.Safe.Util.to_number (member "rests_after_ms" (List.hd (rows "completed" ran))) in
  check (Alcotest.float 0.01) "nor for the last picture" (rests_after /. 1000.) (!S.Mac.time -. began)

(* It fills in another field, and a button goes by what it knows. *)
let an_app_goes_by_a_text_before_the_next_step () =
  let module S = Scene () in
  let field called top =
    let it = S.field "" (at 720. top 100. 20.) in
    set it "AXTitle" (Text called);
    add S.window it;
    it in
  let code = field "Code" 250. and town = field "Town" 290. in
  let known = ref "" and saved = ref "" in
  let holds_now it text =
    set it "AXSelectedTextRange" (Span (0, String.length (held it)));
    S.Mac.write_over it text in
  code.keeps <- Some (fun name value -> match name, value with
      | "AXSelectedText", Text text ->
        S.Mac.write_over code text;
        S.Mac.after 0.15 (fun () -> known := held code; holds_now town "Rome")
      | "AXFocused", Flag true -> S.Mac.put_caret code
      | _ -> set code name value);
  add S.window (S.button "Save" (at 720. 330. 100. 20.) ~does:(fun () -> saved := !known; Ok ()));
  let told = S.look 1 in
  let fill called text = step "fill" [ on (number_of told (Printf.sprintf "text area %S" called)); "text", `String text ] in
  let save = click [ on (number_of told "button \"Save\"") ] in
  went_well (S.run [ fill "Code" "00100"; fill "Town" "Ostia" ]);
  check string "the text of the run stays" "Ostia" (held town);
  check string "and the one before it" "00100" (held code);
  List.iter (fun (writes, whole) ->
      went_well (S.run [ writes; save ]);
      check string "all of it is saved" whole !saved) [ fill "Code" "00200", "00200"; write "1", "002001" ]

(* Both sides of the window move without an end, and what is between them for a while after a press. The last look of a
   run waits for them, too. *)
let what_never_rests_holds_a_run_up_once () =
  let module S = Scene () in
  let begins = ref infinity in
  S.new_note.does <- [ "AXPress", (fun () ->
      begins := !S.Mac.time;
      S.Mac.after 1. (fun () -> S.Mac.drawing := 1);
      Ok ()) ];
  let press = click (there (10., 10.)) in
  let time_of_five_more () = S.time_of (List.init 6 (Fun.const press)) -. S.time_of [ press ] in
  let at_rest = time_of_five_more () in
  S.Mac.grey := (fun _ x _ ->
      let comes = !S.Mac.time >= !begins && !S.Mac.time < !begins +. 1. in
      if x < 10 || x > 190 || (x > 50 && x < 100 && comes) then S.moving () else 'g');
  check bool "not with every step" true (time_of_five_more () < at_rest +. 2.);
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ press; click [ on number ]; screenshot ] in
  went_well ran;
  let drawing, _, _, _ = drawn (List.hd ran.pictures) in
  check int "what comes of a step beside it is waited for" 1 drawing

(* The app draws one thing in two passes with a short gap. What the second press does depends
   on what arrived in the second pass. *)
let a_pause_in_a_redraw_does_not_let_an_element_go_first () =
  let module S = Scene () in
  let began = ref infinity and ready = ref false and saved = ref false in
  S.new_note.does <- [ "AXPress", (fun () ->
      if !began = infinity then begin
        began := !S.Mac.time;
        S.Mac.after 0.42 (fun () -> ready := true)
      end else saved := !ready;
      Ok ()) ];
  S.Mac.grey := (fun _ x _ ->
      let elapsed = !S.Mac.time -. !began in
      if x < 10 && elapsed >= 0. && elapsed < 0.24 then S.moving ()
      else if x < 10 && !ready then 'A' else 'g');
  let press = click [ on (number_of (S.look 1) "button \"New\"") ] in
  went_well (S.run [ press; press ]);
  check bool "the second press saw the new value" true !saved

(* A clock keeps turning but leaves the same picture up for a fraction of a second each turn. *)
let a_pause_between_frames_does_not_restart_the_wait () =
  let module S = Scene () in
  let pressed = ref [] in
  S.new_note.does <- [ "AXPress", (fun () -> pressed := !S.Mac.time :: !pressed; Ok ()) ];
  let press = click [ on (number_of (S.look 1) "button \"New\"") ] in
  let began = !S.Mac.time in
  S.Mac.grey := (fun _ x _ ->
      let phase = Float.rem (!S.Mac.time -. began) 1. in
      if x < 10 && phase < 0.84 then S.moving () else 'g');
  went_well (S.run (List.init 5 (Fun.const press)));
  match List.rev !pressed with
  | [ first; second; _; _; fifth ] ->
    check bool "the first wait saw more than one turn" true (second -. first >= 1.);
    check bool "three more presses within one wait" true (fifth -. second < 1.5)
  | _ -> Alcotest.fail "expected five presses"

(* What has moved for a while is not taken for something that never rests. The first press brings it a moment later,
   beside something that does not rest, or it takes longer than a step is waited for, and has come to rest while nobody
   looked, or the run has waited for no more than a part of it. The second one opens something in the same place. *)
let what_comes_where_something_has_moved_is_waited_for () =
  List.iter (fun (never_rests, from, until, between) ->
      let module S = Scene () in
      let presses = ref 0 and comes = ref (infinity, infinity) in
      let moves from until = comes := (!S.Mac.time +. from, !S.Mac.time +. until) in
      S.new_note.does <- [ "AXPress", (fun () ->
          incr presses;
          if !presses = 1 then moves from until
          else begin
            moves 0. 0.6;
            S.Mac.after 0.6 (fun () -> S.Mac.drawing := 1)
          end;
          Ok ()) ];
      S.Mac.grey := (fun _ x _ ->
          let from, until = !comes in
          let is_coming = !S.Mac.time >= from && !S.Mac.time < until in
          if (never_rests && x > 190) || (x > 20 && x < 80 && is_coming) then S.moving () else 'g');
      let press = click [ on (number_of (S.look 1) "button \"New\"") ] in
      let ran = S.run ([ press ] @ between @ [ press; screenshot ]) in
      went_well ran;
      let drawing, _, _, _ = drawn (List.hd ran.pictures) in
      check int "the picture shows all of it" 1 drawing)
    [ true, 0.7, 1.2, []; false, 0., 2.5, [ step "waitForQuiet" [] ]; false, 0., 2.5, [ wait 3_000 ];
      false, 0.25, 1.2, [ step "waitForQuiet" [ "milliseconds", `Int 500 ] ] ]

(* A thing that turns while the app loads is how it says that more is to come. *)
let the_last_look_waits_for_what_the_last_step_has_started () =
  let module S = Scene () in
  let until = ref neg_infinity in
  S.new_note.does <- [ "AXPress", (fun () ->
      until := !S.Mac.time +. 3.;
      S.Mac.after 3. (fun () -> S.Mac.drawing := 1);
      Ok ()) ];
  S.Mac.grey := (fun _ x _ -> if x > 20 && x < 40 && !S.Mac.time < !until then S.moving () else 'g');
  let ran = S.run [ click [ on (number_of (S.look 1) "button \"New\"") ] ] in
  went_well ran;
  let drawing, _, _, _ = drawn (last ran.pictures) in
  check int "the picture shows what has come" 1 drawing

(* As when a film plays in it. The rest of the window says little of what a step has come to. *)
let a_window_that_moves_nearly_everywhere_is_waited_for_each_time () =
  let module S = Scene () in
  let presses = ref 0 in
  S.new_note.does <- [ "AXPress", (fun () ->
      incr presses;
      let now = !presses in
      S.Mac.after 1. (fun () -> S.Mac.drawing := now);
      Ok ()) ];
  S.Mac.grey := (fun _ x _ -> if x > 60 then S.moving () else 'g');
  let press = click [ on (number_of (S.look 1) "button \"New\"") ] in
  let ran = S.run [ press; press; screenshot ] in
  went_well ran;
  let drawing, _, _, _ = drawn (List.hd ran.pictures) in
  check int "the picture shows what came of the second press, too" 2 drawing

(* The app puts its list in another order when it has the text, and takes no press for a row but with the pointer. *)
let a_row_is_clicked_where_the_text_before_has_put_it () =
  let module S = Scene () in
  let before = at 720. 500. 100. 20. and afterwards = { left = 720.; top = 300.; wide = 100.; high = 20. } in
  let row = S.button ~by_app:false "Rye" before in
  add S.window row;
  let told = S.look 1 in
  let has_moved = ref false in
  S.Mac.on_write := (fun it name ->
      if it.id = S.body.id && name = "AXSelectedTextRange" then
        S.Mac.after 0.1 (fun () ->
            has_moved := true;
            set row "AXPosition" (Place { x = afterwards.left; y = afterwards.top }));
      Ok ());
  S.Mac.grey := (fun _ _ y -> if y / 10 = (if !has_moved then 2 else 7) then 'A' else 'z');
  went_well (S.run [ step "fill" [ on (number_of told "text area"); "text", `String "Rye" ];
                     click [ on (number_of told "button \"Rye\"") ] ]);
  let places = List.map (fun (_, _, on_screen, _, _, _) -> on_screen) (S.pointer ()) in
  check bool "the press is on it" true (places <> [] && List.for_all (holds afterwards) places)

let no_step_begins_after_the_longest_time () =
  let module S = Scene () in
  let worker = S.start ~limits:{ limits with longest_run = 1. } () in
  stops_at 1 (S.run ~worker [ wait 1_500; click (there (10., 10.)) ]);
  S.nothing_is_sent ()

let a_text_that_takes_too_long_says_where_it_ends () =
  let module S = Scene () in
  let worker = S.start ~limits:{ limits with longest_run = 1. } () in
  let screen = S.field ~takes_text:false "$ " (at 720. 250. 100. 20.) in
  add S.window screen;
  S.Mac.put_caret screen;
  let all = 2_000 in
  let ran = S.run ~worker [ write (String.make all 'a') ] in
  stops_at 0 ran;
  let typed = List.length (S.keys ()) in
  check bool "it begins, and does not go on to its end" true (typed > 0 && typed < all);
  check bool "the Keeper hears how much is there" true
    (has (Yojson.Safe.Util.to_string (member "message" (member "failure" ran.run))) (Printf.sprintf "%d of the %d" typed all))

(* -- Text. -- *)

let a_field_takes_a_text_as_a_whole () =
  let module S = Scene () in
  S.Mac.put_caret S.body;
  went_well (S.run [ write "\n굽기 & 식히기" ]);
  check string "it stands behind what was there" "Slow bread\n굽기 & 식히기" (held S.body);
  check int "no key is pressed" 0 (List.length (S.keys ()))

let a_text_that_shows_later_is_not_typed_twice () =
  let module S = Scene () in
  S.Mac.put_caret S.body;
  S.Mac.takes_text_after := 0.5;
  went_well (S.run [ write " rises" ]);
  check string "it is there once" "Slow bread rises" (held S.body);
  check int "and not by keys as well" 0 (List.length (S.keys ()));
  let ran = S.run [ step "fill" [ on (number_of (S.look 1) "text area"); "text", `String "Rye" ] ] in
  went_well ran;
  check string "nor is the old one left" "Rye" (held S.body);
  check bool "and there is no doubt" true (member "doubt" (List.hd (rows "completed" ran)) = `Null)

(* Somebody brings up another app while the keys go in. *)
let a_text_that_is_cut_off_says_where () =
  let module S = Scene () in
  let screen = S.field ~takes_text:false "$ " (at 720. 250. 100. 20.) in
  add S.window screen;
  S.Mac.put_caret screen;
  S.Mac.on_sleep := (fun () -> if List.length (S.keys ()) = 3 then S.Mac.bring_up 7);
  let ran = S.run ~front:true [ write "make bread" ] in
  stops_at 0 ran;
  check int "the rest does not go to the other app" 3 (List.length (S.keys ()));
  check bool "the Keeper hears how much is there" true
    (has (Yojson.Safe.Util.to_string (member "message" (member "failure" ran.run))) "3 of the 10")

let an_app_that_takes_only_keys_gets_them () =
  let module S = Scene () in
  let screen = S.field ~takes_text:false "$ " (at 720. 250. 100. 20.) in
  add S.window screen;
  S.Mac.put_caret screen;
  went_well (S.run [ write "빵 a!"; press "Enter" ]);
  check bool "one by one, in the window behind" true
    (List.map (fun (towards, _, text, held) -> towards, text, held) (S.keys ())
     = [ behind, "빵", []; behind, " ", []; behind, "a", []; behind, "!", [ Shift ]; behind, "", [] ]);
  let before = List.length (S.keys ()) in
  stops_at 0 (S.run [ write "one\ntwo" ]);
  check int "a line break would be a key of its own, so none is pressed" before (List.length (S.keys ()))

let keys_stay_out_of_another_window () =
  let module S = Scene () in
  let elsewhere = S.field "" (at 320. 320. 100. 20.) in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Other" { S.frame with left = 300. } [ elsewhere ] in
  S.Mac.put_caret S.body;
  S.Mac.put_caret elsewhere;
  S.notes.hears <- false;
  stops_at 0 (S.run [ write "secret" ]);
  stops_at 0 (S.run [ press "Meta+w" ]);
  S.nothing_is_sent ();
  S.notes.hears <- true;
  went_well (S.run [ write " rises"; press "Meta+s" ]);
  check string "the window of the run gets the keyboard" "Slow bread rises" (held S.body);
  check string "and the other one nothing" "" (held elsewhere)

(* A press that does nothing leaves the caret in another field, and what is typed next goes there. *)
let a_text_goes_to_the_field_that_was_pressed () =
  let module S = Scene () in
  let title = S.field "" (at 720. 250. 100. 20.) in
  add S.window title;
  S.Mac.put_caret S.body;
  let on_the_title = click (there (670., 60.)) in
  went_well (S.run [ on_the_title; write "Rye" ]);
  check (list string) "and to no other" [ "Rye"; "Slow bread" ] [ held title; held S.body ];
  S.Mac.put_caret S.body;
  S.Mac.caret_stays := true;
  went_well (S.run [ on_the_title ]);
  stops_at 1 (S.run [ on_the_title; write "Oat" ]);
  stops_at 1 (S.run [ on_the_title; press "Backspace" ]);
  check (list string) "not even when the caret stays there" [ "Rye"; "Slow bread" ] [ held title; held S.body ];
  check int "nor does a key" 0 (List.length (S.keys ()))

(* In another space the app does not say what is at a place, and here there is more than anybody reads. *)
let a_text_goes_to_a_field_that_nobody_has_read_of () =
  let module S = Scene () in
  let subject = S.field "" (at 300. 250. 100. 20.) and answer = S.field "" (at 300. 300. 100. 20.) in
  let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ subject; answer ] in
  S.Mac.goes_to_another_space 200;
  let more = List.init 20_000 (fun _ -> S.label "Rye" (at 500. 500. 40. 20.)) in
  set inbox "AXChildren" (elements ((subject :: more) @ [ answer ]));
  let on_the_subject = click (there (250., 60.)) and on_the_answer = click (there (250., 110.)) in
  let run steps = S.run ~window:(Some 200) steps in
  went_well (run [ on_the_subject; on_the_answer; write "Oat" ]);
  check (list string) "and to no other" [ ""; "Oat" ] [ held subject; held answer ];
  S.Mac.put_caret subject;
  S.Mac.caret_stays := true;
  went_well (run [ on_the_answer ]);
  stops_at 1 (run [ on_the_answer; write "Rye" ]);
  check (list string) "not even when the caret stays there" [ ""; "Oat" ] [ held subject; held answer ]

(* The name of a file looks like a field. A press on it chooses the file, and one that brought the caret there would
   begin another name for it. *)
let keys_go_to_the_list_that_a_name_is_in () =
  let module S = Scene () in
  let files = element "AXOutline" (at 720. 250. 160. 200.) and row = element "AXRow" (at 720. 250. 160. 20.)
  and name = element "AXTextField" (("AXValue", Text "rye.txt") :: at 720. 250. 160. 20.) ~takes:[ "AXFocused" ] in
  add S.window files;
  add files row;
  add row name;
  S.Mac.put_caret files;
  S.Mac.caret_stays := true;
  let written = ref 0 in
  S.Mac.on_write := (fun it _ -> if it.id = name.id then incr written; Ok ());
  went_well (S.run [ click (there (630., 60.)); press "Meta+c" ]);
  check int "the list gets the key" 1 (List.length (S.keys ()));
  check int "and the name is left alone" 0 !written

(* So does an item in the list of a combo box, which closes when one is chosen. *)
let what_is_typed_after_a_choice_goes_to_its_box () =
  let module S = Scene () in
  let box = S.field "Rye" (at 720. 250. 100. 20.) in
  let item = element "AXTextField" (("AXValue", Text "Spelt") :: at 720. 280. 100. 20.) ~takes:[ "AXFocused" ] in
  List.iter (add S.window) [ box; item ];
  S.Mac.put_caret box;
  S.Mac.caret_stays := true;
  S.Mac.on_press := (fun _ ->
      item.gone <- true;
      set S.window "AXChildren" (elements (List.filter (fun it -> it.id <> item.id) (inside S.window))));
  went_well (S.run [ click (there (630., 90.)); write " bread" ]);
  check string "the box has it" "Rye bread" (held box)

let one_doubt answer =
  went_well answer;
  match rows "completed" answer with
  | [ row ] -> member "doubt" row
  | [] | _ :: _ -> Alcotest.fail "one input was attempted"

let a_partial_selection_is_not_replaced () =
  List.iter (fun reaches_the_end ->
      let module S = Scene () in
      let writes = ref 0 in
      S.body.keeps <- Some (fun name value ->
          match name, value with
          | "AXSelectedTextRange", Span (0, _) ->
            set S.body name (Span (0, 3));
            if reaches_the_end then S.Mac.after 0.15 (fun () -> set S.body name value)
          | "AXSelectedText", Text text ->
            incr writes;
            S.Mac.write_over S.body text
          | _ -> set S.body name value);
      let fill = step "fill" [ on (number_of (S.look 1) "text area"); "text", `String "Rye" ] in
      let ran = S.run [ fill ] in
      if reaches_the_end then begin
        went_well ran;
        check string "the full selection was replaced" "Rye" (held S.body);
        check int "one replacement" 1 !writes
      end else begin
        stops_at 0 ran;
        check string "the prefix and suffix remain" "Slow bread" (held S.body);
        check int "no replacement" 0 !writes
      end) [ false; true ];
  let module S = Scene () in
  set S.body "AXNumberOfCharacters" (Number 0.);
  let fill = step "fill" [ on (number_of (S.look 1) "text area"); "text", `String "Rye" ] in
  stops_at 0 (S.run [ fill ]);
  check string "a count of zero does not erase the reported contents" "Slow bread" (held S.body)

(* Some apps tell of the text that has come in and not of their caret, and some lose that for a while. *)
let an_accepted_insertion_is_not_typed_twice () =
  List.iter (fun loses_caret ->
      let module S = Scene () in
      S.Mac.put_caret S.body;
      let writes = ref 0 in
      S.body.keeps <- Some (fun name value ->
          match name, value with
          | "AXSelectedText", Text text ->
            incr writes;
            set S.body "AXValue" (Text (held S.body ^ text));
            if loses_caret then set S.body "AXSelectedTextRange" Unread
          | _ -> set S.body name value);
      check bool "the field says that it is there" true (one_doubt (S.run [ write " rises" ]) = `Null);
      check string "the app got the input once" "Slow bread rises" (held S.body);
      check int "one write" 1 !writes;
      check int "no second try with the keyboard" 0 (List.length (S.keys ()))) [ false; true ]

let a_caret_can_move_without_the_text () =
  List.iter (fun after ->
    let module S = Scene () in
    let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
    S.Mac.put_caret S.body;
    S.body.keeps <- Some (fun name _ ->
        if name = "AXSelectedText" then begin
          set S.body "AXSelectedTextRange" (Span (2, 0));
          set S.body "AXValue" after
        end);
    stops_at 0 (S.run [ write "Rye"; send ]);
    check int "no retry on the first attempt" 0 (List.length (S.keys ()));
    check (list string) "no click on a caret change" [] !S.pressed;
    if after = Text "Slow bread" then begin
      stops_at 0 (S.run [ write "Rye"; send ]);
      check int "one explicit retry by keys" 3 (List.length (S.keys ()));
      check (list string) "a lost retry is still no text" [] !S.pressed
    end) [ Text "Slow bread"; Text ""; Unread ]

let a_native_insertion_is_checked_with_its_surroundings () =
  List.iter (fun (now, exact) ->
    let module S = Scene () in
    let submitted = ref [] in
    S.new_note.does <- [ "AXPress", (fun () -> submitted := held S.body :: !submitted; Ok ()) ];
    let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
    S.Mac.put_caret S.body;
    set S.body "AXValue" (Text "Slow bread\n");
    set S.body "AXNumberOfCharacters" (Number 11.);
    set S.body "AXSelectedTextRange" (Span (0, 4));
    set S.body "AXSelectedText" (Text "Slow");
    S.body.keeps <- Some (fun name _ ->
        if name = "AXSelectedText" then begin
          set S.body "AXSelectedTextRange" (Span (3, 0));
          S.Mac.after 0.4 (fun () -> set S.body "AXValue" (Text now))
        end);
    let ran = S.run [ write "Rye"; send ] in
    went_well ran;
    check (list string) "waits for the value, not just the caret" [now] !submitted;
    let doubt = member "doubt" (List.hd (rows "completed" ran)) in
    check bool "the app's change is reported" true
      (doubt = (if exact then `Null else `Assoc ["kind", `String "holds"; "text", `String now]));
    check int "only one insertion" 0 (List.length (S.keys ())))
    [ "Rye bread\n", true; "R-y-e bread\n", false; "Rye", false; "Rye bread", false ]

(* It says that it takes a text, and leaves everything as it is. The Keeper looks, and types it again. A field that
   hides its text tells how many letters it has. *)
let an_app_that_ignores_a_text_gets_keys_the_next_time () =
  List.iter (fun hides ->
      let module S = Scene () in
      let field = if hides then S.field "" (at 720. 250. 100. 20.) else S.body in
      if hides then begin
        set field "AXSubrole" (Text "AXSecureTextField");
        add S.window field
      end;
      let before = held field and sent = ref [] in
      S.new_note.does <- [ "AXPress", (fun () -> sent := held field :: !sent; Ok ()) ];
      let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
      S.Mac.put_caret field;
      field.keeps <- Some (fun name value -> if name <> "AXSelectedText" then set field name value);
      S.Mac.on_key := (fun ~code:_ ~text _ -> S.Mac.write_over field text);
      stops_at 0 (S.run [ write " rises"; send ]);
      check Alcotest.(pair string (list string)) "the run goes no further" (before, []) (held field, !sent);
      let ran = S.run [ write " rises"; send ] in
      went_well ran;
      let is_doubted = member "doubt" (List.hd (rows "completed" ran)) <> `Null in
      check bool "only what a field hides is left to doubt" hides is_doubted;
      check (list string) "the next step finds it there, and once" [ before ^ " rises" ] !sent) [ false; true ]

(* Its app answers all the time, and puts the text in when the Keeper has heard that nothing of it shows. *)
let a_text_that_comes_after_the_run_is_there_once () =
  List.iter (fun (enter, whole) ->
      let module S = Scene () in
      S.Mac.put_caret S.body;
      S.Mac.takes_text_after := 4.;
      let told = S.look 1 in
      stops_at 0 (S.run [ enter told; click [ on (number_of told "button \"New\"") ] ]);
      S.Mac.sleep 4.;
      check string "once" whole (held S.body);
      check (list string) "and nothing was pressed without it" [] !S.pressed)
    [ (fun _ -> write " rises"), "Slow bread rises";
      (fun told -> step "fill" [ on (number_of told "text area"); "text", `String "Rye" ]), "Rye" ]

(* Nobody could tell there whether a text that went in as a whole is missing, and keys after it could write it again. *)
let a_field_that_does_not_tell_all_gets_only_keys () =
  let takes = [ "AXSelectedText"; "AXSelectedTextRange"; "AXFocused" ] in
  List.iter (fun has ->
      let module S = Scene () in
      let field = element ~takes "AXTextArea" (has @ at 720. 250. 100. 20.) and writes = ref 0 in
      field.keeps <- Some (fun name _ -> if name = "AXSelectedText" then incr writes);
      add S.window field;
      let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
      S.Mac.put_caret field;
      went_well (S.run [ write "Rye"; send ]);
      check int "it is not written as a whole" 0 !writes;
      check (list string) "each letter is typed once" [ "R"; "y"; "e" ]
        (List.map (fun (_, _, letter, _) -> letter) (S.keys ()));
      check (list string) "before the next step" [ "New" ] !S.pressed)
    [ []; [ "AXValue", Text "" ]; [ "AXNumberOfCharacters", Number 0.; "AXSelectedTextRange", Span (0, 0) ] ]

(* A browser of another make than Chromium and WebKit. Its page can be busy, and would have the text twice. The other
   field takes only keys, and never says what it holds. *)
let a_page_that_shows_nothing_of_a_text_gets_no_next_step () =
  List.iter (fun takes_text ->
      let module S = Scene () in
      let page = element "AXWebArea" (("AXTitle", Text "Chat") :: at 700. 240. 180. 200.) in
      let place = at 720. 250. 100. 20. in
      let field = if takes_text then S.field "" place else element "AXTextArea" place ~takes:[ "AXFocused" ] in
      let writes = ref 0 in
      add S.window page;
      add page field;
      field.keeps <- Some (fun name value -> if name = "AXSelectedText" then incr writes else set field name value);
      let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
      S.Mac.put_caret field;
      stops_at 0 (S.run [ write "Rye"; send ]);
      check Alcotest.(pair int int) "the text goes out once"
        (if takes_text then (1, 0) else (0, 3)) (!writes, List.length (S.keys ()));
      check (list string) "New is not pressed" [] !S.pressed;
      went_well (S.run [ send ]);
      check (list string) "another run goes by what the Keeper has seen" [ "New" ] !S.pressed) [ true; false ]

(* The step behind it presses New. *)
let fill_and_go_on ?(hides = false) ~before ~after text =
  let module S = Scene () in
  let view = element ~takes:[ "AXValue" ] "AXTextField"
      ((if hides then [ "AXSubrole", Text "AXSecureTextField" ] else [])
       @ ("AXValue", before) :: at 720. 250. 100. 20.) in
  let writes = ref 0 in
  view.keeps <- Some (fun name _ -> incr writes; set view name after);
  add S.window view;
  let told = S.look 1 in
  let number = number_of told (if hides then "secure text field" else "text field") in
  let send = click [ on (number_of told "button \"New\"") ] in
  let ran = S.run [ step "fill" [ on number; "text", `String text ]; send ] in
  check int "no retry on missing evidence" 1 !writes;
  ran, !S.pressed

(* An app can make something else of a text, as when a phone number gets its dashes, and a field can hide what it holds.
   Neither keeps the run from its next step. *)
let a_fill_says_what_was_confirmed () =
  let doubt_of ?hides ?(before = Text "old") ?(text = "Rye") after =
    let ran, pressed = fill_and_go_on ?hides ~before ~after text in
    went_well ran;
    check (list string) "the next step is done" [ "New" ] pressed;
    member "doubt" (List.hd (rows "completed" ran)) in
  let of_kind kind = `Assoc [ "kind", `String kind ] in
  check bool "the app reported the requested value" true (doubt_of (Text "Rye") = `Null);
  List.iter (fun now ->
      check bool "reports what the app has made of it" true
        (doubt_of (Text now) = `Assoc [ "kind", `String "holds"; "text", `String now ])) [ "Rye\n"; "R-y-e" ];
  check bool "reports that the value is hidden" true
    (doubt_of ~hides:true ~before:(Text "") (Text "abc") = of_kind "value_hidden");
  (* An app can tell of no value where there is none, and an empty box for a message can hold a letter that nobody
     sees. *)
  check bool "an emptied field tells of no value" true (doubt_of ~text:"" Nothing = of_kind "value_unsaid");
  check bool "the box is empty" true (doubt_of ~before:(Text "\u{FEFF}") ~text:"" (Text "\u{FEFF}") = `Null)

(* The app says that it has taken the text. What comes next would send what was there before, or nothing, or what nobody
   has seen. *)
let a_fill_that_leaves_no_trace_stops_the_run () =
  List.iter (fun (hides, before, after, text) ->
      let ran, pressed = fill_and_go_on ~hides ~before ~after text in
      stops_at 0 ran;
      check (list string) "nothing is pressed" [] pressed)
    [ false, Text "old", Text "old", "Rye"; false, Text "old", Text "", "Rye"; false, Text "old", Nothing, "Rye";
      false, Text "old", Unread, "Rye"; false, Unread, Unread, "Rye"; false, Text "old", Text "old", "";
      true, Text "", Text "", "Rye"; true, Text "ab", Text "ab", "Rye"; true, Text "old", Text "old", "Rye";
      true, Unread, Text "old", "Rye"; true, Text "", Text "R", "Rye"; true, Text "oats", Text "R", "Rye" ]

(* Nothing can show of it the second time, and the field takes the next text as it did before. *)
let a_field_can_be_emptied_twice () =
  let module S = Scene () in
  let area = on (number_of (S.look 1) "text area") in
  let fill text = step "fill" [ area; "text", `String text ] in
  went_well (S.run [ fill ""; fill ""; fill "Rye" ]);
  check string "it has the text" "Rye" (held S.body);
  check int "without a key" 0 (List.length (S.keys ()))

(* The field shows as many dots before as after. *)
let a_password_takes_the_place_of_one_as_long () =
  let module S = Scene () in
  let secret = S.field "secret" (at 720. 250. 100. 20.) in
  set secret "AXSubrole" (Text "AXSecureTextField");
  add S.window secret;
  let told = S.look 1 in
  went_well (S.run [ step "fill" [ on (number_of told "secure text field"); "text", `String "s3cret" ];
                     click [ on (number_of told "button \"New\"") ] ]);
  check string "the field has the new one" "s3cret" (held secret);
  check (list string) "and the run goes on" [ "New" ] !S.pressed

(* It keeps the old one, and nobody can read in between that it does. *)
let a_password_that_was_not_seen_to_go_is_not_sent () =
  List.iter (fun in_between ->
      let module S = Scene () in
      let secret = S.field "old" (at 720. 250. 100. 20.) and writes = ref 0 in
      set secret "AXSubrole" (Text "AXSecureTextField");
      secret.takes <- [ "AXValue" ];
      secret.keeps <- Some (fun name _ ->
          incr writes;
          set secret name (if !writes = 1 then in_between else Text "old"));
      add S.window secret;
      let told = S.look 1 in
      stops_at 0 (S.run [ step "fill" [ on (number_of told "secure text field"); "text", `String "Rye" ];
                          click [ on (number_of told "button \"New\"") ] ]);
      check (list string) "nothing is pressed" [] !S.pressed) [ Nothing; Unread ]

(* The field has room for a single letter, whether its app takes a text as a whole or key by key. *)
let a_password_that_is_cut_short_is_not_sent () =
  List.iter (fun (takes_text, enter) ->
      let module S = Scene () in
      let secret = S.field ~takes_text "" (at 720. 250. 100. 20.) in
      set secret "AXSubrole" (Text "AXSecureTextField");
      secret.keeps <- Some (fun name value -> match name, value with
          | "AXSelectedText", Text whole -> S.Mac.write_over secret (String.sub whole 0 1)
          | _ -> set secret name value);
      S.Mac.on_key := (fun ~code:_ ~text _ -> if held secret = "" then S.Mac.write_over secret text);
      add S.window secret;
      S.Mac.put_caret secret;
      let told = S.look 1 in
      stops_at 0 (S.run [ enter told; click [ on (number_of told "button \"New\"") ] ]);
      check string "a part of it is there" "s" (held secret);
      check (list string) "and nothing is pressed" [] !S.pressed)
    [ true, (fun _ -> write "s3cret"); false, (fun _ -> write "s3cret");
      true, (fun told -> step "fill" [ on (number_of told "secure text field"); "text", `String "s3cret" ]) ]

(* A range beyond the end of the mask is contradictory. Not reporting
   a range at all still allows an observed increase in the mask. *)
let the_mask_and_the_caret_must_agree () =
  (* Six UTF-16 units, five scalars and twelve UTF-8 bytes. The fake app
     masks the backing value when it is read. *)
  let full = "한🌾글ab" in
  let cases =
    [ "한", Span (6, 0), false; full, Span (7, 0), false; full, Span (5, 2), false;
      full, Span (-1, 0), false; full, Span (1, max_int), false;
      full, Unread, true; full, Span (6, 0), true ] in
  List.iter (fun takes_text ->
    List.iter (fun (value, caret, accepted) ->
      let module S = Scene () in
      let secret = S.field ~takes_text "" (at 720. 250. 100. 20.) in
      set secret "AXSubrole" (Text "AXSecureTextField");
      let observed () =
        set secret "AXValue" (Text value);
        set secret "AXSelectedTextRange" caret in
      secret.keeps <- Some (fun name _ -> if name = "AXSelectedText" then observed ());
      S.Mac.on_key := (fun ~code:_ ~text:_ _ -> observed ());
      add S.window secret;
      S.Mac.put_caret secret;
      let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
      let ran = S.run [ write full; send ] in
      if accepted then went_well ran else stops_at 0 ran;
      check (list string) "only compatible observations allow a submission"
        (if accepted then ["New"] else []) !S.pressed) cases) [true; false]

let hidden_typing_never_reports_a_character_count () =
  let enter ~hides ~interrupt =
    let module S = Scene () in
    let field = S.field ~takes_text:(not interrupt) "" (at 720. 250. 100. 20.) in
    if hides then set field "AXSubrole" (Text "AXSecureTextField");
    add S.window field;
    S.Mac.put_caret field;
    let send = click [ on (number_of (S.look 1) "button \"New\"") ] in
    S.Mac.on_key := (fun ~code:_ ~text _ ->
        S.Mac.write_over field text;
        S.Mac.time := !S.Mac.time +. limits.longest_run +. 1.);
    let ran = S.run [ write "sample"; send ] in
    if interrupt then begin
      stops_at 0 ran;
      check string "only the first keystroke arrived" "s" (held field);
      check (list string) "no submission after interruption" [] !S.pressed
    end else begin
      went_well ran;
      check string "the whole value arrived" "sample" (held field);
      check (list string) "submission went through" [ "New" ] !S.pressed
    end;
    check bool "only ordinary input discloses the requested length" (not hides) (has ran.words "6 letters")
  in
  List.iter (fun hides -> enter ~hides ~interrupt:false; enter ~hides ~interrupt:true) [ true; false ]

let fill_replaces_what_is_there () =
  let module S = Scene () in
  let size = element "AXSlider" (("AXValue", Number 10.) :: at 720. 250. 100. 20.) ~takes:[ "AXValue"; "AXFocused" ] in
  let fixed = element "AXTextField" (("AXValue", Text "2026") :: at 720. 290. 100. 20.) in
  add S.window size;
  add S.window fixed;
  let told = S.look 1 in
  let fill called text = step "fill" [ on (number_of told called); "text", `String text ] in
  went_well (S.run [ fill "text area" "Rye"; fill "slider" "42" ]);
  check string "a text" "Rye" (held S.body);
  check bool "a number" true (get size "AXValue" = Number 42.);
  stops_at 0 (S.run [ fill "text field" "2027" ]);
  check string "what takes nothing keeps what it has" "2026" (held fixed);
  (* The name of a file comes from the disk with its letters taken apart. *)
  let ran = S.run [ fill "text area" (Uunf_string.normalize_utf_8 `NFD "호밀빵") ] in
  went_well ran;
  check bool "the same text is no doubt" true (List.for_all (fun row -> member "doubt" row = `Null) (rows "completed" ran))

let menu entries =
  let it = element "AXMenu" [] in
  List.iter (add it) entries;
  it

let entry ?(enabled = true) ?opens ?does title =
  let it = element "AXMenuItem" [ "AXTitle", Text title; "AXEnabled", Flag enabled ]
      ~does:(Option.to_list (Option.map (fun does -> "AXPress", does) does)) in
  Option.iter (add it) opens;
  it

(* What has the keyboard in Safari. A page that has loaded again while a frame in it had it is without it itself. The
   sheet asks whether to keep a password, and comes down when the page that it was typed in goes. *)
type has_it = The_address | Another_field | Only_the_page | Nothing_since_it_loaded | A_sheet
type kind = Plain | Hides_its_text | Rich

(* A page in Chromium, in which somebody writes a message and sends it. What is in the page is one thing, and what its
   app tells of it another: that follows a moment later. While the page is at rest, the app tells only as it is asked for
   something in the page, it gets no shortcut from there, and the page scrolls when it shows again. *)
module Page () = struct
  include Scene ()
  module Keys = Mac_apps_worker.Keys

  let of_chromium it = set it "ChromeAXNodeId" (Text (string_of_int it.id)); it
  let page = of_chromium (element "AXWebArea" (("AXTitle", Text "Chat") :: at 1_000. 200. 800. 600.))
  let place = at 1_100. 700. 500. 40.
  let draft =
    of_chromium (element "AXTextArea" (("AXTitle", Text "Draft") :: place)
                   ~takes:[ "AXFocused"; "AXValue"; "AXSelectedText"; "AXSelectedTextRange" ])
  let send = of_chromium (button "Send" (at 1_700. 710. 60. 20.))
  let frame = { left = 1_000.; top = 200.; wide = 800.; high = 600. }
  let chat = Mac.new_app ~pid:30 "Chat"
  let window = Mac.window chat ~number:3 ~title:"Chat" frame [ page ]

  let is_at_rest = ref false

  (* This app has a window over all of it, but for so many points at the right. The page goes on under one that macOS
     does not take for opaque. *)
  let cover ?(but_for = 0.) ?(goes_on = false) pid =
    is_at_rest := but_for = 0. && not goes_on;
    let over_it = { frame with wide = frame.wide -. but_for } in
    ignore (Mac.window (Option.get (Mac.app_of pid)) ~number:9 ~title:"Over it" over_it [] : element)

  let lock () = is_at_rest := true; Mac.screen_is := Locked

  let longest_way = 500
  let scrolled = ref 0 and kept = ref 0  (* points down, and those that wait until the page shows again *)
  let scrolled_as_told = ref 0
  let is_blank = ref false  (* there is nothing to see where the page has scrolled to *)

  let is_rich = ref false
  let has_a_part = ref false  (* as a plain one can in Safari *)
  let text = ref "" and chosen = ref (0, 0) and has_the_caret = ref false
  let heard = ref ""  (* what the script of the page takes for the text *)
  let is_ready = ref false and has_arrived = ref false
  let sent : string list ref = ref []
  let others : element list ref = ref []  (* what else is in the page *)
  let parts_of_the_draft : (unit -> element list) ref = ref (Fun.const [])  (* and in the draft *)
  let bar : element list ref = ref []  (* comes first in the page, and lies over the rest *)
  let values = ref 0  (* so many were put into the draft as a whole *)
  let writes : (string -> string) ref = ref Fun.id  (* what the keyboard makes of a letter *)
  let reported_range = ref (fun from length -> Some (from, length))
  let empty_paragraph_only = ref false
  let is_of_webkit = ref false
  let hint : string option ref = ref None  (* of a field for a password in Safari *)
  let frame_around : element option ref = ref None  (* the draft can be in one *)
  let choosing_takes = ref 0.  (* seconds until what was chosen in the menu is done *)
  let marked : element option ref = ref None  (* the app names it while the draft gets what is typed *)

  let has_now it them = set it "AXChildren" (elements []); List.iter (add it) them

  (* As it is now, for the app to tell later. A rich text has a line break behind its last line, and what is chosen in
     it is counted without any. *)
  let telling () =
    let from, length = !chosen in
    let chosen_text = String.sub !text from length in
    let breaks = List.length (String.split_on_char '\n' chosen_text) - 1 in
    let told, length =
      if !is_rich then
        (if !empty_paragraph_only && !text <> "" then !text else !text ^ "\n"), length - breaks
      else !text, length in
    (* While it is empty, Safari gives the hint for its value. It never says how many letters are in it. *)
    let told = match !hint with Some hint when !text = "" -> hint | Some _ | None -> told in
    let unless_hidden value = if Option.is_some !hint then Nothing else value in
    let range = match !reported_range from length with
      | Some (at, amount) -> Span (at, amount)
      | None -> Nothing in
    let words = if (!is_rich || !has_a_part) && !text <> "" then [ label !text place ] else [] in
    let parts = words @ !parts_of_the_draft () in
    let note = if !has_arrived then [ label "Delivered" (at 1_100. 600. 100. 20.) ] else [] in
    let has_the_caret = !has_the_caret and is_ready = !is_ready and scrolled = !scrolled in
    fun () ->
      scrolled_as_told := scrolled;
      List.iter (fun (name, value) -> set draft name value)
        [ "AXValue", Text told; "AXNumberOfCharacters", unless_hidden (Number (Float.of_int (String.length told)));
          "AXSelectedTextRange", range; "AXSelectedText", unless_hidden (Text chosen_text) ];
      set send "AXEnabled" (Flag is_ready);
      has_now draft parts;
      let draft_as_it_is = match !frame_around with
        | Some frame -> has_now frame [ draft ]; frame
        | None -> draft in
      has_now page (!bar @ draft_as_it_is :: send :: note @ !others);
      if has_the_caret then Mac.put_caret (Option.value !marked ~default:draft)

  let is_asked () = Mac.after 0.05 (telling ())
  let changes what =
    what ();
    if not !is_at_rest then Mac.after 0.15 (telling ())

  let hears now =
    heard := now;
    Mac.after 0.6 (fun () -> changes (fun () -> is_ready := !heard <> ""))

  let choose from length =
    let from = min from (String.length !text) in
    chosen := (from, min length (String.length !text - from))
  let choose_all () = choose 0 (String.length !text)

  let write_in it =
    let from, length = !chosen in
    let past = from + length in
    text := String.sub !text 0 from ^ it ^ String.sub !text past (String.length !text - past);
    choose (from + String.length it) 0;
    hears !text

  (* Its script does not hear of one that Chromium puts into a rich text, nor of a password in Safari. *)
  let put_in now =
    incr values;
    text := now;
    choose (String.length now) 0;
    if not ((!is_rich && not !is_of_webkit) || Option.is_some !hint) then hears now

  let goes_out () =
    sent := !sent @ [ !heard ];
    Mac.after 0.4 (fun () -> changes (fun () -> has_arrived := true))

  let key ~code ~text:letter held =
    let is_all = Result.fold (Keys.read "Meta+a") ~ok:(fun (all : Keys.t) -> all.code = code) ~error:(Fun.const false) in
    if List.mem Command held then (if is_all && not !is_at_rest then changes choose_all)
    else if letter <> "" then changes (fun () -> write_in (!writes letter))
    else if code = Keys.backspace.code then changes (fun () -> write_in "")
    else if code = Keys.line_break.code then
      if List.mem Shift held then changes (fun () -> write_in "\n") else goes_out ()

  let rec is_in_the_page it =
    it.id = page.id || match get it "AXParent" with Element parent -> is_in_the_page parent | _ -> false

  (* Chromium goes by the order of what is in the page, and finds out what is on top for the next time that it is
     asked about this place. *)
  let found_out : element option ref = ref None
  let finds_out_after = ref 0.05
  let says_is_there spot by_order =
    let is_there it = Option.fold (frame_of it) ~none:false ~some:(fun frame -> holds frame spot) in
    match by_order, !found_out with
    | Some it, before when is_in_the_page it ->
      let on_top = List.find_opt is_there !bar in
      Mac.after !finds_out_after (fun () -> found_out := if Option.is_some on_top then on_top else by_order);
      if Option.fold before ~none:false ~some:is_there then before else by_order
    | (Some _ | None), _ -> by_order

  let () =
    chat.itself.takes <- [ "AXManualAccessibility" ];
    Mac.on_ask := (fun it -> if is_in_the_page it then is_asked ());
    Mac.says_is_there := says_is_there;
    Mac.on_key := (fun ~code ~text held -> if !has_the_caret then key ~code ~text held);
    Mac.on_wheel := (fun ~right:_ ~down ->
        if !is_at_rest then kept := !kept + down
        else begin
          scrolled := max 0 (min longest_way (!scrolled + down));
          Mac.after 0.5 (telling ())
        end);
    Mac.grey := (fun (shown : window) _ y ->
        if shown.number = 3 && not !is_blank && (y + !scrolled) / 10 mod 2 = 0 then 'A' else 'z');
    Mac.text_is_at := (fun it ->
        Option.map (fun (first : frame) -> { first with top = first.top -. Float.of_int !scrolled_as_told })
          (frame_of it));
    page.does <- [ "AXScrollToVisible", (fun () -> is_asked (); Ok ()) ];
    send.does <- [ "AXPress", (fun () -> is_asked (); goes_out (); Ok ()) ];
    draft.keeps <- Some (fun name value ->
        is_asked ();
        match name, value with
        | "AXFocused", Flag true -> changes (fun () -> has_the_caret := true)
        | "AXSelectedTextRange", Span (from, length) -> changes (fun () -> choose from length)
        | "AXValue", Text now -> changes (fun () -> put_in now)
        (* It says that it takes a text over what is chosen, and leaves everything as it is. *)
        | _, _ -> ());
    let choose_later () = Mac.after !choosing_takes (fun () -> changes choose_all); Ok () in
    let all = entry "Select All" ~does:choose_later and bar = element "AXMenuBar" [] in
    set all "AXMenuItemCmdChar" (Text "A");
    set all "AXMenuItemCmdModifiers" (Number 0.);
    add bar (entry "Edit" ~opens:(menu [ all ]));
    set chat.itself "AXMenuBar" (Element bar)

  let has ~rich now =
    is_rich := rich;
    text := now;
    heard := now;
    is_ready := now <> "";
    telling () ()

  (* It was at rest when its app was asked, and comes with the next picture that it draws of itself. *)
  let has_not_shown () =
    set window "AXChildren" (elements []);
    Mac.on_front := (fun pid ->
        is_at_rest := pid <> chat.pid;
        if not !is_at_rest then Mac.after 0.3 (fun () -> has_now window [ page ]))

  let comes_after seconds =
    set window "AXChildren" (elements []);
    Mac.after seconds (fun () -> has_now window [ page ])

  (* What Safari has around its page. *)
  let view = element "AXGroup" [] ~takes:[ "AXFocused" ]
  let address = element "AXTextField" (("AXTitle", Text "Address") :: at 1_000. 170. 400. 24.)

  (* WebKit puts a value where the caret is, whatever the value is for. *)
  let writes_over_the_draft it =
    set it "_AXPrimaryScreenHeight" (Number 1_080.);
    it.keeps <- Some (fun name value -> match name, value with
        | "AXValue", Text now -> changes (fun () -> put_in now)
        | _, _ -> ())

  (* The cell of a table in the draft, from this letter on. It is a field of its own. The caret stays where it was when
     the cell takes the keyboard, if it does that, and when the app says that it has pressed the cell. The mouse brings
     the caret there, behind the last letter. Once it is there, the draft has the keyboard for the cell. *)
  let has_a_cell ?(takes_the_keyboard = false) ~from () =
    let cell = element "AXTextArea" (("AXTitle", Text "Cell") :: at 1_100. 710. 200. 20.)
        ~takes:((if takes_the_keyboard then [ "AXFocused" ] else []) @ [ "AXValue"; "AXSelectedTextRange" ])
        ~does:[ "AXPress", Fun.const (Ok ()) ] in
    set cell "_AXPrimaryScreenHeight" (Number 1_080.);
    let gives name value = Option.iter (fun keeps -> keeps name value) draft.keeps in
    let has_the_keyboard it =
      set cell "AXFocused" (Flag it);
      marked := if it then Some cell else None in
    cell.keeps <- Some (fun name value -> match value with
        | Span (at, length) -> has_the_keyboard false; gives name (Span (from + at, length))
        | Flag true -> has_the_keyboard true; gives name value
        | _ -> gives name value);
    Mac.on_press := (fun at ->
        if Option.fold (frame_of cell) ~none:false ~some:(fun frame -> holds frame at) then begin
          has_the_keyboard false;
          gives "AXFocused" (Flag true);
          changes (fun () -> choose (String.length !text) 0)
        end);
    parts_of_the_draft := (fun () ->
        let from = min from (String.length !text) and at, length = !chosen in
        let held = String.sub !text from (String.length !text - from) in
        (* It says how far away both ends of that are, before it and behind it. *)
        let away = abs (at - from) in
        List.iter (fun (name, value) -> set cell name value)
          [ "AXValue", Text held; "AXNumberOfCharacters", Number (Float.of_int (String.length held));
            "AXSelectedTextRange", Span (away, abs (at + length - from) - away) ];
        [ cell ])

  let presses_on it =
    List.length (List.filter (function
        | Mouse { motion = Down Left; on_screen; _ } ->
          Option.fold (frame_of it) ~none:false ~some:(fun frame -> holds frame on_screen)
        | Mouse _ | Wheel _ | Key _ -> false) !Mac.sent)

  (* Its fields say, too, that they take a text as a whole. Its input method answers for one key after the other, and
     for a line break later than for the letters behind it. When the app hears that it is in front, it draws its window
     anew and answers nothing until then, and its page hears of it after that. *)
  let is_of_safari ?(seconds_for_a_key = 0.) ?(draws_for = 0.) ?(keyboard = Another_field) ?(in_a_frame = false) () =
    is_of_webkit := true;
    chat.itself.takes <- [];
    let frame = element "AXWebArea" (at 1_050. 680. 600. 80.) in
    if in_a_frame then frame_around := Some frame;
    List.iter (fun it ->
        it.has <- List.remove_assoc "ChromeAXNodeId" it.has;
        set it "_AXPrimaryScreenHeight" (Number 1_080.)) [ page; frame; draft; send ];
    has_now window [ address; view ];
    has_now view [ page ];
    let takes = !Mac.on_key and answered = ref 0. in
    Mac.on_key := (fun ~code ~text held ->
        answered := Float.max !answered !Mac.time +. seconds_for_a_key;
        let later = if code = Keys.line_break.code then 0.2 else 0. in
        Mac.after (!answered +. later -. !Mac.time) (fun () -> takes ~code ~text held));
    (* Only one of the page and a frame in it has the keyboard, and says so when something in it has it. *)
    let its_page = if in_a_frame then frame else page in
    let is_in_the_view = ref (keyboard <> The_address) and hears_at = ref neg_infinity in
    let has_it = ref (match keyboard with
        | Another_field | Only_the_page | A_sheet -> Some page
        | The_address | Nothing_since_it_loaded -> None) in
    let in_use = ref (if keyboard = Another_field then Some page else None) in
    let is one it = Option.fold !one ~none:false ~some:(Mac.same it) in
    let sheet = 4 in
    let is_below_it () = Mac.is_shown sheet in
    let knows_that_it_has_it it =
      !is_in_the_view && not (is_below_it ()) && !Mac.time >= !hears_at && is has_it it in
    let tell () =
      List.iter (fun it -> set it "AXFocused" (Flag (knows_that_it_has_it it && is in_use it))) [ page; frame ] in
    let hears_after seconds =
      hears_at := Float.max !hears_at (!Mac.time +. seconds);
      tell ();
      Mac.after seconds tell in
    tell ();
    if keyboard = The_address then Mac.put_caret address;
    if draws_for > 0. then begin
      Mac.answers_all_the_same := is_in_the_page;
      Mac.on_news := (fun pid ->
          let until = !Mac.time +. draws_for in
          hears_after (draws_for +. 0.01);
          Mac.after 0.001 (fun () -> Mac.busy := Some (pid, until)))
    end;
    view.keeps <- Some (fun _ _ ->
        if not !is_in_the_view then begin
          is_in_the_view := true;
          has_it := Some page;
          Mac.put_caret page;
          hears_after 0.01
        end);
    Mac.on_write := (fun it name ->
        let around = if it.id = draft.id then its_page else page in
        if name = "AXFocused" && is_in_the_page it && not (knows_that_it_has_it around) then Mac.bring_up chat.pid;
        Ok ());
    (* In the back the app says a moment after the field that it has the keyboard. *)
    let keeps = Option.get draft.keeps in
    let gets_it () =
      has_it := Some its_page;
      in_use := Some its_page;
      tell ();
      set draft "AXFocused" (Flag true);
      Mac.caret_stays := true;
      Mac.after 0.25 (fun () -> Mac.caret_stays := false; Mac.after 0.15 (telling ()));
      keeps "AXFocused" (Flag true) in
    (* What is selected in a plain field takes it there from anywhere, and in a rich text only from the same page. Below
       the sheet nothing gets it before that is answered. The field says that it has it all the same, and a value goes
       to what is selected. *)
    let is_chosen = ref false in
    draft.keeps <- Some (fun name value ->
        let takes_it = name = "AXFocused" || (name = "AXSelectedTextRange" && (not !is_rich || is has_it its_page)) in
        if name <> "AXValue" && is_below_it () then begin
          is_chosen := true;
          if takes_it then set draft "AXFocused" (Flag true)
        end
        else if takes_it then gets_it ();
        if name <> "AXFocused" && (!is_chosen || not (is_below_it ())) then keeps name value);
    if keyboard = A_sheet then begin
      let user = element "AXTextField" (("AXTitle", Text "User Name") :: at 1_100. 300. 200. 24.)
          ~takes:[ "AXFocused"; "AXValue" ] in
      let not_now = element "AXButton" (("AXTitle", Text "Not Now") :: at 1_100. 350. 80. 24.)
          ~does:[ "AXPress", (fun () -> Mac.close sheet; if !is_chosen then gets_it (); Ok ()) ] in
      let place = { left = 1_050.; top = 250.; wide = 400.; high = 200. } in
      add window (Mac.window chat ~number:sheet ~role:"AXSheet" place [ user; not_now ]);
      Mac.put_caret user
    end

  let has_a_password_of_safari ?draws_for ?keyboard ?in_a_frame ~hint:told now =
    is_of_safari ?draws_for ?keyboard ?in_a_frame ();
    hint := Some told;
    set draft "AXSubrole" (Text "AXSecureTextField");
    set draft "AXPlaceholderValue" (Text told);
    has ~rich:false now

  let look () = look 3
  let run ?front steps = run ?front ~window:(Some 3) steps
  let draft_in told = on (number_of told "text area \"Draft\"")
  let fill now = run [ step "fill" [ draft_in (look ()); "text", `String now ] ]

  let with_so_many_seconds seconds =
    let worker = start ~limits:{ limits with longest_run = seconds } () in
    let use tool more = call ~worker tool (("window", `Int 3) :: more) in
    draft_in (use "mac_look" []), fun steps -> use "mac_run" [ "steps", `List steps ]
end

let doubts answer = List.map (fun row -> member "doubt" row <> `Null) (rows "completed" answer)
let no_doubt answer = check bool ("there is no doubt: " ^ answer.words) false (List.mem true (doubts answer))

(* Nothing lies over the window, or one of the terminal does, or one of its own app. *)
let wherever test = List.iter test [ ignore; (fun cover -> cover 7); (fun cover -> cover 30) ]

(* The page keeps a text that comes in as one from its script, unless the field is a plain one. *)
let a_page_sends_what_was_written () =
  wherever (fun lay_over ->
      List.iter (fun (rich, before) ->
          let module P = Page () in
          P.has ~rich before;
          lay_over (fun pid -> P.cover pid);
          let told = P.look () in
          let draft = P.draft_in told and send = click [ on (number_of told "button \"Send\"") ] in
          let goes_well steps = let ran = P.run steps in went_well ran; no_doubt ran in
          let message = "Rye\n& 호밀빵" in
          goes_well [ step "fill" [ draft; "text", `String message ]; send;
                      step "waitForText" [ "text", `String "Delivered" ] ];
          check (list string) "the message goes out once, and whole" [ message ] !P.sent;
          goes_well [ click [ draft ]; press "Meta+a"; write "Spelt\nOat"; send ];
          check (list string) "and so does one that is typed over it" [ message; "Spelt\nOat" ] !P.sent;
          goes_well [ step "fill" [ draft; "text", `String "" ] ];
          check string "a draft can be emptied" "" !P.heard)
        [ true, "Slow\nbread"; true, ""; false, "Slow\nbread"; false, "" ])

let a_rich_text_that_no_key_writes_is_left_alone () =
  let module P = Page () in
  P.has ~rich:true "Slow bread";
  stops_at 0 (P.fill "Rye\tSpelt");
  check string "it holds what it did" "Slow bread" !P.text;
  check int "and no value is put into it" 0 !P.values

(* What makes letters into others on their way, as a Korean keyboard may, does not get at a value. *)
let a_plain_field_of_a_page_ends_with_the_text () =
  List.iter (fun before ->
      let module P = Page () in
      P.has ~rich:false before;
      P.writes := Fun.const "ㅁ";
      let ran = P.fill "Rye" in
      went_well ran;
      no_doubt ran;
      check string "it holds the text" "Rye" !P.heard) [ "Slow bread"; "" ]

let a_plain_field_of_safari_is_not_taken_for_a_rich_one () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:false "Slow bread";
  let is_told = !P.Mac.on_write in
  P.Mac.on_write := (fun it name -> if name = "AXValue" then P.has_a_part := true; is_told it name);
  let ran = P.fill "Rye" in
  went_well ran;
  no_doubt ran;
  check string "the page has heard of the text" "Rye" !P.heard

let safari_gets_every_line_in_its_turn () =
  List.iter (fun (before, text) ->
      let module P = Page () in
      P.is_of_safari ();
      P.has ~rich:true before;
      let draft = P.draft_in (P.look ()) and began = !P.Mac.time in
      let ran = P.run [ step "fill" [ draft; "text", `String text ] ] in
      went_well ran;
      no_doubt ran;
      check string "the lines stand as they were given" text !P.heard;
      check bool "and nobody waits for what does not come" true (!P.Mac.time -. began < 4.))
    [ "Rye", "Rye\n귀리\n\nSpelt"; "Slow bread", "\n귀리\nSpelt" ]

(* A page has it come to the front for a field that gets the keyboard before the page has it, and knows that. So has a
   frame in the page. Somebody who reads the page sees no press in it, unless nothing else brings the keyboard there. *)
let safari_stays_in_the_back_when_a_field_gets_the_keyboard () =
  let try_it (kind, role) (keyboard, has_it) in_a_frame hundredths =
    let module P = Page () in
    let draws_for = Float.of_int hundredths /. 100. and came_up = ref false in
    (match kind with
     | Hides_its_text -> P.has_a_password_of_safari ~draws_for ~keyboard ~in_a_frame ~hint:"Hidden" ""
     | Plain | Rich -> P.is_of_safari ~draws_for ~keyboard ~in_a_frame (); P.has ~rich:(kind = Rich) "");
    P.Mac.on_front := (fun pid -> if pid = P.chat.pid then came_up := true);
    went_well (P.run [ step "fill" [ on (number_of (P.look ()) role); "text", `String "s3cret" ] ]);
    let about what =
      Printf.sprintf "%s: %s, rich: %b, in a frame: %b, %s has the keyboard, after %d hundredths of a second" what role
        (kind = Rich) in_a_frame has_it hundredths in
    check string (about "the field has the text") "s3cret" !P.text;
    check bool (about "the app has come up") false !came_up;
    let needs_a_press = match kind with
      | Rich -> in_a_frame || keyboard = Nothing_since_it_loaded
      | Plain | Hides_its_text -> false in
    check int (about "presses on it") (Bool.to_int needs_a_press) (P.presses_on P.draft) in
  let each them what = List.iter what them in
  each [ Plain, "text area \"Draft\""; Hides_its_text, "secure text field \"Draft\""; Rich, "text area \"Draft\"" ]
    (fun field ->
       each [ The_address, "the address"; Another_field, "another field"; Only_the_page, "only the page";
              Nothing_since_it_loaded, "nothing since the page has loaded again" ]
         (fun keyboard ->
            each [ false; true ] (fun in_a_frame -> each [ 1; 3; 6; 10; 20; 40 ] (try_it field keyboard in_a_frame))))

(* Only a press brings the keyboard to it, and that would go to the button. So the app comes up for a moment. *)
let a_button_over_a_rich_text_is_not_pressed_to_fill_that () =
  List.iter (fun is_a_part ->
      let module P = Page () in
      P.is_of_safari ~in_a_frame:true ();
      P.has ~rich:true "";
      let accept = P.button "Accept" (at 1_050. 680. 600. 80.) in
      if is_a_part then P.parts_of_the_draft := Fun.const [ accept ] else P.others := [ accept ];
      P.telling () ();
      went_well (P.fill "Rye");
      check string "the field has the text" "Rye" !P.text;
      check int "presses on the button" 0 (P.presses_on accept);
      check int "the person has their app" 7 !P.Mac.front) [ false; true ]

(* The Keeper can take one of them for a field. A press on it does something, and the keyboard is of no use there. A
   combo box without a field of its own tells of a selection, and nothing comes of writing it. *)
let what_holds_no_text_is_not_pressed_to_fill_it () =
  List.iter (fun (role, called, tells) ->
      let module P = Page () in
      let came_up = ref false in
      P.is_of_safari ~keyboard:The_address ();
      P.has ~rich:false "";
      P.Mac.on_front := (fun pid -> if pid = P.chat.pid then came_up := true);
      let other =
        element role (("AXTitle", Text "Size") :: ("AXValue", Text "Small") :: tells @ at 1_100. 300. 200. 30.)
          ~takes:("AXFocused" :: List.map fst tells) ~does:[ "AXPress", P.note "Size" ] in
      set other "_AXPrimaryScreenHeight" (Number 1_080.);
      P.others := [ other ];
      P.telling () ();
      stops_at 0 (P.run [ step "fill" [ on (number_of (P.look ()) called); "text", `String "Large" ] ]);
      check int ("presses on the " ^ called) 0 (P.presses_on other);
      check (list string) "nor does its app press it" [] !P.pressed;
      check bool "the app has come up" false !came_up)
    [ "AXPopUpButton", "pop up button \"Size\"", []; "AXButton", "button \"Size\"", [];
      "AXComboBox", "combo box \"Size\"", [ "AXSelectedTextRange", Span (0, 0) ] ]

let a_text_goes_only_to_a_field_of_safari () =
  List.iter (fun (role, value, called) ->
      let module P = Page () in
      P.is_of_safari ();
      P.has ~rich:true "Rye";
      let other = element role (("AXTitle", Text "Year") :: ("AXValue", value) :: at 1_100. 300. 200. 30.)
          ~takes:[ "AXFocused"; "AXValue" ] in
      P.writes_over_the_draft other;
      P.others := [ other ];
      P.telling () ();
      stops_at 0 (P.run [ step "fill" [ on (number_of (P.look ()) called); "text", `String "2027" ] ]);
      check string ("the draft after a fill of the " ^ called) "Rye" !P.text)
    [ "AXHeading", Number 1., "heading \"Year\""; "AXSlider", Number 5., "slider \"Year\"";
      "AXGroup", Text "", "group \"Year\"" ]

(* A value would go in place of all of the draft, and below a sheet no key comes there. What is typed next goes on in
   the cell. *)
let a_cell_in_a_text_of_safari_is_filled_by_itself () =
  let try_it held takes_the_keyboard (keyboard, is_in_the_text) =
    let module P = Page () in
    P.is_of_safari ~keyboard ();
    P.has_a_cell ~takes_the_keyboard ~from:4 ();
    P.has ~rich:true ("Rye " ^ held);
    let told = P.look () in
    if is_in_the_text then went_well (P.run [ click [ P.draft_in told ] ]);
    let cell = on (number_of told "text area \"Cell\"") in
    let ran = P.run [ step "fill" [ cell; "text", `String "Oat" ]; write " rolls" ] in
    let is_filled = keyboard <> A_sheet in
    if is_filled then went_well ran else stops_at 0 ran;
    check string "the text with the cell" ("Rye " ^ if is_filled then "Oat rolls" else held) !P.text in
  List.iter (fun held ->
      List.iter (fun takes_the_keyboard ->
          List.iter (try_it held takes_the_keyboard)
            [ Another_field, false; Another_field, true; Only_the_page, false; The_address, false;
              Nothing_since_it_loaded, false; A_sheet, false ]) [ false; true ])
    [ "Spelt"; "" ]

(* The draft has the keyboard before the press and after it, and the caret is still somewhere else in there. *)
let a_text_goes_to_no_other_cell_than_the_one_that_was_pressed () =
  let module P = Page () in
  P.is_of_safari ();
  P.has_a_cell ~from:4 ();
  P.has ~rich:true "Rye Spelt";
  let told = P.look () in
  went_well (P.run [ click [ P.draft_in told ]; write "Oat " ]);
  P.Mac.sleep 1.;
  let held = !P.text in
  stops_at 1 (P.run [ click [ on (number_of told "text area \"Cell\"") ]; write "Oat " ]);
  P.Mac.sleep 1.;
  check string "the text with the cell" held !P.text

(* The draft has the keyboard all the time. *)
let a_text_goes_to_where_the_mouse_has_pressed_in_a_cell () =
  List.iter (fun takes_the_keyboard ->
      let module P = Page () in
      P.is_of_safari ();
      P.has_a_cell ~takes_the_keyboard ~from:4 ();
      P.has ~rich:true "Rye Spelt";
      let told = P.look () in
      went_well (P.run ~front:true [ click [ P.draft_in told ] ]);
      went_well (P.run ~front:true [ click [ on (number_of told "text area \"Cell\"") ]; write " rolls" ]);
      check string "the text with the cell" "Rye Spelt rolls" !P.text) [ false; true ]

(* Safari says then that the item has the keyboard, and the keys go to the field. *)
let a_field_with_an_item_marked_is_filled_and_sent () =
  let module P = Page () in
  P.is_of_safari ();
  let item = P.label "Rye bread" (at 1_100. 300. 200. 20.) in
  P.others := [ item ];
  P.marked := Some item;
  P.has_a_part := true;
  P.has ~rich:false "";
  let draft = P.draft_in (P.look ()) and began = !P.Mac.time in
  let looks_for name = went_well (P.run [ step "fill" [ draft; "text", `String name ]; press "Enter" ]) in
  looks_for "Rye";
  check bool "nobody waits for the keyboard" true (!P.Mac.time -. began < 3.);
  looks_for "Oat";
  check (list string) "what was looked for" [ "Rye"; "Oat" ] !P.sent

(* Its text is no part of it. *)
let a_page_that_is_a_text_gets_a_value_below_a_sheet () =
  let module P = Page () in
  P.is_of_safari ~keyboard:A_sheet ();
  P.has ~rich:true "";
  P.page.takes <- "AXValue" :: P.page.takes;
  went_well (P.fill "Rye");
  check string "the page has the text" "Rye" !P.heard

(* As one that only opens the real one. *)
let a_field_of_safari_that_passes_the_keyboard_on_is_not_filled () =
  List.iter (fun (keyboard, held) ->
      let module P = Page () in
      P.is_of_safari ~keyboard ();
      P.has ~rich:false "Rye";
      let has = ("AXTitle", Text "Search") :: ("AXValue", Text held) :: at 1_100. 300. 200. 30. in
      let search = element "AXTextField" has ~takes:[ "AXFocused"; "AXValue"; "AXSelectedTextRange" ] in
      P.writes_over_the_draft search;
      P.others := [ search ];
      P.telling () ();
      stops_at 0 (P.run [ step "fill" [ on (number_of (P.look ()) "text field \"Search\""); "text", `String "Oat" ] ]);
      check string "the field that has the keyboard" "Rye" !P.text)
    [ Another_field, "Spelt"; Another_field, ""; A_sheet, "Spelt"; A_sheet, "" ]

(* It does not say then whether the caret is in it, and no press gets there. *)
let a_rich_text_in_another_frame_waits_for_the_sheet () =
  let module P = Page () in
  P.is_of_safari ~keyboard:A_sheet ~in_a_frame:true ();
  P.has ~rich:true "";
  stops_at 0 (P.fill "Rye");
  check string "nothing is in it" "" !P.text;
  went_well (P.run [ click [ on (number_of (P.look ()) "button \"Not Now\"") ] ]);
  went_well (P.fill "Rye");
  check string "the page has the text" "Rye" !P.heard

(* A key would go to the sheet, and a line break can press a button there. *)
let a_field_below_a_sheet_is_filled_without_the_keyboard () =
  List.iter (fun ((kind, role), front) ->
      let module P = Page () in
      let came_up = ref false in
      (match kind with
       | Hides_its_text -> P.has_a_password_of_safari ~keyboard:A_sheet ~hint:"Hidden" ""
       | Plain | Rich -> P.is_of_safari ~keyboard:A_sheet (); P.has ~rich:(kind = Rich) "");
      P.Mac.on_front := (fun pid -> if pid = P.chat.pid then came_up := true);
      let told = P.look () and began = !P.Mac.time in
      let draft = on (number_of told role) in
      let fill = step "fill" [ draft; "text", `String "s3cret" ] in
      let ran = P.run ~front [ fill; press "Enter" ] in
      let about what = Printf.sprintf "%s: %s, rich: %b, in front: %b" what role (kind = Rich) front in
      (match kind with
       | Plain | Rich ->
         stops_at 1 ran;
         check string (about "the page has the text") "s3cret" !P.heard
       (* Only keys tell the page of one. *)
       | Hides_its_text ->
         stops_at 0 ran;
         check string (about "nothing is in the field") "" !P.text);
      check bool (about "the answer names what has the keyboard") true (has ran.words "\"User Name\"");
      check bool (about "nobody waits for the keyboard") true (!P.Mac.time -. began < 3.);
      stops_at 1 (P.run ~front [ click [ draft ]; write "Rye" ]);
      check bool (about "a key is sent") false
        (List.exists (function Key _ -> true | Mouse _ | Wheel _ -> false) !P.Mac.sent);
      check bool (about "the app has come up") front !came_up;
      went_well (P.run [ click [ on (number_of told "button \"Not Now\"") ]; fill ]);
      check string (about "the field has the text once the sheet is answered") "s3cret" !P.text)
    (List.concat_map (fun field -> [ field, false; field, true ])
       [ Plain, "text area \"Draft\""; Hides_its_text, "secure text field \"Draft\""; Rich, "text area \"Draft\"" ])

(* One can hang on another, and have nothing but buttons. *)
let keys_after_a_fill_do_not_go_to_a_sheet_on_a_sheet () =
  let module P = Page () in
  P.is_of_safari ~keyboard:A_sheet ();
  P.has ~rich:false "";
  let place = { left = 1_100.; top = 300.; wide = 200.; high = 100. } in
  let replace = P.button "Replace" (at 1_110. 350. 80. 24.) in
  add (snd (P.Mac.with_number 4)) (P.Mac.window P.chat ~number:5 ~role:"AXSheet" place [ replace ]);
  P.chat.main <- Some 5;
  let draft = P.draft_in (P.look ()) in
  stops_at 1 (P.run [ step "fill" [ draft; "text", `String "Rye" ]; press "Enter" ]);
  check string "the page has the text" "Rye" !P.heard;
  check bool "no key is sent" false
    (List.exists (function Key _ -> true | Mouse _ | Wheel _ -> false) !P.Mac.sent)

let keys_after_a_fill_in_a_sheet_go_there () =
  let module P = Page () in
  P.is_of_safari ~keyboard:A_sheet ();
  P.has ~rich:false "";
  let told = P.look () in
  let fill called text = step "fill" [ on (number_of told called); "text", `String text ] in
  went_well (P.run [ fill "text area \"Draft\"" "Rye"; fill "text field \"User Name\"" "Oat"; press "Enter" ]);
  check bool "the key is sent" true
    (List.exists (function Key _ -> true | Mouse _ | Wheel _ -> false) !P.Mac.sent)

(* The caret did not come with the press, and what has the keyboard since then is another thing. *)
let a_name_goes_to_the_sheet_that_a_menu_opens () =
  let module S = Scene () in
  let title = S.field "" (at 720. 250. 100. 20.) and name = S.field "" (at 750. 320. 100. 20.) in
  add S.window title;
  let asks_for_a_name () =
    let place = { left = 740.; top = 300.; wide = 200.; high = 100. } in
    add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place [ name ]);
    S.Mac.caret_stays := false;
    S.Mac.put_caret name;
    Ok () in
  let bar = element "AXMenuBar" [] in
  add bar (entry "File" ~opens:(menu [ entry "Save" ~does:asks_for_a_name ]));
  set S.notes.itself "AXMenuBar" (Element bar);
  S.Mac.put_caret S.body;
  S.Mac.caret_stays := true;
  went_well (S.run [ click (there (670., 60.)); choose [ "File"; "Save" ]; write "Rye" ]);
  check (list string) "the texts" [ ""; "Rye" ] [ held title; held name ]

let slider_of_safari () =
  let size = element "AXSlider" (("AXTitle", Text "Size") :: ("AXValue", Number 10.) :: at 1_100. 300. 200. 30.)
      ~takes:[ "AXValue" ] in
  add size (element "AXValueIndicator" (at 1_110. 305. 20. 20.));
  set size "_AXPrimaryScreenHeight" (Number 1_080.);
  size.keeps <- Some (fun name value -> match value with
      | Text text -> set size name (Number (float_of_string text))
      | _ -> ());
  size

let a_slider_of_safari_is_set () =
  let module P = Page () in
  let size = slider_of_safari () in
  P.is_of_safari ();
  P.others := [ size ];
  P.telling () ();
  went_well (P.run [ step "fill" [ on (number_of (P.look ()) "slider \"Size\""); "text", `String "1234.567" ] ]);
  check bool "it has the number" true (get size "AXValue" = Number 1_234.567)

(* It is set without the keyboard, which the address has. *)
let keys_after_a_slider_of_safari_go_to_no_other_field () =
  let module P = Page () in
  P.is_of_safari ~keyboard:The_address ();
  P.others := [ slider_of_safari () ];
  P.telling () ();
  let fill = step "fill" [ on (number_of (P.look ()) "slider \"Size\""); "text", `String "70" ] in
  stops_at 1 (P.run [ fill; press "Enter" ]);
  check bool "a key is sent" false
    (List.exists (function Key _ -> true | Mouse _ | Wheel _ -> false) !P.Mac.sent)

(* The first line takes longer than the page is waited for when nothing moves. *)
let lines_are_typed_beside_what_is_there () =
  let module P = Page () in
  P.is_of_safari ~seconds_for_a_key:0.06 ();
  P.has ~rich:true " and bread";
  let text = "Rye that has slept in the cold\n귀리\nSpelt" in
  let ran = P.run [ click [ P.draft_in (P.look ()) ]; write text ] in
  went_well ran;
  no_doubt ran;
  P.Mac.sleep 1.;
  check string "the lines stand before the rest" (text ^ " and bread") !P.heard

(* A page at rest can take long to say that. *)
let lines_go_to_the_field_that_was_pressed_when_nobody_says_where_the_caret_is () =
  let module P = Page () in
  P.has ~rich:false "";
  P.Mac.names_the_caret := false;
  let ran = P.run [ click [ P.draft_in (P.look ()) ]; write "Rye\nOat" ] in
  went_well ran;
  check bool "the answer says that nobody knows" true (last (doubts ran));
  P.Mac.sleep 1.;
  check string "both lines are there" "Rye\nOat" !P.heard

(* What has the keyboard there only the field says. *)
let safari_in_another_space_gets_every_line () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:true "";
  let draft = P.draft_in (P.look ()) in
  P.Mac.goes_to_another_space 3;
  P.Mac.names_the_caret := false;
  let ran = P.run [ click [ draft ]; write "Rye\n귀리" ] in
  went_well ran;
  no_doubt ran;
  P.Mac.sleep 1.;
  check string "the lines stand as they were typed" "Rye\n귀리" !P.heard

(* An Electron page stayed on its old 35-letter draft after Select All
   and 35 new letters. *)
let a_page_that_misses_keys_cannot_send_the_old_draft () =
  let module P = Page () in
  let before = "Rye\n귀리\n\nOat\nRye\n귀리\n\nOat\nRye\n귀리\n\nOat" in
  let after = "Oat\n\n귀리\nRye\nOat\n\n귀리\nRye\nOat\n\n귀리\nRye" in
  P.has ~rich:true before;
  P.cover 7;
  let told = P.look () and letters = ref [] in
  let send = click [ on (number_of told "button \"Send\"") ] in
  P.Mac.on_key := (fun ~code:_ ~text _ -> if text <> "" then letters := text :: !letters);
  stops_at 2 (P.run [ click [ P.draft_in told ]; press "Meta+a"; write after; wait 100; send ]);
  check string "the original keys went out exactly once"
    (String.concat "" (String.split_on_char '\n' after)) (String.concat "" (List.rev !letters));
  check string "the page has its old text" before !P.heard;
  check (list string) "no message left the page" [] !P.sent

(* It looks the same before and after, and is no old draft. *)
let a_text_over_the_same_one_can_be_sent () =
  let module P = Page () in
  P.has ~rich:false "Rye";
  let told = P.look () in
  let send = click [ on (number_of told "button \"Send\"") ] in
  let ran = P.run [ click [ P.draft_in told ]; press "Meta+a"; write "Rye"; send ] in
  went_well ran;
  no_doubt ran;
  check (list string) "it goes out" [ "Rye" ] !P.sent

(* It hands each key to its shell, which writes it somewhere else in the page, and its field stays empty. A list beside
   a field that makes nothing of its keys can change as much, so only the Keeper can tell that the text is there. *)
let a_field_that_stays_empty_gets_no_enter () =
  let module P = Page () in
  P.has ~rich:false "";
  let typed = ref "" and commands = ref [] in
  P.Mac.on_key := (fun ~code ~text _ ->
      if code = P.Keys.line_break.code then commands := !typed :: !commands else typed := !typed ^ text);
  P.Mac.grey := (fun _ x _ -> if x < 20 * String.length !typed then '\255' else '\000');
  let enter = press "Enter" in
  stops_at 1 (P.run [ click [ P.draft_in (P.look ()) ]; write "ls"; enter ]);
  check Alcotest.(pair string (list string)) "the letters go out, and no Enter" ("ls", []) (!typed, !commands);
  went_well (P.run [ enter ]);
  check (list string) "the Keeper has seen them, and goes on from there" [ "ls" ] !commands

(* Whether the text went in, or the field lost what it had, nobody can tell. *)
let a_field_that_tells_no_more_what_it_holds_gets_no_enter () =
  List.iter (fun (before, after) ->
      let module P = Page () in
      P.has ~rich:false before;
      let draft = P.draft_in (P.look ()) in
      let enters = ref 0 in
      P.Mac.on_key := (fun ~code ~text:_ _ ->
          if code = P.Keys.line_break.code then incr enters;
          P.Mac.on_ask := ignore;
          P.Mac.after 0.2 (fun () -> set P.draft "AXValue" after));
      stops_at 1 (P.run [ click [ draft ]; write "Rye"; press "Enter" ]);
      check int "the page gets no Enter" 0 !enters) [ "", Nothing; "Oat", Nothing; "", Unread; "Oat", Unread ]

(* A page tells how many letters it hides, and where its caret is. A password looks the same as another that is as long,
   and as itself. What is chosen cannot always be read, and the caret has not moved because of that. *)
let a_password_that_a_page_has_not_got_is_not_sent () =
  let all _ = true and none _ = false and the_first_one letter = letter = "s" in
  List.iter (fun (before, gets, tells_caret) ->
      let module P = Page () in
      set P.draft "AXSubrole" (Text "AXSecureTextField");
      P.has ~rich:false before;
      let takes = !P.Mac.on_key in
      P.Mac.on_key := (fun ~code ~text held ->
          if text = "" || gets text then takes ~code ~text held;
          if text <> "" && not tells_caret then begin
            P.Mac.on_ask := ignore;
            P.Mac.after 0.2 (fun () ->
                List.iter (fun name -> set P.draft name Unread) [ "AXSelectedText"; "AXSelectedTextRange" ])
          end);
      let told = P.look () in
      let send = click [ on (number_of told "button \"Send\"") ] in
      let secret = on (number_of told "secure text field \"Draft\"") in
      let ran = P.run [ click [ secret ]; press "Meta+a"; write "s3cret"; send ] in
      let is_there = gets "3" in
      if is_there then begin
        went_well ran;
        check bool "the Keeper hears that nobody can read it" true
          (member "doubt" (List.nth (rows "completed" ran) 2) = `Assoc [ "kind", `String "value_hidden" ])
      end else stops_at 2 ran;
      check (list string) "what is sent" (if is_there then [ "s3cret" ] else []) !P.sent)
    [ "", all, true; "", none, true; "", the_first_one, true; "s3cret", all, true; "s3cret", none, true;
      "s3cret", the_first_one, true; "s3cret", none, false ]

(* The page tells that the old one is chosen when it is asked after that, and the new one is as long. *)
let a_password_takes_the_place_of_another_in_a_page_at_rest () =
  List.iter (fun seconds ->
      let module P = Page () in
      set P.draft "AXSubrole" (Text "AXSecureTextField");
      P.has ~rich:false "h1dden";
      P.choose 6 0;
      P.telling () ();
      P.choosing_takes := seconds;
      P.cover 7;
      let told = P.look () in
      let secret = on (number_of told "secure text field \"Draft\"") in
      let send = click [ on (number_of told "button \"Send\"") ] in
      went_well (P.run [ click [ secret ]; press "Meta+a"; write "s3cret"; send ]);
      check (list string) "the new one is sent" [ "s3cret" ] !P.sent) [ 0.; 0.4 ]

(* The hint has as many letters as either password. *)
let a_password_goes_into_a_page_of_safari () =
  let fill secret = [ step "fill" [ secret; "text", `String "s3cret" ] ] in
  let type_it secret = [ click [ secret ]; press "Meta+a"; write "s3cret" ] in
  List.iter (fun (before, enter) ->
      let module P = Page () in
      P.has_a_password_of_safari ~hint:"Hidden" before;
      let told = P.look () in
      check bool "only one that is there has dots" (before <> "") (has (line_of told "secure text field") "•");
      let send = click [ on (number_of told "button \"Send\"") ] in
      went_well (P.run (enter (on (number_of told "secure text field \"Draft\"")) @ [ send ]));
      check (list string) "the script of the page has it" [ "s3cret" ] !P.sent)
    [ "", fill; "f1lled", fill; "", type_it; "f1lled", type_it ]

(* After a rich editor was cleared, Electron, Safari and Chrome showed a
   lone newline. Typing replaced it with the new text, with no trailing
   newline. A plain text area with the same initial value must keep it. *)
let a_cleared_paragraph_is_not_a_line_of_a_plain_draft () =
  let try_it ?children ~rich ~before ~drop ~is_sure () =
    let module P = Page () in
    P.empty_paragraph_only := true;
    P.has_the_caret := true;
    P.has ~rich before;
    let takes = !P.Mac.on_key in
    P.Mac.on_key := (fun ~code ~text held ->
        if drop && text = "R" then (P.text := ""; P.choose 0 0);
        takes ~code ~text held);
    let send = click [ on (number_of (P.look ()) "button \"Send\"") ] in
    Option.iter (set P.draft "AXChildren") children;
    let ran = P.run [ write "Rye\n귀리"; send ] in
    let result = "Rye\n귀리" ^ (if drop then "" else before) in
    check string "one insertion reached the page" result !P.heard;
    went_well ran;
    check (list string) "what the field shows is sent" [ result ] !P.sent;
    check bool "the Keeper hears what that is, unless it was sure to come" true
      (member "doubt" (List.hd (rows "completed" ran))
       = if is_sure then `Null else `Assoc [ "kind", `String "holds"; "text", `String result ])
  in
  try_it ~rich:true ~before:"" ~drop:false ~is_sure:true ();
  try_it ~rich:false ~before:"\n" ~drop:false ~is_sure:true ();
  try_it ~rich:false ~before:"\n" ~drop:true ~is_sure:false ();
  try_it ~rich:true ~before:"\n" ~drop:true ~is_sure:false ();
  try_it ~rich:true ~before:"\n\n" ~drop:true ~is_sure:false ();
  List.iter (fun children ->
      try_it ~children ~rich:true ~before:"" ~drop:false ~is_sure:false ())
    [ Nothing; Unread; Many [| Unread |] ]

let a_page_confirms_the_selection_and_its_surroundings () =
  let check_range ~reported ~drops_suffix ~is_sure =
    let module P = Page () in
    P.has ~rich:false "한🌱Rye 끝";
    P.has_the_caret := true;
    (* The test page edits byte offsets. What the app tells the worker is
       an independent accessibility reading in UTF-16 code units. *)
    P.choose (String.length "한🌱") 3;
    P.reported_range := (fun _ _ -> reported);
    P.telling () ();
    let takes = !P.Mac.on_key in
    P.Mac.on_key := (fun ~code ~text held ->
        takes ~code ~text held;
        if drops_suffix && text = "리" then P.changes (fun () ->
            P.text := "한🌱귀리"; P.choose (String.length !P.text) 0; P.hears !P.text));
    let send = click [ on (number_of (P.look ()) "button \"Send\"") ] in
    let ran = P.run [ write "귀리"; send ] and shown = if drops_suffix then "한🌱귀리" else "한🌱귀리 끝" in
    went_well ran;
    check (list string) "what the field shows is sent" [ shown ] !P.sent;
    check bool "the Keeper hears what that is, unless it was sure to come" true
      (member "doubt" (List.hd (rows "completed" ran))
       = if is_sure then `Null else `Assoc [ "kind", `String "holds"; "text", `String shown ])
  in
  check_range ~reported:(Some (3, 3)) ~drops_suffix:false ~is_sure:true;
  check_range ~reported:(Some (3, 3)) ~drops_suffix:true ~is_sure:false;
  (* An offset inside the emoji, a length that contradicts the selected
     text and a missing range cannot establish where the keys went. *)
  List.iter (fun reported -> check_range ~reported ~drops_suffix:false ~is_sure:false)
    [ Some (2, 3); Some (3, 2); None ]

let what_is_typed_is_told_when_the_page_has_it () =
  let module P = Page () in
  P.has ~rich:true "";
  let takes = !P.Mac.on_key in
  P.Mac.on_key := (fun ~code ~text held -> P.Mac.after 0.8 (fun () -> takes ~code ~text held));
  let ran = P.run [ click [ P.draft_in (P.look ()) ]; write "Rye" ] in
  went_well ran;
  no_doubt ran;
  check string "the input was not repeated" "Rye" !P.heard;
  check bool "the answer has it" true (has (line_of ran "text area \"Draft\"") "= \"Rye")

let a_page_may_change_a_line () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:true "";
  P.writes := (function "-" -> "" | letter -> letter);
  let told = P.look () in
  let send = click [ on (number_of told "button \"Send\"") ] in
  let ran = P.run [ click [ P.draft_in told ]; write "- Rye\n- 귀리\n- Spelt"; send ] in
  went_well ran;
  check (list string) "the others keep their places" [ " Rye\n 귀리\n Spelt" ] !P.sent;
  check bool "the Keeper hears what the page has made of it" true
    (member "kind" (member "doubt" (List.nth (rows "completed" ran) 1)) = `String "holds")

let a_field_that_shows_nothing_is_waited_for_once () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:true "";
  P.Mac.on_key := (fun ~code:_ ~text:_ _ -> ());
  let draft = P.draft_in (P.look ()) and began = !P.Mac.time in
  stops_at 1 (P.run [ click [ draft ]; write "Rye\n귀리\nOat\nSpelt\nBarley" ]);
  check bool "not with every line" true (!P.Mac.time -. began < 5.)

(* It leaves out what is typed, and a clock goes on in it. *)
let a_field_that_never_rests_is_left_in_time () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:true "1:00";
  P.writes := Fun.const "";
  let rec goes_on () =
    P.changes (fun () -> P.text := if !P.text = "1:00" then "1:01" else "1:00");
    P.Mac.after 0.5 goes_on in
  goes_on ();
  let draft, run = P.with_so_many_seconds 3. in
  stops_at 1 (run [ click [ draft ]; write (String.make 60 'a' ^ "\nOat") ]);
  check bool "soon after the longest time" true (!P.Mac.time < 8.)

(* The page has a second and a half of letters still to come. *)
let a_field_gets_no_value_while_letters_are_on_their_way () =
  let module P = Page () in
  P.is_of_safari ~seconds_for_a_key:0.06 ();
  P.has ~rich:false "";
  let draft, run = P.with_so_many_seconds 2. in
  stops_at 0 (run [ step "fill" [ draft; "text", `String (String.make 60 'a') ] ]);
  check int "no value is put into it" 0 !P.values

(* The line shows 0.15 seconds after its last letter, and the line break waits for that. *)
let no_line_break_goes_to_an_app_that_comes_up_before_it () =
  let module P = Page () in
  P.is_of_safari ();
  P.has ~rich:true "";
  let takes = !P.Mac.on_key and breaks = ref 0 in
  P.Mac.on_key := (fun ~code ~text held ->
      if code = P.Keys.line_break.code then incr breaks;
      if text = "e" then P.Mac.after 0.05 (fun () -> P.Mac.bring_up P.terminal.pid);
      takes ~code ~text held);
  let draft = P.draft_in (P.look ()) in
  let ran = P.run ~front:true [ step "fill" [ draft; "text", `String "Rye\nSpelt" ] ] in
  stops_at 0 ran;
  check bool ("it says why: " ^ ran.words) true (has ran.words "no longer in front");
  check int "no line break goes out" 0 !breaks;
  check string "the first line is there" "Rye" !P.heard

let a_page_finds_out_what_lies_on_top () =
  let module P = Page () in
  P.has ~rich:false "Slow bread";
  let write_there = [ click [ P.draft_in (P.look ()) ]; write "Rye" ] in
  went_well (P.run write_there);
  let presses = List.length (P.pointer ()) in
  (* It covers the middle of the draft, which has just been pressed there. *)
  let place = at 1_300. 690. 100. 60. in
  List.iter (fun over ->
      P.bar := [ P.of_chromium over ];
      P.telling () ();
      stops_at 0 (P.run write_there);
      check int "it gets no press" presses (List.length (P.pointer ())))
    [ P.button "Menu" place; P.label "We use cookies" place ];
  P.bar := [];
  P.telling () ();
  went_well (P.run write_there)

(* It can take longer than usual. At rest it goes on with what it knew for as long as the Mac is busy, here of the page
   as a whole. *)
let a_page_that_finds_out_late_has_nothing_else_pressed () =
  List.iter (fun is_at_rest ->
      let module P = Page () in
      if is_at_rest then P.cover 7;
      P.finds_out_after := if is_at_rest then 600. else 0.3;
      P.found_out := Some P.page;
      P.others := [ P.of_chromium (P.button "Below" (at 1_100. 400. 160. 30.)) ];
      P.bar := [ P.of_chromium (P.button "Bar" (at 1_150. 400. 60. 30.)) ];
      P.has ~rich:false "Rye";
      let told = P.look () in
      let press_twice called = click [ on (number_of told called); "count", `Int 2 ] in
      stops_at 0 (P.run [ press_twice "button \"Below\"" ]);
      P.nothing_is_sent ();
      went_well (P.run [ press_twice "button \"Send\"" ])) [ false; true ]

(* The words in an empty field lie over it, and get the press in its place. The caret stays where it was. *)
let a_text_goes_to_no_other_field_when_the_caret_does_not_come () =
  let module P = Page () in
  let place = at 1_100. 250. 300. 30. in
  let search = P.of_chromium (element "AXTextArea" (("AXTitle", Text "Search") :: place) ~takes:[ "AXFocused" ]) in
  P.others := [ search; P.of_chromium (P.label "Write a message" (at 1_110. 705. 200. 30.)) ];
  P.has ~rich:false "";
  P.Mac.put_caret search;
  P.Mac.goes_to_another_space 3;
  stops_at 1 (P.run [ click (there (150., 520.)); write "Rye" ]);
  check int "no key goes out" 0 (List.length (P.keys ()))

(* Nobody can read all of it, and its app still says what lies over the button. *)
let more_than_is_read () =
  let much = element "AXGroup" (at 1_100. 500. 40. 20.) in
  set much "AXChildren" (elements (List.init 6_000 (fun _ -> element "AXGroup" (at 1_100. 500. 40. 20.))));
  much

let a_large_page_at_rest_takes_presses () =
  let module P = Page () in
  let much = more_than_is_read () in
  P.others := [ much ];
  P.has ~rich:false "Rye";
  P.cover 7;
  let press_twice = click [ on (number_of (P.look ()) "button \"Send\""); "count", `Int 2 ] in
  went_well (P.run [ press_twice ]);
  let presses = List.length (P.pointer ()) in
  P.others := [ much; P.of_chromium (P.button "Menu" (at 1_650. 700. 140. 40.)) ];
  P.telling () ();
  stops_at 0 (P.run [ press_twice ]);
  check int "what lies over it gets no press" presses (List.length (P.pointer ()))

(* The app tells only of the uppermost window that it has there. *)
let a_large_page_under_a_window_of_its_own_app_takes_none () =
  let module P = Page () in
  P.others := [ more_than_is_read () ];
  P.has ~rich:false "Rye";
  P.cover 30;
  let send = number_of (P.look ()) "button \"Send\"" in
  stops_at 0 (P.run [ click [ on send; "count", `Int 2 ] ]);
  P.nothing_is_sent ()

let scroll down = step "scroll" (("down", `Int down) :: there (100., 100.))

(* Of a page that draws nothing macOS has the last picture. *)
let what_a_page_at_rest_does_not_do_is_said () =
  let module P = Page () in
  let quiet = step "waitForQuiet" [] in
  let all = [ scroll 300; screenshot; quiet ] in
  let goes_well ran = went_well ran; no_doubt ran in
  P.others := [ P.label "The end of the page" (at 1_100. 1_400. 200. 20.) ];
  P.has ~rich:false "";
  P.cover 7 ~but_for:5.;
  goes_well (P.run all);
  check int "it scrolls while some of it shows" 300 !P.scrolled;
  P.Mac.close 9;
  P.cover 7;
  (* It is somewhere else since, and tells of that when it is asked where to scroll. *)
  P.scrolled := 340;
  stops_at 0 (P.run [ scroll 300 ]);
  check int "nothing is left to scroll it later" 0 !P.kept;
  check (list bool) "the picture can be an old one, and that nothing moves says little" [ true; true ]
    (doubts (P.run [ screenshot; quiet ]));
  (* An app without such a page draws all the same. *)
  let (_ : element) = P.Mac.window P.terminal ~number:71 ~title:"log" { left = 0.; top = 0.; wide = 950.; high = 900. } [] in
  goes_well (P.call "mac_run" [ "window", `Int 1; "steps", `List all ])

(* Under a window of about its own size a page goes on, and nobody but its app hears of that. *)
let a_covered_page_that_goes_on_scrolls () =
  List.iter (fun is_blank ->
      let module P = Page () in
      P.others := [ P.label "The end of the page" (at 1_100. 1_400. 200. 20.) ];
      P.has ~rich:false "";
      P.is_blank := is_blank;
      P.cover 7 ~goes_on:true;
      List.iter (fun (down, place) ->
          went_well (P.run [ scroll down ]);
          check int (Printf.sprintf "it stands there after %d more" down) place !P.scrolled)
        [ 300, 300; 300, P.longest_way; 300, P.longest_way; 200 - P.longest_way, 200 ]) [ false; true ]

(* It comes to no harm by that, so the app is asked what lies on top there, as where the page shows. *)
let a_wheel_goes_to_an_element_that_lies_over_another () =
  let module P = Page () in
  let in_the_middle name = P.of_chromium (P.button name (at 1_100. 400. 200. 40.)) in
  let the_end = P.label "The end of the page" (at 1_100. 1_400. 200. 20.) in
  P.others := [ in_the_middle "Below"; in_the_middle "Above"; the_end ];
  P.has ~rich:false "";
  P.cover 7 ~goes_on:true;
  let above = number_of (P.look ()) "button \"Above\"" in
  went_well (P.run [ step "scroll" [ "down", `Int 300; on above ] ]);
  check int "it scrolls" 300 !P.scrolled

(* macOS gives the picture of its window there for one of the sheet. *)
let a_sheet_in_another_space_scrolls () =
  let module P = Page () in
  P.has ~rich:false "";
  let terms = P.button "Terms" (at 1_050. 250. 400. 300.) in
  let place = { left = 1_050.; top = 250.; wide = 400.; high = 300. } in
  add P.window (P.Mac.window P.chat ~number:4 ~role:"AXSheet" place [ terms ]);
  List.iter P.Mac.goes_to_another_space [ 3; 4 ];
  went_well (P.run [ scroll 300 ]);
  check int "its window shows that it does" 300 !P.scrolled

let a_page_with_nothing_in_view_has_come () =
  let module P = Page () in
  P.has_now P.page [ P.label "The end of the page" (at 1_100. 1_400. 200. 20.) ];
  let (_ : answer) = P.look () in
  check bool "nobody waits for it" true (!P.Mac.time < 1.)

let a_page_at_rest_is_told_of_as_it_is_now () =
  List.iter (fun is_locked ->
      let module P = Page () in
      (* An editor has one for what an extension shows. *)
      let page_in_the_page = element "AXWebArea" (at 1_100. 300. 200. 100.) in
      let note = P.label "Building" (at 1_110. 310. 100. 20.) in
      add page_in_the_page note;
      P.others := [ page_in_the_page ];
      P.has ~rich:false "Slow bread";
      let element = P.draft_in (P.look ()) in
      if is_locked then P.lock () else P.cover 7;
      P.changes (fun () -> P.put_in "Fast bread");
      check bool "one element" true (has (P.call "mac_look" [ "window", `Int 3; element ]).words "Fast bread");
      P.changes (fun () -> P.put_in "Rye");
      let asked = !P.Mac.on_ask in
      P.Mac.on_ask := (fun it ->
          asked it;
          if it.id = page_in_the_page.id then P.Mac.after 0.05 (fun () -> set note "AXValue" (Text "Built")));
      let told = P.look () in
      check (list bool) "and all of them, in a page of its own, too" [ true; true ]
        (List.map (has told.words) [ "Rye"; "Built" ])) [ false; true ]

let a_covered_page_that_goes_on_comes_by_itself () =
  let module P = Page () in
  P.has ~rich:false "Slow bread";
  P.cover 7 ~goes_on:true;
  P.comes_after 3.;
  check bool "the first list has it" true (has (P.look ()).words "text area \"Draft\"")

let a_page_that_has_not_shown_comes_in_front () =
  let module P = Page () in
  P.has ~rich:false "Slow bread";
  P.cover 7;
  P.has_not_shown ();
  let is_there (answer : answer) = has answer.words "text area \"Draft\"" in
  check bool "it is in no list" false (is_there (P.look ()));
  let began = !P.Mac.time in
  check bool "nor in the next one" false (is_there (P.look ()));
  check bool "and nobody waits for it again" true (!P.Mac.time -. began < 1.);
  (* Much later than an app is given to answer. *)
  P.Mac.sleep 60.;
  let ran = P.run ~front:true [ step "waitForQuiet" [] ] in
  went_well ran;
  check bool "a run in front has it" true (is_there ran);
  went_well (P.fill "Rye");
  check string "and it can be used behind the other app" "Rye" !P.heard

let a_password_goes_in_unseen () =
  let module S = Scene () in
  let secret = S.field "" (at 720. 250. 100. 20.) in
  set secret "AXSubrole" (Text "AXSecureTextField");
  add S.window secret;
  let number = number_of (S.look 1) "secure text field" in
  let ran = S.run [ step "fill" [ on number; "text", `String "s3cret" ] ] in
  went_well ran;
  check string "the field has it" "s3cret" (held secret);
  check bool "the masked result cannot confirm the value" true
    (one_doubt ran = `Assoc [ "kind", `String "value_hidden" ]);
  check bool "a list has a dot for each letter" true (has (line_of (S.look 1) "secure text field") "= \"••••••\"")

(* macOS itself says what a key writes with Control or Option: Control+c is a character of its own, and no c. A menu
   takes a key with Command only when it says that, too. *)
let chords =
  [ "Enter", 36, "", []; "Shift+Tab", 48, "", [ Shift ]; "Meta+s", 1, "", [ Command ];
    "Meta+Shift+z", 6, "", [ Command; Shift ]; "Meta+S", 1, "", [ Command ]; "?", 44, "?", [ Shift ];
    "Meta++", 24, "", [ Command; Shift ]; "Control+c", 8, "", [ Control ]; "Alt+f", 3, "", [ Option ];
    "Control+Alt+ArrowLeft", 123, "", [ Option; Control ] ]

let keys_have_the_names_that_browsers_give_them () =
  let module S = Scene () in
  went_well (S.run (List.map (fun (chord, _, _, _) -> press chord) chords));
  List.iter2 (fun (chord, code, text, held) (_, sent, written, with_) ->
      check int chord code sent;
      check string (chord ^ " writes") text written;
      check bool (chord ^ " with the same keys held") true (List.sort compare held = List.sort compare with_))
    chords (S.keys ());
  List.iter (fun chord -> check bool (chord ^ " is no key") true (S.run [ press chord ]).refused) [ "Entr"; "Hyper+x"; "Meta+" ]

(* On a French keyboard an American A is a Q, and Command with it ends the app. A Korean one has Latin letters only with
   Command, and a Dvorak one can have other ones there than by themselves. *)
let french = keys "qsdfhgwxcv@bazeryt&é\"'§(-çè)!à$ou^ip ljùkm`;=n,:  <"
let korean = keys "ㅁㄴㅇㄹㅗㅎㅋㅌㅊㅍ ㅠㅂㅈㄷㄱㅛㅅ" ~with_command:"asdfhgzxcv bqweryt"
let dvorak = keys "aoeudi;qjk x',.pfy" ~with_command:"asdfhgzxcv bqweryt"

let a_shortcut_is_pressed_where_the_keyboard_has_it () =
  let module S = Scene () in
  let screen = S.field ~takes_text:false "" (at 720. 250. 100. 20.) in
  add S.window screen;
  S.Mac.put_caret screen;
  let sends what keyboard steps expected =
    S.Mac.has_keys := keyboard;
    let before = List.length (S.keys ()) in
    went_well (S.run steps);
    let sent = List.filteri (fun at _ -> at >= before) (S.keys ()) in
    check bool what true (List.map (fun (_, code, text, held) -> code, text, List.sort compare held) sent = expected) in
  sends "a French one" french [ press "Meta+a"; press "Meta+Shift+q"; press "Meta+!"; write "a!" ]
    [ 12, "", [ Command ]; 0, "", [ Command; Shift ]; 28, "", [ Command ]; 12, "a", []; 28, "!", [] ];
  sends "a Korean one" korean [ press "Meta+a"; press "Control+c"; write "a" ]
    [ 0, "", [ Command ]; 8, "", [ Control ]; 0, "a", [] ];
  sends "a Dvorak one" dvorak [ press "Meta+q"; write "q" ] [ 12, "", [ Command ]; 7, "q", [] ];
  let before = List.length (S.keys ()) in
  S.Mac.has_keys := french;
  stops_at 0 (S.run [ press "Meta+/" ]);
  S.Mac.has_keys := [];
  stops_at 0 (S.run [ press "Meta+a" ]);
  check int "and none that could be another shortcut" before (List.length (S.keys ()))

(* -- Menus. -- *)

let an_item_is_chosen_by_its_titles () =
  let module S = Scene () in
  let item ?enabled title = entry ?enabled ~does:(S.note title) title in
  let export = item "Export…" in
  set export "AXMenuItemCmdChar" (Text "E");
  set export "AXMenuItemCmdModifiers" (Number 0.);
  let file = menu [ export; entry ""; item ~enabled:false "Close"; entry "Share" ~opens:(menu [ item "Mail" ]) ] in
  let bar = element "AXMenuBar" [] in
  add bar (entry "File" ~opens:file);
  set S.notes.itself "AXMenuBar" (Element bar);
  let told = S.look 1 ~more:[ "menu", texts [ "File" ] ] in
  check bool "it can be read" true (List.for_all (has told.words) [ "Export…"; "Meta+E"; "Close"; "Share" ]);
  (* People write three dots, and do not mind capitals. *)
  went_well (S.run [ choose [ "File"; "Export..." ]; choose [ "file"; "Share"; "Mail" ] ]);
  check (list string) "both are chosen" [ "Export…"; "Mail" ] !S.pressed;
  List.iter (fun path -> stops_at 0 (S.run [ choose path ])) [ [ "File"; "Close" ]; [ "File"; "Share" ]; [ "File"; "Print" ] ];
  check int "and nothing else" 2 (List.length !S.pressed)

(* An app can wait for the end of a text before it goes by it. *)
let a_text_from_a_menu_is_taken_before_the_next_step () =
  let module S = Scene () in
  let known = ref "" and saved = ref "" in
  let paste () =
    S.Mac.write_over S.body ", rye";
    S.Mac.after 0.15 (fun () -> known := held S.body);
    Ok () in
  add S.window (S.button "Save" (at 720. 330. 100. 20.) ~does:(fun () -> saved := !known; Ok ()));
  let bar = element "AXMenuBar" [] in
  add bar (entry "Edit" ~opens:(menu [ entry "Paste" ~does:paste ]));
  set S.notes.itself "AXMenuBar" (Element bar);
  let save = click [ on (number_of (S.look 1) "button \"Save\"") ] in
  went_well (S.run [ choose [ "Edit"; "Paste" ]; save ]);
  check string "all of it is saved" "Slow bread, rye" !saved

(* Until Command goes down, the menu bar of an app in the back stands as it did when it was in front. *)
let an_item_is_chosen_by_how_it_stands_now () =
  let module S = Scene () in
  let item title enabled = entry title ~enabled ~does:(S.note title) in
  let save = item "Save" false and paste = item "Paste" true in
  let bar = element "AXMenuBar" [] in
  add bar (entry "File" ~opens:(menu [ save; paste ]));
  set S.notes.itself "AXMenuBar" (Element bar);
  S.Mac.on_command := (fun () ->
      S.Mac.after 0.02 (fun () ->
          set save "AXEnabled" (Flag (S.notes.active && S.notes.key));
          set paste "AXEnabled" (Flag false)));
  went_well (S.run [ choose [ "File"; "Save" ] ]);
  stops_at 0 (S.run [ choose [ "File"; "Paste" ] ]);
  check (list string) "what can be chosen, and nothing else" [ "Save" ] !S.pressed

let a_menu_path_must_identify_one_enabled_command () =
  let module S = Scene () in
  let item title = entry title ~does:(S.note title) in
  let share = item "Share" in
  let file = menu [ item "Export…"; item "EXPORT..."; item "Close"; item "Close"; share ] in
  let folder = entry "File" ~opens:file and bar = element "AXMenuBar" [] in
  add bar folder;
  set S.notes.itself "AXMenuBar" (Element bar);
  let choose name = S.run [ choose [ "File"; name ] ] in
  stops_at 0 (choose "export...");
  stops_at 0 (choose "Close");
  List.iter (fun value ->
      set share "AXEnabled" value;
      stops_at 0 (choose "Share")) [ Nothing; Unread; Number 1. ];
  set share "AXEnabled" (Flag true);
  List.iter (fun value ->
      set folder "AXEnabled" value;
      stops_at 0 (choose "Share")) [ Nothing; Flag false ];
  set folder "AXEnabled" (Flag true);
  set share "AXChildren" Unread;
  stops_at 0 (choose "Share");
  check (list string) "no guessed press reached the app" [] !S.pressed;
  set share "AXChildren" Nothing;
  went_well (choose "Export…");
  went_well (choose "Share");
  check (list string) "a unique exact title wins over a spelling variant" [ "Export…"; "Share" ] !S.pressed

let a_shortcut_needs_an_unambiguous_menu () =
  let module S = Scene () in
  let module Menus = Mac_apps_worker.Menus.Make (S.Mac) in
  let key = Result.get_ok (Mac_apps_worker.Keys.read "Meta+s") in
  let save = entry "Save" and other = entry "Save As" in
  let file = menu [ save ] and bar = element "AXMenuBar" [] in
  let folder = entry "File" ~opens:file in
  add bar folder;
  let path () = Result.map (Option.map fst) (Menus.with_shortcut bar key) in
  let unknown label = check bool label true (Result.is_error (path ())) in
  check bool "the list really has no shortcut" true (path () = Ok None);
  set save "AXMenuItemCmdChar" (Text "S");
  List.iter (fun value ->
      set save "AXMenuItemCmdModifiers" value;
      unknown "no invented Command modifier") [ Unread; Number (-1.); Number 0.5; Number 32.; Number nan ];
  set save "AXMenuItemCmdModifiers" (Number 0.);
  set folder "AXEnabled" Unread;
  unknown "the parent is not confirmed";
  set folder "AXEnabled" (Flag true);
  set save "AXEnabled" Nothing;
  unknown "the command is not confirmed";
  set save "AXEnabled" (Flag true);
  let unique () = path () = Ok (Some [ "File"; "Save" ]) in
  check bool "the unique shortcut" true (unique ());
  set other "AXMenuItemCmdChar" (Text "S");
  set other "AXMenuItemCmdModifiers" (Number 0.);
  add bar (entry "Tools" ~opens:(menu [ other ]));
  unknown "two menus advertise the same shortcut";
  set other "AXEnabled" (Flag false);
  check bool "a disabled item is not a competing action" true (unique ());
  other.gone <- true;
  unknown "an incomplete menu does not identify the shortcut"

let globe_and_command_are_distinct_shortcuts () =
  let module P = Page () in
  P.has ~rich:true "Draft";
  P.cover 7;
  let bar = element "AXMenuBar" [] in
  let command title letter mask =
    let item = entry title ~does:(P.note title) in
    set item "AXMenuItemCmdChar" (Text letter);
    set item "AXMenuItemCmdModifiers" (Number mask);
    item in
  add bar (entry "Edit" ~opens:(menu [
      command "Emoji & Symbols" "E" 24.; command "Enter Full Screen" "F" 24.;
      command "Center" "C" 28.; command "Globe and Command" "F" 16.;
      command "Find" "F" 0.; command "Copy" "C" 0.; command "Use Selection" "E" 0. ]));
  set P.chat.itself "AXMenuBar" (Element bar);
  went_well (P.run [ click [ P.draft_in (P.look ()) ]; press "Meta+f"; press "Meta+c"; press "Meta+e" ]);
  check (list string) "the ordinary menu commands were chosen" [ "Find"; "Copy"; "Use Selection" ] !P.pressed;
  check bool "no keys substituted" true (P.keys () = [])

let omitted_modifiers_are_checked_on_their_own () =
  let module S = Scene () in
  let copy = entry "Copy" and bar = element "AXMenuBar" [] in
  set copy "AXMenuItemCmdChar" (Text "C");
  add bar copy;
  let single = ref (Ok [ Nothing ]) in
  let module Mac = struct
    include S.Mac
    let read item attributes =
      if same item copy && attributes = [ "AXMenuItemCmdModifiers" ] then !single
      else S.Mac.read item attributes
  end in
  let module Menus = Mac_apps_worker.Menus.Make (Mac) in
  let key = Result.get_ok (Mac_apps_worker.Keys.read "Meta+c") in
  let path () = Result.map (Option.map fst) (Menus.with_shortcut bar key) in
  check bool "single read confirms default Command" true (path () = Ok (Some [ "Copy" ]));
  single := Ok [ Number 2. ];
  check bool "an Option modifier omitted only in bulk is respected" true (path () = Ok None);
  single := Error No_answer;
  check bool "a timeout cannot mean Command" true (Result.is_error (path ()))

let a_shortcut_can_become_enabled_after_command () =
  let attempt change expected =
    let module P = Page () in
    P.has ~rich:true "Draft";
    P.cover 7;
    let save title =
      let item = entry title ~does:(P.note title) in
      set item "AXMenuItemCmdChar" (Text "S");
      set item "AXMenuItemCmdModifiers" (Number 0.);
      item in
    let original = save "Save" and bar = element "AXMenuBar" [] in
    let file = menu [ original ] in
    set original "AXEnabled" (Flag false);
    add bar (entry "File" ~opens:file);
    set P.chat.itself "AXMenuBar" (Element bar);
    P.Mac.on_command := (fun () ->
        P.Mac.after 0.15 (fun () ->
            set original "AXEnabled" (Flag true);
            change file original (save "Another")));
    let ran = P.run [ click [ P.draft_in (P.look ()) ]; press "Meta+s" ] in
    if expected = [] then stops_at 1 ran else went_well ran;
    check (list string) "the same unique command must remain" expected !P.pressed;
    check bool "no key sent to the resting page" true (P.keys () = []) in
  attempt (fun _ _ _ -> ()) [ "Save" ];
  attempt (fun file _ other -> add file other) [];
  attempt (fun file _ other -> set file "AXChildren" (elements [ other ])) [];
  attempt (fun _ original _ -> set original "AXTitle" (Text "Save to Cloud")) [];
  attempt (fun _ original _ -> set original "AXEnabled" (Flag false)) []

let only_a_primary_may_disambiguate_dynamic_titles () =
  let module S = Scene () in
  let original = entry "Expand" ~does:(S.note "original") in
  let alternate = entry "Expand" ~does:(S.note "alternate") in
  let bar = element "AXMenuBar" [] in
  add bar (entry "View" ~opens:(menu [ alternate; original ]));
  set S.notes.itself "AXMenuBar" (Element bar);
  set alternate "AXMenuItemCmdChar" (Text "E");
  set alternate "AXMenuItemCmdModifiers" (Number 2.);
  let run () = S.run [ choose [ "View"; "Expand" ] ] in
  let collision = run () in
  stops_at 0 collision;
  check bool "the refusal names the competing shortcut" true (has collision.words "Alt+Meta+E");
  List.iter (fun item -> set item "AXMenuItemPrimaryUIElement" (Element original)) [ original; alternate ];
  went_well (run ());
  check (list string) "the primary can come second" [ "original" ] !S.pressed;
  set original "AXEnabled" (Flag false);
  stops_at 0 (run ());
  check (list string) "a disabled primary is not replaced" [ "original" ] !S.pressed

let trouble_with_a_menu_stops_writing_on_a_resting_page () =
  let attempt ~gone =
    let module P = Page () in
    P.has ~rich:true "Draft before";
    P.cover 7;
    let bar = match get P.chat.itself "AXMenuBar" with
      | Element bar -> bar
      | _ -> Alcotest.fail "a page with a menu bar" in
    let other = entry "Also select" ~does:(P.note "other") in
    set other "AXMenuItemCmdChar" (Text "A");
    set other "AXMenuItemCmdModifiers" (Number 0.);
    let sibling = entry "Another entry" in
    add bar (entry "History" ~opens:(menu [ other; sibling ]));
    other.gone <- gone;
    if gone then begin
      let told = P.call "mac_look" [ "window", `Int 3; "menu", texts [ "History" ] ] in
      check bool "readable entries survive with a warning" true
        (not told.refused && has told.words "Another entry" && has told.words "Incomplete menu")
    end;
    let told = P.look () in
    let draft = P.draft_in told and send = click [ on (number_of told "button \"Send\"") ] in
    let ran = P.run [ click [ draft ]; press "Meta+a"; write "Append"; send ] in
    stops_at 1 ran;
    check (list string) "no message sent" [] !P.sent;
    check string "draft unchanged" "Draft before" !P.text;
    check bool "no substitute key reached the page" true (P.keys () = []);
    check (list string) "the other command did not run" [] !P.pressed in
  attempt ~gone:true;
  attempt ~gone:false

let a_shortcut_absent_from_the_menu_reports_uncertain_delivery () =
  let module P = Page () in
  P.has ~rich:true "Before";
  P.cover 7;
  let ran = P.run [ click [ P.draft_in (P.look ()) ]; press "Meta+s" ] in
  went_well ran;
  check bool "the key was sent" true (P.keys () <> []);
  check bool "no receipt from the resting page" true (last (doubts ran))

let an_unread_menu_does_not_trigger_another_press () =
  let module S = Scene () in
  let popup = element "AXPopUpButton" ~does:[ "AXPress", S.note "opened" ]
      (("AXTitle", Text "Size") :: at 300. 210. 60. 20.) in
  add S.window popup;
  let number = number_of (S.look 1) "pop up button \"Size\"" in
  set popup "AXChildren" Unread;
  stops_at 0 (S.run [ choose ~from:number [ "Large" ] ]);
  check (list string) "an unread child is not proof the menu is closed" [] !S.pressed

let the_app_can_still_show_the_unreadable_controls_menu () =
  let module S = Scene () in
  let popup = element "AXPopUpButton" (("AXTitle", Text "Size") :: at 300. 210. 60. 20.) in
  let offered = menu [ entry "Large" ~does:(S.note "Large") ] in
  offered.does <- [ "AXCancel", S.note "closed" ];
  popup.does <- [ "AXPress", (fun () ->
      set popup "AXChildren" Unread;
      add S.notes.itself offered;
      Ok ()) ];
  add S.window popup;
  let number = number_of (S.look 1) "pop up button \"Size\"" in
  stops_at 0 (S.run [ choose ~from:number [ "Large" ] ]);
  check (list string) "only the new menu was cancelled" [ "closed" ] !S.pressed

let a_pop_up_button_offers_its_menu () =
  let module S = Scene () in
  let size = element "AXPopUpButton" (("AXTitle", Text "Size") :: at 300. 210. 60. 20.) in
  let offered = menu [ entry "Large" ~does:(S.note "Large") ] in
  offered.does <- [ "AXCancel", S.note "closed again" ];
  size.does <- [ "AXPress", (fun () -> S.Mac.after 0.2 (fun () -> add size offered); Ok ()) ];
  add S.window size;
  let number = number_of (S.look 1) "pop up button \"Size\"" in
  went_well (S.run [ choose ~from:number [ "Large" ] ]);
  check (list string) "it is chosen" [ "Large" ] !S.pressed;
  stops_at 0 (S.run [ choose ~from:number [ "Huge" ] ]);
  check (list string) "a menu without the item does not stay open" [ "Large"; "closed again" ] !S.pressed

let the_menu_of_something_else_is_closed_first () =
  let module S = Scene () in
  let size = element "AXPopUpButton" (("AXTitle", Text "Size") :: at 300. 210. 60. 20.) in
  let offered = menu [ entry "Large" ~does:(S.note "Large") ] in
  let other = menu [ entry "Large" ~does:(S.note "the wrong one") ] in
  other.does <- [ "AXCancel", S.note "closed" ];
  add S.notes.itself other;
  size.does <- [ "AXPress", (fun () -> S.Mac.after 0.2 (fun () -> add S.notes.itself offered); set S.notes.itself "AXChildren"
      (elements (List.filter (fun it -> it != other) (inside S.notes.itself))); Ok ()) ];
  add S.window size;
  let number = number_of (S.look 1) "pop up button \"Size\"" in
  went_well (S.run [ choose ~from:number [ "Large" ] ]);
  check (list string) "the item is the one that was meant" [ "closed"; "Large" ] !S.pressed

(* -- Waiting. -- *)

let a_text_that_comes_later_is_waited_for () =
  let module S = Scene () in
  S.Mac.after 2. (fun () -> add S.window (S.button "All saved" (at 300. 210. 60. 20.)));
  let ran = S.run [ step "waitForText" [ "text", `String "saved" ] ] in
  went_well ran;
  check bool "and no longer than that" true (!S.Mac.time >= 2. && !S.Mac.time < 5.);
  went_well (S.run [ click [ on (Scanf.sscanf (after ran.words " in [") "%d]" Fun.id) ] ]);
  let began = !S.Mac.time in
  stops_at 0 (S.run [ step "waitForText" [ "text", `String "burnt"; "milliseconds", `Int 1_000 ] ]);
  check bool "and no longer than the Keeper wants" true (!S.Mac.time -. began < 10.)

let a_run_goes_on_in_the_window_that_opens () =
  let module S = Scene () in
  S.new_note.does <- [ "AXPress", (fun () ->
      S.Mac.after 0.5 (fun () ->
          let ok = S.button ~by_app:false "OK" (at 310. 310. 60. 20.) in
          let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"" { left = 300.; top = 300.; wide = 400.; high = 300. } [ ok ] in
          ());
      Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; step "waitForWindow" []; click (there (20., 30.)) ] in
  went_well ran;
  (match S.pointer () with
   | (towards, _, on_screen, _, _, _) :: _ ->
     check bool "the place is one of the new window" true
       (towards = In_the_back { pid = 10; window = 2 } && on_screen = { x = 320.; y = 330. })
   | [] -> Alcotest.fail "nothing is clicked");
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "which the Keeper sees at the end" 2 window;
  check bool "with its elements" true (tells ran "button \"OK\"");
  check (list int) "and with the press in it, and not the one before" [ 2 ] (marks (last (rows "pictures" ran)));
  let went_to = member "goes_on_in" (List.nth (rows "completed" ran) 1) in
  check string "a program learns where it went on" "Notes" (Yojson.Safe.Util.to_string (member "app" went_to))

let what_opens_in_another_space_is_gone_on_in () =
  let module S = Scene () in
  let answer = S.button "Answer" (at 110. 210. 60. 24.) and send = S.button "Send" (at 310. 310. 60. 20.) in
  let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ answer ] in
  S.Mac.goes_to_another_space 200;
  answer.does <- [ "AXPress", (fun () ->
      S.Mac.after 0.5 (fun () ->
          let place = { left = 300.; top = 300.; wide = 400.; high = 300. } in
          let (_ : element) = S.Mac.window S.mail ~number:201 ~title:"Re: Rye" place [ send ] in
          S.Mac.goes_to_another_space 201);
      Ok ()) ];
  let number = number_of (S.look 200) "button \"Answer\"" in
  let ran = S.run ~window:(Some 200) [ click [ on number ]; step "waitForWindow" [] ] in
  went_well ran;
  went_well (S.run ~window:(Some 201) [ click [ on (number_of ran "button \"Send\"") ] ]);
  check (list string) "what is in it can be used" [ "Send" ] !S.pressed

(* macOS lists neither a sheet nor a popover there, and a sheet can have a title as a window has. *)
let a_sheet_that_opens_in_another_space_is_a_part_of_its_window () =
  List.iter (fun title ->
      let module S = Scene () in
      let attach = S.button "Attach" (at 110. 210. 60. 24.) and choose = S.button "Choose" (at 310. 310. 60. 20.) in
      let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ attach ] in
      S.Mac.goes_to_another_space 200;
      attach.does <- [ "AXPress", (fun () ->
          S.Mac.after 0.5 (fun () ->
              let place = { left = 300.; top = 300.; wide = 400.; high = 300. } in
              add inbox (S.Mac.window S.mail ~number:201 ~title ~role:"AXSheet" place [ choose ]);
              S.Mac.goes_to_another_space 201);
          Ok ()) ];
      let number = number_of (S.look 200) "button \"Attach\"" in
      let ran = S.run ~window:(Some 200) [ click [ on number ]; step "waitForWindow" [] ] in
      went_well ran;
      let _, window, _, _ = drawn (last ran.pictures) in
      check int "the run stays in the window" 200 window;
      went_well (S.run ~window:(Some 200) [ click [ on (number_of ran "button \"Choose\"") ] ]);
      check (list string) "and what is in the sheet can be used" [ "Choose" ] !S.pressed) [ ""; "Open" ]

(* A browser has its own name in every title. *)
let a_title_that_is_there_already_is_waited_for_until_it_changes () =
  List.iter (fun is_elsewhere ->
      let module S = Scene () in
      let next = S.button "Next" (at 110. 210. 60. 24.) in
      let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Rye - Mail" S.frame [ next ] in
      if is_elsewhere then S.Mac.goes_to_another_space 200;
      let comes_after = 5. in
      next.does <- [ "AXPress", (fun () ->
          S.Mac.after comes_after (fun () -> S.Mac.change 200 (fun window -> { window with title = "Oat - Mail" }));
          Ok ()) ];
      let number = number_of (S.look 200) "button \"Next\"" in
      let began = !S.Mac.time in
      went_well (S.run ~window:(Some 200) [ click [ on number ]; step "waitForWindow" [ "title", `String "Mail" ] ]);
      check bool "no step begins before that" true (!S.Mac.time -. began >= comes_after)) [ false; true ]

(* Whoever opens a file, or a page in a browser, often waits for its title next. *)
let the_window_that_a_step_has_opened_need_not_open_again () =
  let module S = Scene () in
  S.Mac.on_disk := [ { shown_as = "Notes"; file_name = "Notes"; path = "/Applications/Notes.app" } ];
  S.Mac.starts := (fun _ _ ->
      if not (S.Mac.is_shown 5) then
        S.Mac.after 0.5 (fun () -> ignore (S.Mac.window S.notes ~number:5 ~title:"Rye" S.frame [] : element));
      10);
  let wait_for title = step "waitForWindow" [ "title", `String title ] in
  (* The second time it is open already. *)
  List.iter (fun wait ->
      went_well (S.run ~window:None [ step "open" [ "app", `String "Notes"; "file", `String "/b/Rye" ]; wait ]))
    [ wait_for "Rye"; wait_for "Rye"; step "waitForWindow" [] ];
  S.new_note.does <- [ "AXPress", (fun () -> S.Mac.change 1 (fun window -> { window with title = "Oat" }); Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; wait_for "Oat" ] in
  went_well ran;
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "nor one that shows something else now" 1 window;
  stops_at 1 (S.run [ click (there (10., 10.)); wait_for "Oat" ])

(* To the screen a sheet is a window, and to a Keeper it is a part of the one that it hangs from. *)
let a_sheet_belongs_to_its_window () =
  let module S = Scene () in
  let save = S.button ~by_app:false "Save" (at 420. 420. 60. 20.) in
  S.new_note.does <- [ "AXPress", (fun () ->
      let place = { left = 300.; top = 220.; wide = 400.; high = 300. } in
      add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place [ save ]);
      Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; step "waitForWindow" [] ] in
  went_well ran;
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the run stays in the window" 1 window;
  went_well (S.run [ click (there (place_of ran "button \"Save\"")) ]);
  match S.pointer () with
  | (towards, _, on_screen, in_window, _, _) :: _ ->
    check bool "a place in it goes to the sheet" true (towards = In_the_back { pid = 10; window = 3 });
    check bool "where the sheet has it" true
      (in_window = { x = on_screen.x -. 300.; y = on_screen.y -. 220. } && holds { left = 420.; top = 420.; wide = 60.; high = 20. } on_screen)
  | [] -> Alcotest.fail "nothing is clicked"

let an_app_with_a_sheet_is_seen_as_a_whole () =
  let module S = Scene () in
  let save = S.button "Save" (at 420. 420. 60. 20.) in
  let place = { left = 300.; top = 220.; wide = 400.; high = 300. } in
  add S.window (S.Mac.window S.notes ~number:3 ~role:"AXSheet" place [ save ]);
  let seen = S.call "mac_look" [ "app", `String "Notes" ] in
  let _, window, _, _ = drawn (List.hd seen.pictures) in
  check int "in the window that the sheet hangs from" 1 window;
  check (list bool) "with what is in both" [ true; true ] (List.map (tells seen) [ "button \"New\""; "button \"Save\"" ])

(* Safari has such a window below its address, with pictures beside it. *)
let what_is_listed_in_place_of_a_window_is_in_another_one () =
  let module S = Scene () in
  let rye = S.button "Rye" (at 320. 260. 60. 20.) in
  S.new_note.does <- [ "AXPress", (fun () ->
      let place = { left = 300.; top = 220.; wide = 400.; high = 300. } in
      let offers = [ element "AXImage" (at 310. 230. 20. 20.);
                     S.Mac.window S.notes ~number:3 ~role:"AXScrollArea" place [ rye ] ] in
      List.iter (add S.window) offers;
      S.Mac.listed_too := offers;
      Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; step "waitForWindow" [] ] in
  went_well ran;
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the run stays in the window" 1 window;
  let seen = S.look 1 in
  check (list bool) "a look has what is in both" [ true; true ]
    (List.map (tells seen) [ "button \"New\""; "button \"Rye\"" ]);
  went_well (S.run [ click [ on (number_of seen "button \"Rye\"") ] ]);
  check (list string) "and what is offered can be used" [ "Rye" ] !S.pressed

let what_opens_in_another_app_is_named () =
  let module S = Scene () in
  let reply = S.button "Reply" (at 110. 210. 60. 24.) in
  S.new_note.does <- [ "AXPress", (fun () ->
      let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ reply ] in
      Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ] ] in
  went_well ran;
  check bool "with the number that a run takes" true (has ran.words "200 \"Inbox\"")

(* macOS goes on to tell of a window that its app has closed and keeps. *)
let a_window_that_an_app_keeps_is_not_open () =
  let module S = Scene () in
  S.new_note.does <- [ "AXPress", (fun () -> S.Mac.close_and_keep 1; Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  stops_at 1 (S.run [ click [ on number ]; click (there (10., 10.)) ]);
  check int "nothing is clicked in it" 0 (List.length (S.pointer ()));
  check bool "it is not among the windows" false (has (S.call "mac_windows" []).words "\"Bread\"");
  check bool "nor can it be seen" true (S.look 1).refused;
  S.Mac.show_again 1;
  went_well (S.look 1)

let a_window_that_closes_ends_the_steps_in_it () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 300. } [] in
  S.new_note.does <- [ "AXPress", (fun () -> S.Mac.close 1; Ok ()) ];
  let number = number_of (S.look 1) "button \"New\"" in
  let ran = S.run [ click [ on number ]; click (there (10., 10.)) ] in
  stops_at 1 ran;
  check int "no other window is clicked" 0 (List.length (S.pointer ()));
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the Keeper sees what the app has now" 2 window

(* -- In front. -- *)

let drag = step "drag" [ "from", `Assoc (there (50., 100.)); "to", `Assoc (there (300., 400.)) ]

let front_is_as_if_by_hand () =
  let module S = Scene () in
  let in_front = ref 0 in
  S.Mac.on_press := (fun _ -> in_front := !S.Mac.front);
  went_well (S.run ~front:true [ drag ]);
  check int "the app is in front" 10 !in_front;
  let way = S.pointer () in
  check bool "everything is done with the real cursor" true (List.for_all (fun (towards, _, _, _, _, _) -> towards = In_front) way);
  (match way, last way with
   | (_, Move, first, _, _, _) :: (_, Down Left, _, _, _, _) :: _, (_, Up Left, end_, _, _, _) ->
     check bool "from the one place to the other" true (first = { x = 150.; y = 300. } && end_ = { x = 400.; y = 600. })
   | _, _ -> Alcotest.fail "a hand moves to a thing, presses it, and lets go at the end");
  check int "afterwards the person has their app again" 7 !S.Mac.front;
  check bool "and their cursor" true (!S.Mac.pointer = still)

(* macOS lets it go by while a window comes out of the Dock. *)
let an_app_that_does_not_come_up_is_asked_again () =
  let module S = Scene () in
  let in_front = ref 0 in
  S.Mac.on_press := (fun _ -> in_front := !S.Mac.front);
  S.Mac.unheard := 1;
  went_well (S.run ~front:true [ click (there (10., 10.)) ]);
  check int "it is in front when it gets the press" 10 !in_front;
  check int "and the one that was there is so again" 7 !S.Mac.front

(* macOS slides from one space to the other, and what is pressed on the way gets lost. *)
let a_press_in_front_waits_for_the_space_of_its_app () =
  let module S = Scene () in
  let browser = S.Mac.new_app ~pid:30 "Browser" in
  S.open_mail ();
  let (_ : element) = S.Mac.window browser ~number:300 ~title:"Rye" S.frame [] in
  List.iter S.Mac.goes_to_another_space [ 200; 300 ];
  S.Mac.sliding_takes := 0.7;
  List.iter (fun presses ->
      let ran = S.run ~front:true ~window:(Some 200) [ click (there (10., 10.)) ] in
      went_well ran;
      let downs = List.filter (fun (_, motion, _, _, _, _) -> motion = Down Left) (S.pointer ()) in
      check int "it arrives" presses (List.length downs);
      check bool "what was there before has not opened" false (has ran.words "\"Rye\"");
      check int "the person has their app again" 7 !S.Mac.front;
      check bool "and its space" true (List.exists (fun (window : window) -> window.pid = 7) (S.Mac.windows ~on_screen_only:true)))
    [ 1; 2 ]

(* Whatever somebody types after that would go into the field. *)
let a_field_for_a_password_does_not_keep_the_front () =
  List.iter (fun goes_on ->
      let module S = Scene () in
      S.open_mail ();
      let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
      List.iter (add S.window) [ secret; S.button "Log in" (at 720. 280. 60. 24.) ];
      let told = S.look 1 in
      let fill = step "fill" [ on (number_of told "secure text field"); "text", `String "s3cret" ] in
      let more = if goes_on then [ step "open" [ "app", `String "Mail" ]; click (there (10., 10.)) ] else [] in
      went_well (S.run ~front:true (fill :: more));
      check string "the field has it" "s3cret" (held secret);
      check int "the person has their app again" 7 !S.Mac.front;
      (* The field still has the keyboard of its app. *)
      went_well (S.run ~front:true [ click [ on (number_of told "button \"Log in\"") ] ]);
      check int "and after the next run" 7 !S.Mac.front) [ false; true ]

type deed = They_press | They_write | It_shows of string | It_selects_all | It_hangs

(* When they are taken back to their own app, the rest of a password goes to that one. *)
let whoever_can_be_typing_a_password_stays_there () =
  let focus secret = click [ secret ] and fill secret = step "fill" [ secret; "text", `String "s3cret" ] in
  List.iter (fun (what, first, later, in_front) ->
      List.iter (fun goes_on ->
          let module S = Scene () in
          S.open_mail ();
          let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
          add S.window secret;
          let number = on (number_of (S.look 1) "secure text field") in
          let happens = function
            | They_press -> S.Mac.by_hand ()
            | They_write -> S.Mac.writes ()
            | It_shows text -> set secret "AXValue" (Text text)
            | It_selects_all -> set secret "AXSelectedTextRange" (Span (0, String.length (held secret)))
            | It_hangs -> S.Mac.busy := Some (S.notes.pid, infinity) in
          S.Mac.on_front := (fun pid ->
              if pid = S.notes.pid then
                List.iter (fun (seconds, deed) -> S.Mac.after seconds (fun () -> happens deed)) later);
          let more = if goes_on then [ step "open" [ "app", `String "Mail" ] ] else [] in
          let ran = S.run ~front:true (first number :: wait 5_000 :: more) in
          let hangs = List.exists (fun (_, deed) -> deed = It_hangs) later in
          let fails = if goes_on && in_front = 10 then Some 2 else None in
          if not hangs then check (option int) (what ^ ": " ^ ran.words) fails (failed_at ran);
          check int (what ^ ", and the app in front") in_front !S.Mac.front) [ false; true ])
    [ "filled by the run", fill, [], 7;
      "they were still writing as it came up", fill, [ 0., They_write ], 7;
      "they write a second later", fill, [ 1.2, They_write ], 10;
      "they press something", fill, [ 2., They_press ], 10;
      "the run leaves it to them", focus, [], 10;
      "the app has not taken it, and waits for another one", fill, [ 3., It_shows "" ], 10;
      "and it leaves the wrong one there, to be typed over", fill, [ 3., It_selects_all ], 10;
      "the app hangs, and nobody knows", fill, [ 3., It_hangs ], 10 ]

(* As with Tab, to the next field. macOS lets the next app that asks come up from then on. *)
let whoever_leaves_a_field_for_a_password_stays_in_its_app () =
  List.iter (fun (they_write, goes_on) ->
      for tenths = 15 to 75 do
        let module S = Scene () in
        S.open_mail ();
        let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
        add S.window secret;
        let number = on (number_of (S.look 1) "secure text field") in
        let leaves_at = Float.of_int tenths /. 10. in
        let has_come = ref false and goes_elsewhere = ref None in
        S.Mac.on_front := (fun pid ->
            if pid = S.notes.pid && not !has_come then begin
              has_come := true;
              let write () = S.Mac.writes (); S.Mac.write_over secret "x" in
              List.iter (fun at -> if at < leaves_at then S.Mac.after at write) they_write;
              S.Mac.after leaves_at (fun () -> S.Mac.writes (); S.Mac.put_caret S.body)
            end
            else if !has_come then goes_elsewhere := Some pid);
        let more = if goes_on then [ step "open" [ "app", `String "Mail" ] ] else [] in
        let (_ : answer) = S.run ~front:true (click [ number ] :: more) in
        S.Mac.sleep 3.;
        check (option int) (Printf.sprintf "no other app comes up when they leave it after %.1f seconds" leaves_at) None
          !goes_elsewhere
      done)
    (List.concat_map (fun goes_on ->
         [ List.init 64 (fun more -> 1.2 +. (Float.of_int more /. 10.)), goes_on; [], goes_on ]) [ false; true ])

(* macOS takes half a second to tell of what they have pressed, and the end does not wait for that. *)
let whoever_leaves_a_field_for_a_password_stays_in_its_app_when_the_worker_ends () =
  for tenths = 6 to 34 do
    let module S = Scene () in
    let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
    add S.window secret;
    let number = on (number_of (S.look 1) "secure text field") in
    let after = Float.of_int tenths /. 10. in
    let has_come = ref false and goes_elsewhere = ref None in
    S.Mac.on_front := (fun pid ->
        if pid = S.notes.pid && not !has_come then begin
          has_come := true;
          S.Mac.after 1.2 (fun () -> S.Mac.writes (); S.Mac.write_over secret "x");
          S.Mac.after 1.5 (fun () -> S.Mac.writes (); S.Mac.put_caret S.body);
          S.Mac.after (1.5 +. after) (fun () -> S.Work.stop S.worker)
        end
        else if !has_come then goes_elsewhere := Some pid);
    let (_ : answer) = S.run ~front:true [ click [ number ]; wait 5_000 ] in
    S.Mac.sleep 3.;
    check (option int) (Printf.sprintf "no other app comes up when it ends %.1f seconds after they leave it" after) None
      !goes_elsewhere
  done

(* A password manager can do so for as long as it is open. *)
let an_app_in_the_back_that_hides_what_is_typed_keeps_nobody_waiting () =
  let scene ~goes_on ~at_a_password =
    let module S = Scene () in
    S.open_mail ();
    let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
    add S.window secret;
    let keychain = S.Mac.new_app ~pid:30 "Keychain" in
    S.Mac.hides_all := Some keychain.pid;
    keychain.active <- true;
    let told = S.look 1 in
    let first = if at_a_password then "secure text field" else "button \"New\"" in
    let more = if goes_on then [ step "open" [ "app", `String "Mail" ] ] else [] in
    let began = !S.Mac.time in
    let ran = S.run ~front:true (click [ on (number_of told first) ] :: more) in
    ran, !S.Mac.time -. began, !S.Mac.front in
  List.iter (fun goes_on ->
      let ran, took, in_front = scene ~goes_on ~at_a_password:false in
      went_well ran;
      check int "their app is in front again" 7 in_front;
      check bool (Printf.sprintf "and nobody waits for it: %.1f seconds" took) true (took < 2.)) [ false; true ];
  let _, _, in_front = scene ~goes_on:false ~at_a_password:true in
  check int "whoever is to type a password stays there" 10 in_front

(* macOS lets the run come up as soon as they have left theirs. The terminal stops to hide when it has the password. *)
let whoever_goes_from_one_password_to_a_terminal_stays_there () =
  for tenths = 14 to 34 do
    let module S = Scene () in
    let number = on (number_of (S.look 1) "button \"New\"") in
    let theirs = for_a_password (S.field "" (at 10. 50. 60. 20.)) and next = S.field "" (at 10. 20. 60. 20.) in
    List.iter (add (snd (S.Mac.with_number 70))) [ theirs; next ];
    S.Mac.put_caret theirs;
    S.Mac.hides_all := Some S.notes.pid;
    S.Mac.after 1. (fun () -> S.Mac.writes (); S.Mac.put_caret next);
    let stops_after = Float.of_int tenths /. 10. in
    let has_come = ref false and goes_elsewhere = ref None in
    S.Mac.on_front := (fun pid ->
        if pid = S.notes.pid && not !has_come then begin
          has_come := true;
          S.Mac.after 1.2 S.Mac.writes;
          S.Mac.after stops_after (fun () -> S.Mac.hides_all := None)
        end
        else if !has_come then goes_elsewhere := Some pid);
    went_well (S.run ~front:true [ click [ number ] ]);
    S.Mac.sleep 3.;
    check bool "the run has come to the front" true !has_come;
    check (option int) (Printf.sprintf "no other app comes up when it stops to hide after %.1f seconds" stops_after) None
      !goes_elsewhere
  done

(* The app has taken the password and goes on by itself. *)
let whoever_has_left_a_password_to_a_run_has_their_app_again () =
  let module S = Scene () in
  add S.window (for_a_password (S.field "" (at 720. 250. 100. 20.)));
  let secret = on (number_of (S.look 1) "secure text field") in
  S.Mac.on_front := (fun pid -> if pid = S.notes.pid then S.Mac.after 4. (fun () -> S.Mac.put_caret S.body));
  went_well (S.run ~front:true [ click [ secret ] ]);
  check int "the person has their app again" 7 !S.Mac.front

(* What they type there comes in as the keys of this worker do. So the next one that it sends hides it. *)
let whoever_types_a_password_on_another_computer_stays_there () =
  List.iter (fun goes_on ->
      let module S = Scene () in
      S.keep_looking_at_their_hands ();
      add S.window (for_a_password (S.field "" (at 720. 250. 100. 20.)));
      let secret = on (number_of (S.look 1) "secure text field") in
      S.Mac.on_front := (fun pid ->
          if pid = S.notes.pid then S.Mac.after 1.7 (fun () -> S.Mac.from_afar := [ !S.Mac.time ]));
      let more = if goes_on then [ press "End" ] else [] in
      went_well (S.run ~front:true (step "fill" [ secret; "text", `String "s3cret" ] :: wait 3_000 :: more));
      check int "they are still in it" 10 !S.Mac.front) [ false; true ]

(* macOS can take half a second to tell of a press. *)
let whoever_goes_to_a_password_at_the_last_moment_stays_there () =
  List.iter (fun tenths ->
      let module S = Scene () in
      add S.window (for_a_password (S.field "" (at 720. 250. 100. 20.)));
      let secret = on (number_of (S.look 1) "secure text field") in
      S.Mac.on_press := (fun _ -> S.Mac.after 0.3 S.Mac.by_hand);
      went_well (S.run ~front:true
                   [ wait (100 * tenths); step "fill" [ secret; "text", `String "s3cret" ]; click [ secret ] ]);
      check int "they are still in it" 10 !S.Mac.front) [ 1; 2; 3; 4; 5 ]

type asks = Another_app of { holds : string; by_hand : bool } | The_same_app | Macos | Nobody_and_they_type
          | Nobody_and_they_leave_it

(* The worker waits to be sure that they have used nothing, and the apps go on. *)
let whoever_is_asked_for_another_password_stays_there () =
  List.iter (fun (who, asks, goes_on) ->
      for tenths = 1 to 24 do
        let module S = Scene () in
        S.open_mail ();
        let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
        add S.window secret;
        let keychain = S.Mac.new_app ~pid:30 "Keychain" in
        let held = match asks with
          | Another_app { holds; by_hand = _ } -> holds
          | The_same_app | Macos | Nobody_and_they_type | Nobody_and_they_leave_it -> "" in
        let another = for_a_password (S.field held (at 910. 50. 60. 20.)) in
        let place = { left = 900.; top = 0.; wide = 100.; high = 90. } in
        let (_ : element) = S.Mac.window keychain ~number:300 ~title:"Unlock" place [ another ] in
        S.Mac.put_caret another;
        let number = on (number_of (S.look 1) "secure text field") in
        let has_begun = ref false and are_asked = ref false and are_taken_away = ref false in
        let ask () =
          are_asked := true;
          match asks with
          | Another_app { by_hand; holds = _ } -> if by_hand then S.Mac.by_hand (); S.Mac.bring_up keychain.pid
          | The_same_app -> set secret "AXValue" (Text "")
          (* It does not come to the front while the app there hides what is typed. *)
          | Macos when S.Mac.hides_what_is_typed () ->
            S.Mac.change 300 (fun window -> { window with layer = 1000 });
            S.Mac.raise_window ~over_all:true 300
          | Macos -> S.Mac.bring_up keychain.pid
          | Nobody_and_they_type -> S.Mac.writes (); S.Mac.write_over secret "x"
          (* When nobody has typed until then, the run has gone on from there through their own app. *)
          | Nobody_and_they_leave_it when !S.Mac.front <> S.notes.pid -> are_asked := false
          | Nobody_and_they_leave_it ->
            S.Mac.writes ();
            S.Mac.write_over secret "x";
            S.Mac.after 0.3 (fun () -> S.Mac.writes (); S.Mac.put_caret S.body) in
        S.Mac.on_front := (fun pid ->
            if pid = S.terminal.pid && !are_asked then are_taken_away := true;
            if pid = S.notes.pid && not !has_begun then begin
              has_begun := true;
              S.Mac.after (1. +. Float.of_int tenths /. 10.) ask
            end);
        let more = if goes_on then [ step "open" [ "app", `String "Mail" ] ] else [] in
        (* What they type in the first second can be meant for their own app. *)
        let ran = S.run ~front:true (wait 1_000 :: step "fill" [ number; "text", `String "s3cret" ] :: more) in
        S.Mac.sleep 3.;
        check bool (Printf.sprintf "%s, %d tenths of a second later: %s" who tenths ran.words) false !are_taken_away
      done)
    [ "another app", Another_app { holds = ""; by_hand = false }, false;
      "another app, which remembers one", Another_app { holds = "remembered"; by_hand = false }, false;
      "another app, and they go there", Another_app { holds = ""; by_hand = true }, true;
      "the same app", The_same_app, false; "macOS", Macos, false; "macOS, and the run goes on", Macos, true;
      "nobody, and they type", Nobody_and_they_type, false;
      "nobody, and they leave it", Nobody_and_they_leave_it, false;
      "nobody, and they leave it as the run goes on", Nobody_and_they_leave_it, true ]

(* Some terminals hide what is typed at such a prompt, and tell of their text as ever. *)
let whoever_types_a_password_in_a_terminal_stays_there () =
  let module S = Scene () in
  S.Mac.hides_all := Some S.notes.pid;
  went_well (S.run ~front:true [ click [ on (number_of (S.look 1) "text area") ] ]);
  check int "the one that asks is still in front" 10 !S.Mac.front

let no_run_takes_the_front_from_a_password () =
  let module S = Scene () in
  let theirs = for_a_password (S.field "" (at 10. 50. 60. 20.)) in
  add (snd (S.Mac.with_number 70)) theirs;
  S.Mac.put_caret theirs;
  let ran = S.run ~front:true [ click (there (10., 10.)) ] in
  check bool ("the run does not begin: " ^ ran.words) true ran.refused;
  S.nothing_is_sent ();
  check int "they go on in it" 7 !S.Mac.front

let a_space_still_sliding_is_not_arrival () =
  let module S = Scene () in
  S.open_mail ();
  S.Mac.goes_to_another_space 200;
  S.Mac.sliding_takes := 2. *. Mac_apps_worker.Aim.longest_slide;
  let ran = S.run ~front:true ~window:(Some 200) [ click (there (10., 10.)) ] in
  check bool ("still sliding: " ^ ran.words) true ran.refused;
  S.nothing_is_sent ();
  check int "their app is in front again" 7 !S.Mac.front

let a_window_that_closes_on_activation_never_arrives () =
  let attempt reuse =
    let module S = Scene () in
    S.open_mail ();
    S.Mac.on_front := (fun pid ->
        if pid = S.mail.pid && Option.is_some (S.Mac.numbered 200) then begin
          S.Mac.close 200;
          if reuse then ignore (S.Mac.window S.notes ~number:200 ~title:"Other" S.frame [] : element)
        end);
    (* Even a first step which does not itself inspect the window cannot begin. *)
    let ran = S.run ~front:true ~window:(Some 200) [ wait 10 ] in
    check bool ("closed on activation: " ^ ran.words) true ran.refused;
    S.nothing_is_sent ();
    check int "their app is in front again" 7 !S.Mac.front in
  attempt false;
  attempt true

let a_window_that_stays_in_another_space_is_not_pressed_in_front () =
  let module S = Scene () in
  let inbox = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [] in
  inbox.takes <- [ "AXMinimized" ];
  set inbox "AXMinimized" (Flag true);
  S.Mac.goes_to_another_space 200;
  S.Mac.follows_apps := false;
  let ran = S.run ~front:true ~window:(Some 200) [ click (there (10., 10.)) ] in
  check bool ("the window does not come: " ^ ran.words) true ran.refused;
  S.nothing_is_sent ();
  check bool "it is in the Dock as before" true (get inbox "AXMinimized" = Flag true);
  check int "the person has their app again" 7 !S.Mac.front

let an_app_that_comes_up_as_it_opens_goes_back () =
  let module S = Scene () in
  S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
  S.Mac.starts := (fun _ _ -> S.open_mail (); S.Mac.bring_up S.mail.pid; S.mail.pid);
  went_well (S.run ~front:true ~window:None [ step "open" [ "app", `String "Mail" ]; click (there (10., 10.)) ]);
  check int "the person has their app again" 7 !S.Mac.front

(* An app that is told to come to the front while it is there holds that place for the next one that opens. *)
let what_opens_after_a_run_in_front_stays_behind () =
  List.iter (fun window ->
      let module S = Scene () in
      let left = ref 0 in
      let (_ : element) = S.Mac.window S.terminal ~number:71 ~title:"logs" { S.frame with left = 1_000. } [] in
      S.terminal.main <- Some 70;
      List.iter S.Mac.goes_to_another_space [ 71; 1 ];
      S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
      S.Mac.starts := (fun _ _ ->
          S.open_mail ();
          if !S.Mac.holds_the_front then S.Mac.bring_up S.mail.pid;
          S.mail.pid);
      went_well (S.run ~front:true ~window:(Some window) [ click (there (10., 10.)) ]);
      S.Mac.on_front := (fun _ -> incr left);
      went_well (S.run ~window:None [ step "open" [ "app", `String "Mail" ] ]);
      check int "nobody loses the app that they are in" 0 !left)
    (* In another app, and in theirs. *)
    [ 1; 70 ]

let the_screen_goes_back_when_the_window_has_closed () =
  let module S = Scene () in
  S.Mac.on_press := (fun _ -> S.Mac.close 1);
  went_well (S.run ~front:true [ click (there (10., 10.)) ]);
  check int "their app" 7 !S.Mac.front;
  check bool "their cursor" true (!S.Mac.pointer = still)

let what_is_beyond_the_screen_is_not_clicked () =
  let module S = Scene () in
  S.Mac.edge := { x = 500.; y = infinity };
  stops_at 0 (S.run ~front:true [ click (there (700., 10.)) ]);
  check bool "no button goes down where the cursor stays behind" true
    (List.for_all (fun (_, motion, _, _, _, _) -> motion = Move) (S.pointer ()))

let a_step_that_fails_gives_the_screen_back () =
  let module S = Scene () in
  stops_at 1 (S.run ~front:true [ click (there (10., 10.)); click [ on 999 ] ]);
  check int "their app" 7 !S.Mac.front;
  check bool "their cursor" true (!S.Mac.pointer = still)

(* One that is there already, or one that starts with it. *)
let what_a_step_in_front_brings_up_goes_back () =
  List.iter (fun is_there ->
      let module S = Scene () in
      if is_there then S.open_mail ();
      S.Mac.on_press := (fun _ ->
          if not is_there then S.open_mail ();
          S.Mac.bring_up S.mail.pid);
      went_well (S.run ~front:true [ click (there (10., 10.)) ]);
      check int "the person has their app again" 7 !S.Mac.front;
      check bool "and their cursor" true (!S.Mac.pointer = still)) [ true; false ]

let a_window_goes_back_into_the_dock_with_its_app () =
  let module S = Scene () in
  set S.window "AXMinimized" (Flag true);
  S.window.takes <- "AXMinimized" :: S.window.takes;
  S.Mac.unheard := max_int;
  let ran = S.run ~front:true [ click (there (10., 10.)) ] in
  check bool ("the app does not come to the front: " ^ ran.words) true ran.refused;
  check bool "its window is where it was" true (get S.window "AXMinimized" = Flag true)

(* In another app, or in another window of the one that they were in before. *)
let whoever_takes_the_screen_keeps_it () =
  List.iter (fun (window, (last, ends)) ->
      let module S = Scene () in
      S.open_mail ();
      let (_ : element) = S.Mac.window S.terminal ~number:71 ~title:"logs" S.frame [] in
      S.Mac.raise_window 70;
      let ({ pid; _ } : window), _ = S.Mac.with_number window in
      S.Mac.after 1. (fun () ->
          S.Mac.by_hand ();
          S.Mac.bring_up pid;
          S.Mac.raise_window window;
          S.Mac.pointer := { x = 77.; y = 77. });
      ends (S.run ~front:true [ wait 2_000; last ]);
      check int "nothing is clicked in what came up" 0 (List.length (S.pointer ()));
      check int "it stays in front" pid !S.Mac.front;
      check int "with the same window on top" window (fst (List.hd !S.Mac.shown)).number;
      check bool "and the cursor where the person has it" true (!S.Mac.pointer = { x = 77.; y = 77. }))
    (List.concat_map (fun window -> List.map (fun last -> window, last)
                         [ click (there (10., 10.)), stops_at 1; wait 5_000, went_well ]) [ 200; 71 ])

(* The app of the run can come up by itself later, or open a window in which the run would go on. *)
let whoever_has_taken_the_screen_is_left_alone () =
  let theirs = { x = 77.; y = 77. } in
  List.iter (fun (steps, opens, ends) ->
      let module S = Scene () in
      S.open_mail ();
      S.Mac.after 1. (fun () ->
          S.Mac.by_hand ();
          S.Mac.bring_up S.mail.pid;
          S.Mac.pointer := theirs);
      S.Mac.after 7. (fun () ->
          if opens then ignore (S.Mac.window S.notes ~number:3 ~title:"Rye" S.frame [] : element)
          else S.Mac.bring_up S.notes.pid);
      ends (S.run ~front:true steps);
      check int "the person has the app that they went to" S.mail.pid !S.Mac.front;
      check bool "and their cursor" true (!S.Mac.pointer = theirs))
    [ List.init 6 (fun _ -> wait 2_000), false, went_well;
      [ step "waitForWindow" [] ], true, stops_at 0;
      [ wait 2_000; step "waitForWindow" [] ], true, stops_at 1 ]

(* Somebody used the Mac shortly before, so macOS does not tell whether they have gone to it. *)
let a_run_in_front_goes_on_in_the_app_that_a_step_brings_up () =
  let module S = Scene () in
  S.open_mail ();
  S.Mac.by_hand ();
  S.Mac.sleep 1.;
  S.Mac.on_press := (fun _ -> S.Mac.bring_up S.mail.pid);
  let press = click (there (10., 10.)) in
  went_well (S.run ~front:true [ press; step "open" [ "app", `String "Mail" ]; press ])

let a_run_in_front_comes_back_from_an_app_that_a_step_has_started () =
  let module S = Scene () in
  let has_started = ref false in
  S.Mac.on_press := (fun _ ->
      if not !has_started then begin
        has_started := true;
        S.open_mail ();
        S.Mac.bring_up S.mail.pid
      end);
  let press = click (there (10., 10.)) in
  went_well (S.run ~front:true [ press; step "open" [ "app", `String "Notes" ]; press ])

(* What they did last before the run began was in their own app. *)
let whoever_typed_before_a_run_in_front_has_their_cursor_again () =
  let module S = Scene () in
  S.Mac.writes ();
  S.Mac.sleep 1.;
  S.Mac.on_press := (fun _ -> S.Mac.bring_up 7);
  went_well (S.run ~front:true [ click (there (10., 10.)); wait 5_000 ]);
  check int "a link has brought their app up" 7 !S.Mac.front;
  check bool "the cursor is where it was" true (!S.Mac.pointer = still)

(* An app can take its time to open, and the screen is theirs until it is there. *)
let whoever_goes_on_while_an_app_opens_comes_back_there () =
  List.iter (fun (is_in_the_other_space, comes_by_itself) ->
      let module S = Scene () in
      let open_logs () = ignore (S.Mac.window S.terminal ~number:71 ~title:"logs" S.frame [] : element) in
      if is_in_the_other_space then begin
        open_logs ();
        S.Mac.goes_to_another_space 71;
        S.terminal.main <- Some 70
      end;
      S.Mac.on_disk := [ { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" } ];
      S.Mac.starts := (fun _ _ ->
          S.Mac.after 1. (fun () ->
              S.Mac.by_hand ();
              if is_in_the_other_space then S.Mac.raise_window 71 else open_logs ());
          S.Mac.after 2. (fun () ->
              let over_theirs = { S.frame with left = 0.; top = 0. } in
              let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" over_theirs [] in
              if comes_by_itself then S.Mac.bring_up S.mail.pid);
          S.mail.pid);
      went_well (S.run ~front:true ~window:None [ step "open" [ "app", `String "Mail" ] ]);
      check int "the person has their app again" 7 !S.Mac.front;
      check (option int) "and the window that they went to" (Some 71) S.terminal.main;
      check bool "in its space" true (fst (S.Mac.with_number 71)).on_screen)
    [ false, false; false, true; true, false ]

let what_floats_over_the_app_is_not_clicked () =
  let module S = Scene () in
  let (_ : element) =
    S.Mac.window S.terminal ~number:71 ~title:"notice" ~layer:3 { left = 100.; top = 200.; wide = 50.; high = 50. } [] in
  List.iter (fun hangs ->
      S.Mac.hangs := hangs;
      stops_at 0 (S.run ~front:true [ click (there (10., 10.)) ])) [ []; [ 7 ] ];
  check int "the click would go there" 0 (List.length (S.pointer ()));
  went_well (S.run [ click (there (10., 10.)) ])

(* The windows of an app come up a moment after the app itself. *)
let what_is_about_to_be_uncovered_is_waited_for () =
  let module S = Scene () in
  let (_ : element) =
    S.Mac.window S.terminal ~number:71 ~title:"notice" ~layer:3 { left = 100.; top = 200.; wide = 50.; high = 50. } [] in
  S.Mac.after 0.4 (fun () -> S.Mac.close 71);
  went_well (S.run ~front:true [ click (there (10., 10.)) ])

(* Somebody stops the Keeper, and masc ends the worker. The run may be waiting for an app that hangs. *)
let the_screen_goes_back_when_the_worker_ends () =
  let module S = Scene () in
  let number = number_of (S.look 1) "text area" in
  let gate = gate () in
  S.Mac.on_write := (fun _ _ -> gate.stand (); Ok ());
  let steps = [ step "hover" (there (10., 10.)); step "fill" [ on number; "text", `String "Rye" ] ] in
  let run = Thread.create (fun () -> S.run ~front:true steps) () in
  gate.until_somebody_stands ();
  check int "the run has the screen" 10 !S.Mac.front;
  S.Work.stop S.worker;
  let is_given_back when_ =
    check int ("the person has their app " ^ when_) 7 !S.Mac.front;
    check bool ("and their cursor " ^ when_) true (!S.Mac.pointer = still) in
  is_given_back "again";
  gate.go_on ();
  Thread.join run;
  is_given_back "still"

(* masc waits two seconds for the end, and then nothing is put right in the apps any more. *)
let the_end_waits_for_no_app () =
  List.iter (fun fills ->
      let module S = Scene () in
      let secret = for_a_password (S.field "" (at 720. 250. 100. 20.)) in
      add S.window secret;
      let number = on (number_of (S.look 1) "secure text field") in
      let gate = gate () in
      let is_at_work () = !S.Mac.front = S.notes.pid && (not fills || held secret <> "") in
      S.Mac.on_sleep := (fun () -> if is_at_work () then gate.stand ());
      let steps = [ (if fills then step "fill" [ number; "text", `String "s3cret" ] else wait 300); wait 300 ] in
      let run = Thread.create (fun () -> S.run ~front:true steps) () in
      gate.until_somebody_stands ();
      S.Mac.unheard := max_int;
      let began = !S.Mac.time in
      S.Work.stop S.worker;
      check (Alcotest.float 0.) "their app may come up later" began !S.Mac.time;
      gate.go_on ();
      Thread.join run) [ false; true ]

let a_button_comes_up_before_the_worker_ends () =
  let module S = Scene () in
  let gate = gate () in
  let is_down () = match List.rev (S.pointer ()) with (_, Down Left, _, _, _, _) :: _ -> true | _ -> false in
  S.Mac.on_sleep := (fun () -> if is_down () then gate.stand ());
  let run = Thread.create (fun () -> S.run ~front:true [ drag ]) () in
  gate.until_somebody_stands ();
  let has_ended = ref false in
  let stop = Thread.create (fun () -> S.Work.stop S.worker; has_ended := true) () in
  Thread.delay 0.05;
  check bool "the end waits for it" false !has_ended;
  gate.go_on ();
  List.iter Thread.join [ stop; run ];
  let came_up () = match last (S.pointer ()) with
    | _, Up Left, on_screen, _, _, _ ->
      check bool "what is dragged comes to where it was to go" true (on_screen = { x = 400.; y = 600. })
    | _ -> Alcotest.fail "the button stays down" in
  came_up ();
  check int "the person has their app again" 7 !S.Mac.front;
  (match S.run [ click (there (10., 10.)) ] with
   | (_ : answer) -> Alcotest.fail "a click begins after the end"
   | exception Mac_apps_worker.Ending.Over -> ());
  came_up ()

(* -- Several Keepers. -- *)

(* Runs [other] in a thread of its own while the caller's run sleeps for the first time. *)
let in_the_middle on_sleep other meanwhile =
  let thread = ref None and asked = ref false in
  on_sleep := (fun () ->
      if not !asked then begin
        asked := true;
        thread := Some (Thread.create other ());
        meanwhile ()
      end);
  fun () -> Option.iter Thread.join !thread

let runs_in_one_app_take_turns () =
  let module S = Scene () in
  add S.window (S.button "Other" (at 300. 210. 60. 20.));
  let ada = number_of (S.look ~keeper:"ada" 1) "button \"New\"" in
  let bob = number_of (S.look ~keeper:"bob" 1) "button \"Other\"" in
  let join = in_the_middle S.Mac.on_sleep (fun () -> went_well (S.run ~keeper:"bob" [ click [ on bob ] ]))
      (fun () -> Thread.delay 0.05) in
  went_well (S.run ~keeper:"ada" [ click [ on ada ]; wait 100; click [ on ada ] ]);
  join ();
  check (list string) "the second begins after the first" [ "New"; "New"; "Other" ] !S.pressed

(* The first run has opened a window there, so the app could have come up by itself. *)
let whoever_comes_to_an_app_stays_there_when_the_next_run_begins () =
  let module S = Scene () in
  let ada = number_of (S.look ~keeper:"ada" 1) "button \"New\"" in
  S.new_note.does <- [ "AXPress", (fun () ->
      S.Mac.after 0.2 (fun () -> ignore (S.Mac.window S.notes ~number:3 ~title:"Drafts" S.frame [] : element));
      Ok ()) ];
  let join = in_the_middle S.Mac.on_sleep (fun () -> went_well (S.run ~keeper:"bob" [ wait 2_000 ]))
      (fun () -> Thread.delay 0.05) in
  S.Mac.after 4. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.notes.pid);
  went_well (S.run ~keeper:"ada" [ click [ on ada ]; wait 6_000 ]);
  join ();
  check int "the app is still in front" S.notes.pid !S.Mac.front

(* The keyboard is in the window of the first run, which is in the same space as the app that comes up. *)
let somebody_in_the_app_of_another_run_has_their_window_again () =
  let module S = Scene () in
  let comes_up () = S.Mac.after 0.1 (fun () -> S.Mac.bring_up S.mail.pid); Ok () in
  let reply = S.button "Reply" (at 110. 210. 60. 24.) ~does:comes_up in
  let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ reply ] in
  let (_ : element) = S.Mac.window S.notes ~number:2 ~title:"Recipes" { S.frame with left = 1_000. } [] in
  S.Mac.bring_up S.notes.pid;
  let number = number_of (S.look ~keeper:"bob" 200) "button \"Reply\"" in
  S.notes.main <- Some 2;
  List.iter S.Mac.goes_to_another_space [ 1; 200 ];
  let answered = ref false and had_it = ref None and after = ref (None, false) in
  let other () =
    had_it := S.notes.main;
    went_well (S.run ~keeper:"bob" ~window:(Some 200) [ click [ on number ] ]);
    after := (S.notes.main, (fst (S.Mac.with_number 2)).on_screen);
    answered := true in
  let join = in_the_middle S.Mac.on_sleep other (fun () -> ignore (comes_true answered : bool)) in
  went_well (S.run ~keeper:"ada" [ click (there (10., 10.)) ]);
  join ();
  check (option int) "the first run has the keyboard" (Some 1) !had_it;
  check (Alcotest.pair (option int) bool) "their window has it when the app comes back" (Some 2, true) !after

let runs_in_two_apps_go_on_together () =
  let module S = Scene () in
  let (_ : element) = S.Mac.window S.mail ~number:200 ~title:"Inbox" S.frame [ S.button "Reply" (at 110. 210. 60. 24.) ] in
  let ada = number_of (S.look ~keeper:"ada" 1) "button \"New\"" in
  let bob = number_of (S.look ~keeper:"bob" 200) "button \"Reply\"" in
  let answered = ref false in
  let other () = went_well (S.run ~keeper:"bob" ~window:(Some 200) [ click [ on bob ] ]); answered := true in
  let join = in_the_middle S.Mac.on_sleep other (fun () -> ignore (comes_true answered : bool)) in
  went_well (S.run ~keeper:"ada" [ wait 100; click [ on ada ] ]);
  join ();
  check (list string) "the other is done before this one" [ "Reply"; "New" ] !S.pressed

(* The first sleeps of another thread wait at these gates, one at each. This one does [mine] in its own. *)
let beside on_sleep gates ~mine =
  let this = Thread.id (Thread.self ()) and left = ref gates in
  on_sleep := (fun () ->
      if Thread.id (Thread.self ()) = this then mine ()
      else match !left with
        | gate :: more -> left := more; gate.stand ()
        | [] -> ())

(* The other run has begun before it and goes on in the back, where what it presses opens a link. The browser can start
   with that. *)
let a_run_in_front_keeps_the_screen () =
  List.iter (fun is_there ->
      let module S = Scene () in
      S.open_mail ();
      let browser = S.Mac.new_app ~pid:30 "Browser" in
      let open_browser () = ignore (S.Mac.window browser ~number:300 S.frame [] : element) in
      if is_there then open_browser ();
      let gate = gate () and goes_on = ref false and is_done = ref false and in_front = ref [] in
      S.Mac.on_press := (fun _ ->
          in_front := !in_front @ [ !S.Mac.front ];
          if not !is_done then begin
            if not is_there then open_browser ();
            S.Mac.bring_up browser.pid
          end);
      beside S.Mac.on_sleep [ gate ] ~mine:(fun () ->
          if !S.Mac.front = S.notes.pid && not !goes_on then begin
            goes_on := true;
            gate.go_on ();
            ignore (comes_true is_done : bool)
          end);
      let steps = [ wait 300; click (there (10., 10.)); wait 300 ] in
      let bob = Thread.create (fun () ->
          went_well (S.run ~keeper:"bob" ~window:(Some 200) steps);
          is_done := true) () in
      gate.until_somebody_stands ();
      went_well (S.run ~keeper:"ada" ~front:true [ wait 1_000; click (there (10., 10.)) ]);
      Thread.join bob;
      check (list int) "its app is in front for both of them" [ S.notes.pid; S.notes.pid ] !in_front;
      check int "afterwards the person has their app again" 7 !S.Mac.front;
      check bool "and their cursor" true (!S.Mac.pointer = still)) [ true; false ]

let a_run_that_begins_beside_one_in_front_knows_who_was_there () =
  let module S = Scene () in
  S.open_mail ();
  let gate = gate () and bob = ref None in
  let begins () = Thread.create (fun () -> went_well (S.run ~keeper:"bob" ~window:(Some 200) [ wait 300; wait 300 ])) () in
  beside S.Mac.on_sleep [ gate ] ~mine:(fun () ->
      if !S.Mac.front = S.notes.pid && Option.is_none !bob then begin
        bob := Some (begins ());
        gate.until_somebody_stands ()
      end);
  went_well (S.run ~keeper:"ada" ~front:true [ wait 300 ]);
  gate.go_on ();
  Option.iter Thread.join !bob;
  check bool "the other one was there in the meantime" true (Option.is_some !bob);
  check int "the person keeps their app when the one in front is over" 7 !S.Mac.front

(* They correct what a run in the back has put into the field, and that one still goes on. *)
let no_run_takes_the_front_from_a_password_of_another_one () =
  let module S = Scene () in
  S.open_mail ();
  add S.window (for_a_password (S.field "" (at 720. 250. 100. 20.)));
  let secret = on (number_of (S.look ~keeper:"ada" 1) "secure text field") and began = !S.Mac.time in
  S.Mac.after 3. (fun () -> S.Mac.by_hand (); S.Mac.bring_up S.notes.pid);
  let bob = ref None and is_over = ref false and is_refused = ref false in
  let begins () =
    Thread.create (fun () ->
        let ran = S.run ~keeper:"bob" ~window:(Some 200) ~front:true [ click (there (10., 10.)) ] in
        is_refused := ran.refused;
        is_over := true) () in
  beside S.Mac.on_sleep [] ~mine:(fun () ->
      if !S.Mac.time -. began > 8. && Option.is_none !bob then begin
        bob := Some (begins ());
        ignore (comes_true is_over : bool)
      end);
  went_well (S.run ~keeper:"ada" [ step "fill" [ secret; "text", `String "s3cret" ]; wait 9_000 ]);
  Option.iter Thread.join !bob;
  check bool "the other run does not begin" true !is_refused;
  check int "and they go on in it" 10 !S.Mac.front

(* Another run knows that by the time it opens a link. *)
let whoever_leaves_the_app_of_a_run_in_front_is_left_alone () =
  let module S = Scene () in
  S.open_mail ();
  let chat = S.Mac.new_app ~pid:40 "Chat" and browser = S.Mac.new_app ~pid:30 "Browser" in
  let (_ : element) = S.Mac.window chat ~number:400 S.frame [] in
  let (_ : element) = S.Mac.window browser ~number:300 S.frame [] in
  let gate = gate () and have_left = ref false and is_done = ref false in
  S.Mac.on_press := (fun _ -> S.Mac.bring_up browser.pid);
  beside S.Mac.on_sleep [ gate ] ~mine:(fun () ->
      if !S.Mac.front = S.notes.pid && not !have_left then begin
        have_left := true;
        S.Mac.by_hand ();
        S.Mac.bring_up chat.pid;
        gate.go_on ();
        ignore (comes_true is_done : bool)
      end);
  let steps = [ wait 300; wait 5_000; click (there (10., 10.)) ] in
  let bob = Thread.create (fun () ->
      went_well (S.run ~keeper:"bob" ~window:(Some 200) steps);
      is_done := true) () in
  gate.until_somebody_stands ();
  went_well (S.run ~keeper:"ada" ~front:true [ wait 300 ]);
  Thread.join bob;
  check int "they stay where they went" chat.pid !S.Mac.front

let the_next_run_in_front_begins_when_their_app_is_back () =
  let module S = Scene () in
  S.open_mail ();
  let is_slow = ref false in
  S.Mac.on_sleep := (fun () ->
      if !S.Mac.front = S.notes.pid && not !is_slow then begin
        is_slow := true;
        S.Mac.unheard := 1;
        S.Mac.after 2.5 (fun () -> S.Mac.bring_up 7)
      end);
  went_well (S.run ~keeper:"ada" ~front:true [ wait 300 ]);
  check int "it is back as the run ends" 7 !S.Mac.front;
  went_well (S.run ~keeper:"bob" ~window:(Some 200) ~front:true [ wait 300 ]);
  check int "and after the next one" 7 !S.Mac.front

let mail_on_disk = { shown_as = "Mail"; file_name = "Mail"; path = "/Applications/Mail.app" }

(* It comes up by itself while another run looks at the screen, and goes back before that one looks again. *)
let what_one_run_opens_nobody_has_gone_to_for_another () =
  let module S = Scene () in
  let first = gate () and second = gate () and has_looked = ref false in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      S.Mac.after 1. (fun () ->
          S.Mac.bring_up S.mail.pid;
          first.go_on ();
          second.until_somebody_stands ();
          has_looked := true);
      S.Mac.after 2. S.open_mail;
      S.mail.pid);
  beside S.Mac.on_sleep [ first; second ] ~mine:ignore;
  let bob = Thread.create (fun () -> went_well (S.run ~keeper:"bob" [ wait 300; wait 300 ])) () in
  first.until_somebody_stands ();
  went_well (S.run ~keeper:"ada" ~window:None [ step "open" [ "app", `String "Mail" ] ]);
  check bool "the other one has looked in the meantime" true !has_looked;
  second.go_on ();
  Thread.join bob;
  check int "the person keeps their app" 7 !S.Mac.front

(* The other run looks while the screen is on its way back. *)
let nor_to_one_that_a_step_in_front_has_started () =
  let module S = Scene () in
  S.open_mail ();
  let browser = S.Mac.new_app ~pid:30 "Browser" in
  let first = gate () and second = gate () and has_looked = ref false in
  S.Mac.on_press := (fun _ ->
      let (_ : element) = S.Mac.window browser ~number:300 S.frame [] in
      S.Mac.bring_up browser.pid;
      S.Mac.unheard := 1);
  beside S.Mac.on_sleep [ first; second ] ~mine:(fun () ->
      let is_on_its_way = !S.Mac.front = browser.pid && !S.Mac.unheard = 0 in
      if is_on_its_way && not !has_looked then begin
        has_looked := true;
        first.go_on ();
        second.until_somebody_stands ()
      end);
  let steps = [ wait 300; wait 300 ] in
  let bob = Thread.create (fun () -> went_well (S.run ~keeper:"bob" ~window:(Some 200) steps)) () in
  first.until_somebody_stands ();
  went_well (S.run ~keeper:"ada" ~front:true [ click (there (10., 10.)) ]);
  check bool "the other one has looked in the meantime" true !has_looked;
  second.go_on ();
  Thread.join bob;
  check int "the person keeps their app" 7 !S.Mac.front

(* It has no window yet as the other run begins, and comes up when the one that started it is over. *)
let nor_to_one_that_was_started_just_before () =
  let module S = Scene () in
  let is_started = ref false and gate = gate () and bob = ref None in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      is_started := true;
      S.Mac.after 2. S.open_mail;
      S.mail.pid);
  let begins () = Thread.create (fun () -> went_well (S.run ~keeper:"bob" [ wait 300; wait 300 ])) () in
  beside S.Mac.on_sleep [ gate ] ~mine:(fun () ->
      if !is_started && Option.is_none !bob then begin
        bob := Some (begins ());
        gate.until_somebody_stands ()
      end);
  went_well (S.run ~keeper:"ada" ~window:None [ step "open" [ "app", `String "Mail" ] ]);
  S.Mac.bring_up S.mail.pid;
  gate.go_on ();
  Option.iter Thread.join !bob;
  check bool "the other one has begun in the meantime" true (Option.is_some !bob);
  check int "the person keeps their app" 7 !S.Mac.front

(* -- Opening. -- *)

let an_app_is_opened_by_any_of_its_names () =
  List.iter (fun name ->
      let module S = Scene () in
      let path = "/Applications/Notes.app" in
      S.Mac.on_disk := [ { shown_as = "메모"; file_name = "Notes"; path }; { shown_as = "메일"; file_name = "Mail"; path = "/m" } ];
      S.Mac.links := [ "/Links/Notes.app", path ];
      S.Mac.close 1;
      S.Mac.starts := (fun app _ ->
          if app <> path then 0
          else begin
            S.Mac.after 1. (fun () ->
                let (_ : element) = S.Mac.window S.notes ~number:5 ~title:"Bread" S.frame [ S.button "New" (at 110. 210. 60. 24.) ] in
                ());
            10
          end);
      let ran = S.run ~window:None [ step "open" [ "app", `String name ]; press "Meta+n" ] in
      went_well ran;
      let _, window, _, _ = drawn (last ran.pictures) in
      check int (name ^ ": the run goes on in the window that opens") 5 window;
      check int "with the next step" 1 (List.length (S.keys ())))
    [ "메모"; "notes"; "Notes.app"; "com.example.notes"; "/Applications/Notes.app"; "/Links/Notes.app" ]

let an_app_with_a_window_is_not_opened_again () =
  let module S = Scene () in
  let goes_on_there () =
    let ran = S.run ~window:None [ step "open" [ "app", `String "Notes" ] ] in
    went_well ran;
    let _, window, _, _ = drawn (last ran.pictures) in
    check int "the run goes on in the window that it has" 1 window in
  S.Mac.on_disk := [ { shown_as = "Notes"; file_name = "Notes"; path = "/Applications/Notes.app" } ];
  S.Mac.starts := (fun _ _ -> Alcotest.fail "macOS is asked to open it");
  goes_on_there ();
  S.Mac.goes_to_another_space 1;
  goes_on_there ();
  (* macOS gets one out of the Dock. *)
  set S.window "AXMinimized" (Flag true);
  S.Mac.starts := (fun _ _ ->
      set S.window "AXMinimized" (Flag false);
      S.Mac.in_the_other_space := [];
      S.Mac.show_again 1;
      10);
  goes_on_there ()

let an_app_that_nobody_can_mean_is_not_started () =
  let module S = Scene () in
  S.Mac.starts := (fun _ _ -> Alcotest.fail "an app is started");
  let twice = List.map (fun path -> { shown_as = "Editor"; file_name = "Editor"; path }) [ "/Applications/Editor.app"; "/Old/Editor.app" ] in
  S.Mac.on_disk := twice;
  let asks name = S.run ~window:None [ step "open" [ "app", `String name ] ] in
  stops_at 0 (asks "Edtor");
  let ran = asks "Editor" in
  stops_at 0 ran;
  check bool "the Keeper can choose between two" true (List.for_all (fun (it : installed) -> has ran.words it.path) twice)

(* Two folders can have a file of the same name, and only some apps say which one a window shows. *)
let a_file_opens_in_the_window_that_shows_it () =
  let file = "/b/my notes.txt" and mine = "file:///b/my%20notes.txt" and another = "file:///a/my%20notes.txt" in
  let says window = Option.iter (fun url -> set window "AXDocument" (Text url)) in
  List.iter (fun (of_the_old_one, comes_up, goes_on_in) ->
      let module S = Scene () in
      S.Mac.on_disk := [ { shown_as = "Notes"; file_name = "Notes"; path = "/Applications/Notes.app" } ];
      S.Mac.change 1 (fun window -> { window with title = "my notes.txt" });
      says S.window of_the_old_one;
      S.Mac.starts := (fun _ given ->
          check (option string) "the app gets the file" (Some file) given;
          Option.iter (fun (title, url) ->
              S.Mac.after 1. (fun () -> says (S.Mac.window S.notes ~number:5 ~title S.frame []) url)) comes_up;
          10);
      let ran = S.run ~window:None [ step "open" [ "app", `String "Notes"; "file", `String file ] ] in
      match goes_on_in with
      | None -> stops_at 0 ran
      | Some (window, is_sure) ->
        went_well ran;
        let _, shown, _, _ = drawn (last ran.pictures) in
        check int "the run goes on in this window" window shown;
        check bool "and says whether that is sure" is_sure (member "doubt" (List.hd (rows "completed" ran)) = `Null))
    [ Some another, Some ("my notes.txt", Some mine), Some (5, true);
      Some another, None, None;
      Some mine, None, Some (1, true);
      None, Some ("my notes.txt", None), Some (5, true);
      None, Some ("Page 1", None), Some (1, false);
      Some another, Some ("Page 1", None), Some (5, false) ]

let a_title_about_a_file_does_not_confirm_it () =
  List.iter (fun already ->
      let module S = Scene () in
      S.Mac.on_disk := [ mail_on_disk ];
      let opens () =
        ignore (S.Mac.window S.mail ~number:201 ~title:"Opening rye.psd" S.frame [] : element) in
      if already then opens ();
      S.Mac.starts := (fun _ _ -> if not already then opens (); S.mail.pid);
      let ran = S.run ~window:None [
          step "open" [ "app", `String "Mail"; "file", `String "/b/rye.psd" ]; screenshot; press "Enter" ] in
      stops_at 2 ran;
      let doubt = member "doubt" (List.hd (rows "completed" ran)) in
      check (option string) "what was known about the window"
        (Some (if already then "open_before" else "file_unsaid"))
        (Yojson.Safe.Util.to_string_option (member "kind" doubt));
      let _, window, _, _ = drawn (List.hd ran.pictures) in
      check int "the window can still be inspected" 201 window;
      check int "no key goes to an unconfirmed file" 0 (List.length (S.keys ())))
    [ true; false ]

let a_file_window_is_judged_among_its_peers () =
  List.iter (fun exact ->
      let module S = Scene () in
      S.Mac.on_disk := [ mail_on_disk ];
      let show number title = ignore (S.Mac.window S.mail ~number ~title S.frame [] : element) in
      show 200 "rye.psd — old";
      show 201 "Copy of rye.psd";
      show 202 "Timer";
      let rec changes tick =
        S.Mac.change 202 (fun window -> { window with title = string_of_int tick });
        S.Mac.after 0.15 (fun () -> changes (tick + 1)) in
      S.Mac.starts := (fun _ _ ->
          if exact then changes 0;
          show 203 (if exact then "rye.psd" else "rye.psd @ 100%");
          S.mail.pid);
      let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/rye.psd" ] ] in
      went_well ran;
      let _, window, _, _ = drawn (last ran.pictures) in
      check int "earlier titles do not hide the new window" 203 window;
      check (list bool) "only the stable exact name is confirmed" [not exact] (doubts ran);
      if exact then check bool "the other window's timer does not hold it up" true (!S.Mac.time < 3.))
    [ false; true ]

let an_exact_title_can_appear_after_the_app_starts_slowly () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      S.Mac.after 4. (fun () ->
          ignore (S.Mac.window S.mail ~number:203 ~title:"rye.psd" S.frame [] : element));
      S.mail.pid);
  let ran = S.run ~window:None [
      step "open" [ "app", `String "Mail"; "file", `String "/b/rye.psd" ]; press "Enter" ] in
  went_well ran;
  check bool "the opening is confirmed" false (List.hd (doubts ran));
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the stable file window is used" 203 window;
  check int "the next key is sent once" 1 (List.length (S.keys ()))

let windows_with_the_same_name_wait_for_the_document () =
  List.iter (fun identifies ->
      let module S = Scene () in
      S.Mac.on_disk := [ mail_on_disk ];
      S.Mac.starts := (fun _ _ ->
          let show number = S.Mac.window S.mail ~number ~title:"rye.psd" S.frame [] in
          let wanted = show 201 in
          ignore (show 202 : element);
          if identifies then S.Mac.after 4. (fun () -> set wanted "AXDocument" (Text "file:///b/rye.psd"));
          S.mail.pid);
      let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/rye.psd" ] ] in
      if not identifies then stops_at 0 ran
      else begin
        went_well ran;
        no_doubt ran;
        let _, window, _, _ = drawn (last ran.pictures) in
        check int "the window that identified the document" 201 window;
        check bool "not chosen from equal titles" true (!S.Mac.time >= 4.)
      end)
    [ false; true ]

(* Finder says of no window which folder it shows, and gives it a name a moment after it has opened. *)
let a_new_window_with_the_name_of_the_file_is_enough () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      S.Mac.after 0.2 (fun () -> ignore (S.Mac.window S.mail ~number:201 S.frame [] : element));
      S.Mac.after 1. (fun () -> S.Mac.change 201 (fun window -> { window with title = "Recipes" }));
      S.mail.pid);
  let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/Recipes" ] ] in
  went_well ran;
  check bool "it is in no doubt" true (member "doubt" (List.hd (rows "completed" ran)) = `Null);
  check bool "and the run goes on soon" true (!S.Mac.time < 2.5)

(* One about the opening has the name of the file, too. *)
let a_window_that_tells_how_far_a_file_has_opened_is_not_its_own () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      let (_ : element) = S.Mac.window S.mail ~number:201 ~title:"Opening rye.psd" S.frame [] in
      S.Mac.after 2. (fun () ->
          S.Mac.close 201;
          ignore (S.Mac.window S.mail ~number:202 ~title:"rye.psd @ 100%" S.frame [] : element));
      S.mail.pid);
  let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/rye.psd" ] ] in
  went_well ran;
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the run goes on in the window of the file" 202 window

let what_a_new_window_shows_is_waited_for () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.Mac.starts := (fun _ _ ->
      let (_ : element) = S.Mac.window S.mail ~number:201 ~title:"Recipes" S.frame [] in
      let until = !S.Mac.time +. 1. in
      S.Mac.grey := (fun (window : window) _ _ ->
          if window.number = 201 && !S.Mac.time < until then S.moving () else 'g');
      S.Mac.after 1. (fun () -> S.Mac.drawing := 1);
      S.mail.pid);
  let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/Recipes" ]; screenshot ] in
  went_well ran;
  let drawing, _, _, _ = drawn (List.hd ran.pictures) in
  check int "the next step sees it" 1 drawing

(* What never rested there belongs to what the window has shown before. *)
let what_a_file_shows_in_a_window_that_is_there_is_waited_for () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.open_mail ();
  let comes_until = ref infinity in
  S.Mac.grey := (fun _ x _ -> if x > 20 && x < 80 && !S.Mac.time < !comes_until then S.moving () else 'g');
  S.Mac.starts := (fun _ _ ->
      S.Mac.change 200 (fun window -> { window with title = "Recipes" });
      comes_until := !S.Mac.time +. 1.;
      S.Mac.after 1. (fun () -> S.Mac.drawing := 1);
      S.mail.pid);
  let opens = step "open" [ "app", `String "Mail"; "file", `String "/b/Recipes" ] in
  let ran = S.run ~window:(Some 200) [ click (there (10., 10.)); opens; screenshot ] in
  went_well ran;
  let drawing, _, _, _ = drawn (List.hd ran.pictures) in
  check int "the next step sees it" 1 drawing

let a_file_that_opens_in_another_space_is_found () =
  let module S = Scene () in
  S.Mac.on_disk := [ mail_on_disk ];
  S.open_mail ();
  S.Mac.goes_to_another_space 200;
  S.Mac.starts := (fun _ _ ->
      S.Mac.after 1. (fun () ->
          set (S.Mac.window S.mail ~number:201 ~title:"Rye" S.frame []) "AXDocument" (Text "file:///b/rye.eml");
          S.Mac.goes_to_another_space 201);
      S.mail.pid);
  let ran = S.run ~window:None [ step "open" [ "app", `String "Mail"; "file", `String "/b/rye.eml" ] ] in
  went_well ran;
  let _, window, _, _ = drawn (last ran.pictures) in
  check int "the run goes on in its window" 201 window

(* -- What the answer says to a program. -- *)

let a_picture_bears_the_presses_that_led_to_it () =
  let module S = Scene () in
  let ran = S.run [ click (there (10., 10.)); step "screenshot" [ area 0 0 50 50 ]; click (there (700., 500.)); wait 10;
                    screenshot; click (there (20., 20.)) ] in
  went_well ran;
  let sent, others = List.partition (fun picture -> member "missing" picture = `Null) (rows "pictures" ran) in
  check int "every picture is told of" (List.length ran.pictures) (List.length sent);
  check int "the last one, which is the same as the one before, is not sent twice" 1 (List.length others);
  let read picture =
    let region = member "region" picture in
    Yojson.Safe.Util.(to_int (member "index" picture), to_int (member "width" region), marks picture) in
  check (list (Alcotest.triple int int (list int)))
    "each has the step, its part of the window and its presses, with those that changed nothing"
    [ 1, 50, [ 0 ]; 4, 800, [ 2; 5 ] ] (List.map read sent);
  let landed = member "landed" (List.hd (rows "completed" ran)) in
  check (Alcotest.pair (Alcotest.float 0.5) (Alcotest.float 0.5)) "a press is where the picture has it" (10., 10.)
    Yojson.Safe.Util.(to_number (member "x" landed), to_number (member "y" landed))

let a_step_that_may_not_have_gone_as_meant_says_so () =
  let module S = Scene () in
  add S.window (S.button "Open" (at 300. 210. 60. 20.) ~does:(fun () -> Error No_answer));
  let number = number_of (S.look 1) "button \"Open\"" in
  S.Mac.grey := (fun _ x _ -> if x > 50 then Char.chr (Float.to_int (!S.Mac.time *. 1000.) mod 200) else 'g');
  let ran = S.run [ click [ on number ]; step "waitForQuiet" []; wait 10 ] in
  went_well ran;
  check (list bool) "an app that does not answer, a window that does not rest, and no other" [ true; true; false ]
    (List.map (fun row -> member "doubt" row <> `Null) (rows "completed" ran))

let is_for_the_user = function
  | S.ImageContent { annotations = Some { audience = Some roles; priority = _ }; _ } -> List.mem S.User roles
  | ImageContent _ -> true
  | TextContent _ | AudioContent _ | ResourceContent _ | ResourceLinkContent _ -> false

let a_look_says_what_its_picture_shows () =
  let module S = Scene () in
  let seen = S.look 1 ~more:[ area 100 50 200 100 ] in
  went_well seen;
  check bool "nothing is handed over that only the Keeper looked at" false
    (List.exists is_for_the_user seen.whole.content);
  let shown = match rows "pictures" seen with [ picture ] -> picture | _ -> Alcotest.fail "one look is one picture" in
  let side name = Yojson.Safe.Util.to_int (member name (member "region" shown)) in
  check (list int) "the part of the window" [ 100; 50; 200; 100 ] (List.map side [ "x"; "y"; "width"; "height" ]);
  check (list string) "the window and its app" [ "Bread"; "Notes" ]
    (List.map (fun name -> Yojson.Safe.Util.to_string (member name shown)) [ "title"; "app" ])

let a_picture_that_macos_does_not_take_says_why () =
  let module S = Scene () in
  let why = "macOS did not take the picture in time" in
  S.Mac.no_picture := Some why;
  List.iter (fun answer ->
      went_well answer;
      check (list string) "a program learns it" [ why ]
        (List.map (fun picture -> Yojson.Safe.Util.to_string (member "why" picture)) (rows "pictures" answer)))
    [ S.look 1; S.run [ wait 10 ] ]

let the_last_picture_is_the_one_that_is_kept () =
  let module S = Scene () in
  S.Mac.weight := 3_000;
  S.Mac.on_sleep := (fun () -> incr S.Mac.drawing);
  let most = 20_000 in
  let worker = S.start ~limits:{ limits with max_reply_bytes = most } () in
  let ran = S.run ~worker (List.concat (List.init 8 (fun _ -> [ wait 10; screenshot ]))) in
  went_well ran;
  check bool "the host can read the answer" true (Lane_worker_reply.bytes ran.whole <= most);
  let kept = List.length ran.pictures in
  check bool "some pictures have room" true (kept > 0 && kept < 9);
  check (list bool) "a program learns which of them have none" (List.init 9 (fun nth -> nth < 9 - kept))
    (List.map (fun picture -> member "missing" picture <> `Null) (rows "pictures" ran));
  let drawing, _, _, _ = drawn (last ran.pictures) in
  check int "the last one among them" !S.Mac.drawing drawing

(* -- Who may, and whether macOS lets masc. -- *)

let before_anything = snd (Lane_addon_tool_result.failure
  (Lane_worker_reply.text "" ~is_error:true ~meta:(Lane_addon_tool_result.of_failure Workflow_rejection Proven_pre_effect)))

let is_refused answer =
  check bool ("it is refused: " ^ answer.words) true answer.refused;
  check bool "the host hears that nothing was done" true (snd (Lane_addon_tool_result.failure answer.whole) = before_anything)

let what_cannot_be_done_is_refused_before_it_begins () =
  let module S = Scene () in
  is_refused (S.by Operator "mac_run" [ "window", `Int 1; "steps", `List [ click (there (10., 10.)) ] ]);
  is_refused (S.run [ click (there (10., 10.)); step "click" [ "x", `Int 3 ] ]);
  is_refused (S.run []);
  is_refused (S.run ~window:None [ click (there (10., 10.)) ]);
  is_refused (S.run ~window:(Some 404) [ click (there (10., 10.)) ]);
  is_refused (S.look 404);
  S.nothing_is_sent ()

let a_missing_permission_names_the_app_that_has_to_get_it () =
  let module S = Scene () in
  S.Mac.may_use := false;
  let ran = S.run [ click (there (10., 10.)) ] in
  is_refused ran;
  S.nothing_is_sent ();
  List.iter (fun answer -> check bool "the app is named" true (has answer.words "Ghostty")) [ ran; S.call "mac_windows" [] ];
  check int "a picture needs the other permission" 1 (List.length (S.look 1).pictures)

let without_macos_every_tool_says_so () =
  let module S = Scene () in
  S.Mac.is_a_mac := false;
  let worker = S.start () in
  List.iter is_refused [ S.call ~worker "mac_windows" []; S.look ~worker 1; S.run ~worker [ screenshot ] ];
  S.nothing_is_sent ()

let () =
  Alcotest.run "mac apps" [
    "looking", [
      case "a place in a list is the place that is clicked" a_place_in_a_list_is_the_place_that_is_clicked;
      case "a picture is as large as a model takes it" a_picture_is_as_large_as_a_model_takes_it;
      case "a part is as sharp as the screen" a_part_is_as_sharp_as_the_screen;
      case "a long text can be read to its end" a_long_text_can_be_read_to_its_end;
      case "windows have the numbers that the tools take" windows_have_the_numbers_that_the_tools_take;
      case "an app that fills the screen is used from another one" an_app_that_fills_the_screen_is_used_from_another_one;
      case "each window in another space has its turn" each_window_in_another_space_has_its_turn;
      case "an app made of web pages tells of them" an_app_made_of_web_pages_tells_of_them;
      case "an app that hangs holds up nobody elsewhere" an_app_that_hangs_holds_up_nobody_elsewhere;
      case "an app that is busy is waited for" an_app_that_is_busy_is_waited_for;
      case "another app that comes up meanwhile goes back" another_app_that_comes_up_meanwhile_goes_back ];
    "pressing", [
      case "an app presses its own elements" an_app_presses_its_own_elements;
      case "what an app cannot press gets the pointer" what_an_app_cannot_press_gets_the_pointer;
      case "an app in the back does what it does in front" an_app_in_the_back_does_what_it_does_in_front;
      case "an app in another space does what it does in front" an_app_in_another_space_does_what_it_does_in_front;
      case "what is off in another space can come on" what_is_off_in_another_space_can_come_on;
      case "a popover in another space is pressed" a_popover_in_another_space_is_pressed;
      case "an app is in the back again after a while" an_app_is_in_the_back_again_after_a_while;
      case "whoever comes to the app of a run types where they look"
        whoever_comes_to_the_app_of_a_run_types_where_they_look;
      case "whoever comes to a busy app types where they look later"
        whoever_comes_to_a_busy_app_types_where_they_look_later;
      case "an app that nobody goes on in stays below the others" an_app_that_nobody_goes_on_in_stays_below_the_others;
      case "no window comes up for somebody at the desktop" no_window_comes_up_for_somebody_at_the_desktop;
      case "a panel over the windows of an app keeps the keyboard"
        a_panel_over_the_windows_of_an_app_keeps_the_keyboard;
      case "what comes up by itself goes back" what_comes_up_by_itself_goes_back;
      case "an alert goes back while somebody uses their app" an_alert_goes_back_while_somebody_uses_their_app;
      case "whoever goes to another app stays there" whoever_goes_to_another_app_stays_there;
      case "whoever starts an app stays in it" whoever_starts_an_app_stays_in_it;
      case "an app that a run starts goes back" an_app_that_a_run_starts_goes_back;
      case "an app that comes up before its window goes back at once"
        an_app_that_comes_up_before_its_window_goes_back_at_once;
      case "and so does one that comes up after it" nor_does_one_stay_that_comes_up_after_its_window;
      case "whoever works in front has their window on top again" whoever_works_in_front_has_their_window_on_top_again;
      case "somebody in the same app has the keyboard again" somebody_in_the_same_app_has_the_keyboard_again;
      case "somebody in the same app has their window in front again" somebody_in_the_same_app_has_their_window_in_front_again;
      case "somebody in the same app stays in their space" somebody_in_the_same_app_stays_in_their_space;
      case "whoever leaves while the spaces slide stays away" whoever_leaves_while_the_spaces_slide_stays_away;
      case "what comes up in a run does not take their keyboard" what_comes_up_in_a_run_does_not_take_their_keyboard;
      case "whoever goes somewhere stays there" whoever_goes_somewhere_stays_there;
      case "what comes up stays until they write" what_comes_up_stays_until_they_write;
      case "what comes up long after a step stays" what_comes_up_long_after_a_step_stays;
      case "whoever comes back has their window on top" whoever_comes_back_has_their_window_on_top;
      case "whoever is in a window stays there when the run comes"
        whoever_is_in_a_window_stays_there_when_the_run_comes;
      case "whoever has opened a window stays there when the run comes"
        whoever_has_opened_a_window_stays_there_when_the_run_comes;
      case "what comes up in a busy app goes back later" what_comes_up_in_a_busy_app_goes_back_later;
      case "what comes up before the app answers goes back" what_comes_up_before_the_app_answers_goes_back;
      case "what a run waits for does not take their keyboard" what_a_run_waits_for_does_not_take_their_keyboard;
      case "whoever leaves as a run ends finds their window on top"
        whoever_leaves_as_a_run_ends_finds_their_window_on_top;
      case "whoever goes to another window as a run ends stays there"
        whoever_goes_to_another_window_as_a_run_ends_stays_there;
      case "what comes up goes back when the worker ends" what_comes_up_goes_back_when_the_worker_ends;
      case "what comes up goes back after the run has left their window"
        what_comes_up_goes_back_after_the_run_has_left_their_window;
      case "what comes up does not stay over their sheet" what_comes_up_does_not_stay_over_their_sheet;
      case "whoever opens a window by a shortcut stays there" whoever_opens_a_window_by_a_shortcut_stays_there;
      case "whoever comes back after a run types where they look" whoever_comes_back_after_a_run_types_where_they_look;
      case "whoever comes back has the keyboard beside the window of a run"
        whoever_comes_back_has_the_keyboard_beside_the_window_of_a_run;
      case "what comes up by a press does not stay over theirs" what_comes_up_by_a_press_does_not_stay_over_theirs;
      case "whoever presses in theirs before a run does goes on there"
        whoever_presses_in_theirs_before_a_run_does_goes_on_there;
      case "whoever goes to a third window before a run presses stays there"
        whoever_goes_to_a_third_window_before_a_run_presses_stays_there;
      case "what lay over their window stays there" what_lay_over_their_window_stays_there;
      case "whoever leaves the app of a run sees the other one" whoever_leaves_the_app_of_a_run_sees_the_other_one;
      case "whoever is in the app has the keyboard again when the worker ends"
        whoever_is_in_the_app_has_the_keyboard_again_when_the_worker_ends;
      case "whoever goes to the window of a run stays there" whoever_goes_to_the_window_of_a_run_stays_there;
      case "whoever comes back to the window of a run stays there"
        whoever_comes_back_to_the_window_of_a_run_stays_there;
      case "whoever comes back to another window stays there" whoever_comes_back_to_another_window_stays_there;
      case "whoever goes to a window of the app has the keyboard there again"
        whoever_goes_to_a_window_of_the_app_has_the_keyboard_there_again;
      case "whoever comes back to where they wrote goes on there" whoever_comes_back_to_where_they_wrote_goes_on_there;
      case "whoever closes their window during a run types in the next one"
        whoever_closes_their_window_during_a_run_types_in_the_next_one;
      case "a run that goes on in another window has not taken theirs"
        a_run_that_goes_on_in_another_window_has_not_taken_theirs;
      case "no step waits for a window that nobody sees" no_step_waits_for_a_window_that_nobody_sees;
      case "somebody with a window in each space has the same one again" somebody_with_a_window_in_each_space_has_the_same_one_again;
      case "somebody at the bare desktop stays there" somebody_at_the_bare_desktop_stays_there;
      case "what a run puts into the Dock stays there" what_a_run_puts_into_the_dock_stays_there;
      case "each display shows again what it did" each_display_shows_again_what_it_did;
      case "what only rests on a thing needs the front" what_only_rests_on_a_thing_needs_the_front;
      case "what an app may have done is not done again" what_an_app_may_have_done_is_not_done_again;
      case "an element that is another by now is not pressed" an_element_that_is_another_by_now_is_not_pressed;
      case "a row is known by the text in it" a_row_is_known_by_the_text_in_it;
      case "a row with one cell is that cell" a_row_with_one_cell_is_that_cell;
      case "one element has the focus" one_element_has_the_focus;
      case "what is out of view in a page comes into view first" what_is_out_of_view_in_a_page_comes_into_view_first;
      case "what lies over an element does not get its press" what_lies_over_an_element_does_not_get_its_press;
      case "of two things in one place only front presses one" of_two_things_in_one_place_only_front_presses_one;
      case "nor is a thing pressed when that is not known" what_lies_over_a_thing_in_another_space_has_to_be_known;
      case "a window there is known when another one has opened"
        a_window_in_another_space_is_known_when_another_one_has_opened;
      case "somebody in the same app keeps the keyboard while a run waits"
        somebody_in_the_same_app_keeps_the_keyboard_while_a_run_waits;
      case "what is in an element or around it does not lie over it" what_is_in_an_element_or_around_it_does_not_lie_over_it;
      case "only what takes a press is in the way" only_what_takes_a_press_is_in_the_way;
      case "a popover is in the way only in front" a_popover_is_in_the_way_only_in_front;
      case "what stands for another thing by now is not pressed" what_stands_for_another_thing_by_now_is_not_pressed;
      case "what has changed before a run is not used later in it" what_has_changed_before_a_run_is_not_used_later_in_it;
      case "what another step has turned on is not turned off" what_another_step_has_turned_on_is_not_turned_off;
      case "a run goes on with what it has changed itself" a_run_goes_on_with_what_it_has_changed_itself;
      case "nobody presses a number that they were not told" nobody_presses_a_number_that_they_were_not_told;
      case "a disabled element is not pressed" a_disabled_element_is_not_pressed;
      case "a scrolled control must still be usable" a_scrolled_control_must_still_be_usable;
      case "a writable text view need not report AXEnabled" a_text_view_can_take_text_without_an_enabled_flag;
      case "even a read-only view can be pressed without AXEnabled" a_view_can_be_pressed_without_an_enabled_flag;
      case "an unreadable state prevents a press or fill" a_control_with_an_unreadable_state_is_not_used;
      case "a missing flag does not enable a control" losing_the_flag_does_not_enable_a_control;
      case "a place in a window of another size is not clicked" a_place_in_a_window_of_another_size_is_not_clicked;
      case "a place outside of the window is not clicked" a_place_outside_of_the_window_is_not_clicked;
      case "a drag starts where things are by then" a_drag_starts_where_things_are_by_then ];
    "whoever approves a run", [
      case "reads what its numbers stand for" a_run_says_what_its_numbers_stand_for;
      case "reads what is at its places" a_run_says_what_is_at_its_places;
      case "reads the same while it does the same" a_run_says_the_same_while_it_does_the_same;
      case "is not asked about one that nobody can make" a_run_that_nobody_can_make_is_refused_before_anybody_is_asked ];
    "a run", [
      case "ends at the first step that fails" a_run_ends_at_the_first_step_that_fails;
      case "tells what is new at the end" the_end_tells_what_is_new;
      case "tells once what has moved" what_has_moved_is_told_once;
      case "does not bring back as news what had no room" what_had_no_room_does_not_come_back_as_news;
      case "waits with the picture until the app has drawn" the_picture_waits_until_the_app_has_drawn;
      case "is not held up by what never rests" what_never_rests_does_not_hold_a_run_up;
      case "takes a caret that blinks for no movement" a_caret_that_blinks_is_no_movement;
      case "waits once for a window to rest" a_window_rests_once_for_all_that_look_at_it;
      case "lets its app go by a text before the next step" an_app_goes_by_a_text_before_the_next_step;
      case "is held up once by what never rests" what_never_rests_holds_a_run_up_once;
      case "waits through a pause in a redraw" a_pause_in_a_redraw_does_not_let_an_element_go_first;
      case "recognizes a clock with pauses" a_pause_between_frames_does_not_restart_the_wait;
      case "waits for what comes where something has moved" what_comes_where_something_has_moved_is_waited_for;
      case "waits in the end for what its last step has started" the_last_look_waits_for_what_the_last_step_has_started;
      case "waits each time in a window that moves nearly everywhere"
        a_window_that_moves_nearly_everywhere_is_waited_for_each_time;
      case "clicks a row where the text before has put it" a_row_is_clicked_where_the_text_before_has_put_it;
      case "begins no step after the longest time" no_step_begins_after_the_longest_time;
      case "ends a text that takes too long, and says where" a_text_that_takes_too_long_says_where_it_ends ];
    "text", [
      case "a field takes it as a whole" a_field_takes_a_text_as_a_whole;
      case "one that shows later is not typed twice" a_text_that_shows_later_is_not_typed_twice;
      case "one that is cut off says where" a_text_that_is_cut_off_says_where;
      case "an app that takes only keys gets them" an_app_that_takes_only_keys_gets_them;
      case "keys stay out of another window" keys_stay_out_of_another_window;
      case "it goes to the field that was pressed" a_text_goes_to_the_field_that_was_pressed;
      case "also when nobody has read of that" a_text_goes_to_a_field_that_nobody_has_read_of;
      case "keys go to the list that a name is in" keys_go_to_the_list_that_a_name_is_in;
      case "after a choice it goes to the box" what_is_typed_after_a_choice_goes_to_its_box;
      case "a prefix is not the whole selection" a_partial_selection_is_not_replaced;
      case "a caret can move without the text" a_caret_can_move_without_the_text;
      case "checks a native insertion with its surroundings" a_native_insertion_is_checked_with_its_surroundings;
      case "an accepted insertion is not typed twice" an_accepted_insertion_is_not_typed_twice;
      case "an app that ignores a text gets keys the next time" an_app_that_ignores_a_text_gets_keys_the_next_time;
      case "a text that comes after the run is there once" a_text_that_comes_after_the_run_is_there_once;
      case "a field that does not tell all gets only keys" a_field_that_does_not_tell_all_gets_only_keys;
      case "a page that shows nothing of a text gets no next step"
        a_page_that_shows_nothing_of_a_text_gets_no_next_step;
      case "a fill says what was confirmed" a_fill_says_what_was_confirmed;
      case "a fill that leaves no trace stops the run" a_fill_that_leaves_no_trace_stops_the_run;
      case "a field can be emptied twice" a_field_can_be_emptied_twice;
      case "a password takes the place of one as long" a_password_takes_the_place_of_one_as_long;
      case "a password that was not seen to go is not sent" a_password_that_was_not_seen_to_go_is_not_sent;
      case "the mask and the caret must agree" the_mask_and_the_caret_must_agree;
      case "a password that is cut short is not sent" a_password_that_is_cut_short_is_not_sent;
      case "hidden typing reports no character count" hidden_typing_never_reports_a_character_count;
      case "fill replaces what is there" fill_replaces_what_is_there;
      case "a page sends what was written" a_page_sends_what_was_written;
      case "a rich text that no key writes is left alone" a_rich_text_that_no_key_writes_is_left_alone;
      case "a plain field of a page ends with the text" a_plain_field_of_a_page_ends_with_the_text;
      case "what a page at rest does not do is said" what_a_page_at_rest_does_not_do_is_said;
      case "a page at rest is told of as it is now" a_page_at_rest_is_told_of_as_it_is_now;
      case "Safari stays in the back when a field gets the keyboard"
        safari_stays_in_the_back_when_a_field_gets_the_keyboard;
      case "a button over a rich text is not pressed to fill that"
        a_button_over_a_rich_text_is_not_pressed_to_fill_that;
      case "what holds no text is not pressed to fill it" what_holds_no_text_is_not_pressed_to_fill_it;
      case "a text goes only to a field of Safari" a_text_goes_only_to_a_field_of_safari;
      case "a cell in a text of Safari is filled by itself" a_cell_in_a_text_of_safari_is_filled_by_itself;
      case "a text goes to no other cell than the one that was pressed"
        a_text_goes_to_no_other_cell_than_the_one_that_was_pressed;
      case "a text goes to where the mouse has pressed in a cell" a_text_goes_to_where_the_mouse_has_pressed_in_a_cell;
      case "a field with an item marked is filled and sent" a_field_with_an_item_marked_is_filled_and_sent;
      case "a page that is a text gets a value below a sheet" a_page_that_is_a_text_gets_a_value_below_a_sheet;
      case "a rich text in another frame waits for the sheet" a_rich_text_in_another_frame_waits_for_the_sheet;
      case "a field of Safari that passes the keyboard on is not filled"
        a_field_of_safari_that_passes_the_keyboard_on_is_not_filled;
      case "a plain field of Safari is not taken for a rich one" a_plain_field_of_safari_is_not_taken_for_a_rich_one;
      case "a field below a sheet is filled without the keyboard"
        a_field_below_a_sheet_is_filled_without_the_keyboard;
      case "keys after a fill do not go to a sheet on a sheet" keys_after_a_fill_do_not_go_to_a_sheet_on_a_sheet;
      case "keys after a fill in a sheet go there" keys_after_a_fill_in_a_sheet_go_there;
      case "a name goes to the sheet that a menu opens" a_name_goes_to_the_sheet_that_a_menu_opens;
      case "a slider of Safari is set" a_slider_of_safari_is_set;
      case "keys after a slider of Safari go to no other field" keys_after_a_slider_of_safari_go_to_no_other_field;
      case "Safari gets every line in its turn" safari_gets_every_line_in_its_turn;
      case "lines are typed beside what is there" lines_are_typed_beside_what_is_there;
      case "lines go to the field that was pressed when nobody says where the caret is"
        lines_go_to_the_field_that_was_pressed_when_nobody_says_where_the_caret_is;
      case "Safari in another space gets every line" safari_in_another_space_gets_every_line;
      case "a page that misses keys cannot send the old draft" a_page_that_misses_keys_cannot_send_the_old_draft;
      case "a text over the same one can be sent" a_text_over_the_same_one_can_be_sent;
      case "a field that stays empty gets no Enter" a_field_that_stays_empty_gets_no_enter;
      case "a field that tells no more what it holds gets no Enter"
        a_field_that_tells_no_more_what_it_holds_gets_no_enter;
      case "a password that a page has not got is not sent" a_password_that_a_page_has_not_got_is_not_sent;
      case "a password takes the place of another in a page at rest"
        a_password_takes_the_place_of_another_in_a_page_at_rest;
      case "a password goes into a page of Safari" a_password_goes_into_a_page_of_safari;
      case "a page confirms the selection and its surroundings" a_page_confirms_the_selection_and_its_surroundings;
      case "a cleared rich paragraph and a plain newline" a_cleared_paragraph_is_not_a_line_of_a_plain_draft;
      case "what is typed is told when the page has it" what_is_typed_is_told_when_the_page_has_it;
      case "a page may change a line" a_page_may_change_a_line;
      case "a field that shows nothing is waited for once" a_field_that_shows_nothing_is_waited_for_once;
      case "a field that never rests is left in time" a_field_that_never_rests_is_left_in_time;
      case "a field gets no value while letters are on their way" a_field_gets_no_value_while_letters_are_on_their_way;
      case "no line break goes to an app that comes up before it" no_line_break_goes_to_an_app_that_comes_up_before_it;
      case "a page finds out what lies on top" a_page_finds_out_what_lies_on_top;
      case "and nothing else is pressed when that comes late" a_page_that_finds_out_late_has_nothing_else_pressed;
      case "a large page at rest takes presses" a_large_page_at_rest_takes_presses;
      case "a large page under a window of its own app takes none"
        a_large_page_under_a_window_of_its_own_app_takes_none;
      case "a text goes to no other field when the caret does not come"
        a_text_goes_to_no_other_field_when_the_caret_does_not_come;
      case "a covered page that goes on scrolls" a_covered_page_that_goes_on_scrolls;
      case "a wheel goes to an element that lies over another" a_wheel_goes_to_an_element_that_lies_over_another;
      case "so does a sheet in another space" a_sheet_in_another_space_scrolls;
      case "a page with nothing in view has come" a_page_with_nothing_in_view_has_come;
      case "a covered page that goes on comes by itself" a_covered_page_that_goes_on_comes_by_itself;
      case "a page that has not shown comes in front" a_page_that_has_not_shown_comes_in_front;
      case "a password goes in unseen" a_password_goes_in_unseen;
      case "keys have the names that browsers give them" keys_have_the_names_that_browsers_give_them;
      case "a shortcut is pressed where the keyboard has it" a_shortcut_is_pressed_where_the_keyboard_has_it ];
    "menus", [
      case "an item is chosen by its titles" an_item_is_chosen_by_its_titles;
      case "an item is chosen by how it stands now" an_item_is_chosen_by_how_it_stands_now;
      case "a text from a menu is taken before the next step" a_text_from_a_menu_is_taken_before_the_next_step;
      case "a menu path must identify one enabled command" a_menu_path_must_identify_one_enabled_command;
      case "only a primary may disambiguate dynamic titles" only_a_primary_may_disambiguate_dynamic_titles;
      case "a shortcut absent from the menu reports uncertainty" a_shortcut_absent_from_the_menu_reports_uncertain_delivery;
      case "a resting page stops at a menu failure" trouble_with_a_menu_stops_writing_on_a_resting_page;
      case "a shortcut needs an unambiguous menu" a_shortcut_needs_an_unambiguous_menu;
      case "Globe and Command shortcuts can share the same letter" globe_and_command_are_distinct_shortcuts;
      case "AppKit's default modifier needs confirmation" omitted_modifiers_are_checked_on_their_own;
      case "a shortcut can become enabled after Command" a_shortcut_can_become_enabled_after_command;
      case "the app can still identify the new menu" the_app_can_still_show_the_unreadable_controls_menu;
      case "an unread menu does not trigger another press" an_unread_menu_does_not_trigger_another_press;
      case "a pop up button offers its menu" a_pop_up_button_offers_its_menu;
      case "the menu of something else is closed first" the_menu_of_something_else_is_closed_first ];
    "waiting", [
      case "a text that comes later is waited for" a_text_that_comes_later_is_waited_for;
      case "a run goes on in the window that opens" a_run_goes_on_in_the_window_that_opens;
      case "what opens in another space is gone on in" what_opens_in_another_space_is_gone_on_in;
      case "a sheet that opens there is a part of its window" a_sheet_that_opens_in_another_space_is_a_part_of_its_window;
      case "a title that is there already has to change" a_title_that_is_there_already_is_waited_for_until_it_changes;
      case "the window that a step has opened need not open again" the_window_that_a_step_has_opened_need_not_open_again;
      case "a sheet belongs to its window" a_sheet_belongs_to_its_window;
      case "an app with a sheet is seen as a whole" an_app_with_a_sheet_is_seen_as_a_whole;
      case "what is listed in place of a window is in another one"
        what_is_listed_in_place_of_a_window_is_in_another_one;
      case "what opens in another app is named" what_opens_in_another_app_is_named;
      case "a window that an app keeps is not open" a_window_that_an_app_keeps_is_not_open;
      case "a window that closes ends the steps in it" a_window_that_closes_ends_the_steps_in_it ];
    "in front", [
      case "it is as if by hand" front_is_as_if_by_hand;
      case "a step that fails gives the screen back" a_step_that_fails_gives_the_screen_back;
      case "the screen goes back when the window has closed" the_screen_goes_back_when_the_window_has_closed;
      case "an app that does not come up is asked again" an_app_that_does_not_come_up_is_asked_again;
      case "a press waits for the space of its app" a_press_in_front_waits_for_the_space_of_its_app;
      case "a field for a password does not keep the front" a_field_for_a_password_does_not_keep_the_front;
      case "whoever can be typing a password stays there" whoever_can_be_typing_a_password_stays_there;
      case "whoever leaves a field for a password stays in its app" whoever_leaves_a_field_for_a_password_stays_in_its_app;
      case "whoever leaves a field for a password stays in its app when the worker ends"
        whoever_leaves_a_field_for_a_password_stays_in_its_app_when_the_worker_ends;
      case "an app in the back that hides what is typed keeps nobody waiting"
        an_app_in_the_back_that_hides_what_is_typed_keeps_nobody_waiting;
      case "whoever goes from one password to a terminal stays there"
        whoever_goes_from_one_password_to_a_terminal_stays_there;
      case "whoever has left a password to a run has their app again"
        whoever_has_left_a_password_to_a_run_has_their_app_again;
      case "whoever types a password on another computer stays there"
        whoever_types_a_password_on_another_computer_stays_there;
      case "whoever goes to a password at the last moment stays there"
        whoever_goes_to_a_password_at_the_last_moment_stays_there;
      case "whoever is asked for another password stays there" whoever_is_asked_for_another_password_stays_there;
      case "whoever types a password in a terminal stays there" whoever_types_a_password_in_a_terminal_stays_there;
      case "no run takes the front from a password" no_run_takes_the_front_from_a_password;
      case "nor from that of another run" no_run_takes_the_front_from_a_password_of_another_one;
      case "a space still sliding is not arrival" a_space_still_sliding_is_not_arrival;
      case "a window that closes on activation never arrives" a_window_that_closes_on_activation_never_arrives;
      case "a window that stays in another space is not pressed" a_window_that_stays_in_another_space_is_not_pressed_in_front;
      case "an app that comes up as it opens goes back" an_app_that_comes_up_as_it_opens_goes_back;
      case "what opens after a run in front stays behind" what_opens_after_a_run_in_front_stays_behind;
      case "what is beyond the screen is not clicked" what_is_beyond_the_screen_is_not_clicked;
      case "what a step in front brings up goes back" what_a_step_in_front_brings_up_goes_back;
      case "a window goes back into the Dock with its app" a_window_goes_back_into_the_dock_with_its_app;
      case "whoever takes the screen keeps it" whoever_takes_the_screen_keeps_it;
      case "whoever has taken it is left alone" whoever_has_taken_the_screen_is_left_alone;
      case "a run goes on in the app that a step brings up" a_run_in_front_goes_on_in_the_app_that_a_step_brings_up;
      case "and comes back from one that a step has started"
        a_run_in_front_comes_back_from_an_app_that_a_step_has_started;
      case "whoever typed before it has their cursor again" whoever_typed_before_a_run_in_front_has_their_cursor_again;
      case "whoever goes on while an app opens comes back there" whoever_goes_on_while_an_app_opens_comes_back_there;
      case "what floats over the app is not clicked" what_floats_over_the_app_is_not_clicked;
      case "what is about to be uncovered is waited for" what_is_about_to_be_uncovered_is_waited_for;
      case "the screen goes back when the worker ends" the_screen_goes_back_when_the_worker_ends;
      case "the end waits for no app" the_end_waits_for_no_app;
      case "a button comes up before the worker ends" a_button_comes_up_before_the_worker_ends ];
    "several Keepers", [
      case "runs in one app take turns" runs_in_one_app_take_turns;
      case "whoever comes to an app stays there when the next run begins"
        whoever_comes_to_an_app_stays_there_when_the_next_run_begins;
      case "somebody in the app of another run has their window again"
        somebody_in_the_app_of_another_run_has_their_window_again;
      case "runs in two apps go on together" runs_in_two_apps_go_on_together;
      case "a run in front keeps the screen" a_run_in_front_keeps_the_screen;
      case "a run that begins beside one in front knows who was there"
        a_run_that_begins_beside_one_in_front_knows_who_was_there;
      case "whoever leaves the app of a run in front is left alone"
        whoever_leaves_the_app_of_a_run_in_front_is_left_alone;
      case "the next run in front begins when their app is back" the_next_run_in_front_begins_when_their_app_is_back;
      case "what one run opens nobody has gone to for another" what_one_run_opens_nobody_has_gone_to_for_another;
      case "nor to one that a step in front has started" nor_to_one_that_a_step_in_front_has_started;
      case "nor to one that was started just before" nor_to_one_that_was_started_just_before ];
    "opening", [
      case "an app is opened by any of its names" an_app_is_opened_by_any_of_its_names;
      case "an app with a window is not opened again" an_app_with_a_window_is_not_opened_again;
      case "an app that nobody can mean is not started" an_app_that_nobody_can_mean_is_not_started;
      case "a title about a file cannot confirm the target" a_title_about_a_file_does_not_confirm_it;
      case "a file window is judged among its peers" a_file_window_is_judged_among_its_peers;
      case "an exact file title may appear after a slow start" an_exact_title_can_appear_after_the_app_starts_slowly;
      case "windows with the same name wait for the document" windows_with_the_same_name_wait_for_the_document;
      case "a file opens in the window that shows it" a_file_opens_in_the_window_that_shows_it;
      case "a new window with the name of the file is enough" a_new_window_with_the_name_of_the_file_is_enough;
      case "a window that tells how far a file has opened is not its own"
        a_window_that_tells_how_far_a_file_has_opened_is_not_its_own;
      case "what a new window shows is waited for" what_a_new_window_shows_is_waited_for;
      case "what a file shows in a window that is there is waited for"
        what_a_file_shows_in_a_window_that_is_there_is_waited_for;
      case "a file that opens in another space is found" a_file_that_opens_in_another_space_is_found ];
    "the answer", [
      case "a picture bears the presses that led to it" a_picture_bears_the_presses_that_led_to_it;
      case "a look says what its picture shows" a_look_says_what_its_picture_shows;
      case "a step that may not have gone as meant says so" a_step_that_may_not_have_gone_as_meant_says_so;
      case "a picture that macOS does not take says why" a_picture_that_macos_does_not_take_says_why;
      case "the last picture is the one that is kept" the_last_picture_is_the_one_that_is_kept ];
    "refusals", [
      case "what cannot be done is refused before it begins" what_cannot_be_done_is_refused_before_it_begins;
      case "a missing permission names the app that has to get it" a_missing_permission_names_the_app_that_has_to_get_it;
      case "without macOS every tool says so" without_macos_every_tool_says_so ] ]
