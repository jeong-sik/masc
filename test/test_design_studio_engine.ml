(* masc.design_studio_worker with an engine that is played here: every question
   gets its own answer in whatever order they come, an engine that ends or
   hangs takes no question with it, and a drawing is never told to be of
   another browser than the one that made it. *)

open Design_studio_worker
open Design_studio_played

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))

let with_engine ?(start = start) run () =
  Eio_mock.Backend.run (fun () ->
      Eio.Switch.run (fun sw ->
          let clock = clock () and played = create (fun _ -> Waits) in
          let hello = Protocol.hello ~kept:"/kept" ~drawn:"/drawn" ~fonts:"/fonts" ~browser:None in
          let engine = Engine.create ~sw ~sleep:(sleep clock) ~start:(start played) ~hello in
          run ~sw clock played engine))

let said = function
  | Ok answer -> answer
  | Error (Engine.Not_here why) -> "not here: " ^ why
  | Error (Refused { why = _; say }) -> String.concat "; " say
  | Error Starting -> "it is starting"
  | Error Not_yet -> "not yet"
  | Error (Took_too_long seconds) -> Printf.sprintf "ended after %.0f s" seconds
  | Error (Broke_off why) -> "broke off: " ^ why
  | Error Maker_changed -> "maker changed"
  | Error (Another_build (_ : string)) -> "another build"

let later ~sw act =
  let answer = later ~sw act in
  fun () -> Option.fold (answer ()) ~none:"open" ~some:said

let page = String.make 64 'a'
let element mark = Protocol.element ~sheet:page ~parts:[] mark
let ask ~sw engine mark = later ~sw (fun () ->
    Result.map fst (Engine.ask engine ~until:(Engine.after engine 10.) (element mark)))
let markup text : Yojson.Safe.t = `Assoc [ "text", `String text ]

let words = { Words.lang = "ko"; foundation = None; sheet = page; parts = []; pictures = []; fonts = [] }
let look frame = Protocol.look { Protocol.words; order = [] } ~frame ~at:None ~scale:1 Protocol.At_rest

let draw ~sw engine frame = later ~sw (fun () ->
    Result.map (fun (_, (maker : Engine.maker)) -> maker.browser) (Engine.drawn_by engine (look frame)))

let picture : Yojson.Safe.t =
  `Assoc [ "picture", `String page; "width", `Int 390; "height", `Int 865; "say", `List [] ]

let marks played = List.rev_map (fun asked -> match get "mark" asked.question, get "frame" asked.question with
    | `String mark, _ | _, `String mark -> Printf.sprintf "%d: %s" asked.run mark
    | _ -> asked.ask) played.heard

(* -- Questions and answers. -- *)

let every_question_gets_its_own_answer ~sw _ played engine =
  let first = ask ~sw engine "e1" and second = ask ~sw engine "e2" and same = ask ~sw engine "e1" in
  texts "what is open already is not asked again" [ "1: e1"; "1: e2" ] (marks played);
  (match played.heard with
   | [ two; one ] ->
     answers played two.id (markup "둘째");
     check "the later one first" "둘째" (second ());
     check "the other one waits" "open" (first ());
     answers played one.id (markup "첫째")
   | _ -> Alcotest.fail "not two questions");
  check "its own" "첫째" (first ());
  check "whoever asked the same" "첫째" (same ())

let a_question_outlives_an_engine_that_ends ~sw _ played engine =
  let answer = ask ~sw engine "e1" in
  ends played;
  check "it is asked again" "open" (answer ());
  texts "of the next one" [ "1: e1"; "2: e1" ] (marks played);
  answers played (last played).id (markup "빵");
  check "and answered" "빵" (answer ());
  let twice = ask ~sw engine "e2" in
  ends played; settle (); ends played;
  check "not a third time" "broke off: it ended" (twice ());
  Alcotest.(check int) "three were started" 3 played.runs;
  let next = ask ~sw engine "e3" in
  answers played (last played).id (markup "다음");
  check "the next question has a new one" "다음" (next ())

let comparisons_use_the_engine_that_drew_the_pages ~sw _ played engine =
  let question = Protocol.differ ~before:[page] ~after:[page] ~marks:None in
  let until = Engine.after engine 10. in
  let name = match Engine.name engine ~until with
    | Ok name -> name
    | Error trouble -> Alcotest.fail (Engine.words_of trouble) in
  let compare name = later ~sw (fun () ->
      let drawn_by = { Engine.engine = name; browser = "Chromium/1" } in
      Result.map (fun (_ : Protocol.difference) -> "compared") (Engine.ask ~drawn_by engine ~until question)) in
  let here = compare name in
  check "an older engine's request cannot join the current one" "maker changed" (compare "previous" ());
  texts "only the current engine's facts were sent" [ "differ" ] (marks played);
  answers played (last played).id (`Assoc [ "changes", `List []; "same", `List [] ]);
  check "the current question is still answered" "compared" (here ());
  let same_build = compare name in
  ends played; settle ();
  answers played (last played).id (`Assoc [ "changes", `List []; "same", `List [] ]);
  check "a restart with the same engine can retry" "compared" (same_build ());
  let replaced = compare name in
  played.engine <- "engine-2";
  ends played;
  check "an upgrade requires fresh measurements" "maker changed" (replaced ());
  Alcotest.(check (list int)) "no stale retry went to the new engine" [ 1; 1; 2; 2 ]
    (List.rev_map (fun (request : asked) -> request.run) played.heard)

let a_drawing_that_hangs_ends_the_engine ~sw clock played engine =
  let hangs = draw ~sw engine "390" in
  let waits = draw ~sw engine "1440" in
  texts "one drawing at a time" [ "1: 390" ] (marks played);
  pass clock 1.;
  let text = ask ~sw engine "e1" in
  pass clock 10.;
  check "whoever asked for a text does not wait for that" "not yet" (text ());
  pass clock 318.;
  check "a drawing may take its time" "open" (hangs ());
  let late = ask ~sw engine "e2" in
  pass clock 1.;
  check "but not for ever" "ended after 330 s" (hangs ());
  check "it was ended" "1" (String.concat " " (List.map string_of_int played.stopped));
  answers played (List.find (fun asked -> asked.run = 2 && get "mark" asked.question = `String "e2") played.heard).id
    (markup "빵");
  check "what was open besides is asked again" "빵" (late ());
  answers played (List.find (fun asked -> asked.run = 2 && get "frame" asked.question = `String "1440") played.heard).id
    picture;
  check "the next drawing is made" "Chromium/1" (waits ())

let a_drawing_is_of_the_browser_that_made_it ~sw _ played engine =
  let drawing = draw ~sw engine "390" in
  played.browser <- Version "Chromium/2";
  refuses played (last played).id "browser_ended";
  check "it is asked again" "open" (drawing ());
  answers played (last played).id picture;
  check "of the new one" "Chromium/2" (drawing ());
  let again = draw ~sw engine "1440" in
  refuses played (last played).id "browser_ended"; settle ();
  refuses played (last played).id "browser_ended";
  check "not a third time" "it says browser_ended" (again ());
  let heavy = draw ~sw engine "1080x1350" in
  refuses played (last played).id "too_heavy";
  check "a page that is too heavy is not asked for again" "it says too_heavy" (heavy ())

let a_browser_can_come_later ~sw _ played engine =
  played.browser <- Not_installed;
  let text = ask ~sw engine "e1" in
  check "nothing to draw with" "there is no Chromium" (draw ~sw engine "390" ());
  answers played (last played).id (markup "빵");
  check "texts need none, and are not thrown back" "빵" (text ());
  Alcotest.(check int) "of the first one" 1 played.runs;
  played.browser <- Version "Chromium/1";
  let drawing = draw ~sw engine "390" in
  answers played (last played).id picture;
  check "somebody installed one" "Chromium/1" (drawing ())

let a_slow_browser_does_not_need_installing ~sw _ played engine =
  played.browser <- Startup_timed_out;
  let text = ask ~sw engine "e1" in
  let draw () =
    let answer = Design_studio_played.later ~sw (fun () -> Engine.drawn_by engine (look "390")) in
    let no = { Protocol.why = Browser_ended; say = [ "try again when the machine is less busy" ] } in
    Alcotest.(check bool) "a timed out greeting keeps its reason" true
      (answer () = Some (Error (Engine.Refused no))) in
  draw ();
  answers played (last played).id (markup "빵");
  check "the text still has its answer" "빵" (text ());
  Alcotest.(check int) "the first run served both questions" 1 played.runs;
  draw ();
  Alcotest.(check int) "the idle run was retried" 2 played.runs

let another_build_is_told ~sw _ played engine =
  let odd = ask ~sw engine "e1" in
  answers played (last played).id (`Assoc [ "html", `String "<p>" ]);
  check "an answer with other fields" "another build" (odd ());
  let refused = ask ~sw engine "e1" in
  refuses played (last played).id "no_place";
  check "a refusal keeps its words" "it says no_place" (refused ());
  let unknown = ask ~sw engine "e2" in
  refuses played (last played).id "tired";
  check "a reason that is not known" "another build" (unknown ());
  let noise = ask ~sw engine "e3" in
  Eio.Stream.add played.says (Ok "a warning"); settle ();
  answers played (last played).id (markup "빵");
  check "a line that is no answer ends the run" "빵" (noise ())

let one_that_does_not_start_is_tried_again ~sw _ played engine =
  check "it is not there" "not here: node is not on PATH" (ask ~sw engine "e1" ());
  check "it ends before it says hello" "not here: it ended" (ask ~sw engine "e1" ());
  let answer = ask ~sw engine "e1" in
  answers played (last played).id (markup "빵");
  check "somebody installed it" "빵" (answer ())

let missing_at_first played =
  let tries = ref 0 in
  fun () ->
    incr tries;
    match !tries with
    | 1 -> Error "node is not on PATH"
    | 2 -> Ok { Line_program.send = (fun _ -> Ok ()); next_line = (fun () -> Error "it ended"); stop = Fun.id }
    | _ -> start played ()

let it_ends_when_nobody_asks ~sw clock played engine =
  let half_an_hour () = pass clock 900.; pass clock 900. in
  Engine.wake engine; Engine.wake engine; settle ();
  let fetches = later ~sw (fun () ->
      Result.map (fun () -> "fetched")
        (Engine.ask engine ~until:(Engine.after engine 7_200.) (Protocol.fonts { Protocol.words; order = [] }))) in
  half_an_hour (); half_an_hour ();
  Alcotest.(check (list int)) "never under an open question" [] played.stopped;
  answers played (last played).id (`Assoc [ "missing", `List [] ]);
  check "which has its answer" "fetched" (fetches ());
  half_an_hour ();
  Alcotest.(check (list int)) "but then" [ 1 ] played.stopped;
  let next = ask ~sw engine "e1" in
  answers played (last played).id (markup "빵");
  check "the next question starts another one" "빵" (next ());
  Alcotest.(check int) "the second" 2 played.runs

let the_end_of_the_worker_ends_it ~sw _ played engine =
  let answer = ask ~sw engine "e1" in
  Engine.stop engine;
  Alcotest.(check (list int)) "it was ended" [ 1 ] played.stopped;
  check "no other one is started" "not here: the worker ends" (answer ())

let () =
  let test ?start name run = Alcotest.test_case name `Quick (with_engine ?start run) in
  Alcotest.run "design_studio_engine" [
    "questions", [
      test "each gets its own answer" every_question_gets_its_own_answer;
      test "one outlives an engine that ends" a_question_outlives_an_engine_that_ends;
      test "another build is told" another_build_is_told ];
    "drawings", [
      test "a comparison belongs to its engine" comparisons_use_the_engine_that_drew_the_pages;
      test "one that hangs ends the engine" a_drawing_that_hangs_ends_the_engine;
      test "each is of the browser that made it" a_drawing_is_of_the_browser_that_made_it;
      test "a slow browser does not need installing" a_slow_browser_does_not_need_installing;
      test "a browser can come later" a_browser_can_come_later ];
    "the program", [
      test ~start:missing_at_first "one that does not start is tried again" one_that_does_not_start_is_tried_again;
      test "it ends when nobody asks" it_ends_when_nobody_asks;
      test "it ends with the worker" the_end_of_the_worker_ends_it ] ]
