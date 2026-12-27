(* masc.design_studio_worker, what drafts have in common: a person is asked all
   the same when nobody can measure it, no draft is drawn twice for it, and what
   a Keeper reads of it can be sent as it stands. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let is what expected found = Alcotest.(check bool) what expected found
let shows run arguments = ignore (does run "design_show" arguments : told)
let waiting run = ok (Store.read run.kit.store (fun db -> Rounds.open_of db "slow-bread"))
let count run ask = List.length (List.filter (fun asked -> String.equal asked.ask ask) run.played.heard)

(* What the engine does about the facts of two drawings. *)
let compares run act =
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask "alike" then act asked.question else knows asked)

(* Three that say other words, in one foundation. *)
let three_drafts run =
  ignore (does run "design_draw" first : told);
  List.iter (fun word -> ignore (does run "design_edit" (edit [ swap "느린" word ]) : told)) [ "바쁜"; "빠른" ]

(* The question is worth more than what stands beside it. *)
let a_person_is_asked_without_it ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let without = start ~sw folder ~begins:(fun _ () -> Error "node is not on PATH") in
  shows without (ask [ 1; 2 ]);
  let round = Option.get (waiting without) in
  is "and nothing is told of what nobody measured" true (round.differ = [] && round.common = None)

let the_same_call_asks_when_there_was_no_time ~sw folder =
  let run = two_drafts ~sw folder in
  let knows = run.played.reply in
  compares run (fun _ -> Waits);
  let told = after_ten_seconds ~sw run "design_show" (ask [ 1; 2 ]) in
  is "it takes longer than a call" true (told.refused && waiting run = None);
  answers run.played (last run.played).id (alike ~build:2 []); settle ();
  run.played.reply <- knows;
  shows run (ask [ 1; 2 ]);
  is "and then a person is asked" true (Option.is_some (waiting run))

(* A drawing that lacks a font is not kept, so whoever asks for it draws it. *)
let a_draft_is_not_drawn_for_each_comparison ~sw folder =
  let run = start ~sw folder in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "draw" then Answers (drawing drawn ~whole:false page [ "390" ]) else knows asked);
  three_drafts run;
  let before = count run "draw" in
  shows run (ask [ 1; 2; 3 ]);
  Alcotest.(check int) "each once" 3 (count run "draw" - before)

let edit_in told =
  let begins = "design_edit " in
  let call_in line = match String_util.find_substring line begins with
    | None -> None
    | Some at ->
      let from = at + String.length begins in
      (match Yojson.Safe.from_string (String.sub line from (String.length line - from)) with
       | `Assoc arguments -> Some arguments
       | _ -> Alcotest.fail "this is no call") in
  List.find_map call_in (String.split_on_char '\n' told.text)

let what_a_keeper_reads_can_be_sent ~sw folder =
  let run = two_drafts ~sw folder in
  let told = does run "design_show" (ask ~decides:"build" [ 1; 2 ]) in
  ignore (does run "design_edit" (Option.get (edit_in told)) : told);
  let newest = List.hd (drafts run) in
  is "it is the second draft in the colours of the first" true
    (newest.parent = Some 2 && newest.took = [ Foundation.Colour, "slow-bread/1" ])

(* A page can look otherwise by what is written into it alone. design_edit
   refuses to take what a draft has already. *)
let one_foundation_has_nothing_to_give ~sw folder =
  let run = start ~sw folder in
  three_drafts run;
  compares run (fun _ -> Answers (alike ~build:2 [ "colour", 10; "type", 10; "scale", 10; "shape", 2; "content", 2 ]));
  List.iter (fun decides ->
      let decides = Decides.text decides in
      let told = does run "design_show" (ask ~decides [ 1; 2; 3 ]) in
      is ("no such call is told of " ^ decides) true (Option.is_none (edit_in told))) Decides.all

let a_page_is_held_against_the_others ~sw folder =
  let run = start ~sw folder in
  let types page = does run "design_draw" [ "design", string "slow-bread"; "page", string page ] in
  ignore (does run "design_draw" first : told);
  ignore (types "<p>호밀</p>" : told);
  let facts_of_the_first = string (Bytes.name (Printf.sprintf "facts of %s at 390" page)) in
  compares run (fun question ->
      Answers (alike ~build:(if get "other" question = facts_of_the_first then 7 else 6) []));
  let told = types "<p>보리</p>" in
  let names draft = String_util.contains_substring told.text draft in
  is "it stands on the skeleton of both, and nearer to one" true (names "slow-bread/1" && not (names "slow-bread/2"));
  let before = count run "alike" in
  ignore (does run "design_edit" (edit ~draft:"slow-bread/3" [ swap "보리" "밀" ]) : told);
  Alcotest.(check int) "an edit is not held against them" before (count run "alike")

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_likeness" [
    "a round", [
      test "is put without it" a_person_is_asked_without_it;
      test "is put by the same call when there was no time" the_same_call_asks_when_there_was_no_time;
      test "draws each draft once" a_draft_is_not_drawn_for_each_comparison;
      test "tells a call that works" what_a_keeper_reads_can_be_sent;
      test "tells none that would be refused" one_foundation_has_nothing_to_give ];
    "a page", [ test "is held against the other ones" a_page_is_held_against_the_others ] ]
