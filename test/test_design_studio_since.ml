(* masc.design_studio_worker, what an edit did, as the board marks it on both
   drafts. An engine cannot read what another one wrote down of a drawing. *)

open Design_studio_played
open Design_studio_called
open Design_studio_operated
module Board = Design_studio_board_shapes

let texts = Alcotest.(check (list string))

let what_differs =
  let changed key because was is : Yojson.Safe.t =
    `Assoc [ "key", string key; "because", `List (List.map string because); "say", string (key ^ " is otherwise");
             "was", `List (List.map spot was); "is", `List (List.map spot is) ] in [
    changed "e4" [] [ "1440", (20., 140.), (200., 18.) ] [];
    changed "e1" [ "paper" ] [ "390", (39., 0.), (50., 20.) ] [ "390", (39., 0.), (50., 23.6) ];
    changed "paper" [] [] [ "390", (0., 300.), (390., 40.) ] ]

let finds_what_differs run =
  let knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "differ" then Answers (`Assoc [ "changes", `List what_differs; "same", `List [] ])
      else knows asked)

let second = show [ "draft", `Int 2 ]

let is_told run =
  let changed, unasked = reads run Board.since "since" second in
  texts "what the edit changed, and what came of that"
    [ "390: [50x20 at (39, 0)] -> [50x24 at (39, 0), 390x40 at (0, 300)]" ] changed;
  texts "what nobody asked for" [ "1440: [200x18 at (20, 140)] -> []" ] unasked

let both_drafts_get_their_places ~sw folder =
  let run = two_drafts ~sw folder in
  finds_what_differs run;
  is_told run

let another_engine_draws_both_first ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let run = start ~sw folder in
  run.played.engine <- "engine-2";
  finds_what_differs run;
  let knows = run.played.reply in
  holding "draw" run;
  let answer = later ~sw (fun () -> operates run (action "since" second)) in
  pass run.clock 1.;
  (match answer () with
   | Some (ending, _, _) ->
     Alcotest.(check string) "a person is told to come back" "failed_before_effect" ending
   | None -> Alcotest.fail "a person waits for a browser");
  run.played.reply <- knows;
  goes_on folder run;
  is_told run;
  texts "each was drawn again, and nothing was compared before that" [ "draw"; "draw"; "differ" ]
    (List.rev_map (fun asked -> asked.ask) run.played.heard)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_since" [
    "what an edit did", [
      test "is marked on both drafts" both_drafts_get_their_places;
      test "is compared by the engine that drew them" another_engine_draws_both_first ] ]
