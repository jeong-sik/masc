(* masc.design_studio_worker with an engine that is played here: every question
   gets its own answer in whatever order they come, an engine that ends or
   hangs takes no question with it, and a drawing is never told to be of
   another browser than the one that made it. *)

open Design_studio_worker
module Fiber = Eio.Fiber
module Promise = Eio.Promise

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))

(* -- A clock that is turned by hand. -- *)

type clock = { mutable time : float; mutable asleep : (float * unit Promise.u) list }

let sleep clock seconds =
  let woken, wake = Promise.create () in
  clock.asleep <- (clock.time +. seconds, wake) :: clock.asleep;
  Promise.await woken

let settle () = for _ = 1 to 50 do Fiber.yield () done

let pass clock seconds =
  clock.time <- clock.time +. seconds;
  let due, later = List.partition (fun (at, _) -> at <= clock.time) clock.asleep in
  clock.asleep <- later;
  List.iter (fun (_, wake) -> Promise.resolve wake ()) due;
  settle ()

(* -- The engine, played. -- *)

type asked = { run : int; id : int; ask : string; question : Yojson.Safe.t }

type played = {
  mutable runs : int;
  mutable browser : string option;
  mutable heard : asked list;  (* The last one first. Without the hellos. *)
  mutable says : (string, string) result Eio.Stream.t;  (* Of the run that is there. *)
  mutable stopped : int list;
}

let get key = function
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let answers played id answer =
  Eio.Stream.add played.says (Ok (Yojson.Safe.to_string (`Assoc [ "id", `Int id; "ok", answer ])))

let refuses played id why =
  Eio.Stream.add played.says (Ok (Yojson.Safe.to_string (
      `Assoc [ "id", `Int id; "no", `Assoc [ "why", `String why; "say", `List [ `String ("it says " ^ why) ] ] ])))

let ends played = Eio.Stream.add played.says (Error "it ended")

let start played () =
  played.runs <- played.runs + 1;
  let run = played.runs and says = Eio.Stream.create max_int in
  played.says <- says;
  Ok { Line_program.send = (fun line ->
      let question = Yojson.Safe.from_string line in
      (match get "id" question, get "ask" question with
       | `Int id, `String "hello" ->
         let seen = match played.browser with
           | Some version -> "browser", `String version
           | None -> "none", `String "there is no Chromium" in
         answers played id (`Assoc [ "engine", `String "engine-1"; seen ])
       | `Int id, `String ask -> played.heard <- { run; id; ask; question } :: played.heard
       | _ -> Alcotest.fail "a question without a number");
      Ok ());
       next_line = (fun () -> Eio.Stream.take says);
       stop = (fun () -> played.stopped <- run :: played.stopped) }

let with_engine ?(start = start) run () =
  Eio_mock.Backend.run (fun () ->
      Eio.Switch.run (fun sw ->
          let clock = { time = 0.; asleep = [] } in
          let played = { runs = 0; browser = Some "Chromium/1"; heard = []; says = Eio.Stream.create 0; stopped = [] } in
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
  | Error (Another_build (_ : string)) -> "another build"

(* What comes of a question, in a fiber of its own. *)
let later ~sw act =
  let answer = Fiber.fork_promise ~sw act in
  settle ();
  fun () -> settle (); match Promise.peek answer with
    | Some answer -> said (Result.get_ok answer)
    | None -> "open"

let page = String.make 64 'a'
let element mark = Protocol.element ~sheet:page ~parts:[] mark
let ask ~sw engine mark = later ~sw (fun () ->
    Result.map fst (Engine.ask engine ~until:(Engine.after engine 10.) (element mark)))
let markup text : Yojson.Safe.t = `Assoc [ "text", `String text ]

let words = { Words.lang = "ko"; foundation = None; sheet = page; parts = []; pictures = [] }
let look frame = Protocol.look { Protocol.words; order = [] } ~frame ~at:None ~scale:1

let draw ~sw engine frame = later ~sw (fun () ->
    Result.map (fun (_, (maker : Engine.maker)) -> maker.browser) (Engine.drawn_by engine (look frame)))

let picture : Yojson.Safe.t =
  `Assoc [ "picture", `String page; "width", `Int 390; "height", `Int 865; "say", `List [] ]

let marks played = List.rev_map (fun asked -> match get "mark" asked.question, get "frame" asked.question with
    | `String mark, _ | _, `String mark -> Printf.sprintf "%d: %s" asked.run mark
    | _ -> asked.ask) played.heard

let last played = match played.heard with
  | asked :: _ -> asked.id
  | [] -> Alcotest.fail "nothing was asked"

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
  answers played (last played) (markup "빵");
  check "and answered" "빵" (answer ());
  let twice = ask ~sw engine "e2" in
  ends played; settle (); ends played;
  check "not a third time" "broke off: it ended" (twice ());
  Alcotest.(check int) "three were started" 3 played.runs;
  let next = ask ~sw engine "e3" in
  answers played (last played) (markup "다음");
  check "the next question has a new one" "다음" (next ())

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
  played.browser <- Some "Chromium/2";
  refuses played (last played) "browser_ended";
  check "it is asked again" "open" (drawing ());
  answers played (last played) picture;
  check "of the new one" "Chromium/2" (drawing ());
  let again = draw ~sw engine "1440" in
  refuses played (last played) "browser_ended"; settle ();
  refuses played (last played) "browser_ended";
  check "not a third time" "it says browser_ended" (again ());
  let heavy = draw ~sw engine "1080x1350" in
  refuses played (last played) "too_heavy";
  check "a page that is too heavy is not asked for again" "it says too_heavy" (heavy ())

let a_browser_can_come_later ~sw _ played engine =
  played.browser <- None;
  let text = ask ~sw engine "e1" in
  check "nothing to draw with" "there is no Chromium" (draw ~sw engine "390" ());
  answers played (last played) (markup "빵");
  check "texts need none, and are not thrown back" "빵" (text ());
  Alcotest.(check int) "of the first one" 1 played.runs;
  played.browser <- Some "Chromium/1";
  let drawing = draw ~sw engine "390" in
  answers played (last played) picture;
  check "somebody installed one" "Chromium/1" (drawing ())

let another_build_is_told ~sw _ played engine =
  let odd = ask ~sw engine "e1" in
  answers played (last played) (`Assoc [ "html", `String "<p>" ]);
  check "an answer with other fields" "another build" (odd ());
  let refused = ask ~sw engine "e1" in
  refuses played (last played) "no_place";
  check "a refusal keeps its words" "it says no_place" (refused ());
  let unknown = ask ~sw engine "e2" in
  refuses played (last played) "tired";
  check "a reason that is not known" "another build" (unknown ());
  let noise = ask ~sw engine "e3" in
  Eio.Stream.add played.says (Ok "a warning"); settle ();
  answers played (last played) (markup "빵");
  check "a line that is no answer ends the run" "빵" (noise ())

let one_that_does_not_start_is_tried_again ~sw _ played engine =
  check "it is not there" "not here: node is not on PATH" (ask ~sw engine "e1" ());
  check "it ends before it says hello" "not here: it ended" (ask ~sw engine "e1" ());
  let answer = ask ~sw engine "e1" in
  answers played (last played) (markup "빵");
  check "somebody installed it" "빵" (answer ())

let missing_at_first played =
  let tries = ref 0 in
  fun () ->
    incr tries;
    match !tries with
    | 1 -> Error "node is not on PATH"
    | 2 -> Ok { Line_program.send = (fun _ -> Ok ()); next_line = (fun () -> Error "it ended"); stop = Fun.id }
    | _ -> start played ()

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
      test "one that hangs ends the engine" a_drawing_that_hangs_ends_the_engine;
      test "each is of the browser that made it" a_drawing_is_of_the_browser_that_made_it;
      test "a browser can come later" a_browser_can_come_later ];
    "the program", [
      test ~start:missing_at_first "one that does not start is tried again" one_that_does_not_start_is_tried_again;
      test "it ends with the worker" the_end_of_the_worker_ends_it ] ]
