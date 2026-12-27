(* masc.design_studio_worker, what else a Keeper sees of a draft: in a state, with
   other content, at instants, and inside a part. The engine takes a question only
   when it is right to the letter, so what goes out is held against the protocol. *)

open Design_studio_played
open Design_studio_called

let is what expected found = Alcotest.(check bool) what expected found
let texts = Alcotest.(check (list string))
let look run drafts more = call run "design_look" (("of", `List (List.map string drafts)) :: more)

let one_thing_at_a_time ~sw folder =
  let run = two_drafts ~sw folder in
  let hover = "state", string "hover" and empty = "stress", string "empty" and at = "at", string "e1" in
  let moments : string * Yojson.Safe.t = "moments", `List [ `Int 0; `Int 600 ] in
  let cases all : string * Yojson.Safe.t = "cases", `List (List.map (fun one -> `Assoc one) all) in
  List.iter (fun (what, drafts, more) -> is what true (look run drafts more).refused) [
    "two of them", [ "slow-bread/1" ], [ hover; empty ];
    "both of them in a case", [ "slow-bread/1" ], [ cases [ [ hover; empty ] ] ];
    "nothing in a case", [ "slow-bread/1" ], [ cases [ [ at ] ] ];
    "of two drafts", [ "slow-bread/1"; "slow-bread/2" ], [ moments ] ];
  is "the engine is not asked" false (asks run "look" || asks run "beside");
  List.iter (fun (key, value) ->
      ignore (look run [ "slow-bread/1" ] [ key, value ] : told);
      let question = (last run.played).question in
      texts "this one alone" [ key ]
        (List.filter (fun key -> get key question <> `Null) [ "state"; "stress"; "moments"; "cases" ]);
      is "as it came" true (get key question = value)) [ hover; empty; moments; cases [ [ hover; at ]; [ empty ] ] ]

(* Whoever wrote the page knows its classes, and learns the marks from an answer. *)
let a_place_is_a_mark_or_a_selector ~sw folder =
  let run = two_drafts ~sw folder in
  let at place = look run [ "slow-bread/1" ] [ "at", string place ] in
  List.iter (fun place ->
      is place false (at place).refused;
      texts "the engine is asked for what was written" [ place ] [ text_of (get "at" (last run.played).question) ])
    [ "e1"; "e1/e2"; ".price > b" ];
  is "what stands in the text of a part has no place on the page" true (at "bread-row/e2").refused

(* The engine finds a row of a table only where a page asks for its part. *)
let an_element_of_a_part_is_read ~sw folder =
  let run = start ~sw folder in
  let parts = "parts", `Assoc [ "bread-row", string "<tr><td>{bread}</td></tr>" ] in
  ignore (does run "design_draw" (parts :: first) : told);
  let read mark = call run "design_read" [ "of", string ("slow-bread/1#" ^ mark) ] in
  is "a part that is not there" true (read "bread-day/e2").refused;
  is "is not asked for" false (asks run "element");
  has (read "bread-row/e2").text "<h1>빵</h1>";
  let asked key = text_of (get key (last run.played).question) in
  texts "the part stands on a page of its own" [ "<bread-row></bread-row>"; "e1/e2" ]
    [ ok (Bytes.get run.kit.kept (asked "sheet")); asked "mark" ];
  is "a picture shows it only at a place of the page" true (look run [ "slow-bread/1#bread-row/e2" ] []).refused

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_look" [
    "a look", [
      test "asks for one thing at a time" one_thing_at_a_time;
      test "shows a mark, or what a selector finds" a_place_is_a_mark_or_a_selector;
      test "goes inside a part" an_element_of_a_part_is_read ] ]
