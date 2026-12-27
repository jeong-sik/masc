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

(* Only the engine knows what is there, and at which frame. *)
let a_place_goes_out_as_it_came ~sw folder =
  let run = two_drafts ~sw folder in
  let asked key told = if told.refused then Alcotest.fail told.text else text_of (get key (last run.played).question) in
  let read mark = call run "design_read" [ "of", string ("slow-bread/1#" ^ mark) ] in
  let see at = asked "at" (look run [ "slow-bread/1" ] [ "frame", string "parts"; "at", string at ]) in
  let marks = [ "e12"; "e12/e3"; "bread-row"; "bread-row/e2"; "bread-row:2:hover/e2/e1"; "e5@bread-row:open" ] in
  texts "to be read" marks (List.map (fun mark -> asked "mark" (read mark)) marks);
  (* Whoever wrote a page knows its classes, and looks by a selector too. *)
  let places = ".price" :: "main > em" :: marks in
  texts "to be seen" places (List.map see places);
  let heard = List.length run.played.heard in
  List.iter (fun text -> is text true (read text).refused)
    [ "bread row"; "e12:hover"; "bread-row:"; "bread-row/x"; "e5@e6"; "e1@e2@bread-row"; ".price" ];
  Alcotest.(check int) "nothing else goes out" heard (List.length run.played.heard)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_look" [
    "a look", [
      test "asks for one thing at a time" one_thing_at_a_time;
      test "finds a place" a_place_goes_out_as_it_came ] ]
