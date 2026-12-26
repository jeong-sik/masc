(* What stays in heard.sqlite3 when the station stops halfway, and what is gone
   from it when its time is over. *)

module Laws = Radio_heard_laws
module Records = Radio_heard.Records

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let in_folder act () =
  let state = Filename.temp_dir "radio-heard" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
      Unix.rmdir state)
    (fun () -> act state)

let every _ = true
let open_ ?(now = 100) state = Records.open_ ~state ~now ~chosen:every

let using ?now state act =
  let records = ok (open_ ?now state) in
  Fun.protect ~finally:(fun () -> Records.close records) (fun () -> act records)

let morning = { Records.programme = "morning-news"; episode = "guid-1" }
let harbour = { Records.programme = "harbour-talk"; episode = "guid-7" }
let afternoon = { Records.programme = "afternoon-talk"; episode = "1766639100" }

let about source =
  { Records.source; publisher = "Example Radio"; title = "The Morning"; episode_title = Some "Rain"; aired_at = Some 90;
    page = "https://example.org/morning" }

let again = Alcotest.(check bool) "it is fetched again"
let start records ~now key source = Records.start records ~now key (about source)

let answer ?(chosen = every) records ~now key said = Records.answer records ~now ~chosen key said

let hear records key ~until words =
  ok (start records ~now:100 key Laws.Podcast);
  ok (Records.hand_over records ~now:101 key);
  ok (answer records ~now:102 key (Records.Words { words; until }))

let standing ?(now = 500) ?(chosen = every) records key =
  let entries = ok (Records.entries records ~now ~chosen ~since:0) in
  match List.find_opt (fun (entry : Records.entry) -> entry.key = key) entries with
  | Some entry -> entry.standing
  | None -> Alcotest.fail "the episode is not there"

let test_what_was_handed_over_is_not_sent_again state =
  using state (fun records ->
    ok (start records ~now:100 morning Laws.Podcast);
    ok (Records.hand_over records ~now:101 morning));
  using state (fun records ->
    let unanswered = match standing records morning with
      | Records.Unanswered _ -> true
      | Under_way | Unsent _ | Missed | Without_words _ | Undecided _ | Lapsed | Passed_over _ | Written _ -> false in
    Alcotest.(check bool) "nobody knows the answer" true unanswered;
    again false (Result.is_ok (start records ~now:200 morning Laws.Podcast)))

let test_what_did_not_leave_is_fetched_again state =
  using state (fun records -> ok (start records ~now:100 morning Laws.Podcast));
  using state (fun records ->
    again true (Result.is_ok (start records ~now:200 morning Laws.Podcast));
    ok (Records.hand_over records ~now:201 morning);
    ok (answer records ~now:202 morning (Records.Not_sent "the server is not running"));
    again true (Result.is_ok (start records ~now:300 morning Laws.Podcast));
    (* A broadcast is over by then. *)
    ok (start records ~now:300 afternoon Laws.Live);
    Alcotest.(check bool) "on its way" true (standing records afternoon = Records.Under_way);
    ok (answer records ~now:301 afternoon (Records.Not_sent "no connection"));
    again false (Result.is_ok (start records ~now:400 afternoon Laws.Live)))

let test_an_answer_that_nobody_waits_for state =
  using state (fun records ->
    let said = Records.Words { words = "Good morning."; until = 500 } in
    let refused key = Alcotest.(check bool) "refused" true (Result.is_error (answer records ~now:102 key said)) in
    refused morning;
    ok (start records ~now:100 morning Laws.Podcast);
    refused morning;
    ok (Records.hand_over records ~now:101 morning);
    ok (answer records ~now:102 morning said);
    refused morning)

let test_one_program_at_a_time state =
  using state (fun _ ->
    match open_ state with
    | Error reason -> Alcotest.(check string) "why" "another program listens for this station" reason
    | Ok second -> Records.close second; Alcotest.fail "two programs have it open");
  using state (fun records -> hear records morning ~until:1000 "Good morning.");
  let broken _ = failwith "the settings are gone" in
  Alcotest.check_raises "its own trouble" (Failure "the settings are gone") (fun () ->
    ignore (Records.open_ ~state ~now:200 ~chosen:broken : (Records.t, string) result));
  using state ignore

(* Every byte that the station has in its folder. *)
let on_disk state =
  Sys.readdir state |> Array.to_list
  |> List.map (fun name -> In_channel.with_open_bin (Filename.concat state name) In_channel.input_all)
  |> String.concat "\n"

let holds text ~sub =
  let size = String.length sub in
  let rec from at = at + size <= String.length text && (String.equal (String.sub text at size) sub || from (at + 1)) in
  from 0

let sentence = "The harbour bridge opens at nine tomorrow."

(* Longer than a page of the file, so that it also lies on pages of its own. *)
let long_words = String.concat " " (List.init 400 (fun _ -> sentence))

let test_no_byte_is_left_after_its_time state =
  using state (fun records ->
    hear records morning ~until:1000 long_words;
    hear records harbour ~until:1000 "Boats leave late.";
    let write key piece passage =
      Records.decide records ~now:500 ~chosen:every key ~by:"editor" (Records.Writes { piece; passage }) in
    Alcotest.(check bool) "written" true (write morning "A bridge has news." sentence = Ok ());
    Alcotest.(check bool) "it is there before" true (holds (on_disk state) ~sub:"harbour bridge");
    ok (Records.tidy records ~now:999 ~chosen:every);
    Alcotest.(check bool) "still read" true
      (ok (Records.words records ~now:999 ~chosen:every morning) = Some long_words);
    (* The settings drop one programme, and only its words go. *)
    ok (Records.tidy records ~now:999 ~chosen:(String.equal harbour.programme));
    Alcotest.(check bool) "gone from the disk" false (holds (on_disk state) ~sub:"harbour bridge");
    Alcotest.(check bool) "the other stays" true
      (ok (Records.words records ~now:999 ~chosen:every harbour) = Some "Boats leave late.");
    ok (Records.tidy records ~now:1000 ~chosen:every);
    Alcotest.(check bool) "its time is over" false (holds (on_disk state) ~sub:"Boats leave");
    Alcotest.(check bool) "what the newsroom wrote stays" true
      (standing records morning = Records.Written { by = "editor"; at = 500; piece = "A bridge has news." });
    again false (Result.is_ok (start records ~now:2000 morning Laws.Podcast)))

let sqlite state act =
  let db = Sqlite3.db_open (Filename.concat state "heard.sqlite3") in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () -> act (fun sql ->
    Sqlite3.Rc.check (Sqlite3.exec db sql)))

(* The power fails while the words are removed: the journal is still there. *)
let test_a_removal_that_was_cut_short state =
  using state (fun records -> hear records morning ~until:1000 long_words);
  let journal = Filename.concat state "heard.sqlite3-journal" in
  sqlite state (fun run ->
    run "PRAGMA secure_delete = ON; BEGIN IMMEDIATE; UPDATE episodes SET words = NULL";
    Unix.link journal (journal ^ "-kept");
    run "COMMIT");
  let file = In_channel.with_open_bin (Filename.concat state "heard.sqlite3") In_channel.input_all in
  Alcotest.(check bool) "the words are gone" false (holds file ~sub:"harbour bridge");
  Sys.rename (journal ^ "-kept") journal;
  using ~now:999 state (fun records ->
    Alcotest.(check bool) "they are back" true
      (ok (Records.words records ~now:999 ~chosen:every morning) = Some long_words));
  using ~now:1000 state (fun _ ->
    Alcotest.(check bool) "removed when it is opened" false (holds (on_disk state) ~sub:"harbour bridge"))

let test_a_step_that_cannot_be_written state =
  using state (fun records ->
    hear records harbour ~until:1000 sentence;
    ok (start records ~now:100 morning Laws.Podcast);
    let failed what result = Alcotest.(check bool) what true (Result.is_error result) in
    sqlite state (fun run ->
      run "CREATE TRIGGER full BEFORE UPDATE ON episodes BEGIN SELECT RAISE(ABORT, 'the disk is full'); END");
    failed "handed over" (Records.hand_over records ~now:101 morning);
    failed "removed" (Records.tidy records ~now:1000 ~chosen:every);
    sqlite state (fun run -> run "DROP TRIGGER full");
    ok (Records.hand_over records ~now:102 morning);
    ok (Records.tidy records ~now:1000 ~chosen:every);
    Alcotest.(check bool) "removed after all" false (holds (on_disk state) ~sub:"harbour bridge"))

let test_words_that_come_too_late state =
  using state (fun records ->
    let late key ~now ~chosen =
      ok (start records ~now:100 key Laws.Podcast);
      ok (Records.hand_over records ~now:101 key);
      ok (answer records ~now ~chosen key (Records.Words { words = sentence; until = 1000 })) in
    late morning ~now:1000 ~chosen:every;
    late harbour ~now:102 ~chosen:(String.equal morning.programme);
    Alcotest.(check bool) "never on the disk" false (holds (on_disk state) ~sub:"harbour bridge");
    Alcotest.(check bool) "nobody can decide any more" true (standing records harbour = Records.Lapsed);
    again false (Result.is_ok (start records ~now:200 harbour Laws.Podcast)))

let test_the_words_are_not_read_after_their_time state =
  using state (fun records ->
    hear records morning ~until:1000 sentence;
    let undecided = Records.Undecided { until = 1000 } in
    Alcotest.(check bool) "someone may decide" true (standing records ~now:999 morning = undecided);
    Alcotest.(check bool) "too late" true (standing records ~now:1000 morning = Records.Lapsed);
    Alcotest.(check (option string)) "before anybody tidied" None
      (ok (Records.words records ~now:1000 ~chosen:every morning)))

let test_a_decision state =
  using state (fun records ->
    hear records morning ~until:1000 sentence;
    let decide ?(now = 500) key verdict = Records.decide records ~now ~chosen:every key ~by:"editor" verdict in
    let writes passage = Records.Writes { piece = "A bridge has news."; passage } in
    let refused what why verdict = Alcotest.(check bool) what true (decide morning verdict = Error why) in
    refused "words that nobody said" Records.Not_in_the_transcript (writes "closes at nine");
    refused "no words" Records.Not_in_the_transcript (writes "");
    refused "only a blank" Records.Not_in_the_transcript (writes " ");
    Alcotest.(check bool) "too late" true
      (decide ~now:1000 morning (writes sentence) = Error Records.No_words_to_decide_on);
    Alcotest.(check bool) "never heard" true
      (decide harbour (writes sentence) = Error Records.No_words_to_decide_on);
    Alcotest.(check bool) "passed over" true (decide morning (Records.Passes { why = "only advertisements" }) = Ok ());
    refused "a second time" Records.Decided_before (writes sentence);
    Alcotest.(check bool) "as it was decided" true
      (standing records morning = Records.Passed_over { by = "editor"; at = 500; why = "only advertisements" }))

let test_a_file_of_another_edition state =
  let db = Sqlite3.db_open (Filename.concat state "heard.sqlite3") in
  Sqlite3.Rc.check (Sqlite3.exec db "CREATE TABLE episodes(id TEXT); PRAGMA user_version = 7");
  ignore (Sqlite3.db_close db : bool);
  Alcotest.(check bool) "refused" true (Result.is_error (open_ state))

let () =
  let case name act = Alcotest.test_case name `Quick (in_folder act) in
  Alcotest.run "radio heard"
    [ ( "listening",
        [ case "what was handed over is not sent again" test_what_was_handed_over_is_not_sent_again;
          case "what did not leave is fetched again" test_what_did_not_leave_is_fetched_again;
          case "an answer that nobody waits for" test_an_answer_that_nobody_waits_for;
          case "a step that cannot be written" test_a_step_that_cannot_be_written;
          case "one program at a time" test_one_program_at_a_time;
          case "a file of another edition" test_a_file_of_another_edition ] );
      ( "the words",
        [ case "no byte is left after its time" test_no_byte_is_left_after_its_time;
          case "a removal that was cut short" test_a_removal_that_was_cut_short;
          case "words that come too late" test_words_that_come_too_late;
          case "they are not read after their time" test_the_words_are_not_read_after_their_time;
          case "a decision" test_a_decision ] ) ]
