(* masc.design_studio_worker, what comes of drawing a draft: a drawing is not
   lost when nobody waits for it any more, one that failed or lacks a font is
   not the last word, two are held against each other only when one browser
   made both, and every broken promise is told. *)

open Design_studio_worker
open Design_studio_played

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let ok = function Ok value -> value | Error why -> Alcotest.fail why

let with_folder run () = in_a_folder (fun folder ->
    Eio_mock.Backend.run (fun () -> Eio.Switch.run (fun sw -> run ~sw folder)))

(* One run of the worker on this folder, with an engine of its own. *)
type run = { played : t; drawings : Drawings.t; kept : Bytes.t; drawn : Bytes.t }

let start ~sw ?(browser = "Chromium/1") folder reply =
  let inside = Filename.concat folder in
  let kept = Bytes.create (inside "kept") and drawn = Bytes.create (inside "drawn") in
  let clock = clock () and played = create (reply drawn) in
  played.browser <- Version browser;
  let hello = Protocol.hello ~kept:(Bytes.folder kept) ~drawn:(Bytes.folder drawn) ~fonts:"/fonts" ~browser:None in
  let engine = Engine.create ~sw ~sleep:(sleep clock) ~start:(Design_studio_played.start played) ~hello in
  let drawings = Drawings.create ~sw (Store.create ~state:folder) ~kept ~drawn engine ~now:(fun () -> clock.time) in
  { played; drawings; kept; drawn }

let draft ?(n = 1) run page =
  let words = { Words.lang = "ko"; foundation = None; sheet = ok (Bytes.put run.kept page); parts = []; pictures = [] } in
  { Drawings.brief = "동네 빵집";
    draft = { design = "slow-bread"; n; parent = None; took = []; wears = None; words = ok (Words.put run.kept words);
              frames = [ "390" ]; note = ""; who = "bakery"; at = 1. } }

let waits (_ : Bytes.t) (_ : asked) = Waits

let draws ?whole ?(page = "빵") drawn asked = match asked.ask with
  | "fonts" -> Answers (`Assoc [ "missing", `List [] ])
  | _ -> Answers (drawing drawn ?whole page [ "390" ])

let nobody_waits = Eio.Promise.create_resolved ()
let for_ever = fst (Eio.Promise.create ())

let said = function
  | Ok ({ maker; _ } : Drawings.made) -> "drawn by " ^ maker.browser
  | Error Drawings.Goes_on -> "it goes on"
  | Error (Unanswered trouble) -> Engine.words_of trouble
  | Error (Records why) -> why
  | Error (Flawed { flaw = _; mending = _ }) -> "a flaw"

let make ?(fetch = false) ?(until = for_ever) run asked = said (Drawings.make run.drawings asked ~fetch ~until:(lazy until))

let state run asked = match Drawings.state run.drawings asked with
  | Drawings.Drawn (_ : Protocol.drawn) -> "drawn"
  | Being_drawn -> "being drawn"
  | Not_drawn trouble -> said (Error trouble)
  | Never_drawn -> "never drawn"

let asks run = List.rev_map (fun asked -> asked.ask) run.played.heard

(* -- Drawings. -- *)

let a_drawing_outlives_whoever_asked ~sw folder =
  let run = start ~sw folder waits in
  let page = draft run "<h1>빵</h1>" in
  check "before" "never drawn" (state run page);
  check "nobody waits" "it goes on" (make run page ~until:nobody_waits);
  settle ();
  check "it goes on" "being drawn" (state run page);
  answers run.played (last run.played).id (drawing run.drawn "빵" [ "390" ]); settle ();
  check "it is there" "drawn" (state run page);
  let later = start ~sw folder waits in
  check "another run of the worker has it" "drawn by Chromium/1" (make later page);
  texts "without asking" [] (asks later);
  Fs_compat.remove_tree (Bytes.folder run.drawn);
  run.played.reply <- draws run.drawn;
  check "somebody removed the pictures" "never drawn" (state run page);
  check "whoever asks gets new ones" "drawn by Chromium/1" (make run page);
  texts "so it is drawn again" [ "draw"; "draw" ] (asks run)

let an_engine_that_comes_back_draws_once ~sw folder =
  let run browser page = start ~sw ~browser folder (draws ~page) in
  let first = run "Chromium/1" "빵" in
  let page = draft first "<h1>빵</h1>" in
  let without_the_pictures run =
    Fs_compat.remove_tree (Bytes.folder run.drawn);
    make run page in
  check "one draws" "drawn by Chromium/1" (make first page);
  check "then another one" "drawn by Chromium/2" (without_the_pictures (run "Chromium/2" "느린 빵"));
  let back = run "Chromium/1" "빵" in
  check "then the first one again" "drawn by Chromium/1" (without_the_pictures back);
  check "and what it drew is found" "drawn by Chromium/1" (make back page);
  texts "without asking twice" [ "draw" ] (asks back)

let what_failed_is_told_and_then_tried_again ~sw folder =
  let run = start ~sw folder waits in
  let page = draft run "<h1>빵</h1>" in
  check "nobody waits" "it goes on" (make run page ~until:nobody_waits);
  settle ();
  refuses run.played (last run.played).id "bytes_differ"; settle ();
  check "a list says so" "it says bytes_differ" (state run page);
  check "whoever asks next hears it" "it says bytes_differ" (make run page);
  texts "of the drawing that was made" [ "draw" ] (asks run);
  run.played.reply <- draws run.drawn;
  check "and whoever asks then gets a new one" "drawn by Chromium/1" (make run page);
  texts "that was asked for" [ "draw"; "draw" ] (asks run)

let a_page_that_is_too_heavy_is_drawn_once ~sw folder =
  let run = start ~sw folder (fun _ _ -> Refuses "too_heavy") in
  let page = draft run "<h1>빵</h1>" in
  check "whoever asks hears it" "it says too_heavy" (make run page);
  check "and so does everybody else" "it says too_heavy" (make run page);
  texts "of one drawing" [ "draw" ] (asks run)

let one_without_its_font_is_not_the_last_word ~sw folder =
  let run = start ~sw folder (draws ~whole:false) in
  let page = draft run "<h1>빵</h1>" in
  check "it is shown" "drawn by Chromium/1" (make run page ~fetch:true);
  check "whoever only looks brings no font" "drawn by Chromium/1" (make run page);
  run.played.reply <- draws run.drawn;
  check "the font comes" "drawn by Chromium/1" (make run page ~fetch:true);
  check "and the drawing is kept" "drawn by Chromium/1" (make run page ~fetch:true);
  texts "four calls" [ "fonts"; "draw"; "draw"; "fonts"; "draw" ] (asks run)

let one_that_cannot_be_read_is_made_again ~sw folder =
  let run = start ~sw folder draws in
  let page = draft run "<h1>빵</h1>" in
  check "it is drawn" "drawn by Chromium/1" (make run page);
  (* Another version of the worker may have other fields. *)
  ok (Store.write (Store.create ~state:folder) (fun db -> Store.add db "UPDATE drawings SET drawn = '{}'" []));
  check "nothing can be told of it" "never drawn" (state run page);
  check "whoever asks gets a new one" "drawn by Chromium/1" (make run page);
  check "which stays" "drawn" (state run page);
  texts "it took two" [ "draw"; "draw" ] (asks run)

let two_that_are_compared_have_one_maker ~sw folder =
  let made run asked = match Drawings.make run.drawings asked ~fetch:false ~until:(lazy for_ever) with
    | Ok made -> made
    | Error trouble -> Alcotest.fail (said (Error trouble)) in
  let pair run ~before ~after there =
    match Drawings.pair run.drawings ~before ~after there ~until:(lazy for_ever) with
    | Ok (first, second) -> said (Ok first) ^ ", " ^ said (Ok second)
    | Error trouble -> said (Error trouble) in
  (* Each engine here draws one page, whatever it is asked for. *)
  let there_are run ~before ~after = match Drawings.both run.drawings ~before ~after with
    | Ok None -> "none"
    | Ok (Some (first, second)) -> if String.equal first.page second.page then "two by one engine" else "two by two"
    | Error trouble -> said (Error trouble) in
  let old = start ~sw folder (draws ~page:"빵") in
  let before = draft old "<h1>빵</h1>" and after = draft old ~n:2 "<h1>느린 빵</h1>" in
  ignore (made old before : Drawings.made);
  let run = start ~sw ~browser:"Chromium/2" folder (draws ~page:"느린 빵") in
  let there = made run after in
  check "whoever does not wait has nothing to compare" "none" (there_are run ~before ~after);
  check "the first one is drawn again" "drawn by Chromium/2, drawn by Chromium/2" (pair run ~before ~after there);
  check "then both are there" "two by one engine" (there_are run ~before ~after);
  let third = draft old ~n:3 "<h1>빵집</h1>" in
  let there = made old third in
  check "also when another one has drawn the first one since" "two by one engine" (there_are run ~before ~after:third);
  let newest = start ~sw ~browser:"Chromium/3" folder draws in
  check "neither can be made as it was" "drawn by Chromium/3, drawn by Chromium/3"
    (pair newest ~before:after ~after:third there)

(* -- What is said of them. -- *)

let drawn_with folder bounds =
  ok (Argument_shape.read Protocol.drawn "a drawing" (drawing (Bytes.create folder) "빵" [ "390" ] ~bounds))

let verdict (judged : Judge.judged) =
  let says = List.map (fun (reading : Protocol.reading) -> reading.say) in
  (match judged.verdict with
   | Judge.Kept -> "kept"
   | Broken by -> "broken by " ^ String.concat " " (says by)
   | Not_measured -> "not measured"
   | Not_comparable -> "not comparable")
  ^ (match judged.meant with [] -> "" | meant -> ", meant " ^ String.concat " " (says meant))

let names = List.map (fun (judged : Judge.judged) -> judged.bound.promise)

let every_reading_counts ~sw:_ folder =
  let small = reading (3, 1) "three" and large = reading (5, 1) "five" and meant = reading ~meant:"on purpose" (6, 1) "six" in
  let judged readings = match Judge.promises (drawn_with folder [ at_most "sizes <= 4" (4, 1) readings ]) with
    | [ judged ] -> verdict judged
    | [] | _ :: _ -> Alcotest.fail "not one promise" in
  check "none lies outside" "kept" (judged [ small ]);
  check "one does" "broken by five" (judged [ large; small ]);
  check "and one does on purpose" "broken by five, meant six" (judged [ meant; large; small ]);
  check "only that one" "kept, meant six" (judged [ meant ]);
  check "there is nothing of it" "not measured" (judged []);
  let nothing = reading (5, 0) "five of nothing" in
  check "a number that says nothing" "not comparable" (judged [ nothing ]);
  let of_every_design = at_most ~check:"uneven" "the spaces are even" (4, 1) [ nothing; large ] in
  let report = Report.of_drawing Report.Short (drawn_with folder [ of_every_design ]) in
  Alcotest.(check bool) "and what lies beside it is not lost" true
    (List.exists (String_util.string_contains_substring ~needle:"; five") report)

let what_an_edit_broke_is_all_told ~sw:_ folder =
  let promise n readings = at_most (Printf.sprintf "promise %d" n) (4, 1) readings in
  let kept = [ reading (3, 1) "three" ] and broken = [ reading (5, 1) "five" ] in
  let all = List.init 40 Fun.id in
  let overlaps places = at_most ~check:"overlap" "words do not lie on other words" (1, 100)
      (List.map (reading (2, 100)) places) in
  let before = drawn_with folder (promise 0 broken :: overlaps [ "e2 on e1"; "e4 on e3" ]
                                  :: List.map (fun n -> promise n kept) (List.init 20 succ)) in
  let after = drawn_with folder (overlaps [ "e4 on e3"; "e9 on e8" ] :: List.map (fun n -> promise n broken) all) in
  let changed key because line = { Protocol.key; because; line; was = []; is = [] } in
  let difference = { Protocol.changed = [
      changed "title.size" [] "title.size"; changed "e2 place" [ "title.size" ] "e2";
      changed "e9 colour" [ "e8" ] "e9" ]; same = [] } in
  let since = Judge.since ~before ~after ~edited:[ "title.size" ] difference in
  texts "broken as it was" [ "words do not lie on other words"; "promise 0" ] (names (List.map fst since.still));
  check "with the place that is new in front" "broken by e9 on e8 e4 on e3" (verdict (fst (List.hd since.still)));
  Alcotest.(check int) "kept before, or not promised before" 39 (List.length since.newly);
  let lines = List.map (fun (changed : Protocol.changed) -> changed.line) in
  texts "asked for" [ "title.size" ] (lines since.asked);
  texts "came of it" [ "e2" ] (lines since.followed);
  texts "nobody asked for it" [ "e9" ] (lines since.unasked);
  let report = Report.since Report.Short ~parent:"slow-bread/1" since after in
  let is_told n = List.exists (String_util.string_contains_substring ~needle:(Printf.sprintf "promise %d:" n)) report in
  Alcotest.(check (list int)) "the short report has every one" [] (List.filter (fun n -> not (is_told n)) all)

let what_an_edit_mended_is_told ~sw:_ folder =
  let promises = [ at_most "sizes <= 4" (4, 1); at_most "area(accent) <= 4%" (4, 100);
                   at_most ~check:"uneven" "the spaces are even" (2, 1) ] in
  let drawn readings = drawn_with folder (List.map2 ( @@ ) promises readings) in
  let before = drawn (List.map (fun _ -> [ reading (5, 1) "five" ]) promises) in
  let after = drawn [ [ reading (3, 1) "three" ]; []; [] ] in
  let since = Judge.since ~before ~after ~edited:[] { Protocol.changed = []; same = [] } in
  texts "none is broken now" [] (names (since.newly @ List.map fst since.still));
  texts "and the second one has nothing left to hold it against" [ "sizes <= 4"; "the spaces are even" ]
    (names since.mended)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_drawings" [
    "drawings", [
      test "one outlives whoever asked" a_drawing_outlives_whoever_asked;
      test "an engine that comes back draws once" an_engine_that_comes_back_draws_once;
      test "what failed is told and tried again" what_failed_is_told_and_then_tried_again;
      test "a page that is too heavy is drawn once" a_page_that_is_too_heavy_is_drawn_once;
      test "one without its font is not kept" one_without_its_font_is_not_the_last_word;
      test "one that cannot be read is made again" one_that_cannot_be_read_is_made_again;
      test "two that are compared have one maker" two_that_are_compared_have_one_maker ];
    "promises", [
      test "every reading counts" every_reading_counts;
      test "what an edit broke is all told" what_an_edit_broke_is_all_told;
      test "what an edit mended is told" what_an_edit_mended_is_told ] ]
