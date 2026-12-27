(* masc.design_studio_worker, what else a Keeper sees of a draft: in a state, with
   other content, at instants, inside a part, and one page of several. The engine
   takes a question only when it is right to the letter, so what goes out is held
   against the protocol. *)

open Design_studio_worker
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

(* -- One page of several. -- *)

let sheet = sheet_with [ "home", "빵"; "menu", "차림" ]
let draws page = ("page", string page) :: List.remove_assoc "page" first
let asked run key = text_of (get key (last run.played).question)

let an_address_can_name_a_page () =
  let reads text address = is text true (Address.of_text text = Ok address) in
  let first_release = Address.Version (Option.get (Address.version_of_text "1.0.0")) in
  let on_it = Address.Element ("slow-bread", Number 4, On_the_page "menu:e12/e3") in
  reads "slow-bread/4:order-done" (Page ("slow-bread", Number 4, "order-done"));
  reads "slow-bread@1.0.0:menu" (Page ("slow-bread", first_release, "menu"));
  reads "slow-bread/4:menu#e12/e3" on_it;
  reads "slow-bread/4#menu:e12/e3" on_it;
  reads (Address.element (Address.draft "slow-bread" 4) "menu:e12/e3") on_it;
  reads "slow-bread/4#bread-day/e2" (Element ("slow-bread", Number 4, In_a_part ("bread-day", "e2")));
  List.iter (fun text -> is text true (Result.is_error (Address.of_text text))) [
    "slow-bread:menu"; "slow-bread/4:"; "slow-bread/4:e12"; "slow-bread/4:Menu"; "slow-bread/4:menu#home:e2";
    "slow-bread/4:menu#bread-day/e2" ]

let one_is_seen_in_the_drawing_of_all ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" (draws sheet) : told);
  let menu = look run [ "slow-bread/1:menu" ] in
  let picture frame = Printf.sprintf "glance of %s at %s" sheet frame in
  texts "at the first size" [ picture "menu 390" ] (menu []).pictures;
  texts "at another one" [ picture "menu 1440" ] (menu [ "frame", string "1440" ]).pictures;
  is "a picture of another page" true (menu [ "frame", string "home 390" ]).refused;
  is "nothing is drawn for it" false (asks run "look");
  List.iter (fun (address, more, mark) ->
      ignore (look run [ address ] more : told);
      texts address [ "menu 390"; mark ] [ asked run "frame"; asked run "at" ]) [
    "slow-bread/1:menu#e2", [], "menu:e2";
    "slow-bread/1", [ "at", string "menu:e3" ], "menu:e3";
    "slow-bread/1:menu", [ "at", string "e1" ], "e1";
    "slow-bread/1:menu", [ "at", string ".price" ], ".price" ]

let one_is_drawn_alone ~sw folder =
  let run = start ~sw folder in
  holding "draw" run;
  ignore (after_ten_seconds ~sw run "design_draw" (draws sheet) : told);
  let restarted = start ~sw folder in
  is "nobody has drawn the draft, and it is seen" false (look restarted [ "slow-bread/1:menu" ] []).refused;
  texts "at the first size" [ "menu 390" ] [ asked restarted "frame" ];
  is "the others are not drawn for it" false (asks restarted "draw");
  answers run.played (last run.played).id (`Assoc []); settle ()

let one_is_read ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" (draws sheet) : told);
  let read more = (does run "design_read" (("of", string "slow-bread/1:menu") :: more)).text in
  let outline frame = Printf.sprintf "outline of %s at %s" sheet frame in
  let both = read [] in
  has both "<h1>빵</h1>";
  texts "the markup of the page" [ "menu" ] [ asked run "mark" ];
  List.iter (fun told ->
      has told (outline "menu 390");
      has told (outline "menu 1440");
      is "nothing of another page" false (String_util.contains_substring told (outline "home 390")))
    [ both; read [ "what", string "outline" ] ]

let words_are_found_on_a_page ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" (draws sheet) : told);
  let found address what words =
    (does run "design_read" [ "of", string address; "what", string what; "find", string words ]).text in
  has (found "slow-bread/1:menu" "page" "빵") "from 0: <h1>빵</h1>";
  let outline address = found address "outline" "outline of" in
  List.iter (fun frame -> has (outline "slow-bread/1") (Printf.sprintf "at %s, from " frame))
    [ "390"; "home 1440"; "menu 390" ];
  has (outline "slow-bread/1:menu") "at menu 1440, from ";
  is "nothing of another page" false (String_util.contains_substring (outline "slow-bread/1:menu") "at home 1440")

(* In this engine the outline holds the text of the page, so a line of one is a
   line of the other. The last line is another one at each frame. *)
let what_looks_the_same_is_told_once ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" (draws (sheet ^ "\ne2 is the same\ne1")) : told);
  let read mark = (does run "design_read" [ "of", string ("slow-bread/1#" ^ mark) ]).text in
  has (read "e2") "at 390, 1440, home 390, home 1440, menu 390, menu 1440: e2 is the same";
  let other = read "e1" in
  has other "at home 390: e1 at home 390";
  has other "at menu 390: e1 at menu 390"

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_look" [
    "a look", [
      test "asks for one thing at a time" one_thing_at_a_time;
      test "shows a mark, or what a selector finds" a_place_is_a_mark_or_a_selector;
      test "goes inside a part" an_element_of_a_part_is_read ];
    "one page of several", [
      Alcotest.test_case "has an address" `Quick an_address_can_name_a_page;
      test "is seen in the drawing of all" one_is_seen_in_the_drawing_of_all;
      test "is drawn alone as long as there is none" one_is_drawn_alone;
      test "is read with its outline" one_is_read;
      test "is told where words are found" words_are_found_on_a_page;
      test "and what looks the same on all is told once" what_looks_the_same_is_told_once ] ]
