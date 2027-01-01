(* The line masc-radio-decide reads and the line it answers
   (lib/radio_clock_wire), and the program over a few lines. *)

module W = Radio_clock_wire

let quiet =
  [ ("regime", `String "live"); ("occurrence", `Null); ("slot", `String "hosted");
    ("head", `String "none"); ("turn", `Bool false); ("panel", `String "none");
    ("air", `String "nothing"); ("left", `Int 300); ("opening", `Null);
    ("song", `Int 200); ("news", `Null); ("report", `Null); ("part", `Null);
    ("ambience", `Bool true); ("listener", `Bool false) ]

let set changes =
  List.map (fun (k, v) -> match List.assoc_opt k changes with Some v' -> (k, v') | None -> (k, v)) quiet

let json request = Yojson.Safe.to_string request
let line ?(served = 4) world = json (`Assoc [ ("served", `Int served); ("world", `Assoc world) ])
let action a = json (`Assoc [ ("action", `String a) ])
let error reason = json (`Assoc [ ("error", `String reason) ])
let notice slot paid = `Assoc [ ("slot", `Int slot); ("paid", `Bool paid) ]
(* A three-minute song with a ten-second introduction at 1000. The programme
   ends at 5000. *)
let asked_song =
  [ ("now", `Int 1000); ("served", `Int 0); ("intro", `Int 10); ("length", `Int 180); ("least", `Int 60);
    ("day", `Int 9000); ("closing", `Int 5000); ("booked", `List []) ]

let song_line changes =
  json (`Assoc [ ("song", `Assoc (List.map (fun (k, v) -> (k, Option.value (List.assoc_opt k changes) ~default:v)) asked_song)) ])

let planned ?clip ends_at =
  let clip = match clip with Some minute -> `Int minute | None -> `Null in
  json (`Assoc [ ("plan", `Assoc [ ("ends_at", `Int ends_at); ("clip", clip) ]) ])

let check_answer name expected got = Alcotest.(check string) name expected got

(* The announced keys are the keys the reader needs, and every announced
   value is one the reader takes. *)
let names_are_the_names_read () =
  let names =
    match Yojson.Safe.from_string W.names_line with
    | `Assoc [ ("names", `Assoc names) ] -> names
    | _ -> Alcotest.fail "names line has another shape"
  in
  let listed key =
    match List.assoc_opt key names with
    | Some (`List xs) -> List.map (function `String s -> s | _ -> Alcotest.fail key) xs
    | _ -> Alcotest.fail ("names has no " ^ key)
  in
  Alcotest.(check (list string)) "request keys" [ "served"; "world" ] (listed "request");
  Alcotest.(check (list string)) "world keys" (List.map fst quiet) (listed "world");
  Alcotest.(check (list string)) "occurrence keys" [ "slot"; "paid" ] (listed "occurrence");
  List.iter
    (fun key ->
      List.iter
        (fun value ->
          match W.request_of_line (line (set [ (key, `String value) ])) with
          | Ok _ -> ()
          | Error reason -> Alcotest.failf "%s %s: %s" key value reason)
        (listed key))
    [ "regime"; "slot"; "head"; "panel"; "air" ];
  Alcotest.(check (list string)) "song keys" (List.map fst asked_song) (listed "song");
  Alcotest.(check (list string)) "plan keys" [ "ends_at"; "clip" ] (listed "plan");
  Alcotest.(check int) "actions" 12 (List.length (List.sort_uniq String.compare (listed "action")))

let decisions () =
  check_answer "a song that fits" (action "song") (W.answer (line quiet));
  check_answer "a notice that is due" (action "timed")
    (W.answer (line (set [ ("occurrence", notice 5 false) ])));
  check_answer "a notice of an occurrence that aired" (action "song")
    (W.answer (line ~served:5 (set [ ("occurrence", notice 5 false) ])));
  check_answer "a song longer than the seconds left" (action "ambience")
    (W.answer (line (set [ ("song", `Int 301) ])));
  check_answer "nothing fits over ambience" (action "continue")
    (W.answer (line (set [ ("air", `String "ambience"); ("song", `Null) ])));
  check_answer "a song on air when the channel is off" (action "stop")
    (W.answer (line (set [ ("air", `String "song"); ("regime", `String "off") ])))

let songs () =
  let booked minutes = ("booked", `List (List.map (fun m -> `Int m) minutes)) in
  let asks name expected changes = check_answer name expected (W.answer (song_line changes)) in
  asks "no booked minute" (planned 1190) [];
  asks "a song that ends on the minute is whole" (planned 1190) [ booked [ 1190 ] ];
  asks "a song that runs past it ends there" (planned 1100) [ booked [ 1100 ] ];
  asks "a minute after the introduction is enough" (planned 1070) [ booked [ 1070 ] ];
  asks "one second less and the clip goes first" (planned ~clip:1069 1190) [ booked [ 1069 ] ];
  asks "an introduction that runs past the minute" (planned ~clip:1005 1190) [ booked [ 1005 ] ];
  asks "a whole song still ends with its programme" (planned ~clip:1040 1100)
    [ ("closing", `Int 1100); booked [ 1040 ] ];
  asks "a short song that fits is not held back" (planned 1040) [ ("length", `Int 30); booked [ 1045 ] ];
  asks "the nearest minute counts, in any order" (planned 1100) [ booked [ 1150; 1100 ] ];
  asks "a minute its clip has served is over" (planned 1190) [ ("served", `Int 1040); booked [ 1040 ] ];
  asks "the minute after a served one still counts" (planned 1120)
    [ ("served", `Int 1040); booked [ 1040; 1120 ] ];
  asks "the programme ends before the minute" (planned 1050) [ ("closing", `Int 1050); booked [ 1060 ] ];
  asks "a programme end on the minute calls no clip" (planned 1050) [ ("closing", `Int 1050); booked [ 1050 ] ];
  asks "a channel without programmes" (planned 1100) [ ("closing", `Null); booked [ 1100 ] ];
  check_answer "a booked minute that is not a number" (error "song.booked is not a whole number")
    (W.answer (song_line [ ("booked", `List [ `String "1100" ]) ]));
  check_answer "a song beside a request" (error {|request has an unknown key "song"|})
    (W.answer (json (`Assoc [ ("song", `Assoc asked_song); ("served", `Int 4) ])))

let refusals () =
  let without key = `Assoc (List.remove_assoc key quiet) in
  let refuses name reason request = check_answer name (error reason) (W.answer request) in
  let request pairs = json (`Assoc pairs) in
  let occurrence o = line (set [ ("occurrence", o) ]) in
  refuses "an unknown top key" {|request has an unknown key "at"|}
    (request [ ("served", `Int 4); ("world", `Assoc quiet); ("at", `Int 0) ]);
  refuses "a request that is a list" "request is not an object" (json (`List []));
  refuses "a blank line" "the line is not JSON" "";
  refuses "a cut character" "the line is not JSON" "{\"served\":4 \"\xea\xb0";
  refuses "an unknown world key" {|request.world has an unknown key "extra"|}
    (line (quiet @ [ ("extra", `Int 1) ]));
  refuses "a key outside ASCII" {|request.world has an unknown key "\255"|}
    (line (quiet @ [ ("\xff", `Int 1) ]));
  refuses "a missing world key" "request.world has no listener"
    (request [ ("served", `Int 4); ("world", without "listener") ]);
  refuses "a repeated key" "request repeats a key"
    (request [ ("served", `Int 4); ("served", `Int 4); ("world", `Assoc quiet) ]);
  refuses "negative seconds" "request.world.left is negative" (line (set [ ("left", `Int (-1)) ]));
  refuses "seconds past an int" "request.world.left is too large"
    (line (set [ ("left", `Intlit "1180591620717411303424") ]));
  refuses "negative past an int" "request.served is negative"
    (request [ ("served", `Intlit "-1180591620717411303424"); ("world", `Assoc quiet) ]);
  refuses "a fraction" "request.world.song is not a whole number" (line (set [ ("song", `Float 1.5) ]));
  refuses "a flag that is a number" "request.world.turn is not true or false" (line (set [ ("turn", `Int 0) ]));
  refuses "a value that is a number" "request.world.air is not a string" (line (set [ ("air", `Int 0) ]));
  refuses "an unknown value" {|request.world.air has no value "radio"|} (line (set [ ("air", `String "radio") ]));
  refuses "an occurrence that is a list" "request.world.occurrence is not an object" (occurrence (`List []));
  refuses "an unknown occurrence key" {|request.world.occurrence has an unknown key "at"|}
    (occurrence (`Assoc [ ("slot", `Int 5); ("paid", `Bool false); ("at", `Int 0) ]));
  refuses "a missing occurrence key" "request.world.occurrence has no paid"
    (occurrence (`Assoc [ ("slot", `Int 5) ]));
  refuses "a negative occurrence" "request.world.occurrence.slot is negative" (occurrence (notice (-1) false))

(* The program names itself first, answers every line in order, and goes on
   after a refusal. *)
let program () =
  let out, into = Unix.open_process_args "../bin/masc_radio_decide.exe" [| "masc-radio-decide" |] in
  List.iter (fun l -> output_string into (l ^ "\n")) [ line quiet; "not json"; line (set [ ("song", `Null) ]) ];
  close_out into;
  let lines = In_channel.input_lines out in
  (match Unix.close_process (out, into) with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "the program did not exit 0");
  Alcotest.(check (list string)) "lines"
    [ W.names_line; action "song"; error "the line is not JSON"; action "ambience" ]
    lines

let source_id () =
  let out = Unix.open_process_args_in "../bin/masc_radio_decide.exe" [| "masc-radio-decide"; "--source-id" |] in
  let lines = In_channel.input_lines out in
  let status = Unix.close_process_in out in
  match Radio_source_generated.stamp with
  | Some expected ->
      (match status with
       | Unix.WEXITED 0 -> ()
       | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
           Alcotest.fail "the program did not exit 0 on --source-id");
      Alcotest.(check (list string)) "source id" [ expected ] lines
  | None ->
      (match status with
       | Unix.WEXITED 1 -> ()
       | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
           Alcotest.fail "the program did not exit 1 when radio source ID is unavailable")

(* The radio worker builds its names from its own types and refuses a
   decider whose first line differs, so a change on one side alone would stop
   every comparison in production. *)
let python_names () =
  let script =
    "import sys; sys.path.insert(0, '../addons/radio'); import clock_model; print(clock_model.names_line())"
  in
  let out = Unix.open_process_args_in "python3" [| "python3"; "-I"; "-c"; script |] in
  let lines = In_channel.input_lines out in
  (match Unix.close_process_in out with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "python3 did not exit 0");
  Alcotest.(check (list string)) "names" [ W.names_line ] lines

let verify_shadow () =
  let open Radio_clock_laws in
  let open Shadow_comparison_laws in
  let compare ?(served = 4) name state recorded observed evidence expected =
    let request =
      match W.request_of_line (line ~served state) with Ok row -> row | Error err -> Alcotest.fail err
    in
    let verdict = W.assess request ~recorded ~observed ~evidence in
    Alcotest.(check bool) name true (verdict = expected)
  in
  let plain = { started = M_other; cut = false; asked_ahead = false; turn_held = false; timed_deadline = false } in
  let id = { plain with started = M_id } in
  let due = set [ ("occurrence", notice 5 true) ] in
  compare "false agreement" quiet A_queue A_queue plain (Drift A_song);
  compare "a notice cannot mask drift" quiet A_queue A_timed id (Drift A_song);
  let booking = { plain with started = M_booking } in
  let free = set [ ("occurrence", notice 5 false) ] in
  compare "a campaign starts as booked" due A_timed A_timed booking Matched;
  compare "no evidence of the booking" due A_timed A_timed plain Unexplained;
  compare "an ID cannot satisfy the booking" due A_timed A_timed id Unexplained;
  compare "a booking cannot replace the ID" free A_timed A_timed booking Unexplained;
  compare "the station ID starts" free A_timed A_timed id Matched;
  compare "same occurrence already served" ~served:5 due A_timed A_timed plain (Drift A_song);
  compare "paid occurrence cannot be free" due A_timed A_queue plain Unexplained;
  compare "a due clip left out" due A_timed A_silence plain Unexplained;
  compare "a turn kept for a request" due A_timed A_silence { plain with turn_held = true }
    (Explained (Timed_waits_for_turn, []));
  compare "preserve all matching rows" quiet A_song A_silence plain
    (Explained (Notice_fills, [ Reserve_deferred; Turn_kept_for_request ]));
  compare "an ID when a song fits" quiet A_song A_timed id (Explained (Notice_fills, []));
  compare "news in the queue" (set [ ("occurrence", notice 5 true); ("head", `String "ready") ])
    A_timed A_queue { plain with started = M_news }
    (Explained (Timed_waits_for_news, [ Head_before_timed ]));
  let music = set [ ("air", `String "song"); ("head", `String "ready") ] in
  compare "music with no cut" music A_continue A_queue plain Unexplained;
  compare "music interrupted" music A_continue A_queue { plain with cut = true }
    (Explained (Music_cut_for_line, []));
  let weather = set [ ("report", `Int 40) ] in
  compare "no question" weather A_report A_song plain Unexplained;
  compare "question asked in advance" weather A_report A_song { plain with asked_ahead = true }
    (Explained (Report_waits, []));
  compare "a song while the turn is kept for a request" weather A_report A_song { plain with turn_held = true }
    (Explained (Station_audio_for_listener, []));
  compare "a kept turn cannot explain a song the clock did not have" (set [ ("left", `Int 10) ])
    A_ambience A_song { plain with turn_held = true } Unexplained;
  compare "a timed deadline alone cannot explain a song that fits"
    weather A_report A_song { plain with timed_deadline = true } Unexplained;
  let minute = { plain with timed_deadline = true } in
  List.iter (fun length ->
    compare "missing or fitting song cannot exceed the minute"
      (set [ ("report", `Int 40); ("song", length) ]) A_report A_song minute Unexplained)
    [ `Null; `Int 300 ];
  compare "one second over" (set [ ("report", `Int 40); ("song", `Int 301) ])
    A_report A_song minute (Explained (Free_timed_minute, []));
  compare "queue playback cannot claim song overrun" quiet A_song A_queue minute Unexplained;
  let before_the_minute report = set [ ("left", `Int 12); ("song", `Null); ("report", `Int report) ] in
  compare "a report beyond the minute" (before_the_minute 17) A_ambience A_report minute
    (Explained (Free_timed_minute, []));
  compare "a report beyond another deadline" (before_the_minute 17) A_ambience A_report plain Unexplained;
  compare "a report while the host returns after an answer"
    (set [ ("panel", `String "pickup"); ("report", `Int 17); ("ambience", `Bool false) ])
    A_silence A_report plain (Explained (Notices_after_answer, []));
  compare "reading beyond the minute" (set [ ("part", `Int max_int); ("song", `Null) ])
    A_ambience A_read minute (Explained (Free_timed_minute, []));
  let tight = set [ ("left", `Int 10) ] in
  compare "slot end" tight A_ambience A_song plain Unexplained;
  compare "timed minute" tight A_ambience A_song { plain with timed_deadline = true }
    (Explained (Free_timed_minute, []))

let () =
  Alcotest.run "radio_clock_wire"
    [ ("station log", Radio_clock_log_cases.cases quiet);
      ( "wire",
        [ Alcotest.test_case "names are the names read" `Quick names_are_the_names_read;
          Alcotest.test_case "decisions" `Quick decisions;
          Alcotest.test_case "where a song ends" `Quick songs;
          Alcotest.test_case "refusals" `Quick refusals;
          Alcotest.test_case "verify the shadow before explaining a difference" `Quick verify_shadow;
          Alcotest.test_case "program" `Quick program;
          Alcotest.test_case "source id" `Quick source_id;
          Alcotest.test_case "the radio worker writes the same names" `Quick python_names ] ) ]
